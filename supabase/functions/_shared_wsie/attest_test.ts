// Tests for App Attest verification.
//
// Assertions can be built here from scratch: an assertion is signed by the
// device key, and a test can generate one. An attestation's chain ends at
// Apple's root, which nothing local can sign under, so these tests build their
// own root, intermediate and leaf and pass that root to `verifyAttestation`.
// Each check is then failed on its own, with every other part of the
// attestation left valid. One more test confirms the default root rejects the
// test chain, so production trusts Apple's root only.
//
// A fixture captured from a real device covers what a synthetic chain cannot:
// that Apple's real certificates parse and verify. Those tests skip themselves
// unless the file exists and the run may read it. CI may read only
// supabase/migrations_reference, so CI always skips them. See
// fixtures/README.md for how to capture one.
//
// Run: deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/

import { assert, assertEquals, assertRejects } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { BasicConstraintsExtension, Extension, X509CertificateGenerator } from 'npm:@peculiar/x509@1.12.3';
import {
  APP_IDS,
  AttestError,
  base64ToBytes,
  derToRawSignature,
  parseAuthData,
  sha256,
  verifyAssertion,
  verifyAttestation,
} from './attest.ts';

const EC_P256 = { name: 'ECDSA', namedCurve: 'P-256' } as const;
const RP_ID = APP_IDS[0];

function bytesToBase64(bytes: Uint8Array): string {
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary);
}

function concat(...parts: Uint8Array[]): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

/** The 37-byte blob an assertion carries: the App ID hash, a flags byte, and
 * the signature counter. */
async function authenticatorData(rpId: string, counter: number): Promise<Uint8Array> {
  const rpIdHash = await sha256(new TextEncoder().encode(rpId));
  const tail = new Uint8Array(5);
  new DataView(tail.buffer).setUint32(1, counter, false);
  return concat(rpIdHash, tail);
}

/** WebCrypto signs ECDSA into raw r‖s. Apple's assertions are DER, so the
 * fixture has to go the other way from `derToRawSignature`. */
function rawToDerSignature(raw: Uint8Array): Uint8Array {
  const encodeInteger = (value: Uint8Array): Uint8Array => {
    let start = 0;
    while (start < value.length - 1 && value[start] === 0) start++;
    let trimmed = value.subarray(start);
    // DER integers are signed, so a leading byte over 0x7f needs a zero in
    // front of it or it reads as negative.
    if (trimmed[0] & 0x80) trimmed = concat(new Uint8Array([0]), trimmed);
    return concat(new Uint8Array([0x02, trimmed.length]), trimmed);
  };
  const body = concat(encodeInteger(raw.subarray(0, 32)), encodeInteger(raw.subarray(32, 64)));
  return concat(new Uint8Array([0x30, body.length]), body);
}

/**
 * CBOR for `{ signature: <bytes>, authenticatorData: <bytes> }`, written by
 * hand so the tests do not depend on an encoder as well as a decoder.
 *
 * Only two shapes are needed: a definite-length map of two pairs, text keys
 * under 24 characters, and byte strings under 65536 bytes.
 */
function cborAssertion(signature: Uint8Array, authData: Uint8Array): Uint8Array {
  const textKey = (name: string): Uint8Array => {
    const bytes = new TextEncoder().encode(name);
    return concat(new Uint8Array([0x60 | bytes.length]), bytes);
  };
  const byteString = (bytes: Uint8Array): Uint8Array => {
    const header = new Uint8Array(3);
    header[0] = 0x59; // byte string, two-byte length
    new DataView(header.buffer).setUint16(1, bytes.length, false);
    return concat(header, bytes);
  };
  return concat(
    new Uint8Array([0xa2]), // map of two pairs
    textKey('signature'),
    byteString(signature),
    textKey('authenticatorData'),
    byteString(authData),
  );
}

interface Fixture {
  assertion: string;
  publicKeyJwk: JsonWebKey;
}

/** A signed assertion the verifier should accept, plus the key that signed it. */
async function makeAssertion(
  options: { rpId?: string; counter?: number; clientDataHash?: Uint8Array; corruptSignature?: boolean } = {},
): Promise<Fixture> {
  const rpId = options.rpId ?? RP_ID;
  const counter = options.counter ?? 1;
  const clientDataHash = options.clientDataHash ?? await sha256(new TextEncoder().encode('body'));

  const keys = await crypto.subtle.generateKey(EC_P256, true, ['sign', 'verify']);
  const authData = await authenticatorData(rpId, counter);
  const nonce = await sha256(authData, clientDataHash);
  const raw = new Uint8Array(
    await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, keys.privateKey, nonce),
  );
  if (options.corruptSignature) raw[0] ^= 0xff;

  return {
    assertion: bytesToBase64(cborAssertion(rawToDerSignature(raw), authData)),
    publicKeyJwk: await crypto.subtle.exportKey('jwk', keys.publicKey),
  };
}

