// wsie_nearby: a guarded proxy to Yelp business search for What Should I Eat?
//
// The app sends a ladder of search terms for one dish -- the specific term,
// alternates, then a broad cuisine -- and this function walks it until a rung
// returns enough places, so the app can say "places for pho" rather than
// "Vietnamese places" when it can. The Yelp key never leaves the server.
//
// Privacy and Yelp terms: coordinates and search terms are never logged or
// stored; nothing from Yelp is stored or cached; only an allow-list of fields
// goes back to the app (see yelp.ts). The database holds only rate counters,
// keyed by HMACs of the install ID and of the caller's IP.
//
// Spend: every Yelp call, not every request, counts against the caller's IP
// and install shares of the day and one global daily budget
// (WSIE_YELP_DAILY_CAP), all or nothing; see `yelpShares`. Once the global budget is spent the
// function answers `upstream` and the app falls back to Apple search.
//
// Two more request shapes, picked by `op`. Any other `op` is a `bad_request`,
// so a typo never falls through to search.
// - `{ op: "attest", ... }` registers an App Attest key; see `registerKey` in
//   _shared_wsie/guard.ts.
// - `{ op: "place", installId, id }` looks up one saved Yelp business by its
//   id, so the app can show a saved place again. Same guard and same spend as
//   one search rung, same allow-list; see `lookUpPlace`.
//
// Function secrets, all read through `deps.env` inside the handler:
//   YELP_API_KEY         Yelp Fusion key. Absent means `not_configured`.
//   WSIE_IP_HASH_KEY     keys the HMACs of install IDs and IPs. Absent means
//                        `not_configured`.
//   WSIE_ATTEST_MODE     `off`, `grace` or `enforce`. Unset means
//                        `not_configured`; any other value is `enforce`.
//   WSIE_YELP_DAILY_CAP  Yelp calls a UTC day, across all callers. Unset or
//                        not a whole number means 150.
//   WSIE_IP_PROBE        `on` only during the post-deploy header check
//                        (supabase/README.md, setup step 4).
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are injected by the platform.

import {
  type AttestDeps,
  attestMode,
  type Caller,
  checkAssertion,
  consumeRules,
  enforceRates,
  type GuardDeps,
  identify,
  parseRegistration,
  type RateRule,
  registerKey,
} from '../_shared_wsie/guard.ts';
import {
  dayKey,
  isInt,
  isNumberIn,
  isPlainObject,
  isUuid,
  type JsonObject,
  jsonResponse,
  minuteKey,
  onlyKeys,
  RateLimited,
  readBody,
  servePost,
  type UpstreamReason,
  WsieError,
} from '../_shared_wsie/http.ts';
import { productionAttestDeps, productionGuardDeps } from '../_shared_wsie/db.ts';
import { businessUrl, type Place, type SearchFilters, searchUrl, type Sort, SORTS, toPlace, toPlaces } from './yelp.ts';

const TAG = 'wsie_nearby';

/** Big enough for an attest registration (attestation ≤ 16,000 chars); a
 * search body is a few hundred bytes. */
const MAX_BODY_BYTES = 24 * 1024;

const YELP_TIMEOUT_MS = 8_000;
/** A rung with at least this many places ends the ladder. */
export const MIN_PLACES = 3;
const DEFAULT_LIMIT = 10;
export const MAX_LIMIT = 20;
export const MAX_RADIUS_M = 40_000;
export const MAX_TERMS = 4;
/** `priceMax` runs 1 ($) to this ($$$$). */
export const MAX_PRICE = 4;

// Request limits, per minute. They bound how often one caller can invoke the
// function at all, including searches the Yelp shares below refuse. The day
// limits count Yelp calls, not requests: see `yelpShares`. Both are charged in
// one all-or-nothing call (see `consumeRules`).
export const INSTALL_PER_MINUTE = 10;
export const IP_PER_MINUTE = 30;

/** The Yelp trial is 5,000 calls in total, so the default spends it over a
 * month at most. */
