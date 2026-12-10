// Tests for wsie_nearby. Every dependency is injected, so nothing here opens a
// socket or needs a database.
//
// Run: deno test --allow-net --allow-env supabase/functions/

import { assert, assertEquals, assertFalse, assertStringIncludes } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { ATTRIBUTION, type Deps, handleRequest, INSTALL_PER_DAY, INSTALL_PER_MINUTE, IP_PER_MINUTE } from './index.ts';
import { _resetIpHashKeyWarning, type AttestKeyRow } from '../_shared_wsie/guard.ts';
import { APP_IDS, sha256 } from '../_shared_wsie/attest.ts';
import yelpFixture from './fixtures/yelp_search_pho.json' with { type: 'json' };

const INSTALL = 'wsie:11111111-2222-3333-4444-555555555555';
const OTHER_INSTALL = 'wsie:99999999-8888-7777-6666-555555555555';
const YELP_KEY = 'yelp-SECRET-key-do-not-leak-0123456789';
const IP_HASH_KEY = 'test-ip-hash-secret';
const FIXED_NOW = new Date('2026-12-10T14:03:22.000Z');
const LAT = 37.78373;
const LNG = -122.41721;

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
  rate?: (key: string, window: string, limit: number) => Promise<boolean>;
  attestKeys?: AttestKeyRow[];
  verifyAttestation?: Deps['verifyAttestation'];
  verifyAssertion?: Deps['verifyAssertion'];
  getAttestKey?: Deps['getAttestKey'];
  putAttestKey?: Deps['putAttestKey'];
  touchAttestKey?: Deps['touchAttestKey'];
  yelpTimeoutMs?: number;
}

function makeDeps(options: StubOptions = {}) {
  const calls = {
    yelp: [] as { url: URL; init?: RequestInit }[],
    rate: [] as { key: string; window: string; limit: number }[],
    assertion: [] as Parameters<Deps['verifyAssertion']>[0][],
    touched: [] as { keyId: string; counter: number }[],
  };
  const keys = new Map<string, AttestKeyRow>();
  for (const row of options.attestKeys ?? []) keys.set(row.key_id, { ...row });
  const env: Record<string, string | undefined> = options.env ??
    { YELP_API_KEY: YELP_KEY, WSIE_IP_HASH_KEY: IP_HASH_KEY };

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
    consumeRate: (key, window, limit) => {
      calls.rate.push({ key, window, limit });
      return options.rate ? options.rate(key, window, limit) : Promise.resolve(true);
    },
    verifyAttestation: options.verifyAttestation ??
      (() => Promise.resolve({ publicKeyJwk: STUB_JWK, rpId: APP_IDS[0] })),
    verifyAssertion: (input) => {
      calls.assertion.push(input);
      return options.verifyAssertion ? options.verifyAssertion(input) : Promise.resolve({ counter: 9 });
    },
    getAttestKey: options.getAttestKey ?? ((keyId) => Promise.resolve(keys.get(keyId) ?? null)),
    putAttestKey: options.putAttestKey ?? ((row) => {
      keys.set(row.key_id, { ...row });
      return Promise.resolve();
    }),
    touchAttestKey: options.touchAttestKey ?? ((keyId, counter) => {
      calls.touched.push({ keyId, counter });
      return Promise.resolve();
    }),
    yelpTimeoutMs: options.yelpTimeoutMs,
  };
  return { deps, calls, keys };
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
    headers: { 'Content-Type': 'application/json', 'x-forwarded-for': '203.0.113.7, 10.0.0.1', ...headers },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
}

async function call(body: unknown, options: StubOptions = {}, headers: Record<string, string> = {}) {
  _resetIpHashKeyWarning();
  const harness = makeDeps(options);
  const response = await handleRequest(post(body, headers), harness.deps);
  const text = await response.text();
  return { ...harness, response, text, json: text ? JSON.parse(text) : null };
}

/** Runs `body` with console.log and console.error captured. */
async function captureLogs<T>(body: () => Promise<T>): Promise<{ result: T; logs: string }> {
  const lines: string[] = [];
  const { log, error } = console;
  console.log = (...args: unknown[]) => lines.push(args.map(String).join(' '));
  console.error = (...args: unknown[]) => lines.push(args.map(String).join(' '));
  try {
    const result = await body();
    return { result, logs: lines.join('\n') };
  } finally {
    console.log = log;
    console.error = error;
  }
}

function storedKey(overrides: Partial<AttestKeyRow> = {}): AttestKeyRow {
  return {
    key_id: VALID_KEY_ID,
    install_id: INSTALL,
    rp_id: APP_IDS[0],
    public_key: JSON.stringify(STUB_JWK),
    counter: 3,
    ...overrides,
  };
}