const BODY_HASH = await sha256(new TextEncoder().encode('body'));

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

Deno.test('parseAuthData reads the fixed prefix of an attestation blob', () => {
  const rpIdHash = new Uint8Array(32).fill(7);
  const counterBytes = new Uint8Array([0x00, 0x00, 0x01, 0x02]);
  const aaguid = new Uint8Array(16).fill(9);
  const credentialId = new Uint8Array(32).fill(3);
  const bytes = concat(
    rpIdHash,
    new Uint8Array([0x40]),
    counterBytes,
    aaguid,
    new Uint8Array([0x00, 0x20]),
    credentialId,
  );

  const parsed = parseAuthData(bytes);
  assertEquals(parsed.rpIdHash, rpIdHash);
  assertEquals(parsed.flags, 0x40);
  assertEquals(parsed.counter, 258);
  assertEquals(parsed.aaguid, aaguid);
  assertEquals(parsed.credentialId, credentialId);
});

Deno.test('parseAuthData stops at the counter for an assertion blob', async () => {
  const parsed = parseAuthData(await authenticatorData(RP_ID, 5));
  assertEquals(parsed.counter, 5);
  assertEquals(parsed.aaguid, null);
  assertEquals(parsed.credentialId, null);
});

Deno.test('parseAuthData rejects a blob too short to hold a counter', () => {
  const error = assertRejectsSync(() => parseAuthData(new Uint8Array(36)));
  assertEquals(error.code, 'malformed_auth_data');
});

Deno.test('derToRawSignature pads both halves to 32 bytes', () => {
  // r is one byte, s is 33 bytes because its top bit is set.
  const der = new Uint8Array([
    0x30,
    0x26,
    0x02,
    0x01,
    0x05,
    0x02,
    0x21,
    0x00,
    ...new Array(32).fill(0xff),
  ]);
  const raw = derToRawSignature(der);
  assertEquals(raw.length, 64);
  assertEquals(raw[31], 5);
  assertEquals(raw.subarray(0, 31), new Uint8Array(31));
  assertEquals(raw.subarray(32), new Uint8Array(32).fill(0xff));
});

Deno.test('derToRawSignature rejects something that is not a signature', () => {
  const error = assertRejectsSync(() => derToRawSignature(new Uint8Array([0x04, 0x02, 0x01, 0x02])));
  assertEquals(error.code, 'malformed_signature');
});

Deno.test('base64ToBytes accepts base64url as well as base64', () => {
  assertEquals(base64ToBytes('_-8='), base64ToBytes('/+8='));
});

/** `assertRejects` is for promises; these throw synchronously. */
function assertRejectsSync(body: () => unknown): AttestError {
  try {
    body();
  } catch (error) {
    assert(error instanceof AttestError, `expected AttestError, got ${error}`);
    return error;
  }
  throw new Error('expected a throw');
}

// ---------------------------------------------------------------------------
// Assertions
// ---------------------------------------------------------------------------

Deno.test('a well-formed assertion verifies and returns its counter', async () => {
  const fixture = await makeAssertion({ counter: 4 });
  const result = await verifyAssertion({
    assertion: fixture.assertion,
    clientDataHash: BODY_HASH,
    publicKeyJwk: fixture.publicKeyJwk,
    rpId: RP_ID,
    previousCounter: 3,
  });
  assertEquals(result.counter, 4);
});

Deno.test('an assertion for another App ID is rejected', async () => {
  const fixture = await makeAssertion({ rpId: 'SUFCW5V2QV.com.example.other' });
  await assertRejects(
    () =>
      verifyAssertion({
        assertion: fixture.assertion,
        clientDataHash: BODY_HASH,
        publicKeyJwk: fixture.publicKeyJwk,
        rpId: RP_ID,
        previousCounter: 0,
      }),
    AttestError,
    'rp_id_mismatch',
  );
});

Deno.test('a counter that has not moved is a replay', async () => {
  const fixture = await makeAssertion({ counter: 7 });
  await assertRejects(
    () =>
      verifyAssertion({
        assertion: fixture.assertion,
        clientDataHash: BODY_HASH,
        publicKeyJwk: fixture.publicKeyJwk,
        rpId: RP_ID,
        previousCounter: 7,
      }),
    AttestError,
    'counter_replayed',
  );
});

