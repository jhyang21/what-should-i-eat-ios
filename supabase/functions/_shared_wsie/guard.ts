// Caller identity, rate limits and App Attest, shared by the wsie_ functions.
//
// The patterns are TidyNote's (`tidynote_organize/index.ts`), renamed to the
// wsie_ objects and made to fail closed. Import-safe: every secret is read
// through `deps.env` inside a call, never at import time.

import { sha256 as sha256Bytes, type verifyAssertion, type verifyAttestation } from './attest.ts';
import { clientIp, hmacHex, hourKey, INSTALL_ID_PATTERN, type JsonObject, onlyKeys, WsieError } from './http.ts';

/** What every wsie_ handler needs. Injected so tests never open a socket. */
export interface GuardDeps {
  env(key: string): string | undefined;
  now(): Date;
  /** Adds `cost` units to `key` in `window`, atomically, unless that would
   * pass `limit`; false when it would. */
  consumeRate(key: string, window: string, limit: number, cost: number): Promise<boolean>;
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

export function log(tag: string, fields: Record<string, unknown>): void {
  console.log(JSON.stringify({ tag, ...fields }));
}

export function logError(tag: string, fields: Record<string, unknown>): void {
  console.error(JSON.stringify({ tag, ...fields }));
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
  /** HMAC of the client IP, 64 hex characters. Stored in rate keys only. */
  ip: string;
  /** First 12 characters of `install`, for log lines. */
  tag: string;
}

/**
 * Hashes the caller. Without WSIE_IP_HASH_KEY there is nothing safe to key
 * the hashes with, so the request is `not_configured`; without a client IP
 * there is no per-IP limit to apply, so it is a `bad_request`. Both fail
 * closed: an unlimited caller is the failure this guards against.
 */
export async function identify(req: Request, deps: GuardDeps, installId: string): Promise<Caller> {
  const secret = deps.env('WSIE_IP_HASH_KEY');
  if (!secret) throw new WsieError('not_configured', 'WSIE_IP_HASH_KEY');
  const ip = clientIp(req);
  if (!ip) throw new WsieError('bad_request', 'no client ip');
  const install = await hmacHex(secret, `install:${installId}`);
  return { install, ip: await hmacHex(secret, `ip:${ip}`), tag: install.slice(0, 12) };
}

// ---------------------------------------------------------------------------
// Rate limits
// ---------------------------------------------------------------------------

/**
 * One unit (or `cost` units) against a window. Fails closed: if the counter
 * itself is broken, the request is `upstream`, never served unlimited. A
 * flood that slows the database must not switch the limits off.
 */
export async function withinRate(
  deps: GuardDeps,
  tag: string,
  key: string,
  window: string,
  limit: number,
  cost = 1,
): Promise<boolean> {
  try {
    return await deps.consumeRate(key, window, limit, cost);
  } catch (error) {
    logError(tag, { event: 'rate_limit_unavailable', message: error instanceof Error ? error.name : 'unknown' });
    throw new WsieError('upstream', 'rate limiter unavailable');
  }
}

export interface RateRule {
  /** Bucket prefix; the install or IP hash follows it. */
  prefix: string;
  by: 'install' | 'ip';
  window: string;
  limit: number;
  /** Units this request spends. Defaults to 1. */
  cost?: number;
}

/** Consumes each rule in order and throws `rate_limited` at the first full
 * one. Callers list IP rules first, so a refused IP spends no install
 * budget. */
export async function enforceRates(deps: GuardDeps, tag: string, caller: Caller, rules: RateRule[]): Promise<void> {
  for (const rule of rules) {
    const key = `${rule.prefix}:${rule.by === 'install' ? caller.install : caller.ip}`;
    if (!(await withinRate(deps, tag, key, rule.window, rule.limit, rule.cost ?? 1))) {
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
export const ATTESTS_PER_HOUR = 5;
const MAX_ATTESTATION_SKEW_SECONDS = 300;

export const KEY_ID_HEADER = 'x-wsie-key-id';
export const ASSERTION_HEADER = 'x-wsie-assertion';

/**
 * Checks the assertion headers on a request, per the attest mode.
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
): Promise<void> {
  const mode = attestMode(deps.env('WSIE_ATTEST_MODE'));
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

  let row: AttestKeyRow | null;
  try {
    row = await deps.getAttestKey(keyIdHeader);
  } catch (error) {
    logError(tag, { event: 'attest_lookup_failed', user: caller.tag, message: String(error) });
    throw new WsieError('upstream', 'attest store unavailable');
  }

  let counter: number;
  try {
    if (!row) throw new Error('unknown key id');
    // The key is bound to the install it attested under.
    if (row.install_id !== caller.install) throw new Error('key belongs to another install');
    ({ counter } = await deps.verifyAssertion({
      assertion: assertionHeader,
      clientDataHash: await sha256Bytes(bodyBytes),
      publicKeyJwk: JSON.parse(row.public_key),
      rpId: row.rp_id,
      previousCounter: Number(row.counter ?? 0),
    }));
  } catch (error) {
    logError(tag, { event: 'assertion_rejected', user: caller.tag, message: String(error) });
    throw new WsieError('attest_failed', 'assertion rejected');
  }

  // The read above and this write are separate steps, so two copies of one
  // assertion sent at once can both verify. Only one of them can move the
  // counter; the other is the replay.
  let advanced: boolean;
  try {
    advanced = await deps.advanceAttestCounter(keyIdHeader, counter, deps.now());
  } catch (error) {
    logError(tag, { event: 'attest_counter_failed', user: caller.tag, message: String(error) });
    throw new WsieError('upstream', 'attest store unavailable');
  }
  if (!advanced) {
    logError(tag, { event: 'assertion_replayed', user: caller.tag });
    throw new WsieError('attest_failed', 'counter already used');
  }
}

const ATTEST_FIELDS = ['op', 'installId', 'keyId', 'attestation', 'timestamp'] as const;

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
  if (typeof installId !== 'string' || !INSTALL_ID_PATTERN.test(installId)) throw new WsieError('bad_request');
  if (typeof keyId !== 'string' || !KEY_ID_PATTERN.test(keyId)) throw new WsieError('bad_request');
  if (typeof attestation !== 'string' || attestation.length === 0 || attestation.length > MAX_ATTESTATION_CHARS) {
    throw new WsieError('bad_request');
  }
  if (typeof timestamp !== 'number' || !Number.isInteger(timestamp)) throw new WsieError('bad_request');
  return { installId, keyId, attestation, timestamp };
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
    logError(tag, { event: 'attestation_rejected', user: caller.tag, message: String(error) });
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
    logError(tag, { event: 'attest_store_failed', user: caller.tag, message: String(error) });
    throw new WsieError('upstream', 'attest store unavailable');
  }
  if (existing && existing.install_id === caller.install) return;
  logError(tag, { event: 'attest_key_taken', user: caller.tag });
  throw new WsieError('attest_failed', 'key bound to another install');
}