// ---------------------------------------------------------------------------
// Method and body
// ---------------------------------------------------------------------------

Deno.test('OPTIONS is answered bare, with no CORS grant', async () => {
  const { deps } = makeDeps();
  const response = await handleRequest(new Request('http://localhost/', { method: 'OPTIONS' }), deps);
  assertEquals(response.status, 204);
  assertEquals(response.headers.get('access-control-allow-origin'), null);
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

Deno.test('a body that declares more than 24 KB is refused before it is read', async () => {
  const { deps, calls } = makeDeps();
  const request = new Request('http://localhost/', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'Content-Length': String(25 * 1024) },
    body: JSON.stringify(searchBody()),
  });
  const response = await handleRequest(request, deps);
  assertEquals(response.status, 400);
  assertEquals(calls.yelp.length, 0);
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
    { installId: 'has spaces in it ok?' },
    { installId: 42 },
    { lat: 90.5 },
    { lat: '37.7' },
    { lng: -181 },
    { lng: Number.NaN },
    { terms: [] },
    { terms: 'pho' },
    { terms: ['a', 'b', 'c', 'd', 'e'] },
    { terms: ['pho', 7] },
    { terms: [''] },
    { terms: ['   '] },
    { terms: ['<script>'] },
    { terms: ['x'.repeat(61)] },
    { qualifier: 'organic' },
    { qualifier: 'Halal' },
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

Deno.test('accented terms and every documented option are accepted', async () => {
  const { response, calls } = await call(
    searchBody({
      terms: ['crème brûlée', 'mac & cheese', 'phở'],
      qualifier: 'halal',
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
      qualifier: 'halal',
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
  assertEquals(url.searchParams.get('latitude'), String(LAT));
  assertEquals(url.searchParams.get('longitude'), String(LNG));
  assertEquals(url.searchParams.get('categories'), 'restaurants,food');
  assertEquals(url.searchParams.get('radius'), '1609');
  assertEquals(url.searchParams.get('price'), '1,2');
  assertEquals(url.searchParams.get('open_now'), 'true');
  assertEquals(url.searchParams.get('sort_by'), 'rating');
  assertEquals(url.searchParams.get('limit'), '7');
  assertEquals(new Headers(init?.headers).get('authorization'), `Bearer ${YELP_KEY}`);
  assert(init?.signal instanceof AbortSignal);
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

Deno.test('the qualifier goes on every rung but not into matchedTerm', async () => {
  const { json, calls } = await call(searchBody({ qualifier: 'kosher' }), {
    yelp: [() => Promise.resolve(yelpOk(0)), () => Promise.resolve(yelpOk(3))],
  });
  assertEquals(calls.yelp.map((c) => c.url.searchParams.get('term')), ['kosher pho', 'kosher vietnamese noodle soup']);
  assertEquals(json.matchedTerm, 'vietnamese noodle soup');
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

Deno.test('a business URL that is not an https Yelp page becomes null', async () => {
  const urls = [
    'http://www.yelp.com/biz/x',
    'https://evil.example/biz/x',
    'https://yelp.com.evil.example/x',
    'not a url',
    42,
  ];
  const businesses = urls.map((url, i) => business(`u${i}`, { url }));
  const { json } = await call(searchBody(), {
    yelp: [() => Promise.resolve(new Response(JSON.stringify({ businesses }), { status: 200 }))],
  });
  assertEquals(json.places.length, urls.length);
  for (const place of json.places) assertEquals(place.url, null);
});

Deno.test('a business with no id or no name is skipped, not passed through', async () => {
  const businesses = [{ name: 'No id' }, { id: 'noname' }, 'junk', null, business('ok')];
  const { json } = await call(searchBody({ terms: ['pho'] }), {
    yelp: [() => Promise.resolve(new Response(JSON.stringify({ businesses }), { status: 200 }))],
  });
  assertEquals(json.places.map((p: { id: string }) => p.id), ['ok']);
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
  'second rung fails': {
    yelp: [() => Promise.resolve(yelpOk(1)), () => Promise.resolve(new Response('', { status: 502 }))],
  },
};

for (const [name, options] of Object.entries(UPSTREAM_CASES)) {
  Deno.test(`${name} becomes 502 upstream`, async () => {
    const { response, json } = await call(searchBody(), options);
    assertEquals(response.status, 502);
    assertEquals(json, { error: 'upstream' });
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

Deno.test('the Yelp key appears in no response body and no log line, on any path', async () => {
  const scenarios: Array<[string, unknown, StubOptions, Record<string, string>?]> = [
    ['success', searchBody(), {}],
    ['empty', searchBody(), { yelp: [() => Promise.resolve(yelpOk(0))] }],
    ['bad request', searchBody({ lat: 200 }), {}],
    ['rate limited', searchBody(), { rate: () => Promise.resolve(false) }],
    ['attest failed', searchBody(), { attestMode: 'enforce' }],
    ['not configured', searchBody(), { env: {} }],
    [
      'register',
      { op: 'attest', installId: INSTALL, keyId: VALID_KEY_ID, attestation: 'x', timestamp: 1_765_375_402 },
      {},
    ],
    ...Object.entries(UPSTREAM_CASES).map((
      [name, options],
    ): [string, unknown, StubOptions] => [name, searchBody(), options]),
    [
      'Yelp echoes the key',
      searchBody(),
      { yelp: [() => Promise.resolve(new Response(`{"error":"${YELP_KEY}"}`, { status: 400 }))] },
    ],
  ];
  for (const [name, body, options, headers] of scenarios) {
    const { result, logs } = await captureLogs(() => call(body, options, headers));
    assertFalse(result.text.includes(YELP_KEY), `${name}: key in body`);
    assertFalse(result.text.includes('Bearer'), `${name}: auth header in body`);
    assertFalse(logs.includes(YELP_KEY), `${name}: key in logs`);
  }
});

Deno.test('log lines carry no coordinates, no search terms and no raw install ID', async () => {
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
  ];
  for (const options of scenarios) {
    const { logs } = await captureLogs(() => call(searchBody({ terms: ['pho', 'vietnamese'] }), options));
    assert(logs.length > 0);
    for (const secret of [String(LAT), String(LNG), '37.78', 'pho', 'vietnamese', INSTALL, '203.0.113.7']) {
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

// ---------------------------------------------------------------------------
// Rate limits
// ---------------------------------------------------------------------------

Deno.test('per-install and per-IP limits use the right keys, windows and ceilings', async () => {
  const { calls } = await call(searchBody());
  assertEquals(calls.rate.length, 3);
  assertEquals(calls.rate[0], { key: `n:i:${INSTALL}`, window: '2026-12-10T14:03', limit: INSTALL_PER_MINUTE });
  assertEquals(calls.rate[1], { key: `n:id:${INSTALL}`, window: '2026-12-10', limit: INSTALL_PER_DAY });
  assertEquals(calls.rate[2].window, '2026-12-10T14:03');
  assertEquals(calls.rate[2].limit, IP_PER_MINUTE);
  assert(/^n:ip:[0-9a-f]{64}$/.test(calls.rate[2].key), 'the IP bucket is an HMAC, not the address');
  assertFalse(calls.rate[2].key.includes('203.0.113.7'));
});

Deno.test('the IP bucket is the first forwarded hop, stable for one address and different for another', async () => {
  const a = await call(searchBody(), {}, { 'x-forwarded-for': '198.51.100.1' });
  const b = await call(searchBody(), {}, { 'x-forwarded-for': '198.51.100.1, 10.0.0.9' });
  const c = await call(searchBody(), {}, { 'x-forwarded-for': '198.51.100.2' });
  assertEquals(a.calls.rate[2].key, b.calls.rate[2].key);
  assert(a.calls.rate[2].key !== c.calls.rate[2].key);
});

for (const [name, prefix] of [['install minute', 'n:i:'], ['install day', 'n:id:'], ['IP minute', 'n:ip:']]) {
  Deno.test(`a full ${name} window is 429 rate_limited and never reaches Yelp`, async () => {
    const { response, json, calls } = await call(searchBody(), {
      rate: (key) => Promise.resolve(!key.startsWith(prefix)),
    });
    assertEquals(response.status, 429);
    assertEquals(json, { error: 'rate_limited' });
    assertEquals(response.headers.get('retry-after'), '60');
    assertEquals(calls.yelp.length, 0);
  });
}

Deno.test('without the IP hash secret the IP limit is skipped, not collapsed into one bucket', async () => {
  const { response, calls } = await call(searchBody(), { env: { YELP_API_KEY: YELP_KEY } });
  assertEquals(response.status, 200);
  assertEquals(calls.rate.map((r) => r.key.split(':').slice(0, 2).join(':')), ['n:i', 'n:id']);
});

Deno.test('a broken rate limiter does not block the request', async () => {
  const { response } = await call(searchBody(), { rate: () => Promise.reject(new Error('db down')) });
  assertEquals(response.status, 200);
});

// ---------------------------------------------------------------------------
// App Attest: assertions on a search
// ---------------------------------------------------------------------------

const ASSERTION_HEADERS = { 'x-wsie-key-id': VALID_KEY_ID, 'x-wsie-assertion': 'c3R1Yi1hc3NlcnRpb24=' };

Deno.test('an unset mode is grace: an unattested search is served and logged', async () => {
  const { result, logs } = await captureLogs(() => call(searchBody(), { attestMode: null }));
  assertEquals(result.response.status, 200);
  assertStringIncludes(logs, '"event":"unattested"');
});

Deno.test('enforce refuses an unattested search before any rate window or Yelp call', async () => {
  const { response, json, calls } = await call(searchBody(), { attestMode: 'enforce' });
  assertEquals(response.status, 401);
  assertEquals(json, { error: 'attest_failed' });
  assertEquals(calls.rate.length, 0);
  assertEquals(calls.yelp.length, 0);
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
  const { response, calls } = await call(body, { attestMode: 'enforce', attestKeys: [storedKey()] }, ASSERTION_HEADERS);
  assertEquals(response.status, 200);
  assertEquals(calls.assertion.length, 1);
  assertEquals(calls.assertion[0].clientDataHash, await sha256(new TextEncoder().encode(body)));
  assertEquals(calls.assertion[0].previousCounter, 3);
  assertEquals(calls.assertion[0].rpId, APP_IDS[0]);
  assertEquals(calls.touched, [{ keyId: VALID_KEY_ID, counter: 9 }]);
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
    { attestMode: 'enforce', attestKeys: [storedKey({ install_id: OTHER_INSTALL })] },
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

Deno.test('an assertion the verifier rejects spends nothing', async () => {
  const { response, calls } = await call(
    searchBody(),
    {
      attestMode: 'enforce',
      attestKeys: [storedKey()],
      verifyAssertion: () => Promise.reject(new Error('counter_replayed')),
    },
    ASSERTION_HEADERS,
  );
  assertEquals(response.status, 401);
  assertEquals(calls.rate.length, 0);
  assertEquals(calls.touched.length, 0);
});

Deno.test('a key store that will not answer is an outage, not a forgery', async () => {
  const { response, json } = await call(
    searchBody(),
    { attestMode: 'enforce', getAttestKey: () => Promise.reject(new Error('db down')) },
    ASSERTION_HEADERS,
  );
  assertEquals(response.status, 502);
  assertEquals(json, { error: 'upstream' });
});

Deno.test('a lost counter write does not refuse a request that proved itself', async () => {
  const { response } = await call(
    searchBody(),
    { attestMode: 'enforce', attestKeys: [storedKey()], touchAttestKey: () => Promise.reject(new Error('db down')) },
    ASSERTION_HEADERS,
  );
  assertEquals(response.status, 200);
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

Deno.test('a valid registration stores the key against the install and answers 204', async () => {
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
  assertEquals(row.install_id, INSTALL);
  assertEquals(row.counter, 0);
  assertEquals(JSON.parse(row.public_key), STUB_JWK);
  assertEquals(calls.yelp.length, 0);
  assertEquals(calls.rate.map((r) => [r.key.split(':').slice(0, 2).join(':'), r.window, r.limit]), [
    ['attest:i', '2026-12-10T14', 5],
    ['attest:ip', '2026-12-10T14', 5],
  ]);
});

Deno.test('a registration with any unknown or malformed field is a bad request', async () => {
  for (
    const overrides of [
      { extra: 1 },
      { op: 'search' },
      { installId: 'x' },
      { keyId: 'short' },
      { attestation: '' },
      { attestation: 'a'.repeat(16_001) },
      { timestamp: '1765375402' },
      { timestamp: 1.5 },
    ]
  ) {
    const { response } = await call(registration(overrides));
    assertEquals(response.status, 400, JSON.stringify(overrides));
  }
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
    verifyAttestation: () => Promise.reject(new Error('bad_aaguid')),
  });
  assertEquals(response.status, 401);
  assertEquals(keys.size, 0);
});

Deno.test('a key store that will not write is an outage, not a bad key', async () => {
  const { response } = await call(registration(), { putAttestKey: () => Promise.reject(new Error('db down')) });
  assertEquals(response.status, 502);
});

Deno.test('registration is limited per install and per IP', async () => {
  for (const prefix of ['attest:i:', 'attest:ip:']) {
    const { response, keys } = await call(registration(), { rate: (key) => Promise.resolve(!key.startsWith(prefix)) });
    assertEquals(response.status, 429, prefix);
    assertEquals(keys.size, 0);
  }
});
