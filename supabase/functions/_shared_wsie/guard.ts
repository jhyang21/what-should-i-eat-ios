// Rate limits and App Attest, shared by the wsie_ functions.
//
// The patterns are TidyNote's (`tidynote_organize/index.ts`), renamed to the
// wsie_ objects. Import-safe: every secret is read through `deps.env` inside
// a call, never at import time.

import { sha256 as sha256Bytes, type verifyAssertion, type verifyAttestation } from './attest.ts';
import { clientIp, hourKey, INSTALL_ID_PATTERN, type JsonObject, onlyKeys, WsieError } from './http.ts';

/** What every wsie_ handler needs. Injected so tests never open a socket. */
export interface GuardDeps {
  env(key: string): string | undefined;
  now(): Date;
  /** One unit against `key` in `window`; false once the window holds `limit`. */
  consumeRate(key: string, window: string, limit: number): Promise<boolean>;
}

/** One stored App Attest key. `public_key` is a JWK as JSON. */
export interface AttestKeyRow {
  key_id: string;
  install_id: string;
  rp_id: string;
  public_key: string;
  counter: number;
  last_seen_at?: string;
}

/** The App Attest half. Verification is injected so handler tests can drive
 * the routing without a real chain; `attest_test.ts` tests the crypto. */
export interface AttestDeps {
  verifyAttestation: typeof verifyAttestation;
  verifyAssertion: typeof verifyAssertion;
  getAttestKey(keyId: string): Promise<AttestKeyRow | null>;
  putAttestKey(row: AttestKeyRow): Promise<void>;
  touchAttestKey(keyId: string, counter: number): Promise<void>;
}

export function log(tag: string, fields: Record<string, unknown>): void {
  console.log(JSON.stringify({ tag, ...fields }));
}

export function logError(tag: string, fields: Record<string, unknown>): void {
  console.error(JSON.stringify({ tag, ...fields }));
}

// ---------------------------------------------------------------------------
// Rate limits
// ---------------------------------------------------------------------------

/** Rate limiting is advisory: if the counter itself is broken, serving the
 * request beats a hard outage. */
export async function withinRate(
  deps: GuardDeps,
  tag: string,
  key: string,
  window: string,
  limit: number,
): Promise<boolean> {
  try {
    return await deps.consumeRate(key, window, limit);
  } catch (error) {
    logError(tag, { event: 'rate_limit_unavailable', message: String(error) });
    return true;
  }
}

let ipHashKeyWarned = false;

/** Exposed so tests start from a clean flag. */
export function _resetIpHashKeyWarning(): void {
  ipHashKeyWarned = false;
}

/**
 * The rate-limit bucket for a caller's IP: an HMAC keyed with
 * WSIE_IP_HASH_KEY. A bare SHA-256 of an IPv4 address anonymizes nothing (a
 * laptop enumerates 2^32), so the raw address never reaches the database.
 *
 * Null when the secret is missing: one fixed key would drop every caller in
 * the world into one bucket, so the IP limit is skipped instead, and that is
 * logged once per isolate.
 */
export async function ipRateKey(deps: GuardDeps, tag: string, ip: string, prefix: string): Promise<string | null> {
  const secret = deps.env('WSIE_IP_HASH_KEY');
  if (!secret) {
    if (!ipHashKeyWarned) {
      ipHashKeyWarned = true;
      logError(tag, { event: 'ip_limit_unconfigured' });
    }
    return null;
  }
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, [
    'sign',
  ]);
  const signature = await crypto.subtle.sign('HMAC', key, encoder.encode(ip));
  const hex = Array.from(new Uint8Array(signature))
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
  return `${prefix}:${hex}`;
}

export interface RateRule {
  /** Bucket prefix; the install ID or the IP HMAC follows it. */
  prefix: string;
  by: 'install' | 'ip';
  window: string;
  limit: number;
}

/** Consumes each rule in order and throws `rate_limited` at the first full
 * one. */
export async function enforceRates(
  req: Request,
  deps: GuardDeps,
  tag: string,
  installId: string,
  rules: RateRule[],
): Promise<void> {
  const ip = clientIp(req);
  for (const rule of rules) {
    let key: string | null;
    if (rule.by === 'install') {
      key = `${rule.prefix}:${installId}`;
    } else {
      key = ip ? await ipRateKey(deps, tag, ip, rule.prefix) : null;
    }
    if (key && !(await withinRate(deps, tag, key, rule.window, rule.limit))) {
      throw new WsieError('rate_limited');
    }
  }
}

// ---------------------------------------------------------------------------
// App Attest
// ---------------------------------------------------------------------------

/**
 * How hard App Attest is enforced, from WSIE_ATTEST_MODE.
 *
 * Unset means `grace`: the Simulator cannot attest, and the app ships before
 * enforcement is switched on. A value that is set but unrecognized means
 * `enforce`, so a typo fails closed rather than silently turning the control
 * off.
 */
export type AttestMode = 'enforce' | 'grace' | 'off';

export function attestMode(raw: string | undefined): AttestMode {
  if (raw === undefined || raw === '') return 'grace';
  return raw === 'grace' || raw === 'off' ? raw : 'enforce';
}

/** A key ID is the base64 of a SHA-256: 43 characters and one pad. */
export const KEY_ID_PATTERN = /^[A-Za-z0-9+/\-_]{43}=$/;
const MAX_ATTESTATION_CHARS = 16_000;
const MAX_ASSERTION_CHARS = 4_000;
const ATTESTS_PER_HOUR = 5;
const MAX_ATTESTATION_SKEW_SECONDS = 300;

export const KEY_ID_HEADER = 'x-wsie-key-id';
export const ASSERTION_HEADER = 'x-wsie-assertion';

