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
// Spend: every Yelp call, not every request, counts against one global daily
// budget (WSIE_YELP_DAILY_CAP). Once it is spent the function answers
// `upstream` and the app falls back to Apple search.
//
// A second request shape registers an App Attest key: `{ op: "attest", ... }`,
// see `registerKey` in _shared_wsie/guard.ts.
//
// Function secrets, all read through `deps.env` inside the handler:
//   YELP_API_KEY         Yelp Fusion key. Absent means `not_configured`.
//   WSIE_IP_HASH_KEY     keys the HMACs of install IDs and IPs. Absent means
//                        `not_configured`.
//   WSIE_ATTEST_MODE     `off`, `grace` or `enforce`. Unset is `grace`; any
//                        other value is `enforce`.
//   WSIE_YELP_DAILY_CAP  Yelp calls a UTC day, across all callers. Unset or
//                        not a whole number means 150.
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are injected by the platform.

import {
  type AttestDeps,
  checkAssertion,
  enforceRates,
  type GuardDeps,
  identify,
  log,
  logError,
  parseRegistration,
  registerKey,
  withinRate,
} from '../_shared_wsie/guard.ts';
import {
  dayKey,
  errorResponse,
  INSTALL_ID_PATTERN,
  isInt,
  isNumberIn,
  type JsonObject,
  jsonResponse,
  minuteKey,
  onlyKeys,
  readBody,
  WsieError,
} from '../_shared_wsie/http.ts';
import { productionAttestDeps, productionGuardDeps } from '../_shared_wsie/db.ts';
import { type Place, type SearchFilters, searchUrl, type Sort, SORTS, toPlaces } from './yelp.ts';

const TAG = 'wsie_nearby';

/** Big enough for an attest registration (attestation ≤ 16,000 chars); a
 * search body is a few hundred bytes. */
const MAX_BODY_BYTES = 24 * 1024;

export const YELP_TIMEOUT_MS = 8_000;
/** A rung with at least this many places ends the ladder. */
export const MIN_PLACES = 3;
const DEFAULT_LIMIT = 10;
const MAX_LIMIT = 20;
const MAX_RADIUS_M = 40_000;
const MAX_TERMS = 4;

// Request limits. Each search can cost up to four Yelp calls; the global
// budget below counts the calls themselves.
export const INSTALL_PER_MINUTE = 10;
export const INSTALL_PER_DAY = 200;
export const IP_PER_MINUTE = 30;
export const IP_PER_DAY = 300;

/** The Yelp trial is 5,000 calls in total, so the default spends it over a
 * month at most. */
export const YELP_DAILY_CAP_DEFAULT = 150;
export const YELP_BUDGET_KEY = 'n:g';

export function yelpDailyCap(raw: string | undefined): number {
  return raw !== undefined && /^\d{1,9}$/.test(raw) ? Number(raw) : YELP_DAILY_CAP_DEFAULT;
}

export const QUALIFIERS = ['halal', 'kosher', 'vegan', 'vegetarian', 'gluten-free'] as const;

/** Letters (any script, with accents), digits, spaces and light punctuation,
 * up to 60 characters. Enough for "pho", "crème brûlée", "mac & cheese". */
