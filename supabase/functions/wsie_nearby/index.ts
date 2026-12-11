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
// A second request shape registers an App Attest key: `{ op: "attest", ... }`,
// see `registerKey` in _shared_wsie/guard.ts.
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
  isUuid,
  type JsonObject,
  jsonResponse,
  minuteKey,
  onlyKeys,
  RateLimited,
  readBody,
  servePost,
  WsieError,
} from '../_shared_wsie/http.ts';
import { productionAttestDeps, productionGuardDeps } from '../_shared_wsie/db.ts';
import { type Place, type SearchFilters, searchUrl, type Sort, SORTS, toPlaces } from './yelp.ts';

const TAG = 'wsie_nearby';

/** Big enough for an attest registration (attestation ≤ 16,000 chars); a
 * search body is a few hundred bytes. */
const MAX_BODY_BYTES = 24 * 1024;

const YELP_TIMEOUT_MS = 8_000;
/** A rung with at least this many places ends the ladder. */
const MIN_PLACES = 3;
const DEFAULT_LIMIT = 10;
const MAX_LIMIT = 20;
const MAX_RADIUS_M = 40_000;
const MAX_TERMS = 4;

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

/** Why a ladder walk stopped before its next Yelp call. */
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

const QUALIFIERS = ['halal', 'kosher', 'vegan', 'vegetarian', 'gluten-free'] as const;
type Qualifier = typeof QUALIFIERS[number];
const isQualifier = (value: unknown): value is Qualifier => (QUALIFIERS as readonly unknown[]).includes(value);

/** Letters (any script, with accents), digits, spaces and light punctuation,
 * up to 60 characters. Enough for "pho", "crème brûlée", "mac & cheese". */