/**
 * Checks the assertion headers on a request, per the attest mode.
 *
 * Runs ahead of the rate limits on purpose: a caller who cannot prove it is
 * the app must not spend any install's budget. Throws `attest_failed` on a bad
 * or missing assertion (missing only under `enforce`) and `upstream` when the
 * key store is down -- an outage is not a forgery, and a 401 would tell a
 * genuine install to throw its key away.
 */
export async function checkAssertion(
  req: Request,
  deps: GuardDeps & AttestDeps,
  tag: string,
  installId: string,
  userTag: string,
  bodyBytes: Uint8Array,
): Promise<void> {
  const mode = attestMode(deps.env('WSIE_ATTEST_MODE'));
  if (mode === 'off') return;

  const keyIdHeader = req.headers.get(KEY_ID_HEADER);
  const assertionHeader = req.headers.get(ASSERTION_HEADER);

  if (keyIdHeader === null && assertionHeader === null) {
    if (mode === 'enforce') throw new WsieError('attest_failed', 'unattested');
    // Grace: one line per unattested request, to watch old builds drain.
    log(tag, { event: 'unattested', user: userTag });
    return;
  }

  // Half a pair proves nothing, and reading it as "absent" would let a caller
  // opt out of enforcement by sending one header.
  if (keyIdHeader === null || assertionHeader === null) throw new WsieError('attest_failed', 'half a header pair');

  let row: AttestKeyRow | null;
  try {
    row = KEY_ID_PATTERN.test(keyIdHeader) ? await deps.getAttestKey(keyIdHeader) : null;
  } catch (error) {
    logError(tag, { event: 'attest_lookup_failed', user: userTag, message: String(error) });
    throw new WsieError('upstream', 'attest store unavailable');
  }

  let counter: number;
  try {
    if (!row) throw new Error('unknown key id');
    // The key is bound to the install it attested under.
    if (row.install_id !== installId) throw new Error('key belongs to another install');
    if (assertionHeader.length > MAX_ASSERTION_CHARS) throw new Error('assertion too long');
    ({ counter } = await deps.verifyAssertion({
      assertion: assertionHeader,
      clientDataHash: await sha256Bytes(bodyBytes),
      publicKeyJwk: JSON.parse(row.public_key),
      rpId: row.rp_id,
      previousCounter: Number(row.counter ?? 0),
    }));
  } catch (error) {
    logError(tag, { event: 'assertion_rejected', user: userTag, message: String(error) });
    throw new WsieError('attest_failed', 'assertion rejected');
  }

  try {
    await deps.touchAttestKey(keyIdHeader, counter);
  } catch (error) {
    // The signature was good. A lost counter write costs replay protection
    // for this key until the next write lands, a smaller harm than refusing a
    // request that proved who sent it.
    logError(tag, { event: 'attest_touch_failed', user: userTag, message: String(error) });
  }
}

const ATTEST_FIELDS = ['op', 'installId', 'keyId', 'attestation', 'timestamp'] as const;

/**
 * Registers one App Attest key against one install ID:
 * `{ op: "attest", installId, keyId, attestation, timestamp }`, where the
 * attestation's clientDataHash is SHA-256 of `"<installId>|<timestamp>"` and
 * `timestamp` is Unix seconds within five minutes of server time.
 *
 * Works in every attest mode, so keys can be registered before enforcement is
 * switched on. Returns nothing on success; the caller answers 204. `userTag`
 * is the caller's hash of the install ID, for log lines.
 */
export async function registerKey(
  req: Request,
  deps: GuardDeps & AttestDeps,
  tag: string,
  payload: JsonObject,
  userTag: string,
): Promise<void> {
  onlyKeys(payload, ATTEST_FIELDS, 'attest');
  const { installId, keyId, attestation, timestamp } = payload;

  if (typeof installId !== 'string' || !INSTALL_ID_PATTERN.test(installId)) throw new WsieError('bad_request');
  if (typeof keyId !== 'string' || !KEY_ID_PATTERN.test(keyId)) throw new WsieError('bad_request');
  if (typeof attestation !== 'string' || attestation.length === 0 || attestation.length > MAX_ATTESTATION_CHARS) {
    throw new WsieError('bad_request');
  }
  if (typeof timestamp !== 'number' || !Number.isInteger(timestamp)) throw new WsieError('bad_request');

  const now = deps.now();

  await enforceRates(req, deps, tag, installId, [
    { prefix: 'attest:i', by: 'install', window: hourKey(now), limit: ATTESTS_PER_HOUR },
    { prefix: 'attest:ip', by: 'ip', window: hourKey(now), limit: ATTESTS_PER_HOUR },
  ]);

  if (Math.abs(Math.floor(now.getTime() / 1000) - timestamp) > MAX_ATTESTATION_SKEW_SECONDS) {
    throw new WsieError('attest_failed', 'stale timestamp');
  }

  const clientDataHash = await sha256Bytes(new TextEncoder().encode(`${installId}|${timestamp}`));
  let verified: { publicKeyJwk: JsonWebKey; rpId: string };
  try {
    verified = await deps.verifyAttestation({ keyId, attestation, clientDataHash, now });
  } catch (error) {
    // The failed step never goes back to the caller: naming it helps a forger.
    logError(tag, { event: 'attestation_rejected', user: userTag, message: String(error) });
    throw new WsieError('attest_failed', 'attestation rejected');
  }

  try {
    await deps.putAttestKey({
      key_id: keyId,
      install_id: installId,
      rp_id: verified.rpId,
      public_key: JSON.stringify(verified.publicKeyJwk),
      counter: 0,
      last_seen_at: now.toISOString(),
    });
  } catch (error) {
    logError(tag, { event: 'attest_store_failed', user: userTag, message: String(error) });
    throw new WsieError('upstream', 'attest store unavailable');
  }
}