export const YELP_DAILY_CAP_DEFAULT = 150;
export const YELP_BUDGET_KEY = 'n:g';
const INSTALL_SHARE_KEY = 'n:id';
const IP_SHARE_KEY = 'n:ipd';

function yelpDailyCap(raw: string | undefined): number {
  return raw !== undefined && /^\d{1,9}$/.test(raw) ? Number(raw) : YELP_DAILY_CAP_DEFAULT;
}

/**
 * How many of the day's Yelp calls one install and one IP may spend. The only
 * place these numbers come from; the README gives the same reasoning.
 *
 * - An install gets a tenth of the global cap, so ten callers at least must
 *   share a day's budget before it runs out for anyone else.
 * - An IP gets a fifth: one address can hold several installs (a household,
 *   or a carrier's shared address), but still no fewer than five addresses
 *   are needed to drain the cap.
 * - Neither drops below one full ladder (MAX_TERMS calls), so a caller's
 *   first search can always finish. Below a cap of 40 that floor wins and a
 *   single install can take a larger part of a small cap.
 *
 * Owner: the edge-function owner. What changes them: a paid Yelp plan, which
 * raises WSIE_YELP_DAILY_CAP (the shares follow it), or logs showing real
 * users refused by a share: `yelp_stopped: caller_share` (results came back
 * short) or `detail: yelp_caller_share` (a 429).
 */
export function yelpShares(cap: number): { install: number; ip: number } {
  return {
    install: Math.max(MAX_TERMS, Math.floor(cap / 10)),
    ip: Math.max(MAX_TERMS, Math.floor(cap / 5)),
  };
}

/** Why a ladder walk or a lookup stopped before its next Yelp call. */
type YelpStop = 'caller_share' | 'budget';

/** What one Yelp call spends: the IP's share, the install's share and the
 * global budget, all or none (see `consumeRules`). The order picks which
 * full rule is reported. */
function yelpCallRules(cap: number, window: string): RateRule[] {
  const shares = yelpShares(cap);
  return [
    { prefix: IP_SHARE_KEY, by: 'ip', window, limit: shares.ip },
    { prefix: INSTALL_SHARE_KEY, by: 'install', window, limit: shares.install },
    { prefix: YELP_BUDGET_KEY, window, limit: cap },
  ];
}

/** Today's Yelp-call rules under WSIE_YELP_DAILY_CAP, with the clock they
 * were read at. Search and the lookup both pay through these. */
function yelpDay(deps: Deps): { now: Date; window: string; rules: RateRule[] } {
  const now = deps.now();
  const window = dayKey(now);
  return { now, window, rules: yelpCallRules(yelpDailyCap(deps.env('WSIE_YELP_DAILY_CAP')), window) };
}

/** Pays for one Yelp call. Null when paid; otherwise which rule refused it. */
async function payForYelpCall(deps: Deps, caller: Caller, rules: RateRule[]): Promise<YelpStop | null> {
  const full = await consumeRules(deps, TAG, caller, rules);
  if (!full) return null;
  return full.by ? 'caller_share' : 'budget';
}

/** The answer when a refused call leaves nothing to return: `rate_limited`
 * until the UTC day ends for a spent caller share, `upstream` (category
 * `yelp_budget`) for a spent global budget, so the app falls back to Apple. */
function refusal(stop: YelpStop, day: { now: Date; window: string }): Error {
  return stop === 'caller_share'
    ? new RateLimited(day.window, day.now, 'yelp_caller_share')
    : new UpstreamFailure('yelp_budget');
}

export const QUALIFIERS = ['halal', 'kosher', 'vegan', 'vegetarian', 'gluten-free'] as const;
type Qualifier = typeof QUALIFIERS[number];
const isQualifier = (value: unknown): value is Qualifier => (QUALIFIERS as readonly unknown[]).includes(value);

/** Letters (any script, with accents), digits, spaces and light punctuation,
 * up to 60 characters. Enough for "pho", "crème brûlée", "mac & cheese". */
