// Responses, clock windows and body reading shared by the wsie_ functions.
//
// Import-safe: no env reads and no work at import time.

/**
 * The only error codes a wsie_ function ever returns. Each maps to exactly one
 * HTTP status, so the client can switch on either.
 *
 * - `bad_request`    the request is malformed or names a field we do not take.
 * - `rate_limited`   a rate window is full. `Retry-After` says when it opens.
 * - `attest_failed`  App Attest refused the request or the key registration.
 * - `upstream`       Yelp, our own database or the rate limiter failed or
 *                    timed out, or the day's Yelp budget is spent.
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

/**
 * The only reasons an `upstream` answer to a place lookup may carry, in a
 * `reason` field beside `error`. Each says the failure is about the service,
 * not about the one business asked, so the app pauses lookups instead of
 * holding it against that business (docs/app-spec.md 6.3, R2). An `upstream`
 * with no reason may be about the business. Never Yelp's own body or code.
 *
 * - `yelp_rate_limited` Yelp answered 429, or the day's Yelp budget is spent.
 * - `yelp_key_refused`  Yelp refused the key: a 401, or a 403 without
 *                       `BUSINESS_UNAVAILABLE`.
 * - `yelp_unreachable`  Yelp did not answer in time, or could not be reached.
 */
export const UPSTREAM_REASONS = ['yelp_rate_limited', 'yelp_key_refused', 'yelp_unreachable'] as const;
export type UpstreamReason = typeof UPSTREAM_REASONS[number];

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

function errorResponse(error: WsieError): Response {
  const body = error.reason ? { error: error.code, reason: error.reason } : { error: error.code };
  const response = jsonResponse(body, ERROR_STATUS[error.code]);
  if (error instanceof RateLimited) response.headers.set('Retry-After', String(error.retryAfter));
  return response;
}

/**
 * The thrown form of an error code, so validation can bail from any depth.
 * `detail` says which check failed. It goes into the server's log line, never
 * to the caller, so it must be a fixed string or a field name: never a value
 * from the request, the database or Yelp.
 */
export class WsieError extends Error {
  readonly code: ErrorCode;
  readonly detail: string | undefined;
  readonly reason: UpstreamReason | undefined;
  constructor(code: ErrorCode, detail?: string, reason?: UpstreamReason) {
    super(detail ?? code);
    this.code = code;
    this.detail = detail;
    this.reason = reason;
  }
}

/** `rate_limited` for one full window. `Retry-After` is the seconds until that
 * window ends, so a client that waits is not refused again by the same window.
 * `detail` is a fixed label (the bucket prefix when `enforceRates` throws),
 * never a key. */
export class RateLimited extends WsieError {
  readonly retryAfter: number;
  constructor(window: string, now: Date, detail: string) {
    super('rate_limited', detail);
    this.retryAfter = secondsUntilWindowEnds(window, now);
  }
}

export function log(tag: string, fields: Record<string, unknown>): void {
  console.log(JSON.stringify({ tag, ...fields }));
}

export function logError(tag: string, fields: Record<string, unknown>): void {
  console.error(JSON.stringify({ tag, ...fields }));
}

/** What a log line may say about a thrown value: its class name only. A
 * message can carry upstream text, keys or row data. */
export function errorName(error: unknown): string {
  return error instanceof Error ? error.name : 'unknown';
}

/**
 * The shell of every wsie_ function: POST only, any thrown error answered
 * with the `{ error }` envelope (its detail logged, never sent), and one log line per request whatever
 * happens. `handle` adds to `fields` what that line should carry. Nothing it
 * adds may hold coordinates, terms, the raw install ID, an IP or a key.
 */
