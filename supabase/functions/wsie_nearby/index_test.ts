// Tests for wsie_nearby. Every dependency is injected, so nothing here opens a
// socket or needs a database.
//
// Run: deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/

import { assert, assertEquals, assertFalse, assertStringIncludes } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import {
  ATTRIBUTION,
  type Deps,
  handleRequest,
  INSTALL_PER_MINUTE,
  IP_PER_MINUTE,
  YELP_BUDGET_KEY,
  YELP_DAILY_CAP_DEFAULT,
  yelpShares,
} from './index.ts';
import { businessUrl } from './yelp.ts';
import { type AttestKeyRow, ATTESTS_PER_HOUR, type RateCharge } from '../_shared_wsie/guard.ts';
import { APP_IDS, AttestError, sha256 } from '../_shared_wsie/attest.ts';
import { hmacHex } from '../_shared_wsie/http.ts';
import { captureLogs, DAY_LEFT, FIXED_NOW, HOUR_LEFT, memoryRates, MINUTE_LEFT } from '../_shared_wsie/testing.ts';
import yelpFixture from './fixtures/yelp_search_pho.json' with { type: 'json' };
import detailsFixture from './fixtures/yelp_business_details.json' with { type: 'json' };

const INSTALL = 'abcdef12-3456-4789-8abc-def012345678';
const OTHER_INSTALL = 'fedcba98-7654-4321-8fed-cba987654321';
const YELP_KEY = 'yelp-SECRET-key-do-not-leak-0123456789';
const IP_HASH_KEY = 'test-ip-hash-secret';
const CLIENT_IP = '203.0.113.7';
const LAT = 37.78373;
const LNG = -122.41721;

const INSTALL_HASH = await hmacHex(IP_HASH_KEY, `install:${INSTALL}`);
const OTHER_INSTALL_HASH = await hmacHex(IP_HASH_KEY, `install:${OTHER_INSTALL}`);
const IP_HASH = await hmacHex(IP_HASH_KEY, `ip:${CLIENT_IP}`);

const STUB_JWK: JsonWebKey = { kty: 'EC', crv: 'P-256', x: 'stub-x', y: 'stub-y' };
const VALID_KEY_ID = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
const OTHER_KEY_ID = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=';

// ---------------------------------------------------------------------------
// Harness
// ---------------------------------------------------------------------------

/** A Yelp business with only the fields the allow-list reads. */
function business(id: string, extra: Record<string, unknown> = {}) {
  return {
    id,
    name: `Place ${id}`,
    rating: 4,
    review_count: 10,
    coordinates: { latitude: LAT, longitude: LNG },
    location: { display_address: ['1 Test St', 'Somewhere, CA'] },
    url: `https://www.yelp.com/biz/${id}`,
    distance: 100.4,
    ...extra,
  };
}