export const TERM_PATTERN = /^[\p{L}\p{N}][\p{L}\p{M}\p{N} '&.,\-]{0,59}$/u;

export const NEARBY_FIELDS = [
  'installId',
  'lat',
  'lng',
  'terms',
  'qualifiers',
  'radiusM',
  'priceMax',
  'openNow',
  'sort',
  'limit',
] as const;

export const PLACE_OP = 'place';
export const PLACE_FIELDS = ['op', 'installId', 'id'] as const;

/**
 * The Yelp business id a lookup may send. The app saves only the `id` a
 * search returned, and Yelp's ids are 22 characters of letters, digits, `-`
 * and `_`; 64 leaves room should Yelp lengthen them. Nothing else can reach
 * the URL path, and `businessUrl` encodes the id anyway.
 *
 * Owner: the edge-function owner. What changes it: a real id that search
 * returned and the lookup refuses (log line `detail: id` on `op: place`).
 */
export const PLACE_ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;

export const ATTRIBUTION = { text: 'Results from Yelp', url: 'https://www.yelp.com' } as const;

export interface Deps extends GuardDeps, AttestDeps {
  fetch: typeof fetch;
  /** Overrides YELP_TIMEOUT_MS; only the timeout test sets it. */
  yelpTimeoutMs?: number;
}

interface NearbyRequest {
  installId: string;
  terms: string[];
  /** Diet words put in front of every term, in the order sent. Empty when
   * the request has none. */
  qualifiers: Qualifier[];
  filters: SearchFilters;
}

interface NearbyResponse {
  source: 'yelp';
  /** The term from `terms` that produced `places`, without the qualifiers.
   * Null when every rung came back empty. */
  matchedTerm: string | null;
  /** Zero-based index of `matchedTerm` in `terms`. Null with `matchedTerm`. */
  rung: number | null;
  places: Place[];
  attribution: typeof ATTRIBUTION;
}

interface PlaceRequest {
  installId: string;
  id: string;
}

interface PlaceResponse {
  source: 'yelp';
  /** Null when Yelp no longer has the place, it is closed for good, or it
   * lacks what the app must show. */
  place: Place | null;
  attribution: typeof ATTRIBUTION;
}

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

function parseNearby(body: JsonObject): NearbyRequest {
  onlyKeys(body, NEARBY_FIELDS, 'request');
  const bad = (detail: string) => new WsieError('bad_request', detail);
  const { installId, lat, lng, terms, qualifiers, radiusM, priceMax, openNow, sort, limit } = body;

  if (!isUuid(installId)) throw bad('installId');
  if (!isNumberIn(lat, -90, 90)) throw bad('lat');
  if (!isNumberIn(lng, -180, 180)) throw bad('lng');

  if (!Array.isArray(terms) || terms.length < 1 || terms.length > MAX_TERMS) throw bad('terms');
  const cleanTerms = terms.map((term) => {
    if (typeof term !== 'string') throw bad('terms');
    const trimmed = term.trim().replace(/\s+/g, ' ');
    if (!TERM_PATTERN.test(trimmed)) throw bad('terms');
    return trimmed;
  });

  if (
    qualifiers !== undefined &&
    (!Array.isArray(qualifiers) || qualifiers.length < 1 || !qualifiers.every(isQualifier) ||
      new Set(qualifiers).size !== qualifiers.length)
  ) throw bad('qualifiers');
  if (radiusM !== undefined && !(isNumberIn(radiusM, 1, MAX_RADIUS_M))) throw bad('radiusM');
  if (priceMax !== undefined && !isInt(priceMax, 1, MAX_PRICE)) throw bad('priceMax');
  if (openNow !== undefined && typeof openNow !== 'boolean') throw bad('openNow');
  if (sort !== undefined && !(SORTS as readonly unknown[]).includes(sort)) throw bad('sort');
  if (limit !== undefined && !isInt(limit, 1, MAX_LIMIT)) throw bad('limit');

  return {
    installId,
    terms: cleanTerms,
    qualifiers: (qualifiers as Qualifier[] | undefined) ?? [],
    filters: {
      lat,
      lng,
      radiusM: radiusM as number | undefined,
      priceMax: priceMax as number | undefined,
      openNow: openNow as boolean | undefined,
      sort: sort as Sort | undefined,
      limit: (limit as number | undefined) ?? DEFAULT_LIMIT,
    },
  };
}

/** Validates `{ op: "place", installId, id }`; the caller has checked `op`. */
function parsePlace(body: JsonObject): PlaceRequest {
  onlyKeys(body, PLACE_FIELDS, 'place');
  const { installId, id } = body;
  if (!isUuid(installId)) throw new WsieError('bad_request', 'installId');
  if (typeof id !== 'string' || !PLACE_ID_PATTERN.test(id)) throw new WsieError('bad_request', 'id');
  return { installId, id };
}

// ---------------------------------------------------------------------------
// Yelp
// ---------------------------------------------------------------------------

/** Why a Yelp call failed, for the log line only. Never carries the URL: Deno
 * puts the request URL -- term and coordinates, or the business id -- in
 * fetch error messages. */
class UpstreamFailure extends Error {
  /** `yelpCode` is Yelp's `error.code` token, read only from a 403 body
   * (`yelpGet`). It is never logged: only callers' reasons are. */
  constructor(readonly category: string, readonly yelpStatus?: number, readonly yelpCode?: string) {
    super(category);
  }
}

/** Yelp's `error.code` from an error body, or undefined when the body is
 * not JSON or has no string code. Never returns the message text. */
async function yelpErrorCode(response: Response): Promise<string | undefined> {
  try {
    const body: unknown = await response.json();
    const error = isPlainObject(body) ? body.error : undefined;
    return isPlainObject(error) && typeof error.code === 'string' ? error.code : undefined;
  } catch {
    return undefined;
  }
}

/** The log category for a Yelp status that is not 2xx. A 3xx is never
 * followed (`yelpGet`); a status of 0 is a runtime's opaque redirect. */
function statusCategory(status: number): string {
  if (status === 429) return 'yelp_429';
  if (status >= 500) return 'yelp_5xx';
  if (status < 400) return 'yelp_redirect';
  return 'yelp_4xx';
}

/** One GET to Yelp with the key: the parsed JSON body of a 2xx answer.
 * Anything else throws `UpstreamFailure`, with `yelpStatus` set for a non-2xx
 * answer and, for a 403, `yelpCode` (a 403 is a bad key or one business
 * Yelp will not show; only the code tells them apart). */
async function yelpGet(deps: Deps, apiKey: string, url: string, signal: AbortSignal): Promise<unknown> {
  let response: Response;
  try {
    response = await deps.fetch(url, {
      headers: { Authorization: `Bearer ${apiKey}`, Accept: 'application/json' },
      // Never follow a redirect: it would carry the Bearer key to wherever
      // it points. 'manual' hands back the 3xx itself, so its status can be
      // logged and a lookup can read it as an answer about one business.
      redirect: 'manual',
      signal,
    });
  } catch {
    throw new UpstreamFailure(signal.aborted ? 'timeout' : 'network');
  }

  if (!response.ok) {
    let code: string | undefined;
    if (response.status === 403) code = await yelpErrorCode(response);
    else await response.body?.cancel();
    throw new UpstreamFailure(statusCategory(response.status), response.status, code);
  }

  try {
    return await response.json();
  } catch {
    throw new UpstreamFailure(signal.aborted ? 'timeout' : 'malformed');
  }
}

/** Runs `body` under one deadline of YELP_TIMEOUT_MS, so the app never waits
 * longer than that for Yelp, however many calls `body` makes. */
async function withYelpDeadline<T>(deps: Deps, body: (signal: AbortSignal) => Promise<T>): Promise<T> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), deps.yelpTimeoutMs ?? YELP_TIMEOUT_MS);
  try {
    return await body(controller.signal);
  } finally {
    clearTimeout(timer);
  }
}