export async function servePost(
  tag: string,
  req: Request,
  fields: Record<string, unknown>,
  handle: (fields: Record<string, unknown>) => Promise<Response>,
): Promise<Response> {
  const startedAt = Date.now();
  let response: Response;
  try {
    // OPTIONS too: only the native app calls these functions, and it sends no
    // CORS preflight.
    if (req.method !== 'POST') throw new WsieError('bad_request', 'method');
    response = await handle(fields);
  } catch (error) {
    let failure: WsieError;
    if (error instanceof WsieError) {
      failure = error;
    } else {
      // Only the error's class name: a message could carry request content.
      logError(tag, { event: 'unhandled', error: errorName(error) });
      failure = new WsieError('upstream');
    }
    fields.code = failure.code;
    if (failure.detail !== undefined) fields.detail = failure.detail;
    response = errorResponse(failure);
  }
  log(tag, { ms: Date.now() - startedAt, status: response.status, ...fields });
  return response;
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

/** Each window stamp's form, by its length: what completes it to an ISO
 * time, and how long the window lasts. */
const WINDOW_FORMS: Record<number, { suffix: string; ms: number }> = {
  16: { suffix: 'Z', ms: 60_000 },
  13: { suffix: ':00Z', ms: 3_600_000 },
  10: { suffix: 'T00:00Z', ms: 86_400_000 },
};

/** Whole seconds, at least 1, from `now` until the window stamped `window`
 * (one of the three forms above) ends. */
function secondsUntilWindowEnds(window: string, now: Date): number {
  const form = WINDOW_FORMS[window.length];
  if (!form) throw new Error('not a window stamp');
  const start = Date.parse(window + form.suffix);
  if (Number.isNaN(start)) throw new Error('not a window stamp');
  return Math.max(1, Math.ceil((start + form.ms - now.getTime()) / 1000));
}

// ---------------------------------------------------------------------------
// Request helpers
// ---------------------------------------------------------------------------

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** A lowercase UUID and nothing else, so it cannot carry text. The install ID
 * is one: the app lowercases `UUID().uuidString`. */
export function isUuid(value: unknown): value is string {
  return typeof value === 'string' && UUID_PATTERN.test(value);
}

function hex(bytes: ArrayBuffer): string {
  return Array.from(new Uint8Array(bytes))
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
}

/** HMAC-SHA256 of `message` under `secret`, as 64 hex characters. */
export async function hmacHex(secret: string, message: string): Promise<string> {
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, [
    'sign',
  ]);
  return hex(await crypto.subtle.sign('HMAC', key, encoder.encode(message)));
}

/**
 * The client's address: the one place that picks the header and the hop.
 *
 * UNPROVEN. It reads the first hop of X-Forwarded-For. A Supabase maintainer
 * said in 2022 that the platform fills that header with the client IP, and
 * on 2026-09-03 another app on the same project saw the real address there
 * whatever the caller sent. But no Supabase page says the platform replaces
 * a forged hop rather than appending after it, and one user report says it
 * appends, which would let a caller choose its own bucket. Until setup step 4
 * in supabase/README.md passes on the deployed function, the per-IP limits
 * are not relied on; the global caps are the control. That step names the
 * change to make here for each outcome.
 */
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
 * Reads the body once, as bytes, with a size ceiling. A declared
 * Content-Length over the ceiling is refused before anything is read; a body
 * that declares nothing (chunked) is read through a byte counter and the
 * stream is cancelled the moment it passes the ceiling, so memory stays
 * bounded either way. The bytes are kept because an App Attest assertion
 * signs exactly them.
 */
export async function readBody(req: Request, maxBytes: number): Promise<{ bytes: Uint8Array; json: JsonObject }> {
  const declared = Number(req.headers.get('content-length') ?? Number.NaN);
  if (Number.isFinite(declared) && declared > maxBytes) throw new WsieError('bad_request', 'body too large');

  const chunks: Uint8Array[] = [];
  let total = 0;
  const reader = req.body?.getReader();
  if (reader) {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel().catch(() => {});
        throw new WsieError('bad_request', 'body too large');
      }
      chunks.push(value);
    }
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }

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