Deno.test('a corrupted signature is rejected', async () => {
  const fixture = await makeAssertion({ corruptSignature: true });
  await assertRejects(
    () =>
      verifyAssertion({
        assertion: fixture.assertion,
        clientDataHash: BODY_HASH,
        publicKeyJwk: fixture.publicKeyJwk,
        rpId: RP_ID,
        previousCounter: 0,
      }),
    AttestError,
    'bad_signature',
  );
});

Deno.test('an assertion signed over one body does not verify against another', async () => {
  const fixture = await makeAssertion();
  const otherHash = await sha256(new TextEncoder().encode('a different body'));
  await assertRejects(
    () =>
      verifyAssertion({
        assertion: fixture.assertion,
        clientDataHash: otherHash,
        publicKeyJwk: fixture.publicKeyJwk,
        rpId: RP_ID,
        previousCounter: 0,
      }),
    AttestError,
    'bad_signature',
  );
});

Deno.test('a signature from a different key is rejected', async () => {
  const fixture = await makeAssertion();
  const other = await crypto.subtle.generateKey(EC_P256, true, ['sign', 'verify']);
  const otherJwk = await crypto.subtle.exportKey('jwk', other.publicKey);
  await assertRejects(
    () =>
      verifyAssertion({
        assertion: fixture.assertion,
        clientDataHash: BODY_HASH,
        publicKeyJwk: otherJwk,
        rpId: RP_ID,
        previousCounter: 0,
      }),
    AttestError,
    'bad_signature',
  );
});

Deno.test('a body that is not CBOR is rejected', async () => {
  const fixture = await makeAssertion();
  await assertRejects(
    () =>
      verifyAssertion({
        assertion: bytesToBase64(new TextEncoder().encode('not cbor at all, really not')),
        clientDataHash: BODY_HASH,
        publicKeyJwk: fixture.publicKeyJwk,
        rpId: RP_ID,
        previousCounter: 0,
      }),
    AttestError,
  );
});

// ---------------------------------------------------------------------------
// Attestation
// ---------------------------------------------------------------------------

const FIXTURE_PATH = new URL('./fixtures/attestation.json', import.meta.url);

/** False when the fixture is absent and also when the suite may not read it,
 * which is how CI runs it. The permission is checked rather
 * than tripped over so the run never stops on a prompt. */
function fixtureExists(): boolean {
  try {
    if (Deno.permissions.querySync({ name: 'read', path: FIXTURE_PATH }).state !== 'granted') return false;
    Deno.statSync(FIXTURE_PATH);
    return true;
  } catch {
    return false;
  }
}

Deno.test({
  name: 'a real attestation from a device verifies',
  ignore: !fixtureExists(),
  fn: async () => {
    const fixture = JSON.parse(await Deno.readTextFile(FIXTURE_PATH)) as {
      keyId: string;
      attestation: string;
      installId: string;
      timestamp: number;
      capturedAt?: string;
    };

    const result = await verifyAttestation({
      keyId: fixture.keyId,
      attestation: fixture.attestation,
      clientDataHash: await sha256(new TextEncoder().encode(`${fixture.installId}|${fixture.timestamp}`)),
      // The leaf certificate is only valid for a few days, so the fixture is
      // judged at the moment it was captured rather than at the moment the
      // test runs. Nothing else in the check depends on the clock.
      now: new Date(fixture.capturedAt ?? fixture.timestamp * 1000),
    });

    assert(APP_IDS.includes(result.rpId as typeof APP_IDS[number]));
    assertEquals(result.publicKeyJwk.crv, 'P-256');
  },
});

Deno.test({
  name: 'an attestation with a tampered key ID is rejected',
  ignore: !fixtureExists(),
  fn: async () => {
    const fixture = JSON.parse(await Deno.readTextFile(FIXTURE_PATH)) as {
      keyId: string;
      attestation: string;
      installId: string;
      timestamp: number;
      capturedAt?: string;
    };
    const tampered = base64ToBytes(fixture.keyId);
    tampered[0] ^= 0xff;
    const clientDataHash = await sha256(new TextEncoder().encode(`${fixture.installId}|${fixture.timestamp}`));

    await assertRejects(
      () =>
        verifyAttestation({
          keyId: bytesToBase64(tampered),
          attestation: fixture.attestation,
          clientDataHash,
          now: new Date(fixture.capturedAt ?? fixture.timestamp * 1000),
        }),
      AttestError,
    );
  },
});

// ---------------------------------------------------------------------------
// Attestation, against a test chain
// ---------------------------------------------------------------------------