async function searchOnce(
  deps: Deps,
  apiKey: string,
  term: string,
  filters: SearchFilters,
  signal: AbortSignal,
): Promise<Place[]> {
  const body = await yelpGet(deps, apiKey, searchUrl(term, filters), signal);
  try {
    return toPlaces(body, filters.limit);
  } catch {
    throw new UpstreamFailure('malformed');
  }
}

/**
 * Walks the ladder. The first rung with at least MIN_PLACES places (or
 * `limit`, if smaller) wins. If none reaches it, the rung with the most
 * places wins, earliest on a tie. A repeated term is skipped, not re-fetched.
 * One deadline covers the whole ladder, so the app never waits more than
 * YELP_TIMEOUT_MS. Any failed call fails the whole search: the app then falls
 * back to Apple search, which beats a thin partial answer.
 *
 * Each call is first paid for under `yelpCallRules`. When it is refused the walk
 * stops, and the best rung so far is returned if it has places. Otherwise
 * the search fails rather than show an empty list that is not true (see
 * `refusal`).
 */
async function walkLadder(
  deps: Deps,
  apiKey: string,
  request: NearbyRequest,
  caller: Caller,
): Promise<{ result: NearbyResponse; calls: number; stopped: YelpStop | null }> {
  const threshold = Math.min(MIN_PLACES, request.filters.limit);
  const day = yelpDay(deps);

  const { best, calls, stopped } = await withYelpDeadline(deps, async (signal) => {
    let best: { rung: number; places: Place[] } | null = null;
    let calls = 0;
    let stopped: YelpStop | null = null;
    const seen = new Set<string>();
    for (let rung = 0; rung < request.terms.length; rung++) {
      const term = request.terms[rung];
      if (seen.has(term.toLowerCase())) continue;
      seen.add(term.toLowerCase());

      stopped = await payForYelpCall(deps, caller, day.rules);
      if (stopped) break;
      const query = [...request.qualifiers, term].join(' ');
      calls++;
      const places = await searchOnce(deps, apiKey, query, request.filters, signal);
      if (!best || places.length > best.places.length) best = { rung, places };
      if (places.length >= threshold) break;
    }
    return { best, calls, stopped };
  });

  const found = best && best.places.length > 0 ? best : null;
  if (stopped && !found) throw refusal(stopped, day);
  return {
    calls,
    stopped,
    result: {
      source: 'yelp',
      matchedTerm: found ? request.terms[found.rung] : null,
      rung: found ? found.rung : null,
      places: found ? found.places : [],
      attribution: ATTRIBUTION,
    },
  };
}

