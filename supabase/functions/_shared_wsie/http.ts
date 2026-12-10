// Responses, clock windows and body reading shared by the wsie_ functions.
//
// Import-safe: no env reads and no work at import time.

/**
 * The only error codes a wsie_ function ever returns. Each maps to exactly one
 * HTTP status, so the client can switch on either.
 *
 * - `bad_request`    the request is malformed or names a field we do not take.
 * - `rate_limited`   a per-install or per-IP window is full. Retry later.
 * - `attest_failed`  App Attest refused the request or the key registration.
 * - `upstream`       Yelp, or our own database, failed or timed out.
 * - `not_configured` a required server secret is missing.
 *
 * The app treats `upstream` and `not_configured` from `wsie_nearby` the same
 * way: fall back to Apple search.
 */
export type ErrorCode = 'bad_request' | 'rate_limited' | 'attest_failed' | 'upstream' | 'not_configured';

export const ERROR_STATUS: Record<ErrorCode, number> = {
  bad_request: 400,
  attest_failed: 401,
  rate_limited: 429,
  upstream: 502,
  not_configured: 503,
};

export function jsonResponse(payload: unknown, status: number): Response {
  return new Response(JSON.stringify(payload), {
    status,
    // No CORS headers, anywhere. The only client is the iOS app, which sends
    // no Origin; leaving them off keeps browser pages holding the extractable
    // anon key from calling these functions. `no-store` because nothing a
    // wsie_ function returns may be cached, Yelp content above all.
    headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
  });
}

export function errorResponse(code: ErrorCode): Response {
  const response = jsonResponse({ error: code }, ERROR_STATUS[code]);
  if (code === 'rate_limited') response.headers.set('Retry-After', '60');
  return response;
}

/** The thrown form of an error code, so validation can bail from any depth. */
export class WsieError extends Error {
  readonly code: ErrorCode;
  constructor(code: ErrorCode, detail?: string) {
    super(detail ?? code);
    this.code = code;
  }
}

// ---------------------------------------------------------------------------
// Clock windows, all UTC. Their string forms sort in time order, which the
// prune job in the SQL relies on.
// ---------------------------------------------------------------------------

export function minuteKey(now: Date): string {
  return now.toISOString().slice(0, 16); // 2026-12-10T14:03
}

export function hourKey(now: Date): string {
  return now.toISOString().slice(0, 13); // 2026-12-10T14
}

export function dayKey(now: Date): string {
  return now.toISOString().slice(0, 10); // 2026-12-10
}

// ---------------------------------------------------------------------------
// Request helpers
// ---------------------------------------------------------------------------

export const INSTALL_ID_PATTERN = /^[A-Za-z0-9:_\-.]{8,80}$/;

export async function sha256Hex(input: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(input));
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
}

/** A short hash of the install ID for log lines: enough to correlate a
 * complaint, not enough to rebuild the ID. */
export async function installTag(installId: string): Promise<string> {
  return (await sha256Hex(installId)).slice(0, 12);
}

/** First hop of X-Forwarded-For. The platform replaces whatever the caller
 * sent with the real client address (verified live for TidyNote on
 * 2026-09-03), so later hops are our own proxies. */
export function clientIp(req: Request): string | null {
  const header = req.headers.get('x-forwarded-for');
  if (!header) return null;
  const first = header.split(',')[0]?.trim();
  return first ? first : null;
}

export type JsonObject = Record<string, unknown>;

export function isPlainObject(value: unknown): value is JsonObject {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

/**
 * Reads the body once, as bytes, with a size ceiling checked both on the
 * declared length (before reading) and on what actually arrived. The bytes are
 * kept because an App Attest assertion signs exactly them.
 */
export async function readBody(req: Request, maxBytes: number): Promise<{ bytes: Uint8Array; json: JsonObject }> {
  const declared = Number(req.headers.get('content-length') ?? Number.NaN);
  if (Number.isFinite(declared) && declared > maxBytes) throw new WsieError('bad_request', 'body too large');

  const bytes = new Uint8Array(await req.arrayBuffer());
  if (bytes.length > maxBytes) throw new WsieError('bad_request', 'body too large');

  let json: unknown;
  try {
    json = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw new WsieError('bad_request', 'body is not JSON');
  }
  if (!isPlainObject(json)) throw new WsieError('bad_request', 'body is not an object');
  return { bytes, json };
}

/** Rejects any key outside `allowed`. This is what keeps a client from
 * smuggling a field -- a location, a note -- into a request we would store. */
export function onlyKeys(object: JsonObject, allowed: readonly string[], where: string): void {
  for (const key of Object.keys(object)) {
    if (!allowed.includes(key)) throw new WsieError('bad_request', `unknown field in ${where}`);
  }
}

export function isInt(value: unknown, min: number, max: number): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= min && value <= max;
}

export function isNumberIn(value: unknown, min: number, max: number): value is number {
  return typeof value === 'number' && Number.isFinite(value) && value >= min && value <= max;
}