type CborValue = string | Uint8Array | CborValue[] | { [key: string]: CborValue };

/** CBOR for the four shapes an attestation object uses, written by hand so
 * the tests do not depend on an encoder as well as a decoder. */
function cbor(value: CborValue): Uint8Array<ArrayBuffer> {
  const head = (major: number, length: number): Uint8Array<ArrayBuffer> => {
    if (length < 24) return new Uint8Array([(major << 5) | length]);
    if (length < 256) return new Uint8Array([(major << 5) | 24, length]);
    const out = new Uint8Array(3);
    out[0] = (major << 5) | 25;
    new DataView(out.buffer).setUint16(1, length, false);
    return out;
  };
  if (typeof value === 'string') {
    const bytes = new TextEncoder().encode(value);
    return concat(head(3, bytes.length), bytes);
  }
  if (value instanceof Uint8Array) return concat(head(2, value.length), value);
  if (Array.isArray(value)) return concat(head(4, value.length), ...value.map(cbor));
  const keys = Object.keys(value);
  return concat(head(5, keys.length), ...keys.flatMap((key) => [cbor(key), cbor(value[key])]));
}

/** The nonce extension as Apple writes it: SEQUENCE { [1] { OCTET STRING } }. */
function nonceExtension(nonce: Uint8Array): Uint8Array<ArrayBuffer> {
  const octets = concat(new Uint8Array([0x04, nonce.length]), nonce);
  const wrapper = concat(new Uint8Array([0xa1, octets.length]), octets);
  return concat(new Uint8Array([0x30, wrapper.length]), wrapper);
}

const NONCE_OID = '1.2.840.113635.100.8.2';
const SIGNING = { name: 'ECDSA', hash: 'SHA-256' } as const;
const CHAIN_NOW = new Date('2026-12-10T12:00:00Z');
const VALIDITY = { notBefore: new Date('2026-12-01T00:00:00Z'), notAfter: new Date('2027-01-01T00:00:00Z') };
const ATTEST_CLIENT_DATA_HASH = await sha256(new TextEncoder().encode('install|1765368000'));
const PRODUCTION_AAGUID = concat(new TextEncoder().encode('appattest'), new Uint8Array(7));
const DEVELOPMENT_AAGUID = new TextEncoder().encode('appattestdevelop');

/** One field of an otherwise valid attestation, made wrong. */
interface Spoil {
  /** The intermediate is signed by a key the root never certified. */
  strangerSignsIntermediate?: boolean;
  /** The leaf is signed by a key the intermediate never certified. */
  strangerSignsLeaf?: boolean;
  /** The leaf carries a nonce over some other client data. */
  wrongNonce?: boolean;
  /** The reported key ID is not the hash of the leaf's key. */
  wrongKeyId?: boolean;
  appId?: string;
  counter?: number;
  aaguid?: Uint8Array;
  /** The credential ID in the auth data is not the key ID. */
  wrongCredentialId?: boolean;
}

/** A root, an intermediate and a leaf over a fresh device key, laid out the
 * way Apple's attestation object is, with one field spoiled if asked. */