/** What a lookup found, for the log line: the place, or why there is none.
 * Each reason is about this one business, so the app keeps the null like
 * "gone" and asks again only after its cache life:
 * - `gone`: a 404, or a business closed for good;
 * - `unavailable`: a business Yelp will not give (`unavailableAnswer`);
 * - `not_showable`: no yelp.com link, rating or review count;
 * - `id_changed`: a business whose id is not the one asked for;
 * - `moved`: a 3xx from the details call. Some Yelp clients read one as a
 *   business id that moved; that is not proven (README, "Not proven"), so
 *   the redirect is not followed and no new id is read from it.
 * A key-level or service-level answer (401, any other 403, 429, 5xx,
 * timeout, network, a body that is not an object) stays `upstream`, so a
 * revoked key never makes every saved place "gone". */
type LookupResult = 'found' | 'gone' | 'unavailable' | 'not_showable' | 'id_changed' | 'moved';

/** Details statuses that speak about the one business whatever their body.
 * A 403 never counts on its status alone: it counts only with
 * `BUSINESS_UNAVAILABLE_CODE`. Owner: the edge-function owner. Which 4xx
 * Yelp sends for one business is not proven (README, "Not proven"); this
 * changes when the logs show `lookup: unavailable` or `yelp_status` 4xx on
 * `op: place` for a business that yelp.com still shows, or one it does not. */