function yelpOk(count: number, prefix = 'b'): Response {
  const businesses = Array.from({ length: count }, (_, i) => business(`${prefix}${i}`));
  return new Response(JSON.stringify({ businesses, total: count, region: {} }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
}

interface StubOptions {
  env?: Record<string, string | undefined>;
  /** WSIE_ATTEST_MODE. Defaults to `off` so tests not about attestation need
   * no headers. `null` leaves it unset. */
  attestMode?: string | null;
  /** Answers each Yelp call in order; the last one repeats. */
  yelp?: Array<(url: URL, init?: RequestInit) => Promise<Response>>;
  rate?: (call: RateCharge) => Promise<boolean>;
  /** A limiter to share across requests, so counters persist between them. */
  rates?: ReturnType<typeof memoryRates>;
  attestKeys?: AttestKeyRow[];
  verifyAttestation?: Deps['verifyAttestation'];
  verifyAssertion?: Deps['verifyAssertion'];
  getAttestKey?: Deps['getAttestKey'];
  insertAttestKey?: Deps['insertAttestKey'];
  advanceAttestCounter?: Deps['advanceAttestCounter'];
  yelpTimeoutMs?: number;
}

const DEFAULT_ENV = { YELP_API_KEY: YELP_KEY, WSIE_IP_HASH_KEY: IP_HASH_KEY };

function makeDeps(options: StubOptions = {}) {
  const calls = {
    yelp: [] as { url: URL; init?: RequestInit }[],
    assertion: [] as Parameters<Deps['verifyAssertion']>[0][],
    inserted: [] as AttestKeyRow[],
  };
  // An in-memory key store with the same semantics as the database: insert
  // only, and a compare-and-set counter.
  const keys = new Map<string, AttestKeyRow>();
  for (const row of options.attestKeys ?? []) keys.set(row.key_id, { ...row });
  const env: Record<string, string | undefined> = options.env ?? DEFAULT_ENV;

  const rates = options.rates ?? memoryRates(options.rate);
  const deps: Deps = {
    fetch: ((input: string | URL | Request, init?: RequestInit) => {
      const url = new URL(typeof input === 'string' ? input : input.toString());
      calls.yelp.push({ url, init });
      const handlers = options.yelp ?? [() => Promise.resolve(yelpOk(5))];
      const handler = handlers[Math.min(calls.yelp.length - 1, handlers.length - 1)];
      return handler(url, init);
    }) as typeof fetch,
    env: (key) => {
      if (key === 'WSIE_ATTEST_MODE') return options.attestMode === null ? undefined : options.attestMode ?? 'off';
      return env[key];
    },
    now: () => FIXED_NOW,
    consumeRates: rates.consumeRates,
    verifyAttestation: options.verifyAttestation ??
      (() => Promise.resolve({ publicKeyJwk: STUB_JWK, rpId: APP_IDS[0] })),
    verifyAssertion: (input) => {
      calls.assertion.push(input);
      return options.verifyAssertion ? options.verifyAssertion(input) : Promise.resolve({ counter: 9 });
    },
    getAttestKey: options.getAttestKey ??
      ((keyId) => Promise.resolve(keys.has(keyId) ? { ...keys.get(keyId)! } : null)),
    insertAttestKey: options.insertAttestKey ?? ((row) => {
      calls.inserted.push(row);
      if (keys.has(row.key_id)) return Promise.resolve(false);
      keys.set(row.key_id, { ...row });
      return Promise.resolve(true);
    }),
    advanceAttestCounter: options.advanceAttestCounter ?? ((keyId, counter) => {
      const row = keys.get(keyId);
      if (!row || row.counter >= counter) return Promise.resolve(false);
      row.counter = counter;
      return Promise.resolve(true);
    }),
    yelpTimeoutMs: options.yelpTimeoutMs,
  };
  return { deps, calls: { ...calls, rate: rates.charged }, keys, offered: rates.offered };
}

function searchBody(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    installId: INSTALL,
    lat: LAT,
    lng: LNG,
    terms: ['pho', 'vietnamese noodle soup', 'vietnamese'],
    ...overrides,
  };
}

function post(body: unknown, headers: Record<string, string> = {}): Request {
  return new Request('http://localhost/wsie_nearby', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-forwarded-for': `${CLIENT_IP}, 10.0.0.1`, ...headers },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
}

async function call(body: unknown, options: StubOptions = {}, headers: Record<string, string> = {}) {
  const harness = makeDeps(options);
  const response = await handleRequest(post(body, headers), harness.deps);
  const text = await response.text();
  return { ...harness, response, text, json: text ? JSON.parse(text) : null };
}

function storedKey(overrides: Partial<AttestKeyRow> = {}): AttestKeyRow {
  return {
    key_id: VALID_KEY_ID,
    install_id: INSTALL_HASH,
    rp_id: APP_IDS[0],
    public_key: JSON.stringify(STUB_JWK),
    counter: 3,
    ...overrides,
  };
}

/** A body that streams `chunk`-sized pieces of JSON-ish bytes for ever and
 * counts how many the reader pulled. */
function endlessBody(chunk = 8 * 1024) {
  const counter = { pulls: 0, cancelled: false };
  const stream = new ReadableStream<Uint8Array>({
    pull(controller) {
      counter.pulls++;
      controller.enqueue(new Uint8Array(chunk).fill(0x20));
    },
    cancel() {
      counter.cancelled = true;
    },
  });
  return { stream, counter };
}

// ---------------------------------------------------------------------------
// Method and body
// ---------------------------------------------------------------------------

Deno.test('OPTIONS is a bad request with no CORS grant: only the native app calls this', async () => {
  const { deps } = makeDeps();
  const response = await handleRequest(new Request('http://localhost/', { method: 'OPTIONS' }), deps);
  assertEquals(response.status, 400);
  assertEquals(await response.json(), { error: 'bad_request' });
  assertEquals(response.headers.get('access-control-allow-origin'), null);
});

Deno.test('the failed check is logged as detail but never sent to the caller', async () => {
  const { result: { response, json }, logs } = await captureLogs(() => call(searchBody({ lat: 91 })));
  assertEquals(response.status, 400);
  assertEquals(json, { error: 'bad_request' });
  assertStringIncludes(logs, '"code":"bad_request"');
  assertStringIncludes(logs, '"detail":"lat"');
});

Deno.test('GET is a bad request', async () => {
  const { deps } = makeDeps();
  const response = await handleRequest(new Request('http://localhost/'), deps);
  assertEquals(response.status, 400);
  assertEquals(await response.json(), { error: 'bad_request' });
});

Deno.test('a body that is not a JSON object is a bad request', async () => {
  for (const body of ['not json', '[1,2]', 'null', '"pho"']) {
    const { response, json, calls } = await call(body);
    assertEquals(response.status, 400, body);
    assertEquals(json, { error: 'bad_request' });
    assertEquals(calls.yelp.length, 0);
  }
});

Deno.test('a declared length over 24 KB is refused without reading a byte', async () => {
  const { deps, calls } = makeDeps();
  const { stream, counter } = endlessBody();
  const request = new Request('http://localhost/', {
    method: 'POST',
    headers: { 'Content-Length': String(25 * 1024), 'x-forwarded-for': CLIENT_IP },
    body: stream,
  });
  const response = await handleRequest(request, deps);
  assertEquals(response.status, 400);
  assertEquals(counter.pulls <= 1, true, `pulled ${counter.pulls} chunks`); // a stream may pre-pull one
  assertEquals(calls.yelp.length, 0);
});

Deno.test('a chunked body with no length is cut off once it passes 24 KB', async () => {
  const { deps, calls } = makeDeps();
  const { stream, counter } = endlessBody();
  const request = new Request('http://localhost/', {
    method: 'POST',
    headers: { 'x-forwarded-for': CLIENT_IP },
    body: stream,
  });
  assertEquals(request.headers.get('content-length'), null);
  const response = await handleRequest(request, deps);
  assertEquals(response.status, 400);
  // 24 KB in 8 KB chunks: the fourth chunk passes the ceiling. Allow a
  // little read-ahead, but nowhere near "read it all".
  assert(counter.pulls <= 6, `pulled ${counter.pulls} chunks`);
  assert(counter.cancelled, 'the stream was not cancelled');
  assertEquals(calls.rate.length, 0);
});

// ---------------------------------------------------------------------------
// Strict validation
// ---------------------------------------------------------------------------

Deno.test('an unknown field is refused, whatever it is', async () => {
  for (const extra of [{ address: '1 Main St' }, { note: 'hi' }, { photos: true }, { op2: 'x' }, { latitude: 1 }]) {
    const { response, calls } = await call(searchBody(extra));
    assertEquals(response.status, 400, JSON.stringify(extra));
    assertEquals(calls.yelp.length, 0);
    assertEquals(calls.rate.length, 0);
  }
});

Deno.test('every field is checked for type and range', async () => {
  const bad: Record<string, unknown>[] = [
    { installId: 'short' },
    { installId: INSTALL.toUpperCase() },
    { installId: `wsie:${INSTALL}` },
    { installId: 'lat-37788-lng-122407-aaaaaaaaaaaaaaaa' },
    { installId: 42 },
    { lat: 90.5 },
    { lat: '37.7' },
    { lng: -181 },
    { lng: null },
    { terms: [] },
    { terms: 'pho' },
    { terms: ['a', 'b', 'c', 'd', 'e'] },
    { terms: ['pho', 7] },
    { terms: [''] },
    { terms: ['   '] },
    { terms: ['<script>'] },
    { terms: ['x'.repeat(61)] },
    // The one-word form an early draft took is gone.
    { qualifier: 'halal' },
    { qualifiers: [] },
    { qualifiers: 'halal' },
    { qualifiers: ['halal', 'organic'] },
    { qualifiers: ['halal', 'halal'] },
    { qualifiers: ['Halal'] },
    { radiusM: 0 },
    { radiusM: 40_001 },
    { radiusM: '500' },
    { priceMax: 0 },
    { priceMax: 5 },
    { priceMax: 2.5 },
    { openNow: 'true' },
    { sort: 'review_count' },
    { limit: 0 },
    { limit: 21 },
    { limit: 3.5 },
  ];
  for (const overrides of bad) {
    const { response, json, calls } = await call(searchBody(overrides));
    assertEquals(response.status, 400, JSON.stringify(overrides));
    assertEquals(json, { error: 'bad_request' });
    assertEquals(calls.yelp.length, 0);
  }
});

Deno.test('a number that parses to Infinity is refused', async () => {
  // JSON.stringify cannot write Infinity, so the body is written by hand.
  for (const field of ['lat', 'lng', 'radiusM']) {
    const body = JSON.stringify(searchBody({ [field]: 1 })).replace(`"${field}":1`, `"${field}":1e999`);
    assertStringIncludes(body, '1e999');
    const { response, calls } = await call(body);
    assertEquals(response.status, 400, field);
    assertEquals(calls.yelp.length, 0);
  }
});

Deno.test('accented terms and every documented option are accepted', async () => {
  const { response, calls } = await call(
    searchBody({
      terms: ['crème brûlée', 'mac & cheese', 'phở'],
      qualifiers: ['halal'],
      radiusM: 1609.34,
      priceMax: 2,
      openNow: true,
      sort: 'distance',
      limit: 20,
    }),
  );
  assertEquals(response.status, 200);
  assertEquals(calls.yelp.length, 1);
});

// ---------------------------------------------------------------------------
// The Yelp request
// ---------------------------------------------------------------------------

Deno.test('the Yelp request carries the term, the location, the categories and every filter', async () => {
  const { calls } = await call(
    searchBody({
      terms: ['  beef   pho '],
      qualifiers: ['halal'],
      radiusM: 1609.34,
      priceMax: 2,
      openNow: true,
      sort: 'rating',
      limit: 7,
    }),
  );
  assertEquals(calls.yelp.length, 1);
  const { url, init } = calls.yelp[0];
  assertEquals(url.origin + url.pathname, 'https://api.yelp.com/v3/businesses/search');
  assertEquals(url.searchParams.get('term'), 'halal beef pho');
  assertEquals(url.searchParams.get('latitude'), '37.783730');
  assertEquals(url.searchParams.get('longitude'), '-122.417210');
  assertEquals(url.searchParams.get('categories'), 'restaurants,food');
  assertEquals(url.searchParams.get('radius'), '1609');
  assertEquals(url.searchParams.get('price'), '1,2');
  assertEquals(url.searchParams.get('open_now'), 'true');
  assertEquals(url.searchParams.get('sort_by'), 'rating');
  assertEquals(url.searchParams.get('limit'), '7');
  assertEquals(new Headers(init?.headers).get('authorization'), `Bearer ${YELP_KEY}`);
  assertEquals(init?.redirect, 'manual');
  assert(init?.signal instanceof AbortSignal);
});

Deno.test('coordinates near zero are sent in fixed notation, never as an exponent', async () => {
  // String(3e-7) is "3e-7"; Yelp wants a plain decimal.
  const { calls } = await call(searchBody({ lat: 3e-7, lng: -0.0000042 }));
  assertEquals(calls.yelp[0].url.searchParams.get('latitude'), '0.000000');
  assertEquals(calls.yelp[0].url.searchParams.get('longitude'), '-0.000004');
});

Deno.test('optional filters are left off when the app does not send them', async () => {
  const { calls } = await call(searchBody({ openNow: false }));
  const params = calls.yelp[0].url.searchParams;
  for (const name of ['radius', 'price', 'open_now', 'sort_by']) assertEquals(params.get(name), null, name);
  assertEquals(params.get('limit'), '10');
});

// ---------------------------------------------------------------------------
// The terms ladder
// ---------------------------------------------------------------------------

Deno.test('a thin first rung moves to the second, and the response says which rung matched', async () => {
  const { response, json, calls } = await call(searchBody(), {
    yelp: [() => Promise.resolve(yelpOk(2, 'thin')), () => Promise.resolve(yelpOk(4, 'alt'))],
  });
  assertEquals(response.status, 200);
  assertEquals(calls.yelp.length, 2);
  assertEquals(calls.yelp[1].url.searchParams.get('term'), 'vietnamese noodle soup');
  assertEquals(json.matchedTerm, 'vietnamese noodle soup');
  assertEquals(json.rung, 1);
  assertEquals(json.places.length, 4);
  assertEquals(json.places[0].id, 'alt0');
});

Deno.test('a first rung with three places ends the ladder', async () => {
  const { json, calls } = await call(searchBody(), { yelp: [() => Promise.resolve(yelpOk(3))] });
  assertEquals(calls.yelp.length, 1);
  assertEquals(json.matchedTerm, 'pho');
  assertEquals(json.rung, 0);
});

Deno.test('every rung empty is an empty list, not an error', async () => {
  const { response, json, calls } = await call(searchBody(), { yelp: [() => Promise.resolve(yelpOk(0))] });
  assertEquals(response.status, 200);
  assertEquals(calls.yelp.length, 3);
  assertEquals(json, { source: 'yelp', matchedTerm: null, rung: null, places: [], attribution: ATTRIBUTION });
});

Deno.test('when no rung is enough, the fullest one wins, earliest on a tie', async () => {
  const { json } = await call(searchBody(), {
    yelp: [
      () => Promise.resolve(yelpOk(1, 'a')),
      () => Promise.resolve(yelpOk(2, 'b')),
      () => Promise.resolve(yelpOk(2, 'c')),
    ],
  });
  assertEquals(json.rung, 1);
  assertEquals(json.matchedTerm, 'vietnamese noodle soup');
  assertEquals(json.places.map((p: { id: string }) => p.id), ['b0', 'b1']);
});

Deno.test('a repeated term is not fetched twice, and rungs keep their positions', async () => {
  const { json, calls } = await call(searchBody({ terms: ['sushi', 'Sushi', 'japanese'] }), {
    yelp: [() => Promise.resolve(yelpOk(0)), () => Promise.resolve(yelpOk(5, 'j'))],
  });
  assertEquals(calls.yelp.length, 2);
  assertEquals(calls.yelp[1].url.searchParams.get('term'), 'japanese');
  assertEquals(json.rung, 2);
  assertEquals(json.matchedTerm, 'japanese');
});

Deno.test('a limit under three lowers the bar to the limit', async () => {
  const { json, calls } = await call(searchBody({ limit: 2 }), { yelp: [() => Promise.resolve(yelpOk(2))] });
  assertEquals(calls.yelp.length, 1);
  assertEquals(json.rung, 0);
});

Deno.test('every qualifier goes on every rung, in the order sent, but not into matchedTerm', async () => {
  const { json, calls } = await call(searchBody({ qualifiers: ['kosher', 'gluten-free'] }), {
    yelp: [() => Promise.resolve(yelpOk(0)), () => Promise.resolve(yelpOk(3))],
  });
  assertEquals(calls.yelp.map((c) => c.url.searchParams.get('term')), [
    'kosher gluten-free pho',
    'kosher gluten-free vietnamese noodle soup',
  ]);
  assertEquals(json.matchedTerm, 'vietnamese noodle soup');
});

Deno.test('all five qualifiers at once are accepted', async () => {
  const qualifiers = ['halal', 'kosher', 'vegan', 'vegetarian', 'gluten-free'];
  const { response, calls } = await call(searchBody({ qualifiers }));
  assertEquals(response.status, 200);
  assertEquals(calls.yelp[0].url.searchParams.get('term'), `${qualifiers.join(' ')} pho`);
});

// ---------------------------------------------------------------------------
// The Yelp budget: each caller's share of the day, then the global cap
// ---------------------------------------------------------------------------

const budgetCalls = (calls: RateCharge[]) => calls.filter((c) => c.key === YELP_BUDGET_KEY);
const DEFAULT_SHARES = yelpShares(YELP_DAILY_CAP_DEFAULT);

Deno.test('every Yelp call, not every request, spends the IP share, the install share and the global cap', async () => {
  const { calls } = await call(searchBody(), { yelp: [() => Promise.resolve(yelpOk(0))] });
  assertEquals(calls.yelp.length, 3);
  const perCall = [
    { key: `n:ipd:${IP_HASH}`, window: '2026-12-10', limit: DEFAULT_SHARES.ip, cost: 1 },
    { key: `n:id:${INSTALL_HASH}`, window: '2026-12-10', limit: DEFAULT_SHARES.install, cost: 1 },
    { key: 'n:g', window: '2026-12-10', limit: YELP_DAILY_CAP_DEFAULT, cost: 1 },
  ];
  assertEquals(calls.rate.slice(2), [...perCall, ...perCall, ...perCall]);
});

Deno.test('the shares follow the cap: an install a tenth, an IP a fifth, never under one full ladder', () => {
  assertEquals(yelpShares(150), { install: 15, ip: 30 });
  assertEquals(yelpShares(5_000), { install: 500, ip: 1_000 });
  assertEquals(yelpShares(0), { install: 4, ip: 4 });
  for (const cap of [40, 150, 1_000, 5_000, 100_000]) {
    const { install, ip } = yelpShares(cap);
    // No single install drains the cap, nor a single address.
    assert(install * 10 <= cap && ip * 5 <= cap, String(cap));
    // A full four-term ladder always fits.
    assert(install >= 4 && ip >= 4, String(cap));
  }
});

Deno.test('the shares are taken from WSIE_YELP_DAILY_CAP, not from the default', async () => {
  const { calls } = await call(searchBody(), { env: { ...DEFAULT_ENV, WSIE_YELP_DAILY_CAP: '1000' } });
  assertEquals(calls.rate.slice(2, 5).map((c) => c.limit), [200, 100, 1000]);
});

/** The two request-limit charges every search makes before any Yelp call. */
const REQUEST_CHARGES = 2;

Deno.test("a spent install share never charges its address's share", async () => {
  const { response, calls } = await call(searchBody(), { rate: (c) => Promise.resolve(!c.key.startsWith('n:id:')) });
  assertEquals(response.status, 429);
  assertEquals(calls.rate.slice(REQUEST_CHARGES), []);
});

/** Install IDs a caller might rotate through, one per request. */
const rotatingInstalls = (n: number) =>
  Array.from({ length: n }, (_, i) => `abcdef12-3456-4789-8abc-${String(i).padStart(12, '0')}`);

Deno.test('against a full IP share, searches from ever-new install IDs write no share rows', async () => {
  const rates = memoryRates();
  rates.fill(`n:ipd:${IP_HASH}`, '2026-12-10', DEFAULT_SHARES.ip);
  // One more search than the IP's minute limit allows.
  const installs = rotatingInstalls(IP_PER_MINUTE + 1);
  for (const installId of installs) {
    const { response } = await call(searchBody({ installId }), { rates });
    assertEquals(response.status, 429, installId);
  }
  // No day-share or budget row is touched. Only the minute request rows
  // grow, one per search, and they stop at the IP's minute limit: the last
  // search is refused at that step and writes nothing.
  assertEquals(rates.charged.filter((c) => !c.key.startsWith('n:ip:') && !c.key.startsWith('n:i:')), []);
  assertEquals(rates.charged.length, REQUEST_CHARGES * IP_PER_MINUTE);
});

Deno.test('a full global cap charges neither share', async () => {
  const { response, calls } = await call(searchBody(), { rate: (c) => Promise.resolve(c.key !== YELP_BUDGET_KEY) });
  assertEquals(response.status, 502);
  assertEquals(calls.rate.slice(REQUEST_CHARGES), []);
});

for (const prefix of ['n:ipd:', 'n:id:']) {
  Deno.test(`a spent ${prefix} share is 429 until the UTC day ends, and spends no global budget`, async () => {
    const { response, json, calls } = await call(searchBody(), {
      rate: (c) => Promise.resolve(!c.key.startsWith(prefix)),
    });
    assertEquals(response.status, 429);
    assertEquals(json, { error: 'rate_limited' });
    assertEquals(response.headers.get('retry-after'), DAY_LEFT);
    assertEquals(calls.yelp.length, 0);
    assertEquals(calls.rate.slice(REQUEST_CHARGES), []);
  });
}

Deno.test('a caller share that runs out mid-ladder stops the walk and keeps what it found', async () => {
  let spent = 0;
  const { response, json, calls } = await call(searchBody(), {
    rate: (c) => Promise.resolve(!c.key.startsWith('n:id:') || ++spent <= 1),
    yelp: [() => Promise.resolve(yelpOk(2, 'thin'))],
  });
  assertEquals(response.status, 200);
  assertEquals(calls.yelp.length, 1);
  assertEquals(json.places.length, 2);
  assertEquals(budgetCalls(calls.rate).length, 1);
});

Deno.test('a caller share that runs out mid-ladder with nothing found is 429, not an empty list', async () => {
  let spent = 0;
  const { logs, result: { response, calls } } = await captureLogs(() =>
    call(searchBody(), {
      rate: (c) => Promise.resolve(!c.key.startsWith('n:id:') || ++spent <= 1),
      yelp: [() => Promise.resolve(yelpOk(0))],
    })
  );
  assertEquals(response.status, 429);
  assertEquals(response.headers.get('retry-after'), DAY_LEFT);
  assertEquals(calls.yelp.length, 1);
  assertStringIncludes(logs, '"detail":"yelp_caller_share"');
});

Deno.test('the budget comes from WSIE_YELP_DAILY_CAP, and a value that is not a whole number means 150', async () => {
  for (const [raw, expected] of [['40', 40], ['0', 0], ['1,000', 150], ['-5', 150], ['', 150]] as const) {
    const { offered } = await call(searchBody(), { env: { ...DEFAULT_ENV, WSIE_YELP_DAILY_CAP: raw } });
    assertEquals(offered.flat().find((c) => c.key === YELP_BUDGET_KEY)?.limit, expected, raw);
  }
});

Deno.test('a spent budget is upstream before any Yelp call, so the app falls back to Apple', async () => {
  const { logs, result } = await captureLogs(() =>
    call(searchBody(), { rate: (c) => Promise.resolve(c.key !== YELP_BUDGET_KEY) })
  );
  assertEquals(result.response.status, 502);
  assertEquals(result.json, { error: 'upstream' });
  assertEquals(result.calls.yelp.length, 0);
  assertStringIncludes(logs, '"upstream":"yelp_budget"');
});

Deno.test('a budget that runs out mid-ladder stops the walk and keeps what it found', async () => {
  let spent = 0;
  const { response, json, calls } = await call(searchBody(), {
    rate: (c) => Promise.resolve(c.key !== YELP_BUDGET_KEY || ++spent <= 1),
    yelp: [() => Promise.resolve(yelpOk(2, 'thin'))],
  });
  assertEquals(response.status, 200);
  assertEquals(calls.yelp.length, 1);
  assertEquals(json.rung, 0);
  assertEquals(json.places.length, 2);
});

Deno.test('a budget that runs out mid-ladder with nothing found is upstream, not an empty list', async () => {
  let spent = 0;
  const { response, calls } = await call(searchBody(), {
    rate: (c) => Promise.resolve(c.key !== YELP_BUDGET_KEY || ++spent <= 1),
    yelp: [() => Promise.resolve(yelpOk(0))],
  });
  assertEquals(response.status, 502);
  assertEquals(calls.yelp.length, 1);
});

// ---------------------------------------------------------------------------
// The allow-list
// ---------------------------------------------------------------------------

const PLACE_KEYS = [
  'address',
  'categories',
  'distanceM',
  'id',
  'isClosedNow',
  'lat',
  'lng',
  'name',
  'price',
  'rating',
  'reviewCount',
  'url',
].sort();

Deno.test('only allow-listed fields leave, and a permanently closed business is dropped', async () => {
  const { json, text } = await call(searchBody(), {
    yelp: [() => Promise.resolve(new Response(JSON.stringify(yelpFixture), { status: 200 }))],
  });
  assertEquals(Object.keys(json).sort(), ['attribution', 'matchedTerm', 'places', 'rung', 'source']);
  assertEquals(json.places.length, 3);
  for (const place of json.places) assertEquals(Object.keys(place).sort(), PLACE_KEYS);

  assertEquals(json.places[0], {
    id: 'synthPho0000000000001a',
    name: 'Pho Synthetic One',
    rating: 4.5,
    reviewCount: 812,
    price: '$$',
    distanceM: 413,
    lat: 37.78412,
    lng: -122.41893,
    address: '100 Example St, San Francisco, CA 94102',
    categories: ['Vietnamese', 'Noodles'],
    url: yelpFixture.businesses[0].url,
    isClosedNow: false,
  });
  // business_hours as an object, the shape Yelp's own example uses.
  assertEquals(json.places[1].isClosedNow, true);
  // No hours at all is unknown, not open; no price is null.
  assertEquals(json.places[2].isClosedNow, null);
  assertEquals(json.places[2].price, null);
  assertEquals(json.places[2].name, 'Synthetic Bánh Mì & Phở');

  for (
    const leak of [
      'SYNTHETICPHOTO',
      'image_url',
      '555-01',
      '+1555',
      'alias',
      'transactions',
      'attributes',
      'menu-synthetic',
      'cross_streets',
      'Sample Ave & Test St',
      'region',
      '_synthetic',
      'SYNTHETIC FIXTURE',
      'Pho Closed Forever',
      'hour_type',
    ]
  ) {
    assertFalse(text.includes(leak), `response leaked ${leak}`);
  }
});

Deno.test('a business the app could not attribute to Yelp is dropped', async () => {
  // Yelp's display rules need a link to the Yelp page, the stars and the
  // review count. Each of these lacks one.
  const unattributable = [
    { url: 'http://www.yelp.com/biz/x' },
    { url: 'https://evil.example/biz/x' },
    { url: 'https://yelp.com.evil.example/x' },
    { url: 'not a url' },
    { url: 42 },
    { url: undefined },
    { rating: null },
    { rating: '4.5' },
    { rating: undefined },
    { review_count: null },
    { review_count: undefined },
  ];
  const businesses = [
    ...unattributable.map((extra, i) => business(`u${i}`, extra)),
    business('ok', { url: 'https://m.yelp.com/biz/ok' }),
  ];
  const { json } = await call(searchBody({ terms: ['pho'] }), {
    yelp: [() => Promise.resolve(new Response(JSON.stringify({ businesses }), { status: 200 }))],
  });
  assertEquals(json.places.map((p: { id: string }) => p.id), ['ok']);
  assertEquals(json.places[0].url, 'https://m.yelp.com/biz/ok');
});

Deno.test('a business with no id or no name is skipped, not passed through', async () => {
  const businesses = [
    { name: 'No id' },
    { id: 'noname' },
    { id: 'blank', name: '' },
    { id: 'spaces', name: ' \t\u00a0\u3000\u2028' },
    { ...business('x'), id: ' \u00a0' },
    'junk',
    null,
    business('ok'),
  ];
  const { json } = await call(searchBody({ terms: ['pho'] }), {
    yelp: [() => Promise.resolve(new Response(JSON.stringify({ businesses }), { status: 200 }))],
  });
  assertEquals(json.places.map((p: { id: string }) => p.id), ['ok']);
});

Deno.test('a name is sent with White_Space trimmed from both ends', async () => {
  const padded = { ...business('ok'), name: '\u00a0 Pho Synthetic One\t\u3000' };
  const { json } = await call(searchBody({ terms: ['pho'] }), {
    yelp: [() => Promise.resolve(new Response(JSON.stringify({ businesses: [padded] }), { status: 200 }))],
  });
  assertEquals(json.places[0].name, 'Pho Synthetic One');
});

Deno.test('a search that meets a redirect logs its status and never follows it', async () => {
  const { result: { response, calls }, logs } = await captureLogs(() =>
    call(searchBody(), {
      yelp: [() => Promise.resolve(new Response('', { status: 308, headers: { location: 'https://evil.example/' } }))],
    })
  );
  assertEquals(response.status, 502);
  assertEquals(calls.yelp.length, 1);
  assertEquals(logLine(logs).upstream, 'yelp_redirect');
  assertEquals(logLine(logs).yelp_status, 308);
});

Deno.test('the response is marked no-store and carries the Yelp attribution', async () => {
  const { response, json } = await call(searchBody());
  assertEquals(response.headers.get('cache-control'), 'no-store');
  assertEquals(json.source, 'yelp');
  assertEquals(json.attribution, { text: 'Results from Yelp', url: 'https://www.yelp.com' });
});

// ---------------------------------------------------------------------------
// Upstream failures
// ---------------------------------------------------------------------------

function hangUntilAborted(_url: URL, init?: RequestInit): Promise<Response> {
  return new Promise((_, reject) => {
    const signal = init?.signal;
    signal?.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')));
  });
}

const UPSTREAM_CASES: Record<string, StubOptions> = {
  'Yelp 429': {
    yelp: [() => Promise.resolve(new Response('{"error":{"code":"TOO_MANY_REQUESTS_PER_SECOND"}}', { status: 429 }))],
  },
  'Yelp 500': { yelp: [() => Promise.resolve(new Response('oops', { status: 500 }))] },
  'Yelp 503': { yelp: [() => Promise.resolve(new Response('', { status: 503 }))] },
  'Yelp 401 (bad key)': {
    yelp: [() => Promise.resolve(new Response('{"error":{"code":"TOKEN_INVALID"}}', { status: 401 }))],
  },
  'timeout': { yelp: [hangUntilAborted], yelpTimeoutMs: 20 },
  'malformed JSON': { yelp: [() => Promise.resolve(new Response('{"businesses": [', { status: 200 }))] },
  'businesses missing': { yelp: [() => Promise.resolve(new Response('{"total": 3}', { status: 200 }))] },
  'network error': {
    yelp: [() => Promise.reject(new TypeError('error sending request for url (https://api.yelp.com/...)'))],
  },
  'a redirect, never followed': {
    yelp: [() => Promise.resolve(new Response('', { status: 301, headers: { location: 'https://evil.example/' } }))],
  },
  'second rung fails': {
    yelp: [() => Promise.resolve(yelpOk(1)), () => Promise.resolve(new Response('', { status: 502 }))],
  },
};

// A search carries no `reason`, even where a lookup would (429, 401,
// timeout, network): `json` is checked whole.
for (const [name, options] of Object.entries(UPSTREAM_CASES)) {
  Deno.test(`${name} becomes 502 upstream`, async () => {
    const { response, json, calls } = await call(searchBody(), options);
    assertEquals(response.status, 502);
    assertEquals(json, { error: 'upstream' });
    assert(calls.yelp.length >= 1, 'Yelp was never called');
  });
}

Deno.test('the timeout covers the whole ladder, not each call', async () => {
  let calls = 0;
  const started = Date.now();
  const { response } = await call(searchBody(), {
    yelpTimeoutMs: 60,
    yelp: [
      (_url, init) => {
        calls++;
        // Each call takes 40 ms: two fit in no per-call budget of 60, but
        // together they pass the shared one.
        return new Promise((resolve, reject) => {
          const timer = setTimeout(() => resolve(yelpOk(0)), 40);
          init?.signal?.addEventListener('abort', () => {
            clearTimeout(timer);
            reject(new DOMException('aborted', 'AbortError'));
          });
        });
      },
    ],
  });
  assertEquals(response.status, 502);
  assertEquals(calls, 2);
  assert(Date.now() - started < 1_000);
});

Deno.test('a missing Yelp key is 503 not_configured, and spends neither Yelp nor a rate window', async () => {
  const { response, json, calls } = await call(searchBody(), { env: { WSIE_IP_HASH_KEY: IP_HASH_KEY } });
  assertEquals(response.status, 503);
  assertEquals(json, { error: 'not_configured' });
  assertEquals(calls.yelp.length, 0);
  assertEquals(calls.rate.length, 0);
});

// ---------------------------------------------------------------------------
// Secrets and privacy
// ---------------------------------------------------------------------------

Deno.test('the Yelp key appears in no response body, header or log line on any path that reads it', async () => {
  // Every scenario here reaches the Yelp call, so the key is in hand.
  const scenarios: Array<[string, StubOptions]> = [
    ['success', {}],
    ['empty', { yelp: [() => Promise.resolve(yelpOk(0))] }],
    ['budget spent', { rate: (c) => Promise.resolve(c.key !== YELP_BUDGET_KEY) }],
    ...Object.entries(UPSTREAM_CASES),
    ['Yelp echoes the key', {
      yelp: [() => Promise.resolve(new Response(`{"error":"${YELP_KEY}"}`, { status: 400 }))],
    }],
    ['Yelp echoes the key in a header', {
      yelp: [() => Promise.resolve(new Response('', { status: 500, headers: { 'x-echo': YELP_KEY } }))],
    }],
  ];
  for (const [name, options] of scenarios) {
    const { result, logs } = await captureLogs(() => call(searchBody(), options));
    const headers = [...result.response.headers.entries()].map(([k, v]) => `${k}: ${v}`).join('\n');
    assertFalse(result.text.includes(YELP_KEY), `${name}: key in body`);
    assertFalse(result.text.includes('Bearer'), `${name}: auth header in body`);
    assertFalse(headers.includes(YELP_KEY), `${name}: key in a response header`);
    assertFalse(headers.toLowerCase().includes('bearer'), `${name}: auth in a response header`);
    assertFalse(logs.includes(YELP_KEY), `${name}: key in logs`);
  }
});

Deno.test('log lines carry no coordinates, no search terms, no raw install ID and no IP', async () => {
  const scenarios: StubOptions[] = [
    {},
    {
      yelp: [() =>
        Promise.reject(
          new TypeError(
            `error sending request for url (https://api.yelp.com/v3/businesses/search?term=pho&latitude=${LAT})`,
          ),
        )],
    },
    { yelp: [() => Promise.resolve(new Response('', { status: 500 }))] },
    { attestMode: null },
    { rate: () => Promise.reject(new Error(`db down for n:i:${INSTALL}`)) },
  ];
  for (const options of scenarios) {
    const { logs } = await captureLogs(() => call(searchBody({ terms: ['pho', 'vietnamese'] }), options));
    assert(logs.length > 0);
    for (const secret of [String(LAT), String(LNG), '37.78', 'pho', 'vietnamese', INSTALL, CLIENT_IP]) {
      assertFalse(logs.includes(secret), `log leaked ${secret}: ${logs}`);
    }
  }
});

Deno.test('the log line names the upstream failure without its message', async () => {
  const { logs } = await captureLogs(() =>
    call(searchBody(), { yelp: [() => Promise.resolve(new Response('', { status: 429 }))] })
  );
  assertStringIncludes(logs, '"upstream":"yelp_429"');
  assertStringIncludes(logs, '"yelp_status":429');
});

Deno.test('every stored rate key holds hashes, never the raw install ID or IP', async () => {
  const { calls } = await call(searchBody());
  assert(calls.rate.length >= 5);
  for (const { key } of calls.rate) {
    assertFalse(key.includes(INSTALL), key);
    assertFalse(key.includes(CLIENT_IP), key);
    assert(key === YELP_BUDGET_KEY || /^n:(i|id|ip|ipd):[0-9a-f]{64}$/.test(key), key);
  }
});

// ---------------------------------------------------------------------------
// Rate limits
// ---------------------------------------------------------------------------

Deno.test('the request limits are charged together, with the right keys, windows and ceilings', async () => {
  const { calls } = await call(searchBody());
  assertEquals(calls.rate.slice(0, 2), [
    { key: `n:ip:${IP_HASH}`, window: '2026-12-10T14:03', limit: IP_PER_MINUTE, cost: 1 },
    { key: `n:i:${INSTALL_HASH}`, window: '2026-12-10T14:03', limit: INSTALL_PER_MINUTE, cost: 1 },
  ]);
  assertEquals([IP_PER_MINUTE, INSTALL_PER_MINUTE], [30, 10]);
});

/** The per-minute IP rate key a search spent under `forwarded`. */
async function ipKey(forwarded: string): Promise<string> {
  const { calls } = await call(searchBody(), {}, { 'x-forwarded-for': forwarded });
  return calls.rate.find((c) => c.key.startsWith('n:ip:'))!.key;
}

Deno.test('the IP bucket is the first forwarded hop, stable for one address and different for another', async () => {
  assertEquals(await ipKey('198.51.100.1'), await ipKey('198.51.100.1, 10.0.0.9'));
  assert(await ipKey('198.51.100.1') !== await ipKey('198.51.100.2'));
});

Deno.test('an IPv6 caller is bucketed by its /64, so a fresh address is not a fresh limit', async () => {
  // The address forms themselves are tested in guard_test.ts; this proves the
  // handler keys its limits by the bucket.
  assertEquals(await ipKey('2001:db8:0:1::1'), await ipKey('2001:db8:0:1:ffff:ffff:ffff:ffff'));
  assert(await ipKey('2001:db8:0:1::1') !== await ipKey('2001:db8:0:2::1'));
  assertEquals(await ipKey(`::ffff:${CLIENT_IP}`), `n:ip:${IP_HASH}`);
});

Deno.test('a forwarded value that is not an IP address is a bad request, logged apart from a missing one', async () => {
  for (const value of ['junk', '256.1.1.1', '1.2.3.4:80', '1::2::3', '1:2:3:4:5:6:7:8:9']) {
    const { result: { response, calls }, logs } = await captureLogs(() =>
      call(searchBody(), {}, { 'x-forwarded-for': value })
    );
    assertEquals(response.status, 400, value);
    assertEquals(calls.rate.length, 0);
    assertStringIncludes(logs, '"detail":"client ip not an address"');
  }
});

Deno.test('with WSIE_IP_PROBE=on the log line says which address headers came, as hash prefixes only', async () => {
  const headers = { 'x-forwarded-for': '198.51.100.9, 203.0.113.7', 'cf-connecting-ip': '203.0.113.7' };
  const { logs } = await captureLogs(() =>
    call(searchBody(), { env: { ...DEFAULT_ENV, WSIE_IP_PROBE: 'on' } }, headers)
  );
  const line = JSON.parse(logs.split('\n').find((l) => l.includes('ip_probe'))!);
  const real = IP_HASH.slice(0, 8);
  const forged = (await hmacHex(IP_HASH_KEY, 'ip:198.51.100.9')).slice(0, 8);
  assertEquals(line.ip_probe, {
    xff_hops: 2,
    client_ip: forged,
    xff_last: real,
    x_real_ip: 'absent',
    cf_connecting_ip: real,
  });
  assertFalse(logs.includes('198.51.100.9'));
  assertFalse(logs.includes(CLIENT_IP));
});

Deno.test('without WSIE_IP_PROBE the log line carries no probe', async () => {
  const { logs } = await captureLogs(() => call(searchBody()));
  assertFalse(logs.includes('ip_probe'));
});

for (const prefix of ['n:ip:', 'n:i:']) {
  Deno.test(`a full ${prefix} window is 429 until the minute ends and never reaches Yelp`, async () => {
    const { response, json, calls } = await call(searchBody(), {
      rate: (c) => Promise.resolve(!c.key.startsWith(prefix)),
    });
    assertEquals(response.status, 429);
    assertEquals(json, { error: 'rate_limited' });
    assertEquals(response.headers.get('retry-after'), MINUTE_LEFT);
    assertEquals(calls.yelp.length, 0);
  });
}

Deno.test('a full request limit charges neither', async () => {
  for (const prefix of ['n:ip:', 'n:i:']) {
    const { calls } = await call(searchBody(), { rate: (c) => Promise.resolve(!c.key.startsWith(prefix)) });
    assertEquals(calls.rate.length, 0, prefix);
  }
});

Deno.test('without the hash secret the function is not_configured, not unlimited', async () => {
  const { response, json, calls } = await call(searchBody(), { env: { YELP_API_KEY: YELP_KEY } });
  assertEquals(response.status, 503);
  assertEquals(json, { error: 'not_configured' });
  assertEquals(calls.rate.length, 0);
  assertEquals(calls.yelp.length, 0);
});

Deno.test('a request with no client IP is a bad request, not unlimited, logged as missing', async () => {
  const { deps, calls } = makeDeps();
  const request = new Request('http://localhost/', { method: 'POST', body: JSON.stringify(searchBody()) });
  const { result: response, logs } = await captureLogs(() => handleRequest(request, deps));
  assertEquals(response.status, 400);
  assertStringIncludes(logs, '"detail":"no client ip"');
  assertEquals(calls.rate.length, 0);
  assertEquals(calls.yelp.length, 0);
});

Deno.test('a broken rate limiter fails closed with upstream', async () => {
  const { response, json, calls } = await call(searchBody(), { rate: () => Promise.reject(new Error('db down')) });
  assertEquals(response.status, 502);
  assertEquals(json, { error: 'upstream' });
  assertEquals(calls.yelp.length, 0);
});

Deno.test('a limiter that breaks on the budget check fails closed too', async () => {
  const { response, calls } = await call(searchBody(), {
    rate: (c) => c.key === YELP_BUDGET_KEY ? Promise.reject(new Error('db down')) : Promise.resolve(true),
  });
  assertEquals(response.status, 502);
  assertEquals(calls.yelp.length, 0);
});

// ---------------------------------------------------------------------------
// App Attest: assertions on a search
// ---------------------------------------------------------------------------

const ASSERTION_HEADERS = { 'x-wsie-key-id': VALID_KEY_ID, 'x-wsie-assertion': 'c3R1Yi1hc3NlcnRpb24=' };

Deno.test('an unset mode is not_configured: nothing reaches Yelp until the owner picks a mode', async () => {
  for (const attestMode of [null, '']) {
    const { result, logs } = await captureLogs(() => call(searchBody(), { attestMode }));
    assertEquals(result.response.status, 503);
    assertEquals(result.json, { error: 'not_configured' });
    assertEquals(result.calls.yelp.length, 0);
    assertStringIncludes(logs, '"detail":"WSIE_ATTEST_MODE"');
  }
});

Deno.test('grace serves an unattested search and logs it', async () => {
  const { result, logs } = await captureLogs(() => call(searchBody(), { attestMode: 'grace' }));
  assertEquals(result.response.status, 200);
  assertStringIncludes(logs, '"event":"unattested"');
});

Deno.test('enforce refuses an unattested search before Yelp, after the rate limits', async () => {
  const { response, json, calls } = await call(searchBody(), { attestMode: 'enforce' });
  assertEquals(response.status, 401);
  assertEquals(json, { error: 'attest_failed' });
  assertEquals(calls.yelp.length, 0);
  // The two request limits, and no Yelp share or budget.
  assertEquals(calls.rate.map((c) => c.key.split(':')[1]), ['ip', 'i']);
});

Deno.test('an unset mode costs no rate units: it is read before any limit', async () => {
  const { response, calls } = await call(searchBody(), { attestMode: null });
  assertEquals(response.status, 503);
  assertEquals(calls.rate.length, 0);
});

Deno.test('a full rate window stops a key lookup: made-up key IDs cannot buy free database reads', async () => {
  let lookups = 0;
  const { response } = await call(searchBody(), {
    attestMode: 'enforce',
    rate: () => Promise.resolve(false),
    getAttestKey: () => {
      lookups++;
      return Promise.resolve(null);
    },
  }, { ...ASSERTION_HEADERS, 'x-wsie-key-id': OTHER_KEY_ID });
  assertEquals(response.status, 429);
  assertEquals(lookups, 0);
});

Deno.test('a mode that is set but unrecognized enforces', async () => {
  const { response } = await call(searchBody(), { attestMode: 'enforced' });
  assertEquals(response.status, 401);
});

Deno.test('off checks nothing, even when headers are sent', async () => {
  const { response, calls } = await call(searchBody(), { attestMode: 'off' }, { 'x-wsie-key-id': 'junk' });
  assertEquals(response.status, 200);
  assertEquals(calls.assertion.length, 0);
});

Deno.test('an attested search is served, the assertion signs the exact body, and the counter moves', async () => {
  const body = JSON.stringify(searchBody());
  const { response, calls, keys } = await call(
    body,
    { attestMode: 'enforce', attestKeys: [storedKey()] },
    ASSERTION_HEADERS,
  );
  assertEquals(response.status, 200);
  assertEquals(calls.assertion.length, 1);
  assertEquals(calls.assertion[0].clientDataHash, await sha256(new TextEncoder().encode(body)));
  assertEquals(calls.assertion[0].previousCounter, 3);
  assertEquals(calls.assertion[0].rpId, APP_IDS[0]);
  assertEquals(keys.get(VALID_KEY_ID)!.counter, 9);
});

Deno.test('the same assertion sent twice at once is served once; the copy is a replay', async () => {
  // Both requests read counter 3 before either writes, as two isolates
  // racing on the database would. Only one can move it to 9.
  const harness = makeDeps({ attestMode: 'enforce', attestKeys: [storedKey()] });
  let readers = 0;
  let release!: () => void;
  const bothRead = new Promise<void>((resolve) => (release = resolve));
  const getAttestKey = harness.deps.getAttestKey;
  harness.deps.getAttestKey = async (keyId) => {
    const row = await getAttestKey(keyId);
    if (++readers === 2) release();
    await bothRead;
    return row;
  };
  const body = JSON.stringify(searchBody());
  const [a, b] = await Promise.all([
    handleRequest(post(body, ASSERTION_HEADERS), harness.deps),
    handleRequest(post(body, ASSERTION_HEADERS), harness.deps),
  ]);
  assertEquals([a.status, b.status].sort(), [200, 401]);
  assertEquals(harness.calls.assertion.length, 2);
  assertEquals(harness.calls.yelp.length, 1);
});

Deno.test('half a header pair is refused, even in grace', async () => {
  const halves: Record<string, string>[] = [{ 'x-wsie-key-id': VALID_KEY_ID }, { 'x-wsie-assertion': 'abc' }];
  for (const headers of halves) {
    const { response } = await call(searchBody(), { attestMode: 'grace', attestKeys: [storedKey()] }, headers);
    assertEquals(response.status, 401);
  }
});

Deno.test('a key bound to another install cannot be used for this one', async () => {
  const { response, calls } = await call(
    searchBody(),
    { attestMode: 'enforce', attestKeys: [storedKey({ install_id: OTHER_INSTALL_HASH })] },
    ASSERTION_HEADERS,
  );
  assertEquals(response.status, 401);
  assertEquals(calls.yelp.length, 0);
});

Deno.test('a key id nobody registered, or one of the wrong shape, is refused', async () => {
  for (const keyId of [OTHER_KEY_ID, 'not-a-key-id']) {
    const { response } = await call(
      searchBody(),
      { attestMode: 'enforce', attestKeys: [storedKey()] },
      { ...ASSERTION_HEADERS, 'x-wsie-key-id': keyId },
    );
    assertEquals(response.status, 401, keyId);
  }
});

Deno.test('an assertion the verifier rejects moves no counter and reaches no Yelp', async () => {
  const { result: { response, calls, keys }, logs } = await captureLogs(() =>
    call(
      searchBody(),
      {
        attestMode: 'enforce',
        attestKeys: [storedKey()],
        verifyAssertion: () => Promise.reject(new AttestError('counter_replayed')),
      },
      ASSERTION_HEADERS,
    )
  );
  assertEquals(response.status, 401);
  assertEquals(keys.get(VALID_KEY_ID)!.counter, 3);
  assertEquals(calls.yelp.length, 0);
  assertStringIncludes(logs, '"reason":"counter_replayed"');
});

Deno.test('a library error inside the verifier is logged by class name, not message', async () => {
  const { result: { response }, logs } = await captureLogs(() =>
    call(
      searchBody(),
      {
        attestMode: 'enforce',
        attestKeys: [storedKey()],
        verifyAssertion: () => Promise.reject(new TypeError(`bad byte near ${INSTALL}`)),
      },
      ASSERTION_HEADERS,
    )
  );
  assertEquals(response.status, 401);
  assertStringIncludes(logs, '"reason":"TypeError"');
  assertFalse(logs.includes('bad byte'), `log leaked the library message: ${logs}`);
});

Deno.test('a key store that will not answer is an outage, not a forgery', async () => {
  const { result: { response, json }, logs } = await captureLogs(() =>
    call(
      searchBody(),
      { attestMode: 'enforce', getAttestKey: () => Promise.reject(new Error(`db down for ${INSTALL}`)) },
      ASSERTION_HEADERS,
    )
  );
  assertEquals(response.status, 502);
  assertEquals(json, { error: 'upstream' });
  assertStringIncludes(logs, '"attest_lookup_failed"');
  assertFalse(logs.includes('db down'), `log leaked the database message: ${logs}`);
});

Deno.test('a counter write that fails is upstream: replay protection is never skipped', async () => {
  const { result: { response, calls }, logs } = await captureLogs(() =>
    call(
      searchBody(),
      {
        attestMode: 'enforce',
        attestKeys: [storedKey()],
        advanceAttestCounter: () => Promise.reject(new Error(`db down for ${INSTALL}`)),
      },
      ASSERTION_HEADERS,
    )
  );
  assertEquals(response.status, 502);
  assertEquals(calls.yelp.length, 0);
  assertStringIncludes(logs, '"attest_counter_failed"');
  assertFalse(logs.includes('db down'), `log leaked the database message: ${logs}`);
});

Deno.test('a counter write that changes no row is a replay', async () => {
  const { response, calls } = await call(
    searchBody(),
    { attestMode: 'enforce', attestKeys: [storedKey()], advanceAttestCounter: () => Promise.resolve(false) },
    ASSERTION_HEADERS,
  );
  assertEquals(response.status, 401);
  assertEquals(calls.yelp.length, 0);
});

// ---------------------------------------------------------------------------
// App Attest: key registration
// ---------------------------------------------------------------------------

const NOW_SECONDS = Math.floor(FIXED_NOW.getTime() / 1000);

function registration(overrides: Record<string, unknown> = {}) {
  return {
    op: 'attest',
    installId: INSTALL,
    keyId: VALID_KEY_ID,
    attestation: 'bzJhdHRlc3Q=',
    timestamp: NOW_SECONDS,
    ...overrides,
  };
}

Deno.test('a valid registration stores the key against the hashed install and answers 204', async () => {
  let seenHash: Uint8Array | undefined;
  const { response, text, keys, calls } = await call(registration(), {
    attestMode: 'enforce',
    verifyAttestation: (input) => {
      seenHash = input.clientDataHash;
      return Promise.resolve({ publicKeyJwk: STUB_JWK, rpId: APP_IDS[0] });
    },
  });
  assertEquals(response.status, 204);
  assertEquals(text, '');
  assertEquals(seenHash, await sha256(new TextEncoder().encode(`${INSTALL}|${NOW_SECONDS}`)));
  const row = keys.get(VALID_KEY_ID)!;
  assertEquals(row.install_id, INSTALL_HASH);
  assertFalse(JSON.stringify(row).includes(INSTALL));
  assertEquals(row.counter, 0);
  assertEquals(row.last_seen_at, FIXED_NOW.toISOString());
  assertEquals(JSON.parse(row.public_key), STUB_JWK);
  assertEquals(calls.yelp.length, 0);
  assertEquals(calls.rate, [
    { key: `attest:ip:${IP_HASH}`, window: '2026-12-10T14', limit: ATTESTS_PER_HOUR, cost: 1 },
    { key: `attest:i:${INSTALL_HASH}`, window: '2026-12-10T14', limit: ATTESTS_PER_HOUR, cost: 1 },
  ]);
});

Deno.test('registering a stored key again for the same install succeeds and leaves its counter alone', async () => {
  const { response, keys, calls } = await call(registration(), { attestKeys: [storedKey({ counter: 41 })] });
  assertEquals(response.status, 204);
  assertEquals(calls.inserted.length, 1);
  assertEquals(keys.get(VALID_KEY_ID)!.counter, 41);
});

/** One key ID in both base64 alphabets. */
const URL_SPELLED_KEY_ID = `-_${'A'.repeat(41)}=`;
const STANDARD_KEY_ID = `+/${'A'.repeat(41)}=`;

Deno.test('one key registered under both base64 spellings is stored once, in standard base64', async () => {
  const harness = makeDeps();
  const first = await handleRequest(post(registration({ keyId: URL_SPELLED_KEY_ID })), harness.deps);
  const second = await handleRequest(post(registration({ keyId: STANDARD_KEY_ID })), harness.deps);
  assertEquals([first.status, second.status], [204, 204]);
  assertEquals([...harness.keys.keys()], [STANDARD_KEY_ID]);
  assertEquals(harness.calls.inserted.map((row) => row.key_id), [STANDARD_KEY_ID, STANDARD_KEY_ID]);
});

Deno.test('an assertion sent under the URL spelling spends the one stored counter', async () => {
  const { response, keys } = await call(
    searchBody(),
    { attestMode: 'enforce', attestKeys: [storedKey({ key_id: STANDARD_KEY_ID })] },
    { 'x-wsie-key-id': URL_SPELLED_KEY_ID, 'x-wsie-assertion': 'c3R1Yi1hc3NlcnRpb24=' },
  );
  assertEquals(response.status, 200);
  assertEquals(keys.get(STANDARD_KEY_ID)!.counter, 9);
});

Deno.test('a key already stored for another install cannot be registered to this one', async () => {
  const { response, keys } = await call(registration(), {
    attestKeys: [storedKey({ install_id: OTHER_INSTALL_HASH, counter: 41 })],
  });
  assertEquals(response.status, 401);
  assertEquals(keys.get(VALID_KEY_ID)!.install_id, OTHER_INSTALL_HASH);
  assertEquals(keys.get(VALID_KEY_ID)!.counter, 41);
});

Deno.test('a registration with any unknown or malformed field is a bad request', async () => {
  for (
    const overrides of [
      { extra: 1 },
      { op: 'search' },
      { installId: 'x' },
      { installId: `wsie:${INSTALL}` },
      { keyId: 'short' },
      { attestation: '' },
      { attestation: 'a'.repeat(16_001) },
      { timestamp: '1765375402' },
      { timestamp: 1.5 },
    ]
  ) {
    const { response, calls } = await call(registration(overrides));
    assertEquals(response.status, 400, JSON.stringify(overrides));
    assertEquals(calls.inserted.length, 0);
  }
});

Deno.test('registration needs the hash secret and a client IP like everything else', async () => {
  const missingSecret = await call(registration(), { env: {} });
  assertEquals(missingSecret.response.status, 503);
  const { deps, keys } = makeDeps();
  const noIp = await handleRequest(
    new Request('http://localhost/', { method: 'POST', body: JSON.stringify(registration()) }),
    deps,
  );
  assertEquals(noIp.status, 400);
  assertEquals(keys.size, 0);
});

Deno.test('a stale timestamp is refused without reaching the verifier', async () => {
  let verified = false;
  const { response } = await call(registration({ timestamp: NOW_SECONDS - 301 }), {
    verifyAttestation: () => {
      verified = true;
      return Promise.resolve({ publicKeyJwk: STUB_JWK, rpId: APP_IDS[0] });
    },
  });
  assertEquals(response.status, 401);
  assertFalse(verified);
});

Deno.test('an attestation the verifier rejects stores nothing', async () => {
  const { response, keys } = await call(registration(), {
    verifyAttestation: () => Promise.reject(new AttestError('bad_aaguid')),
  });
  assertEquals(response.status, 401);
  assertEquals(keys.size, 0);
});

Deno.test('a key store that will not write is an outage, not a bad key', async () => {
  const { result: { response }, logs } = await captureLogs(() =>
    call(registration(), { insertAttestKey: () => Promise.reject(new Error(`db down for ${INSTALL}`)) })
  );
  assertEquals(response.status, 502);
  assertStringIncludes(logs, '"attest_store_failed"');
  assertFalse(logs.includes('db down'), `log leaked the database message: ${logs}`);
});

Deno.test('registration is limited per IP and per install, until the hour ends, and a refusal charges neither', async () => {
  for (const prefix of ['attest:ip:', 'attest:i:']) {
    const { response, keys, calls } = await call(registration(), {
      rate: (c) => Promise.resolve(!c.key.startsWith(prefix)),
    });
    assertEquals(response.status, 429, prefix);
    assertEquals(response.headers.get('retry-after'), HOUR_LEFT, prefix);
    assertEquals(keys.size, 0);
    assertEquals(calls.rate.length, 0, prefix);
  }
});

// ---------------------------------------------------------------------------
// Place lookup: { op: "place", installId, id }
// ---------------------------------------------------------------------------

const PLACE_ID = detailsFixture.id;

function placeBody(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return { op: 'place', installId: INSTALL, id: PLACE_ID, ...overrides };
}

function yelpJson(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
}

/** A lookup that Yelp answers with `response`, its logs captured. */
/** A 403 body as Yelp is believed to send it for one business (README,
 * "Not proven"), and one that echoes the id and name in its message. */
const BUSINESS_UNAVAILABLE_403 = '{"error":{"code":"BUSINESS_UNAVAILABLE","description":"Business unavailable"}}';
const BUSINESS_UNAVAILABLE_403_ECHO =
  `{"error":{"code":"BUSINESS_UNAVAILABLE","description":"${PLACE_ID} Pho Synthetic One is unavailable"}}`;

const lookupWith = (response: () => Response) =>
  captureLogs(() => call(placeBody(), { yelp: [() => Promise.resolve(response())] }));

/** The request's one log line, parsed. */
const logLine = (logs: string) => JSON.parse(logs.split('\n').find((line) => line.includes('"status"'))!);

Deno.test('a lookup asks Yelp for that one business, with the key, no redirects and a deadline', async () => {
  const { response, calls } = await call(placeBody(), { yelp: [() => Promise.resolve(yelpJson(detailsFixture))] });
  assertEquals(response.status, 200);
  assertEquals(calls.yelp.length, 1);
  const { url, init } = calls.yelp[0];
  assertEquals(url.toString(), `https://api.yelp.com/v3/businesses/${PLACE_ID}`);
  assertEquals(new Headers(init?.headers).get('authorization'), `Bearer ${YELP_KEY}`);
  assertEquals(init?.redirect, 'manual');
  assert(init?.signal instanceof AbortSignal);
});

Deno.test('the business URL encodes the id, so no id can change the path', () => {
  assertEquals(businessUrl('a/b?c#d'), 'https://api.yelp.com/v3/businesses/a%2Fb%3Fc%23d');
  assertEquals(new URL(businessUrl('../search')).pathname, '/v3/businesses/..%2Fsearch');
});

Deno.test('a lookup answers one place through the search allow-list, with no distance', async () => {
  const { json, text, response } = await call(placeBody(), {
    yelp: [() => Promise.resolve(yelpJson({ ...detailsFixture, distance: 412.7 }))],
  });
  assertEquals(response.headers.get('cache-control'), 'no-store');
  assertEquals(Object.keys(json).sort(), ['attribution', 'place', 'source']);
  assertEquals(json.source, 'yelp');
  assertEquals(json.attribution, ATTRIBUTION);
  assertEquals(Object.keys(json.place).sort(), PLACE_KEYS);
  assertEquals(json.place, {
    id: PLACE_ID,
    name: 'Pho Synthetic One',
    rating: 4.5,
    reviewCount: 812,
    price: '$$',
    distanceM: null,
    lat: 37.78412,
    lng: -122.41893,
    address: '100 Example St, San Francisco, CA 94102',
    categories: ['Vietnamese', 'Noodles'],
    url: detailsFixture.url,
    // From `hours`, the details name; the fixture says not open now.
    isClosedNow: true,
  });
  for (
    const leak of [
      'SYNTHETICPHOTO',
      'photos',
      'special_hours',
      '2026-12-25',
      'messaging',
      '/raq/',
      'is_claimed',
      '555-01',
      '+1555',
      'alias',
      'transactions',
      'menu-synthetic',
      'Sample Ave & Test St',
      'hour_type',
      '_synthetic',
      'SYNTHETIC FIXTURE',
    ]
  ) {
    assertFalse(text.includes(leak), `response leaked ${leak}`);
  }
});

Deno.test('hours are read from `hours` or `business_hours`, as an array or an object; none is unknown', async () => {
  const cases: Array<[Record<string, unknown>, boolean | null]> = [
    [{ hours: [{ is_open_now: true }] }, false],
    [{ hours: { is_open_now: false } }, true],
    [{ business_hours: [{ is_open_now: false }] }, true],
    [{ business_hours: { is_open_now: true } }, false],
    [{ hours: 'junk', business_hours: { is_open_now: true } }, false],
    [{ hours: [] }, null],
    [{}, null],
  ];
  for (const [hours, closed] of cases) {
    const raw = { ...business(PLACE_ID), ...hours };
    const { json } = await call(placeBody(), { yelp: [() => Promise.resolve(yelpJson(raw))] });
    assertEquals(json.place.isClosedNow, closed, JSON.stringify(hours));
  }
});

Deno.test('a lookup id must be a Yelp-shaped id of 1 to 64 characters', async () => {
  const bad = [
    '',
    'a'.repeat(65),
    'a/b',
    '../search',
    'a b',
    'a%2Fb',
    'phở',
    'a?b',
    'a\nb',
    'a\n',
    42,
    null,
    ['a'],
    {},
  ];
  for (const id of bad) {
    const { response, json, calls } = await call(placeBody({ id }));
    assertEquals(response.status, 400, JSON.stringify(id));
    assertEquals(json, { error: 'bad_request' });
    assertEquals(calls.yelp.length, 0);
    assertEquals(calls.rate.length, 0);
  }
  for (const id of ['a', 'a'.repeat(64), 'Ab-_09', PLACE_ID]) {
    const { response } = await call(placeBody({ id }), { yelp: [() => Promise.resolve(yelpJson(business(id)))] });
    assertEquals(response.status, 200, id);
  }
});

Deno.test('a lookup with a missing, extra or malformed field is a bad request', async () => {
  const bodies: Record<string, unknown>[] = [
    { op: 'place', installId: INSTALL },
    { op: 'place', id: PLACE_ID },
    placeBody({ installId: 'short' }),
    placeBody({ installId: INSTALL.toUpperCase() }),
    placeBody({ lat: LAT }),
    placeBody({ terms: ['pho'] }),
    placeBody({ note: 'hi' }),
    placeBody({ keyId: VALID_KEY_ID }),
  ];
  for (const body of bodies) {
    const { response, json, calls } = await call(body);
    assertEquals(response.status, 400, JSON.stringify(body));
    assertEquals(json, { error: 'bad_request' });
    assertEquals(calls.yelp.length, 0);
    assertEquals(calls.rate.length, 0);
  }
});

Deno.test('an unknown op gets the same answer as a bad body and never falls through to search', async () => {
  const badBody = await call('[1,2]');
  assertEquals(badBody.json, { error: 'bad_request' });
  for (const op of ['search', 'Place', 'places', 'place ', 'lookup', '', null, 1, true]) {
    // A whole search body with a stray op: a typo must not run a search.
    for (const body of [searchBody({ op }), placeBody({ op })]) {
      const { response, text, calls } = await call(body);
      assertEquals(response.status, badBody.response.status, JSON.stringify(body));
      assertEquals(text, badBody.text);
      assertEquals(calls.yelp.length, 0);
      assertEquals(calls.rate.length, 0);
    }
  }
});

Deno.test('op picks the shape: place looks up by id, no op searches, attest calls no Yelp', async () => {
  const lookup = await call(placeBody(), { yelp: [() => Promise.resolve(yelpJson(detailsFixture))] });
  assertEquals(lookup.calls.yelp.map((c) => c.url.pathname), [`/v3/businesses/${PLACE_ID}`]);
  const search = await call(searchBody(), { yelp: [() => Promise.resolve(yelpOk(5))] });
  assertEquals(search.calls.yelp.map((c) => c.url.pathname), ['/v3/businesses/search']);
  const attest = await call(registration());
  assertEquals(attest.response.status, 204);
  assertEquals(attest.calls.yelp.length, 0);
});

Deno.test('a found lookup is logged as op place, found, one Yelp call', async () => {
  const { logs } = await lookupWith(() => yelpJson(detailsFixture));
  const line = logLine(logs);
  assertEquals([line.op, line.lookup, line.yelp_calls], ['place', 'found', 1]);
});

Deno.test('a lookup spends the two request limits, then one Yelp call from each share and the budget', async () => {
  const { calls } = await call(placeBody(), { yelp: [() => Promise.resolve(yelpJson(detailsFixture))] });
  assertEquals(calls.yelp.length, 1);
  assertEquals(calls.rate, [
    { key: `n:ip:${IP_HASH}`, window: '2026-12-10T14:03', limit: IP_PER_MINUTE, cost: 1 },
    { key: `n:i:${INSTALL_HASH}`, window: '2026-12-10T14:03', limit: INSTALL_PER_MINUTE, cost: 1 },
    { key: `n:ipd:${IP_HASH}`, window: '2026-12-10', limit: DEFAULT_SHARES.ip, cost: 1 },
    { key: `n:id:${INSTALL_HASH}`, window: '2026-12-10', limit: DEFAULT_SHARES.install, cost: 1 },
    { key: 'n:g', window: '2026-12-10', limit: YELP_DAILY_CAP_DEFAULT, cost: 1 },
  ]);
});

Deno.test('a lookup reads every secret before it spends a rate unit', async () => {
  const cases: StubOptions[] = [
    { env: { WSIE_IP_HASH_KEY: IP_HASH_KEY } },
    { env: { YELP_API_KEY: YELP_KEY } },
    { attestMode: null },
  ];
  for (const options of cases) {
    const { response, json, calls } = await call(placeBody(), options);
    assertEquals(response.status, 503, JSON.stringify(options));
    assertEquals(json, { error: 'not_configured' });
    assertEquals(calls.rate.length, 0);
    assertEquals(calls.yelp.length, 0);
  }
});

for (const prefix of ['n:ip:', 'n:i:']) {
  Deno.test(`a full ${prefix} window stops a lookup before App Attest and before Yelp`, async () => {
    let lookups = 0;
    const { response, json, calls } = await call(placeBody(), {
      attestMode: 'enforce',
      rate: (c) => Promise.resolve(!c.key.startsWith(prefix)),
      getAttestKey: () => {
        lookups++;
        return Promise.resolve(null);
      },
    }, ASSERTION_HEADERS);
    assertEquals(response.status, 429);
    assertEquals(json, { error: 'rate_limited' });
    assertEquals(response.headers.get('retry-after'), MINUTE_LEFT);
    assertEquals(lookups, 0);
    assertEquals(calls.assertion.length, 0);
    assertEquals(calls.yelp.length, 0);
  });
}

Deno.test('an unattested lookup under enforce is refused after the request limits, before any Yelp spend', async () => {
  const { response, json, calls } = await call(placeBody(), { attestMode: 'enforce' });
  assertEquals(response.status, 401);
  assertEquals(json, { error: 'attest_failed' });
  assertEquals(calls.yelp.length, 0);
  assertEquals(calls.rate.map((c) => c.key.split(':')[1]), ['ip', 'i']);
});

Deno.test('an attested lookup is served, and the assertion signs the exact body bytes', async () => {
  const body = JSON.stringify(placeBody());
  const { response, calls, keys } = await call(
    body,
    { attestMode: 'enforce', attestKeys: [storedKey()], yelp: [() => Promise.resolve(yelpJson(detailsFixture))] },
    ASSERTION_HEADERS,
  );
  assertEquals(response.status, 200);
  assertEquals(calls.assertion.length, 1);
  assertEquals(calls.assertion[0].clientDataHash, await sha256(new TextEncoder().encode(body)));
  assertEquals(keys.get(VALID_KEY_ID)!.counter, 9);
  assertEquals(calls.yelp.length, 1);
});

for (const prefix of ['n:ipd:', 'n:id:']) {
  Deno.test(`a spent ${prefix} share stops a lookup with 429 until the UTC day ends, as search does`, async () => {
    const { result: { response, json, calls }, logs } = await captureLogs(() =>
      call(placeBody(), { rate: (c) => Promise.resolve(!c.key.startsWith(prefix)) })
    );
    assertEquals(response.status, 429);
    assertEquals(json, { error: 'rate_limited' });
    assertEquals(response.headers.get('retry-after'), DAY_LEFT);
    assertEquals(calls.yelp.length, 0);
    assertEquals(calls.rate.slice(REQUEST_CHARGES), []);
    assertStringIncludes(logs, '"detail":"yelp_caller_share"');
  });
}

Deno.test('a spent Yelp budget makes a lookup upstream before any Yelp call, with a reason the app pauses on', async () => {
  const { result: { response, json, calls }, logs } = await captureLogs(() =>
    call(placeBody(), { rate: (c) => Promise.resolve(c.key !== YELP_BUDGET_KEY) })
  );
  assertEquals(response.status, 502);
  assertEquals(json, { error: 'upstream', reason: 'yelp_rate_limited' });
  assertEquals(calls.yelp.length, 0);
  assertEquals(calls.rate.slice(REQUEST_CHARGES), []);
  assertStringIncludes(logs, '"upstream":"yelp_budget"');
});

Deno.test('any 404 from Yelp means the place is gone: a null place, logged as gone, the call still spent', async () => {
  for (const body of ['{"error":{"code":"BUSINESS_NOT_FOUND"}}', '', 'not json']) {
    const { result: { response, json, calls }, logs } = await lookupWith(() => new Response(body, { status: 404 }));
    assertEquals(response.status, 200, body);
    assertEquals(json, { source: 'yelp', place: null, attribution: ATTRIBUTION });
    assertEquals(logLine(logs).lookup, 'gone');
    assertEquals(budgetCalls(calls.rate).length, 1);
  }
});

Deno.test('a business closed for good is a null place, logged as gone', async () => {
  const { result: { json }, logs } = await lookupWith(() => yelpJson({ ...detailsFixture, is_closed: true }));
  assertEquals(json, { source: 'yelp', place: null, attribution: ATTRIBUTION });
  assertEquals(logLine(logs).lookup, 'gone');
});

Deno.test('a business the app could not show is a null place, logged apart from gone', async () => {
  const unshowable = [
    { url: undefined },
    { url: 'https://evil.example/biz/x' },
    { rating: undefined },
    { rating: '4.5' },
    { review_count: undefined },
    { review_count: null },
  ];
  for (const extra of unshowable) {
    const { result: { response, json }, logs } = await lookupWith(() => yelpJson({ ...detailsFixture, ...extra }));
    assertEquals(response.status, 200, JSON.stringify(extra));
    assertEquals(json, { source: 'yelp', place: null, attribution: ATTRIBUTION });
    assertEquals(logLine(logs).lookup, 'not_showable');
  }
});

Deno.test('an answer for another id is a null place, logged as id_changed', async () => {
  const moved = 'MovedBusinessId_0000001';
  const { result: { response, json }, logs } = await lookupWith(() => yelpJson({ ...detailsFixture, id: moved }));
  assertEquals(response.status, 200);
  assertEquals(json, { source: 'yelp', place: null, attribution: ATTRIBUTION });
  assertEquals(logLine(logs).lookup, 'id_changed');
  assertFalse(logs.includes(moved), logs);
});

// Each case: the stub, the log category, and the `reason` the answer carries
// (none when the failure may be about the business asked, a 403 included:
// only a 401 is surely the key). Yelp's own code
// in a body never reaches the answer: `json` is checked whole.
const LOOKUP_UPSTREAM: Record<string, [StubOptions, string, string | undefined]> = {
  'Yelp 500': [{ yelp: [() => Promise.resolve(new Response('oops', { status: 500 }))] }, 'yelp_5xx', undefined],
  'Yelp 503': [{ yelp: [() => Promise.resolve(new Response('', { status: 503 }))] }, 'yelp_5xx', undefined],
  'Yelp 429': [
    {
      yelp: [() => Promise.resolve(new Response('{"error":{"code":"ACCESS_LIMIT_REACHED"}}', { status: 429 }))],
    },
    'yelp_429',
    'yelp_rate_limited',
  ],
  'Yelp 403 with another code (a bad key or one business)': [
    {
      yelp: [() => Promise.resolve(new Response('{"error":{"code":"TOKEN_INVALID"}}', { status: 403 }))],
    },
    'yelp_4xx',
    undefined,
  ],
  'Yelp 403 with no parsable body': [
    { yelp: [() => Promise.resolve(new Response('Forbidden', { status: 403 }))] },
    'yelp_4xx',
    undefined,
  ],
  'Yelp 403 with no body': [
    { yelp: [() => Promise.resolve(new Response('', { status: 403 }))] },
    'yelp_4xx',
    undefined,
  ],
  'Yelp 403 whose code is not a string': [
    {
      yelp: [() => Promise.resolve(new Response('{"error":{"code":403}}', { status: 403 }))],
    },
    'yelp_4xx',
    undefined,
  ],
  'Yelp 401 (bad key)': [
    {
      yelp: [() => Promise.resolve(new Response('{"error":{"code":"TOKEN_INVALID"}}', { status: 401 }))],
    },
    'yelp_4xx',
    'yelp_key_refused',
  ],
  'another Yelp 4xx': [
    { yelp: [() => Promise.resolve(new Response('', { status: 422 }))] },
    'yelp_4xx',
    undefined,
  ],
  'a network failure': [
    { yelp: [() => Promise.reject(new TypeError('error sending request'))] },
    'network',
    'yelp_unreachable',
  ],
  'a timeout': [{ yelp: [hangUntilAborted], yelpTimeoutMs: 20 }, 'timeout', 'yelp_unreachable'],
  'malformed JSON': [
    { yelp: [() => Promise.resolve(new Response('{"id": ', { status: 200 }))] },
    'malformed',
    undefined,
  ],
  'an array body': [{ yelp: [() => Promise.resolve(yelpJson([business(PLACE_ID)]))] }, 'malformed', undefined],
  'a null body': [{ yelp: [() => Promise.resolve(yelpJson(null))] }, 'malformed', undefined],
  'a string body': [{ yelp: [() => Promise.resolve(yelpJson('pho'))] }, 'malformed', undefined],
};

Deno.test('a business Yelp will not give is a null place, logged as unavailable, the call still spent', async () => {
  const unavailable: Array<[string, () => Response]> = [
    ['a 400', () => new Response('{"error":{"code":"VALIDATION_ERROR"}}', { status: 400 })],
    ['a 410', () => new Response('', { status: 410 })],
    ['a 403 with BUSINESS_UNAVAILABLE', () => new Response(BUSINESS_UNAVAILABLE_403, { status: 403 })],
    ['a business with no name', () => yelpJson({ ...detailsFixture, name: '' })],
    ['a business with no id', () => yelpJson({ ...detailsFixture, id: undefined })],
    ['a business whose name is only White_Space', () => yelpJson({ ...detailsFixture, name: ' \u00a0\t\u3000' })],
    ['a search body, not a business', () => yelpOk(3)],
  ];
  for (const [name, response] of unavailable) {
    const { result: { response: answer, json, calls }, logs } = await lookupWith(response);
    assertEquals(answer.status, 200, name);
    assertEquals(json, { source: 'yelp', place: null, attribution: ATTRIBUTION }, name);
    assertEquals(logLine(logs).lookup, 'unavailable', name);
    assertEquals(budgetCalls(calls.rate).length, 1, name);
  }
});

Deno.test('a redirect is an answer about that one business: a null place, logged as moved with its status', async () => {
  for (const status of [301, 302, 303, 307, 308]) {
    const moved = 'MovedBusinessId_0000001';
    const { result: { response, json, calls }, logs } = await lookupWith(() =>
      new Response(`{"id":"${moved}"}`, {
        status,
        headers: { location: `https://api.yelp.com/v3/businesses/${moved}` },
      })
    );
    assertEquals(response.status, 200, `${status}`);
    assertEquals(json, { source: 'yelp', place: null, attribution: ATTRIBUTION }, `${status}`);
    assertEquals(logLine(logs).lookup, 'moved', `${status}`);
    assertEquals(logLine(logs).yelp_status, status);
    assertEquals(calls.yelp.length, 1, 'the redirect was followed');
    assertEquals(budgetCalls(calls.rate).length, 1);
    assertFalse(logs.includes(moved), logs);
  }
});

Deno.test('an opaque redirect (status 0, as some runtimes give under manual) is moved too, with no status logged', async () => {
  // `new Response` refuses status 0, so the runtime's answer is built by hand.
  const opaque = () => ({ ok: false, status: 0, type: 'opaqueredirect', body: null }) as unknown as Response;
  const { result: { response, json }, logs } = await lookupWith(opaque);
  assertEquals(response.status, 200);
  assertEquals(json.place, null);
  assertEquals(logLine(logs).lookup, 'moved');
  assertEquals(logLine(logs).yelp_status, undefined);
});

Deno.test('a per-business null logs the Yelp status that gave it', async () => {
  const cases: Array<[number, string]> = [[404, 'gone'], [400, 'unavailable'], [410, 'unavailable']];
  for (const [status, reason] of cases) {
    const { logs } = await lookupWith(() => new Response('', { status }));
    assertEquals(logLine(logs).lookup, reason);
    assertEquals(logLine(logs).yelp_status, status);
  }
});

Deno.test('a 403 with BUSINESS_UNAVAILABLE in a search is still upstream: only a lookup reads the code', async () => {
  const { result: { response }, logs } = await captureLogs(() =>
    call(searchBody(), { yelp: [() => Promise.resolve(new Response(BUSINESS_UNAVAILABLE_403, { status: 403 }))] })
  );
  assertEquals(response.status, 502);
  assertEquals(logLine(logs).upstream, 'yelp_4xx');
});

for (const [name, [options, category, reason]] of Object.entries(LOOKUP_UPSTREAM)) {
  Deno.test(`a lookup that meets ${name} is 502 upstream, ${reason ? `reason ${reason}` : 'with no reason'}`, async () => {
    const { result: { response, json, calls }, logs } = await captureLogs(() => call(placeBody(), options));
    assertEquals(response.status, 502);
    assertEquals(json, reason ? { error: 'upstream', reason } : { error: 'upstream' });
    assertEquals(calls.yelp.length, 1);
    assertEquals(logLine(logs).upstream, category);
  });
}

Deno.test('a lookup log line carries no business id, no Yelp content, no key and no install ID', async () => {
  const scenarios: Array<[string, () => Response]> = [
    ['found', () => yelpJson(detailsFixture)],
    ['gone', () => new Response(`{"error":"${PLACE_ID} not found"}`, { status: 404 })],
    ['closed', () => yelpJson({ ...detailsFixture, is_closed: true })],
    ['not showable', () => yelpJson({ ...detailsFixture, rating: undefined })],
    ['id changed', () => yelpJson({ ...detailsFixture, id: 'MovedBusinessId_0000001' })],
    ['400', () => new Response(`{"error":"${PLACE_ID} unavailable"}`, { status: 400 })],
    ['410', () => new Response(`{"error":"${PLACE_ID} removed"}`, { status: 410 })],
    ['403 unavailable', () => new Response(BUSINESS_UNAVAILABLE_403_ECHO, { status: 403 })],
    ['moved', () =>
      new Response(`{"id":"${PLACE_ID}"}`, {
        status: 301,
        headers: { location: `https://www.yelp.com/biz/${PLACE_ID}-pho-synthetic-one` },
      })],
    [
      '403 other',
      () => new Response(`{"error":{"code":"X","description":"${PLACE_ID} Pho Synthetic"}}`, { status: 403 }),
    ],
    ['upstream', () => new Response(`${PLACE_ID} Pho Synthetic One`, { status: 500 })],
    ['malformed', () => yelpJson({ ...detailsFixture, name: '' })],
  ];
  for (const [name, response] of scenarios) {
    const { logs } = await lookupWith(response);
    assert(logs.length > 0, name);
    for (const secret of [PLACE_ID, 'Pho Synthetic', 'yelp.com/biz', 'Example St', '37.784', YELP_KEY, INSTALL]) {
      assertFalse(logs.includes(secret), `${name}: log leaked ${secret}: ${logs}`);
    }
  }
  // Nor does a fetch error that names the URL, as Deno's do.
  const { logs } = await captureLogs(() =>
    call(placeBody(), {
      yelp: [() => Promise.reject(new TypeError(`error sending request for url (${businessUrl(PLACE_ID)})`))],
    })
  );
  assertFalse(logs.includes(PLACE_ID), logs);
});

Deno.test('the Yelp key appears in no lookup answer or log, whatever Yelp sends back', async () => {
  const echoes = [
    () => new Response(`{"error":"${YELP_KEY}"}`, { status: 400 }),
    () => new Response('', { status: 404, headers: { 'x-echo': YELP_KEY } }),
    () => yelpJson({ ...detailsFixture, photos: [YELP_KEY], phone: YELP_KEY }),
  ];
  for (const echo of echoes) {
    const { result: { text, response }, logs } = await lookupWith(echo);
    const headers = [...response.headers.entries()].map(([k, v]) => `${k}: ${v}`).join('\n');
    assertFalse(text.includes(YELP_KEY));
    assertFalse(headers.includes(YELP_KEY));
    assertFalse(logs.includes(YELP_KEY));
  }
});