async function makeAttestation(spoil: Spoil = {}) {
  const generate = () => crypto.subtle.generateKey(EC_P256, true, ['sign', 'verify']);
  const [rootKeys, intermediateKeys, strangerKeys, deviceKeys] = await Promise.all([
    generate(),
    generate(),
    generate(),
    generate(),
  ]);
  const ca = [new BasicConstraintsExtension(true, undefined, true)];

  const root = await X509CertificateGenerator.createSelfSigned({
    ...VALIDITY,
    serialNumber: '01',
    name: 'CN=Test App Attest Root',
    keys: rootKeys,
    signingAlgorithm: SIGNING,
    extensions: ca,
  });
  const intermediate = await X509CertificateGenerator.create({
    ...VALIDITY,
    serialNumber: '02',
    subject: 'CN=Test App Attest Intermediate',
    issuer: root.subject,
    publicKey: intermediateKeys.publicKey,
    signingKey: (spoil.strangerSignsIntermediate ? strangerKeys : rootKeys).privateKey,
    signingAlgorithm: SIGNING,
    extensions: ca,
  });

  const keyIdBytes = await sha256(new Uint8Array(await crypto.subtle.exportKey('raw', deviceKeys.publicKey)));
  const credentialId = spoil.wrongCredentialId ? new Uint8Array(32).fill(5) : keyIdBytes;
  const counter = new Uint8Array(4);
  new DataView(counter.buffer).setUint32(0, spoil.counter ?? 0, false);
  const authData = concat(
    await sha256(new TextEncoder().encode(spoil.appId ?? RP_ID)),
    new Uint8Array([0x40]),
    counter,
    spoil.aaguid ?? PRODUCTION_AAGUID,
    new Uint8Array([0x00, credentialId.length]),
    credentialId,
  );
  const nonceClientData = spoil.wrongNonce ? await sha256(new TextEncoder().encode('other')) : ATTEST_CLIENT_DATA_HASH;

  const leaf = await X509CertificateGenerator.create({
    ...VALIDITY,
    serialNumber: '03',
    subject: 'CN=Test App Attest Leaf',
    issuer: intermediate.subject,
    publicKey: deviceKeys.publicKey,
    signingKey: (spoil.strangerSignsLeaf ? strangerKeys : intermediateKeys).privateKey,
    signingAlgorithm: SIGNING,
    extensions: [new Extension(NONCE_OID, false, nonceExtension(await sha256(authData, nonceClientData)))],
  });

  const object = cbor({
    fmt: 'apple-appattest',
    attStmt: { x5c: [new Uint8Array(leaf.rawData), new Uint8Array(intermediate.rawData)], receipt: new Uint8Array(0) },
    authData,
  });
  return {
    root,
    deviceKeys,
    input: {
      keyId: bytesToBase64(spoil.wrongKeyId ? new Uint8Array(32).fill(9) : keyIdBytes),
      attestation: bytesToBase64(object),
      clientDataHash: ATTEST_CLIENT_DATA_HASH,
      now: CHAIN_NOW,
    },
  };
}

Deno.test('an attestation whose every check holds verifies and returns the device key', async () => {
  const { root, deviceKeys, input } = await makeAttestation();
  const result = await verifyAttestation(input, root);
  assertEquals(result.rpId, RP_ID);
  const expected = await crypto.subtle.exportKey('jwk', deviceKeys.publicKey);
  assertEquals([result.publicKeyJwk.x, result.publicKeyJwk.y], [expected.x, expected.y]);
});

Deno.test("by default only Apple's root is trusted, so a chain under any other root fails", async () => {
  const { input } = await makeAttestation();
  await assertRejects(() => verifyAttestation(input), AttestError, 'bad_certificate_chain');
});

const ATTESTATION_FAILURES: [string, Spoil | 'expired', string][] = [
  ['an intermediate the root never signed', { strangerSignsIntermediate: true }, 'bad_certificate_chain'],
  ['a leaf the intermediate never signed', { strangerSignsLeaf: true }, 'bad_certificate_chain'],
  ['a chain judged after it expired', 'expired', 'bad_certificate_chain'],
  ['a nonce over other client data', { wrongNonce: true }, 'nonce_mismatch'],
  ['a key ID that is not the hash of the key', { wrongKeyId: true }, 'key_id_mismatch'],
  ['another App ID', { appId: 'SUFCW5V2QV.com.example.other' }, 'rp_id_mismatch'],
  ['a key that has already signed', { counter: 1 }, 'bad_counter'],
  ['a development-environment key', { aaguid: DEVELOPMENT_AAGUID }, 'bad_aaguid'],
  ['a credential ID that is not the key ID', { wrongCredentialId: true }, 'credential_id_mismatch'],
];

for (const [what, spoil, code] of ATTESTATION_FAILURES) {
  Deno.test(`an attestation with ${what} is rejected as ${code}`, async () => {
    const { root, input } = await makeAttestation(spoil === 'expired' ? {} : spoil);
    const judged = spoil === 'expired' ? { ...input, now: new Date('2027-02-01T00:00:00Z') } : input;
    await assertRejects(() => verifyAttestation(judged, root), AttestError, code);
  });
}

Deno.test('an attestation that is not CBOR is rejected before any crypto runs', async () => {
  await assertRejects(
    () =>
      verifyAttestation({
        keyId: bytesToBase64(new Uint8Array(32).fill(1)),
        attestation: bytesToBase64(new TextEncoder().encode('nowhere near an attestation object')),
        clientDataHash: BODY_HASH,
        now: new Date('2026-09-03T00:00:00Z'),
      }),
    AttestError,
  );
});

Deno.test('a key ID that is not 32 bytes is rejected', async () => {
  await assertRejects(
    () =>
      verifyAttestation({
        keyId: bytesToBase64(new Uint8Array(16)),
        attestation: bytesToBase64(new Uint8Array(8)),
        clientDataHash: BODY_HASH,
        now: new Date('2026-09-03T00:00:00Z'),
      }),
    AttestError,
    'bad_key_id',
  );
});