const TERM_PATTERN = /^[\p{L}\p{N}][\p{L}\p{M}\p{N} '&.,\-]{0,59}$/u;

const NEARBY_FIELDS = [
  'installId',
  'lat',
  'lng',
  'terms',
  'qualifier',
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

export interface NearbyRequest {
  installId: string;
  terms: string[];
  qualifier?: typeof QUALIFIERS[number];
  filters: SearchFilters;
}

export interface NearbyResponse {
  source: 'yelp';
  /** The term from `terms` that produced `places`, without the qualifier.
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

export function parseNearby(body: JsonObject): NearbyRequest {
  onlyKeys(body, NEARBY_FIELDS, 'request');
  const bad = (detail: string) => new WsieError('bad_request', detail);
  const { installId, lat, lng, terms, qualifier, radiusM, priceMax, openNow, sort, limit } = body;

  if (typeof installId !== 'string' || !INSTALL_ID_PATTERN.test(installId)) throw bad('installId');
  if (!isNumberIn(lat, -90, 90)) throw bad('lat');
  if (!isNumberIn(lng, -180, 180)) throw bad('lng');

  if (!Array.isArray(terms) || terms.length < 1 || terms.length > MAX_TERMS) throw bad('terms');
  const cleanTerms = terms.map((term) => {
    if (typeof term !== 'string') throw bad('terms');
    const trimmed = term.trim().replace(/\s+/g, ' ');
    if (!TERM_PATTERN.test(trimmed)) throw bad('terms');
    return trimmed;
  });

  if (qualifier !== undefined && !(QUALIFIERS as readonly unknown[]).includes(qualifier)) throw bad('qualifier');
  if (radiusM !== undefined && !(isNumberIn(radiusM, 1, MAX_RADIUS_M))) throw bad('radiusM');
  if (priceMax !== undefined && !isInt(priceMax, 1, 4)) throw bad('priceMax');
  if (openNow !== undefined && typeof openNow !== 'boolean') throw bad('openNow');
  if (sort !== undefined && !(SORTS as readonly unknown[]).includes(sort)) throw bad('sort');
  if (limit !== undefined && !isInt(limit, 1, MAX_LIMIT)) throw bad('limit');

  return {
    installId,
    terms: cleanTerms,
    qualifier: qualifier as NearbyRequest['qualifier'],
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
 * Each call first takes one unit from the global daily Yelp budget. When the
 * budget runs out the walk stops: the best rung so far is returned if it has
 * places, and otherwise the search fails with `upstream` (category
 * `yelp_budget`), so the app falls back to Apple rather than showing an
 * empty list that is not true.
 */
export async function walkLadder(
  deps: Deps,
  apiKey: string,
  request: NearbyRequest,
): Promise<{ result: NearbyResponse; calls: number; budgetSpent: boolean }> {
  const threshold = Math.min(MIN_PLACES, request.filters.limit);
  const budget = yelpDailyCap(deps.env('WSIE_YELP_DAILY_CAP'));
  const budgetWindow = dayKey(deps.now());
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), deps.yelpTimeoutMs ?? YELP_TIMEOUT_MS);
  let best: { rung: number; places: Place[] } | null = null;
  let calls = 0;
  let budgetSpent = false;
  const seen = new Set<string>();

  try {
    for (let rung = 0; rung < request.terms.length; rung++) {
      const term = request.terms[rung];
      if (seen.has(term.toLowerCase())) continue;
      seen.add(term.toLowerCase());

      if (!(await withinRate(deps, TAG, YELP_BUDGET_KEY, budgetWindow, budget))) {
        budgetSpent = true;
        break;
      }
      const query = request.qualifier ? `${request.qualifier} ${term}` : term;
      calls++;
      const places = await searchOnce(deps, apiKey, query, request.filters, controller.signal);
      if (!best || places.length > best.places.length) best = { rung, places };
      if (places.length >= threshold) break;
    }
  } finally {
    clearTimeout(timer);
  }

  const found = best && best.places.length > 0 ? best : null;
  if (budgetSpent && !found) throw new UpstreamFailure('yelp_budget');
  return {
    calls,
    budgetSpent,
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

export async function handleRequest(req: Request, deps: Deps): Promise<Response> {
  const startedAt = Date.now();
  let status = 500;
  let code: string | undefined;
  let op: 'search' | 'attest' = 'search';
  let user = 'none';
  let summary: Record<string, unknown> = {};

  try {
    if (req.method === 'OPTIONS') {
      status = 204;
      return new Response(null, { status });
    }
    if (req.method !== 'POST') throw new WsieError('bad_request', 'method');

    const { bytes, json } = await readBody(req, MAX_BODY_BYTES);

    if ('op' in json) {
      if (json.op !== 'attest') throw new WsieError('bad_request', 'op');
      op = 'attest';
      const registration = parseRegistration(json);
      const caller = await identify(req, deps, registration.installId);
      user = caller.tag;
      await registerKey(deps, TAG, caller, registration);
      status = 204;
      return new Response(null, { status });
    }

    const request = parseNearby(json);

    const apiKey = deps.env('YELP_API_KEY');
    if (!apiKey) throw new WsieError('not_configured', 'YELP_API_KEY');
    const caller = await identify(req, deps, request.installId);
    user = caller.tag;

    // Limits before App Attest, so made-up key IDs cannot buy unlimited key
    // lookups; IP before install, so a refused IP spends no install budget.
    const now = deps.now();
    await enforceRates(deps, TAG, caller, [
      { prefix: 'n:ip', by: 'ip', window: minuteKey(now), limit: IP_PER_MINUTE },
      { prefix: 'n:ipd', by: 'ip', window: dayKey(now), limit: IP_PER_DAY },
      { prefix: 'n:i', by: 'install', window: minuteKey(now), limit: INSTALL_PER_MINUTE },
      { prefix: 'n:id', by: 'install', window: dayKey(now), limit: INSTALL_PER_DAY },
    ]);

    await checkAssertion(req, deps, TAG, caller, bytes);

    let outcome: Awaited<ReturnType<typeof walkLadder>>;
    try {
      outcome = await walkLadder(deps, apiKey, request);
    } catch (error) {
      if (error instanceof UpstreamFailure) {
        summary = { upstream: error.category, ...(error.yelpStatus ? { yelp_status: error.yelpStatus } : {}) };
        throw new WsieError('upstream');
      }
      throw error;
    }

    summary = {
      yelp_calls: outcome.calls,
      ...(outcome.budgetSpent ? { yelp_budget: 'spent' } : {}),
      rung: outcome.result.rung,
      terms: request.terms.length,
      places: outcome.result.places.length,
    };
    status = 200;
    return jsonResponse(outcome.result, 200);
  } catch (error) {
    if (error instanceof WsieError) {
      code = error.code;
      const response = errorResponse(error.code);
      status = response.status;
      return response;
    }
    // Only the error's class name: a message could carry request content.
    logError(TAG, { event: 'unhandled', error: error instanceof Error ? error.name : typeof error });
    code = 'upstream';
    const response = errorResponse('upstream');
    status = response.status;
    return response;
  } finally {
    // One line per request. No coordinates, no terms, no Yelp content, and
    // the install ID only as a hash prefix.
    log(TAG, { ms: Date.now() - startedAt, status, op, user, ...(code ? { code } : {}), ...summary });
  }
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
