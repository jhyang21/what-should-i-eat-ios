// Caller identity, rate limits and App Attest, shared by the wsie_ functions.
//
// The patterns come from another app on the team's edge function, renamed to
// the wsie_ objects and made to fail closed. Import-safe: every secret is read
// through `deps.env` inside a call, never at import time.

import { AttestError, sha256 as sha256Bytes, type verifyAssertion, type verifyAttestation } from './attest.ts';
import {
  clientIp,
  errorName,
  hmacHex,
  hourKey,
  isUuid,
  type JsonObject,
  log,
  logError,
  onlyKeys,
  RateLimited,
  WsieError,
} from './http.ts';

/** What every wsie_ handler needs. Injected so tests never open a socket. */
export interface GuardDeps {
  env(key: string): string | undefined;
  now(): Date;
  /** All or nothing, in one transaction: adds each charge's `cost` to its
   * `key` in its `window` only when every charge stays within its `limit`.
   * Returns the index of the first charge, in the order given, that would
   * pass its limit (and then adds nothing and writes no row), or null when
   * all were added. */
  consumeRates(charges: readonly RateCharge[]): Promise<number | null>;
}

/** One counter a request spends from. */
export interface RateCharge {
  key: string;
  window: string;
  limit: number;
  cost: number;
}

/** One stored App Attest key. `install_id` is the install's HMAC (see
 * `identify`), `public_key` a JWK as JSON. */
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
  /** Insert only. False when the key ID is already stored; the stored row is
   * left as it was. */
  insertAttestKey(row: AttestKeyRow): Promise<boolean>;
  /** Sets the counter to `counter` only where the stored one is lower, in one
   * statement. False when no row changed: another request already used this
   * counter value, so this one is a replay. */
  advanceAttestCounter(keyId: string, counter: number, at: Date): Promise<boolean>;
}

// ---------------------------------------------------------------------------
// Caller identity
// ---------------------------------------------------------------------------

/**
 * Who is calling, in the only forms that reach the database or the logs.
 * Both hashes are HMACs keyed with WSIE_IP_HASH_KEY: a bare SHA-256 of an
 * IPv4 address anonymizes nothing (a laptop enumerates 2^32), and the raw
 * install ID is never stored either.
 */
export interface Caller {
  /** HMAC of the install ID, 64 hex characters. Stored in rate keys, event
   * rows and attest keys. */
  install: string;
  /** HMAC of the client's address bucket (see `ipBucket`), 64 hex
   * characters. Stored in rate keys only. */
  ip: string;
  /** First 12 characters of `install`, for log lines. */
  tag: string;
}

/**
 * Hashes the caller. Without WSIE_IP_HASH_KEY there is nothing safe to key
 * the hashes with, so the request is `not_configured`; without a client IP
 * there is no per-IP limit to apply, so it is a `bad_request`. Both fail
 * closed: an unlimited caller is the failure this guards against.
 *
 * With WSIE_IP_PROBE=on it also puts `ip_probe` (see `ipProbe`) into the log
 * `fields`, for the post-deploy header check in supabase/README.md.
 */
export async function identify(
  req: Request,
  deps: GuardDeps,
  installId: string,
  fields: Record<string, unknown>,
): Promise<Caller> {
  const secret = deps.env('WSIE_IP_HASH_KEY');
  if (!secret) throw new WsieError('not_configured', 'WSIE_IP_HASH_KEY');
  if (deps.env('WSIE_IP_PROBE') === 'on') fields.ip_probe = await ipProbe(req, secret);
  const raw = clientIp(req);
  if (raw === null) throw new WsieError('bad_request', 'no client ip');
  const bucket = ipBucket(raw);
  if (!bucket) throw new WsieError('bad_request', 'client ip not an address');
  const install = await hmacHex(secret, `install:${installId}`);
  return { install, ip: await ipHash(secret, bucket), tag: install.slice(0, 12) };
}

function ipHash(secret: string, bucket: string): Promise<string> {
  return hmacHex(secret, `ip:${bucket}`);
}

/** How many characters of an IP bucket's hash the probe logs. */
const PROBE_HASH_CHARS = 8;

/**
 * For each header that might carry the client's address, what the probe
 * saw: `absent`, `not_ip`, or the first characters of the bucket's HMAC,
 * the same hash the rate keys use. Never the address. Comparing the probe
 * across a plain request and requests with forged headers shows which
 * header the platform sets and which the caller can choose; `clientIp`
 * names the one in use.
 */