const UNAVAILABLE_STATUSES: ReadonlySet<number> = new Set([400, 410]);
const BUSINESS_UNAVAILABLE_CODE = 'BUSINESS_UNAVAILABLE';

/** Whether a failed details call is about the one business, not the key or
 * the service. */
function unavailableAnswer(error: unknown): boolean {
  if (!(error instanceof UpstreamFailure) || error.yelpStatus === undefined) return false;
  if (error.yelpStatus === 403) return error.yelpCode === BUSINESS_UNAVAILABLE_CODE;
  return UNAVAILABLE_STATUSES.has(error.yelpStatus);
}

/**
 * Looks up one business by id: one Yelp call, paid for like one search rung
 * (`yelpCallRules`), under the same deadline. A refused payment answers as
 * `refusal` says. The body goes through the search allow-list (`toPlace`);
 * `distanceM` is always null, since a lookup has no origin. An answer about
 * the one business (a 404, a 3xx, `unavailableAnswer`, or an object with no
 * id or name) is a null place with its reason, and `yelpStatus` for the log
 * when Yelp sent one; a body that is not an object is `upstream`, like any
 * other failed call.
 */
async function lookUpPlace(
  deps: Deps,
  apiKey: string,
  request: PlaceRequest,
  caller: Caller,
): Promise<{ result: PlaceResponse; found: LookupResult; yelpStatus?: number }> {
  const day = yelpDay(deps);
  const stopped = await payForYelpCall(deps, caller, day.rules);
  if (stopped) throw refusal(stopped, day);

  const answer = (place: Place | null, found: LookupResult, yelpStatus?: number) => ({
    found,
    yelpStatus,
    result: { source: 'yelp' as const, place, attribution: ATTRIBUTION },
  });

  let body: unknown;
  try {
    body = await withYelpDeadline(deps, (signal) => yelpGet(deps, apiKey, businessUrl(request.id), signal));
  } catch (error) {
    if (!(error instanceof UpstreamFailure)) throw error;
    if (error.category === 'yelp_redirect') return answer(null, 'moved', error.yelpStatus);
    if (error.yelpStatus === 404) return answer(null, 'gone', 404);
    if (unavailableAnswer(error)) return answer(null, 'unavailable', error.yelpStatus);
    throw error;
  }

  if (!isPlainObject(body)) throw new UpstreamFailure('malformed');
  const place = toPlace(body);
  switch (place) {
    case 'invalid':
      return answer(null, 'unavailable');
    case 'closed':
      return answer(null, 'gone');
    case 'not_showable':
      return answer(null, 'not_showable');
    default:
      // Yelp does not document answering with another id (a merged or moved
      // business). The app keys a lookup by the id it asked for, so such an
      // answer is not that place; the app's decoder refuses it too.
      if (place.id !== request.id) return answer(null, 'id_changed');
      return answer({ ...place, distanceM: null }, 'found');
  }
}

// ---------------------------------------------------------------------------
// Handler
// ---------------------------------------------------------------------------

/**
 * The guard in front of every request that may spend Yelp calls, in this
 * order: every secret is read before any rate unit is spent, so a deploy
 * missing one costs callers nothing; then the per-minute request limits;
 * then App Attest over the exact body bytes. Limits come before App Attest,
 * so made-up key IDs cannot buy unlimited key lookups.
 */
async function guardYelpRequest(
  req: Request,
  deps: Deps,
  installId: string,
  bytes: Uint8Array,
  fields: Record<string, unknown>,
): Promise<{ apiKey: string; caller: Caller }> {
  const apiKey = deps.env('YELP_API_KEY');
  if (!apiKey) throw new WsieError('not_configured', 'YELP_API_KEY');
  const mode = attestMode(deps.env('WSIE_ATTEST_MODE'));
  const caller = await identify(req, deps, installId, fields);
  fields.user = caller.tag;

  const window = minuteKey(deps.now());
  await enforceRates(deps, TAG, caller, [
    { prefix: 'n:ip', by: 'ip', window, limit: IP_PER_MINUTE },
    { prefix: 'n:i', by: 'install', window, limit: INSTALL_PER_MINUTE },
  ]);

  await checkAssertion(req, deps, TAG, caller, bytes, mode);
  return { apiKey, caller };
}