const TERM_PATTERN = /^[\p{L}\p{N}][\p{L}\p{M}\p{N} '&.,\-]{0,59}$/u;

const NEARBY_FIELDS = [
  'installId',
  'lat',
  'lng',
  'terms',
  'qualifier',
  'qualifiers',
  'radiusM',
  'priceMax',
  'openNow',
  'sort',
  'limit',
] as const;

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

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

function parseNearby(body: JsonObject): NearbyRequest {
  onlyKeys(body, NEARBY_FIELDS, 'request');
  const bad = (detail: string) => new WsieError('bad_request', detail);
  const { installId, lat, lng, terms, qualifier, qualifiers, radiusM, priceMax, openNow, sort, limit } = body;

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

  // `qualifiers` carries every diet word; `qualifier` is the older one-word
  // form. Owner: the edge-function owner. Removal condition: drop
  // `qualifier` once every build in use sends `qualifiers`.
  if (qualifier !== undefined && qualifiers !== undefined) throw bad('qualifier');
  if (qualifier !== undefined && !isQualifier(qualifier)) throw bad('qualifier');
  if (
    qualifiers !== undefined &&
    (!Array.isArray(qualifiers) || qualifiers.length < 1 || !qualifiers.every(isQualifier) ||
      new Set(qualifiers).size !== qualifiers.length)
  ) throw bad('qualifiers');
  if (radiusM !== undefined && !(isNumberIn(radiusM, 1, MAX_RADIUS_M))) throw bad('radiusM');
  if (priceMax !== undefined && !isInt(priceMax, 1, 4)) throw bad('priceMax');
  if (openNow !== undefined && typeof openNow !== 'boolean') throw bad('openNow');
  if (sort !== undefined && !(SORTS as readonly unknown[]).includes(sort)) throw bad('sort');
  if (limit !== undefined && !isInt(limit, 1, MAX_LIMIT)) throw bad('limit');

  return {
    installId,
    terms: cleanTerms,
    qualifiers: (qualifiers as Qualifier[] | undefined) ?? (qualifier === undefined ? [] : [qualifier as Qualifier]),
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

// ---------------------------------------------------------------------------
// Yelp
// ---------------------------------------------------------------------------

/** Why a Yelp call failed, for the log line only. Never carries the URL: Deno
 * puts the request URL -- term and coordinates -- in fetch error messages. */
class UpstreamFailure extends Error {
  constructor(readonly category: string, readonly yelpStatus?: number) {
    super(category);
  }
}

async function searchOnce(
  deps: Deps,
  apiKey: string,
  term: string,
  filters: SearchFilters,
  signal: AbortSignal,
): Promise<Place[]> {
  let response: Response;
  try {
    response = await deps.fetch(searchUrl(term, filters), {
      headers: { Authorization: `Bearer ${apiKey}`, Accept: 'application/json' },
      // A redirect would carry the Bearer key to wherever it points.
      redirect: 'error',
      signal,
    });
  } catch {
    throw new UpstreamFailure(signal.aborted ? 'timeout' : 'network');
  }

  if (!response.ok) {
    await response.body?.cancel();
    const category = response.status === 429 ? 'yelp_429' : response.status >= 500 ? 'yelp_5xx' : 'yelp_4xx';
    throw new UpstreamFailure(category, response.status);
  }

  let body: unknown;
  try {
    body = await response.json();
  } catch {
    throw new UpstreamFailure(signal.aborted ? 'timeout' : 'malformed');
  }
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
 * the search fails rather than show an empty list that is not true: with
 * `rate_limited` (until the UTC day ends) when the caller's share is spent,
 * and with `upstream` (category `yelp_budget`) when the global budget is, so
 * the app falls back to Apple.
 */
async function walkLadder(
  deps: Deps,
  apiKey: string,
  request: NearbyRequest,
  caller: Caller,
): Promise<{ result: NearbyResponse; calls: number; stopped: YelpStop | null }> {
  const threshold = Math.min(MIN_PLACES, request.filters.limit);
  const now = deps.now();
  const dayWindow = dayKey(now);
  const callRules = yelpCallRules(yelpDailyCap(deps.env('WSIE_YELP_DAILY_CAP')), dayWindow);
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), deps.yelpTimeoutMs ?? YELP_TIMEOUT_MS);
  let best: { rung: number; places: Place[] } | null = null;
  let calls = 0;
  let stopped: YelpStop | null = null;
  const seen = new Set<string>();

  try {
    for (let rung = 0; rung < request.terms.length; rung++) {
      const term = request.terms[rung];
      if (seen.has(term.toLowerCase())) continue;
      seen.add(term.toLowerCase());

      const full = await consumeRules(deps, TAG, caller, callRules);
      if (full) {
        stopped = full.by ? 'caller_share' : 'budget';
        break;
      }
      const query = [...request.qualifiers, term].join(' ');
      calls++;
      const places = await searchOnce(deps, apiKey, query, request.filters, controller.signal);
      if (!best || places.length > best.places.length) best = { rung, places };
      if (places.length >= threshold) break;
    }
  } finally {
    clearTimeout(timer);
  }

  const found = best && best.places.length > 0 ? best : null;
  if (stopped === 'caller_share' && !found) throw new RateLimited(dayWindow, now, 'yelp_caller_share');
  if (stopped === 'budget' && !found) throw new UpstreamFailure('yelp_budget');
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

// ---------------------------------------------------------------------------
// Handler
// ---------------------------------------------------------------------------

// The log line holds no coordinates, no terms, no Yelp content, and the
// install ID only as a hash prefix.
export function handleRequest(req: Request, deps: Deps): Promise<Response> {
  return servePost(TAG, req, { op: 'search', user: 'none' }, async (fields) => {
    const { bytes, json } = await readBody(req, MAX_BODY_BYTES);

    if ('op' in json) {
      if (json.op !== 'attest') throw new WsieError('bad_request', 'op');
      fields.op = 'attest';
      const registration = parseRegistration(json);
      const caller = await identify(req, deps, registration.installId, fields);
      fields.user = caller.tag;
      await registerKey(deps, TAG, caller, registration);
      return new Response(null, { status: 204 });
    }

    const request = parseNearby(json);

    // Every secret is read before any rate unit is spent, so a deploy missing
    // one costs callers nothing.
    const apiKey = deps.env('YELP_API_KEY');
    if (!apiKey) throw new WsieError('not_configured', 'YELP_API_KEY');
    const mode = attestMode(deps.env('WSIE_ATTEST_MODE'));
    const caller = await identify(req, deps, request.installId, fields);
    fields.user = caller.tag;

    // Limits before App Attest, so made-up key IDs cannot buy unlimited key
    // lookups.
    const window = minuteKey(deps.now());
    await enforceRates(deps, TAG, caller, [
      { prefix: 'n:ip', by: 'ip', window, limit: IP_PER_MINUTE },
      { prefix: 'n:i', by: 'install', window, limit: INSTALL_PER_MINUTE },
    ]);

    await checkAssertion(req, deps, TAG, caller, bytes, mode);

    let outcome: Awaited<ReturnType<typeof walkLadder>>;
    try {
      outcome = await walkLadder(deps, apiKey, request, caller);
    } catch (error) {
      if (error instanceof UpstreamFailure) {
        fields.upstream = error.category;
        if (error.yelpStatus) fields.yelp_status = error.yelpStatus;
        throw new WsieError('upstream');
      }
      throw error;
    }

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