export async function ipProbe(req: Request, secret: string): Promise<Record<string, string | number>> {
  const hops = (req.headers.get('x-forwarded-for') ?? '').split(',').map((hop) => hop.trim()).filter(Boolean);
  const candidates: Record<string, string | undefined> = {
    // The address the code uses, read by the same function, whichever
    // header that is.
    client_ip: clientIp(req) ?? undefined,
    xff_last: hops.at(-1),
    x_real_ip: req.headers.get('x-real-ip') ?? undefined,
    cf_connecting_ip: req.headers.get('cf-connecting-ip') ?? undefined,
  };
  const probe: Record<string, string | number> = { xff_hops: hops.length };
  for (const [name, value] of Object.entries(candidates)) {
    if (value === undefined) {
      probe[name] = 'absent';
      continue;
    }
    const bucket = ipBucket(value);
    probe[name] = bucket === null ? 'not_ip' : (await ipHash(secret, bucket)).slice(0, PROBE_HASH_CHARS);
  }
  return probe;
}

const IPV4 = /^(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$/;
const HEXTET = /^[0-9a-f]{1,4}$/;

/**
 * The unit a per-IP limit counts. An IPv4 address is one caller. An IPv6
 * caller is its /64: one home or phone is handed a whole /64 and can pick
 * any of its 2^64 addresses per request, so counting addresses would give
 * each caller unlimited fresh buckets. An IPv4-mapped IPv6 address counts as
 * the IPv4 address. Anything else is not an address, and null makes the
 * request a `bad_request` (fail closed, as for a missing address).
 */
export function ipBucket(raw: string): string | null {
  const value = raw.trim().toLowerCase();
  if (IPV4.test(value)) return value;
  const hextets = ipv6Hextets(value.replace(/%.*$/, ''));
  if (!hextets) return null;
  if (hextets.slice(0, 6).join(':') === '0:0:0:0:0:ffff') {
    return hextets.slice(6).flatMap((h) => {
      const n = parseInt(h, 16);
      return [n >> 8, n & 255];
    }).join('.');
  }
  return `${hextets.slice(0, 4).join(':')}::/64`;
}

/** The eight groups of an IPv6 address, without leading zeros, or null. A
 * trailing dotted IPv4 part becomes the last two groups. */
function ipv6Hextets(value: string): string[] | null {
  const halves = value.split('::');
  if (halves.length > 2) return null;
  const groups = halves.map((half) => (half === '' ? [] : half.split(':')));
  const last = groups[groups.length - 1];
  const tail = last[last.length - 1];
  if (tail !== undefined && tail.includes('.')) {
    if (!IPV4.test(tail)) return null;
    const [a, b, c, d] = tail.split('.').map(Number);
    last.splice(-1, 1, ((a << 8) | b).toString(16), ((c << 8) | d).toString(16));
  }
  const count = groups.reduce((sum, g) => sum + g.length, 0);
  if (groups.length === 1 ? count !== 8 : count > 7) return null;
  const all = groups.length === 1 ? groups[0] : [...groups[0], ...Array(8 - count).fill('0'), ...groups[1]];
  if (!all.every((h) => HEXTET.test(h))) return null;
  return all.map((h) => parseInt(h, 16).toString(16));
}

// ---------------------------------------------------------------------------
// Rate limits
// ---------------------------------------------------------------------------

export interface RateRule {
  /** Bucket prefix; the install or IP hash follows it. A rule with no `by` is
   * one bucket for everyone, keyed by the prefix alone. */
  prefix: string;
  by?: 'install' | 'ip';
  window: string;
  limit: number;
  /** Units this request spends. Defaults to 1. */
  cost?: number;
}

function rateKey(rule: RateRule, caller: Caller): string {
  if (rule.by === undefined) return rule.prefix;
  return `${rule.prefix}:${rule.by === 'install' ? caller.install : caller.ip}`;
}

/**
 * Charges every rule in one all-or-nothing call (`GuardDeps.consumeRates`)
 * and returns the first full one, or null when all were charged. A refused
 * request charges no rule and writes no row, so a caller refused by one
 * limit spends nothing of the others, and rotating install IDs against a
 * full IP share adds no install rows. The order of `rules` only picks which
 * full rule is reported: callers list IP rules, then install rules, then
 * shared buckets.
 *
 * Fails closed: if the counter itself is broken, the request is `upstream`,
 * never served unlimited. A flood that slows the database must not switch
 * the limits off.
 */
export async function consumeRules(
  deps: GuardDeps,
  tag: string,
  caller: Caller,
  rules: readonly RateRule[],
): Promise<RateRule | null> {
  const charges = rules.map((rule) => ({
    key: rateKey(rule, caller),
    window: rule.window,
    limit: rule.limit,
    cost: rule.cost ?? 1,
  }));
  let full: number | null;
  try {
    full = await deps.consumeRates(charges);
  } catch (error) {
    logError(tag, { event: 'rate_limit_unavailable', message: errorName(error) });
    throw new WsieError('upstream', 'rate limiter unavailable');
  }
  return full === null ? null : rules[full];
}

/** `consumeRules`, throwing `rate_limited` at the full rule, with
 * `Retry-After` set to when its window ends. */
export async function enforceRates(
  deps: GuardDeps,
  tag: string,
  caller: Caller,
  rules: readonly RateRule[],
): Promise<void> {
  const full = await consumeRules(deps, tag, caller, rules);
  if (full) throw new RateLimited(full.window, deps.now(), full.prefix);
}

// ---------------------------------------------------------------------------
// App Attest
// ---------------------------------------------------------------------------

/**
 * How hard App Attest is enforced, from WSIE_ATTEST_MODE.
 *
 * Unset is `not_configured`: a missing secret must not quietly mean a weaker
 * control, so the owner sets `grace` on purpose (setup step 2). A value that
 * is set but unrecognized means `enforce`, so a typo fails closed too.
 */
export type AttestMode = 'enforce' | 'grace' | 'off';

export function attestMode(raw: string | undefined): AttestMode {
  if (raw === undefined || raw === '') throw new WsieError('not_configured', 'WSIE_ATTEST_MODE');
  return raw === 'grace' || raw === 'off' ? raw : 'enforce';
}

/** The verifier's fixed code for a refusal; for anything else, the class name
 * only (a library's message can quote the bytes it choked on). */
function rejectionReason(error: unknown): string {
  return error instanceof AttestError ? error.code : errorName(error);
}

/** A key ID is the base64 of a SHA-256: 43 characters and one pad. Either
 * alphabet is accepted on the way in; see `canonicalKeyId`. */
const KEY_ID_PATTERN = /^[A-Za-z0-9+/\-_]{43}=$/;

const MAX_ATTESTATION_CHARS = 16_000;
const MAX_ASSERTION_CHARS = 4_000;
export const ATTESTS_PER_HOUR = 5;
const MAX_ATTESTATION_SKEW_SECONDS = 300;

export const KEY_ID_HEADER = 'x-wsie-key-id';
export const ASSERTION_HEADER = 'x-wsie-assertion';

/** Apple gives key IDs in standard base64, but a client may URL-encode one,
 * and both spellings decode to the same key. Every key ID is stored and
 * looked up in standard base64, so one key has one row and one counter; two
 * rows would let each assertion be spent once per spelling. */
function canonicalKeyId(keyId: string): string {
  return keyId.replaceAll('-', '+').replaceAll('_', '/');
}

/**
 * Checks the assertion headers on a request, per `mode` (read with
 * `attestMode` before any rate unit is spent, so a deploy missing
 * WSIE_ATTEST_MODE costs callers nothing).
 *
 * The caller runs this after the rate limits, so a flood of made-up key IDs
 * cannot buy unlimited key lookups. Throws `attest_failed` on a bad, replayed
 * or missing assertion (missing only under `enforce`), and `upstream` when the
 * key store is down: an outage is not a forgery, and a 401 would tell a
 * genuine install to throw its key away.
 */
export async function checkAssertion(
  req: Request,
  deps: GuardDeps & AttestDeps,
  tag: string,
  caller: Caller,
  bodyBytes: Uint8Array,
  mode: AttestMode,
): Promise<void> {
  if (mode === 'off') return;

  const keyIdHeader = req.headers.get(KEY_ID_HEADER);
  const assertionHeader = req.headers.get(ASSERTION_HEADER);

  if (keyIdHeader === null && assertionHeader === null) {
    if (mode === 'enforce') throw new WsieError('attest_failed', 'unattested');
    // Grace: one line per unattested request, to watch old builds drain.
    log(tag, { event: 'unattested', user: caller.tag });
    return;
  }

  // Half a pair proves nothing, and reading it as "absent" would let a caller
  // opt out of enforcement by sending one header.
  if (keyIdHeader === null || assertionHeader === null) throw new WsieError('attest_failed', 'half a header pair');
  if (!KEY_ID_PATTERN.test(keyIdHeader) || assertionHeader.length > MAX_ASSERTION_CHARS) {
    throw new WsieError('attest_failed', 'malformed header');
  }

  const keyId = canonicalKeyId(keyIdHeader);
  let row: AttestKeyRow | null;
  try {
    row = await deps.getAttestKey(keyId);
  } catch (error) {
    logError(tag, { event: 'attest_lookup_failed', user: caller.tag, message: errorName(error) });
    throw new WsieError('upstream', 'attest store unavailable');
  }

  let counter: number;
  try {
    if (!row) throw new AttestError('unknown_key_id');
    // The key is bound to the install it attested under.
    if (row.install_id !== caller.install) throw new AttestError('key_bound_to_other_install');
    ({ counter } = await deps.verifyAssertion({
      assertion: assertionHeader,
      clientDataHash: await sha256Bytes(bodyBytes),
      publicKeyJwk: JSON.parse(row.public_key),
      rpId: row.rp_id,
      previousCounter: row.counter,
    }));
  } catch (error) {
    logError(tag, { event: 'assertion_rejected', user: caller.tag, reason: rejectionReason(error) });
    throw new WsieError('attest_failed', 'assertion rejected');
  }

  // The read above and this write are separate steps, so two copies of one
  // assertion sent at once can both verify. Only one of them can move the
  // counter; the other is the replay.
  let advanced: boolean;
  try {
    advanced = await deps.advanceAttestCounter(keyId, counter, deps.now());
  } catch (error) {
    logError(tag, { event: 'attest_counter_failed', user: caller.tag, message: errorName(error) });
    throw new WsieError('upstream', 'attest store unavailable');
  }
  if (!advanced) {
    logError(tag, { event: 'assertion_replayed', user: caller.tag });
    throw new WsieError('attest_failed', 'counter already used');
  }
}

export const ATTEST_FIELDS = ['op', 'installId', 'keyId', 'attestation', 'timestamp'] as const;

export interface Registration {
  installId: string;
  keyId: string;
  attestation: string;
  timestamp: number;
}

/** Validates `{ op: "attest", installId, keyId, attestation, timestamp }`. */
export function parseRegistration(payload: JsonObject): Registration {
  onlyKeys(payload, ATTEST_FIELDS, 'attest');
  const { installId, keyId, attestation, timestamp } = payload;
  if (!isUuid(installId)) throw new WsieError('bad_request');
  if (typeof keyId !== 'string' || !KEY_ID_PATTERN.test(keyId)) throw new WsieError('bad_request');
  if (typeof attestation !== 'string' || attestation.length === 0 || attestation.length > MAX_ATTESTATION_CHARS) {
    throw new WsieError('bad_request');
  }
  if (typeof timestamp !== 'number' || !Number.isInteger(timestamp)) throw new WsieError('bad_request');
  return { installId, keyId: canonicalKeyId(keyId), attestation, timestamp };
}

/**
 * Registers one App Attest key against one install. The attestation's
 * clientDataHash is SHA-256 of `"<installId>|<timestamp>"`, and `timestamp` is
 * Unix seconds within five minutes of server time.
 *
 * Insert only. A key already stored for this install is left as it is and
 * the call still succeeds, so a replayed attestation cannot reset the counter
 * and revive old assertions; a key stored for another install is refused.
 *
 * Works in every attest mode, so keys can be registered before enforcement is
 * switched on. Returns nothing on success; the caller answers 204.
 */
export async function registerKey(
  deps: GuardDeps & AttestDeps,
  tag: string,
  caller: Caller,
  registration: Registration,
): Promise<void> {
  const { installId, keyId, attestation, timestamp } = registration;
  const now = deps.now();

  await enforceRates(deps, tag, caller, [
    { prefix: 'attest:ip', by: 'ip', window: hourKey(now), limit: ATTESTS_PER_HOUR },
    { prefix: 'attest:i', by: 'install', window: hourKey(now), limit: ATTESTS_PER_HOUR },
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
    logError(tag, { event: 'attestation_rejected', user: caller.tag, reason: rejectionReason(error) });
    throw new WsieError('attest_failed', 'attestation rejected');
  }

  let existing: AttestKeyRow | null = null;
  try {
    const inserted = await deps.insertAttestKey({
      key_id: keyId,
      install_id: caller.install,
      rp_id: verified.rpId,
      public_key: JSON.stringify(verified.publicKeyJwk),
      counter: 0,
      last_seen_at: now.toISOString(),
    });
    if (inserted) return;
    existing = await deps.getAttestKey(keyId);
  } catch (error) {
    logError(tag, { event: 'attest_store_failed', user: caller.tag, message: errorName(error) });
    throw new WsieError('upstream', 'attest store unavailable');
  }
  if (existing && existing.install_id === caller.install) return;
  logError(tag, { event: 'attest_key_taken', user: caller.tag });
  throw new WsieError('attest_failed', 'key bound to another install');
}