/** The reason a lookup's `upstream` names when the failure is about the
 * service, not the business asked; undefined when it may be about the
 * business (a Yelp 5xx, a 403 or another 4xx, a body that is not a
 * business). Built from the category and status only: Yelp's body and
 * code never reach it. */
function upstreamReason(failure: UpstreamFailure): UpstreamReason | undefined {
  switch (failure.category) {
    case 'yelp_429':
    case 'yelp_budget':
      return 'yelp_rate_limited';
    case 'timeout':
    case 'network':
      return 'yelp_unreachable';
    case 'yelp_4xx':
      // Only a 401 is surely the key. A 403 may be one business Yelp will
      // not show under a code we have not seen (supabase/README.md, "Not
      // proven"), so it names no reason.
      return failure.yelpStatus === 401 ? 'yelp_key_refused' : undefined;
    default:
      return undefined;
  }
}

/** Runs the Yelp work; a failed call becomes `upstream`, its category and
 * Yelp status in the log line. `withReason` adds `upstreamReason` to the
 * answer: lookups only, since a search falls back to Apple Maps on any
 * `upstream` and has no use for it. */
async function asUpstream<T>(
  fields: Record<string, unknown>,
  work: () => Promise<T>,
  withReason = false,
): Promise<T> {
  try {
    return await work();
  } catch (error) {
    if (error instanceof UpstreamFailure) {
      fields.upstream = error.category;
      if (error.yelpStatus) fields.yelp_status = error.yelpStatus;
      throw new WsieError('upstream', undefined, withReason ? upstreamReason(error) : undefined);
    }
    throw error;
  }
}

// The log line holds no coordinates, no terms, no business id, no Yelp
// content, and the install ID only as a hash prefix.
export function handleRequest(req: Request, deps: Deps): Promise<Response> {
  return servePost(TAG, req, { op: 'search', user: 'none' }, async (fields) => {
    const { bytes, json } = await readBody(req, MAX_BODY_BYTES);

    if ('op' in json) {
      if (json.op === 'attest') {
        fields.op = 'attest';
        const registration = parseRegistration(json);
        const caller = await identify(req, deps, registration.installId, fields);
        fields.user = caller.tag;
        await registerKey(deps, TAG, caller, registration);
        return new Response(null, { status: 204 });
      }
      // Any other op, including a typo, is refused, never read as a search.
      if (json.op !== PLACE_OP) throw new WsieError('bad_request', 'op');
      fields.op = PLACE_OP;
      const request = parsePlace(json);
      const { apiKey, caller } = await guardYelpRequest(req, deps, request.installId, bytes, fields);
      const outcome = await asUpstream(fields, () => lookUpPlace(deps, apiKey, request, caller), true);
      Object.assign(fields, { yelp_calls: 1, lookup: outcome.found });
      if (outcome.yelpStatus) fields.yelp_status = outcome.yelpStatus;
      return jsonResponse(outcome.result, 200);
    }

    const request = parseNearby(json);
    const { apiKey, caller } = await guardYelpRequest(req, deps, request.installId, bytes, fields);
    const outcome = await asUpstream(fields, () => walkLadder(deps, apiKey, request, caller));

    Object.assign(fields, {
      yelp_calls: outcome.calls,
      ...(outcome.stopped ? { yelp_stopped: outcome.stopped } : {}),
      rung: outcome.result.rung,
      terms: request.terms.length,
      places: outcome.result.places.length,
    });
    return jsonResponse(outcome.result, 200);
  });
}

// ---------------------------------------------------------------------------
// Production wiring
// ---------------------------------------------------------------------------

if (import.meta.main) {
  const deps: Deps = {
    ...productionGuardDeps(),
    ...productionAttestDeps(),
    fetch: (input, init) => fetch(input, init),
  };
  Deno.serve((req) => handleRequest(req, deps));
}
