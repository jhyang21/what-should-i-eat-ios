// Tests for wsie_event. Every dependency is injected, so nothing here opens a
// socket or needs a database.
//
// Run: deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/

import { assert, assertEquals, assertFalse, assertStringIncludes } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import {
  CATALOGUE_DISH_IDS,
  type Deps,
  EVENT_TYPES,
  type EventRow,
  EVENTS_PER_DAY,
  GLOBAL_EVENTS_KEY,
  handleRequest,
  INSTALL_EVENTS_PER_DAY,
  INSTALL_PER_MINUTE,
  IP_EVENTS_PER_DAY,
  IP_PER_MINUTE,
  MAX_EVENTS,
  normalizeTs,
} from './index.ts';
import { hmacHex } from '../_shared_wsie/http.ts';
import { captureLogs, DAY_LEFT, FIXED_NOW, memoryRates, MINUTE_LEFT } from '../_shared_wsie/testing.ts';
import type { RateCharge } from '../_shared_wsie/guard.ts';

const INSTALL = 'abcdef12-3456-4789-8abc-def012345678';
const IP_HASH_KEY = 'test-ip-hash-secret';
const CLIENT_IP = '203.0.113.7';
const TS = '2026-12-10T14:01:00Z';
const TS_STORED = '2026-12-10T14:01:00.000Z';
const BATCH_ID = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';

const INSTALL_HASH = await hmacHex(IP_HASH_KEY, `install:${INSTALL}`);
const IP_HASH = await hmacHex(IP_HASH_KEY, `ip:${CLIENT_IP}`);

interface StubOptions {
  env?: Record<string, string | undefined>;
  rate?: (call: RateCharge) => Promise<boolean>;
  /** A limiter to share across requests, so counters persist between them. */
  rates?: ReturnType<typeof memoryRates>;
  insertEvents?: Deps['insertEvents'];
  dishIds?: ReadonlySet<string>;
}

function makeDeps(options: StubOptions = {}) {
  const rates = options.rates ?? memoryRates(options.rate);
  const calls = { rate: rates.charged, inserted: [] as EventRow[][] };
  // Stores rows the way the unique (batch_id, seq) index does: a row whose
  // pair is already stored is skipped; a null batch_id never conflicts.
  const stored = new Set<string>();
  const env = options.env ?? { WSIE_IP_HASH_KEY: IP_HASH_KEY };
  const deps: Deps = {
    env: (key) => env[key],
    now: () => FIXED_NOW,
    consumeRates: rates.consumeRates,
    insertEvents: options.insertEvents ?? ((rows) => {
      calls.inserted.push(rows);
      let added = 0;
      for (const row of rows) {
        if (row.batch_id === null) {
          added++;
          continue;
        }
        const key = `${row.batch_id}/${row.seq}`;
        if (stored.has(key)) continue;
        stored.add(key);
        added++;
      }
      return Promise.resolve(added);
    }),
    dishIds: options.dishIds,
  };
  return { deps, calls };
}

function batch(events: unknown[], overrides: Record<string, unknown> = {}) {
  return { installId: INSTALL, appVersion: '1.0.0 (12)', events, ...overrides };
}

function post(body: unknown, headers: Record<string, string> = {}): Request {
  return new Request('http://localhost/wsie_event', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-forwarded-for': CLIENT_IP, ...headers },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
}

async function call(body: unknown, options: StubOptions = {}, headers: Record<string, string> = {}) {
  const harness = makeDeps(options);
  const response = await handleRequest(post(body, headers), harness.deps);
  const text = await response.text();
  return { ...harness, response, json: text ? JSON.parse(text) : null };
}

/** The smallest valid event of each type. */
function minimal(type: string): Record<string, unknown> {
  return type === 'dish_shown' || type === 'dish_accepted' ? { type, ts: TS, mode: 'instant' } : { type, ts: TS };
}

// ---------------------------------------------------------------------------
// Accepting events
// ---------------------------------------------------------------------------

Deno.test('a valid batch is stored row for row, under the hashed install, and acknowledged', async () => {
  const { response, json, calls } = await call(
    batch([
      { type: 'session_started', ts: TS, mode: 'guided' },
      {
        type: 'dish_shown',
        ts: '2026-12-10T14:01:05.25Z',
        dishId: 'pho-bo',
        mode: 'guided',
        ms: 5250,
        questions: 4,
        first: true,
      },
      { type: 'places_shown', ts: TS, dishId: 'pho-bo', rung: 1, source: 'yelp' },
    ]),
  );
  assertEquals(response.status, 200);
  assertEquals(json, { ok: true, accepted: 3 });
  assertEquals(response.headers.get('cache-control'), 'no-store');
  assertEquals(calls.inserted.length, 1);
  assertEquals(calls.inserted[0][0], {
    install_id: INSTALL_HASH,
    app_version: '1.0.0 (12)',
    batch_id: null,
    seq: 0,
    type: 'session_started',
    ts: TS_STORED,
    dish_id: null,
    mode: 'guided',
    ms: null,
    questions: null,
    rung: null,
    source: null,
    is_first: null,
  });
  const shown = calls.inserted[0][1];
  assertEquals(shown.seq, 1);
  assertEquals(shown.ts, '2026-12-10T14:01:05.250Z');
  assertEquals([shown.ms, shown.questions, shown.is_first], [5250, 4, true]);
  assertEquals([calls.inserted[0][2].rung, calls.inserted[0][2].source], [1, 'yelp']);
});

Deno.test('no stored row or rate key holds the raw install ID or IP', async () => {
  const { calls } = await call(batch(EVENT_TYPES.map(minimal), { batchId: BATCH_ID }));
  for (const row of calls.inserted[0]) {
    assertEquals(row.install_id, INSTALL_HASH);
    assert(/^[0-9a-f]{64}$/.test(row.install_id));
    assertFalse(JSON.stringify(row).includes(INSTALL));
  }
  assertEquals(calls.rate.length, 5);
  for (const { key } of calls.rate) {
    assert(key === 'e:g' || /^e:(ip|ipd|i|id):[0-9a-f]{64}$/.test(key), key);
    assertFalse(key.includes(INSTALL) || key.includes(CLIENT_IP), key);
  }
});

Deno.test('every one of the thirteen event types is accepted', async () => {
  assertEquals(EVENT_TYPES.length, 13);
  const { response, json } = await call(batch(EVENT_TYPES.map(minimal)));
  assertEquals(response.status, 200);
  assertEquals(json.accepted, 13);
});

Deno.test('exactly fifty events is accepted; fifty-one and none are not', async () => {
  const event = { type: 'question_answered', ts: TS };
  assertEquals((await call(batch(Array(MAX_EVENTS).fill(event)))).response.status, 200);
  for (const events of [Array(MAX_EVENTS + 1).fill(event), []]) {
    const { response, calls } = await call(batch(events));
    assertEquals(response.status, 400);
    assertEquals(calls.inserted.length, 0);
  }
});

// ---------------------------------------------------------------------------
// Idempotency
// ---------------------------------------------------------------------------

Deno.test('a batch sent again with the same batchId stores nothing twice and accepts 0', async () => {
  const { deps, calls } = makeDeps();
  const body = batch([{ type: 'session_started', ts: TS }, minimal('dish_shown')], { batchId: BATCH_ID });
  const first = await handleRequest(post(body), deps);
  assertEquals(await first.json(), { ok: true, accepted: 2 });
  const again = await handleRequest(post(body), deps);
  assertEquals(again.status, 200);
  assertEquals(await again.json(), { ok: true, accepted: 0 });
  assertEquals(calls.inserted[0].map((r) => [r.batch_id, r.seq]), [[BATCH_ID, 0], [BATCH_ID, 1]]);
});

Deno.test('batchId must be a lowercase UUID', async () => {
  for (const batchId of ['x', BATCH_ID.toUpperCase(), 7, null, '']) {
    const { response } = await call(batch([{ type: 'session_started', ts: TS }], { batchId }));
    assertEquals(response.status, 400, String(batchId));
  }
});

// ---------------------------------------------------------------------------
// Strict validation
// ---------------------------------------------------------------------------

Deno.test('an unknown event type is refused and nothing is stored', async () => {
  for (const type of ['app_opened', 'SESSION_STARTED', '', 3, null]) {
    const { response, json, calls } = await call(batch([{ type: 'session_started', ts: TS }, { type, ts: TS }]));
    assertEquals(response.status, 400, String(type));
    assertEquals(json, { error: 'bad_request' });
    assertEquals(calls.inserted.length, 0);
  }
});

Deno.test('there is no field that can carry a location or free text', async () => {
  const smuggled = [
    { lat: 37.7 },
    { lng: -122.4 },
    { location: 'San Francisco' },
    { note: 'anything at all' },
    { query: 'pho near me' },
    { term: 'pho' },
    { extra: null },
  ];
  for (const extra of smuggled) {
    const { response, calls } = await call(batch([{ ...minimal('dish_shown'), ...extra }]));
    assertEquals(response.status, 400, JSON.stringify(extra));
    assertEquals(calls.inserted.length, 0);
  }
  for (const extra of [{ location: 'x' }, { lat: 1 }, { deviceModel: 'iPhone' }]) {
    const { response } = await call(batch([minimal('dish_shown')], extra));
    assertEquals(response.status, 400, JSON.stringify(extra));
  }
});

Deno.test('every event field is checked for type and range', async () => {
  const bad: Record<string, unknown>[] = [
    { ts: '2026-12-10 14:01:00' },
    { ts: '2026-12-10T14:01:00+01:00' },
    { ts: 1765375260 },
    { ts: '2026-11-09T14:01:00Z' }, // over 30 days old
    { ts: '2026-12-10T14:09:00Z' }, // over five minutes ahead
    { dishId: 'Pho Bo' },
    { dishId: 'pho bo with extra words' },
    { dishId: 'x'.repeat(49) },
    { dishId: 42 },
    { mode: 'quick' },
    { ms: -1 },
    { ms: 1.5 },
    { ms: 86_400_001 },
    { ms: '100' },
    { questions: 51 },
    { rung: 4 },
    { rung: -1 },
    { source: 'google' },
    { first: 'true' },
    { first: 1 },
  ];
  for (const fields of bad) {
    const { response, calls } = await call(batch([{ ...minimal('dish_shown'), ...fields }]));
    assertEquals(response.status, 400, JSON.stringify(fields));
    assertEquals(calls.inserted.length, 0);
  }
  const longest = await call(batch([{ ...minimal('dish_shown'), dishId: 'x'.repeat(48) }]));
  assertEquals(longest.response.status, 200);
});

Deno.test('impossible calendar dates and times are refused, not rolled over', async () => {
  for (
    const ts of [
      '2026-11-31T12:00:00Z',
      '2026-02-29T12:00:00Z',
      '2026-12-10T24:00:00Z',
      '2026-12-10T13:60:00Z',
      '2026-12-10T13:59:60Z',
      '2026-13-01T00:00:00Z',
      '2026-12-00T00:00:00Z',
    ]
  ) {
    assertEquals(normalizeTs(ts), null, ts);
    const { response, calls } = await call(batch([{ type: 'session_started', ts }]));
    assertEquals(response.status, 400, ts);
    assertEquals(calls.inserted.length, 0);
  }
  assertEquals(normalizeTs('2026-12-10T14:01:00.5Z'), '2026-12-10T14:01:00.500Z');
});

Deno.test('a number that parses to Infinity is refused', async () => {
  const body = JSON.stringify(batch([{ type: 'session_started', ts: TS, ms: 1 }])).replace('"ms":1', '"ms":1e999');
  assertStringIncludes(body, '1e999');
  const { response, calls } = await call(body);
  assertEquals(response.status, 400);
  assertEquals(calls.inserted.length, 0);
});

Deno.test('dish_shown and dish_accepted must say which mode they came from', async () => {
  for (const type of ['dish_shown', 'dish_accepted']) {
    const { response } = await call(batch([{ type, ts: TS }]));
    assertEquals(response.status, 400, type);
  }
  const { response } = await call(batch([{ type: 'dish_rejected', ts: TS }]));
  assertEquals(response.status, 200);
});

Deno.test('first is allowed on dish_shown only', async () => {
  for (const type of ['dish_accepted', 'session_started', 'places_shown']) {
    const { response } = await call(batch([{ ...minimal(type), first: true }]));
    assertEquals(response.status, 400, type);
  }
  const { response, calls } = await call(batch([{ ...minimal('dish_shown'), first: false }]));
  assertEquals(response.status, 200);
  assertEquals(calls.inserted[0][0].is_first, false);
});

Deno.test('the shipped dish list is empty, so any ID of the right shape passes', () => {
  assertEquals(CATALOGUE_DISH_IDS.size, 0);
});

Deno.test('once the dish list has entries, an ID outside it is refused', async () => {
  const dishIds = new Set(['pho-bo', 'banh-mi']);
  const known = await call(batch([{ ...minimal('dish_shown'), dishId: 'pho-bo' }]), { dishIds });
  assertEquals(known.response.status, 200);
  const unknown = await call(batch([{ ...minimal('dish_shown'), dishId: 'secret-message' }]), { dishIds });
  assertEquals(unknown.response.status, 400);
  assertEquals(unknown.calls.inserted.length, 0);
});

Deno.test('the batch envelope is checked too', async () => {
  const event = { type: 'session_started', ts: TS };
  const bad: unknown[] = [
    batch([event], { installId: 'x' }),
    batch([event], { installId: INSTALL.toUpperCase() }),
    batch([event], { installId: `wsie:${INSTALL}` }),
    batch([event], { appVersion: 'v1' }),
    batch([event], { appVersion: '1.0.0 beta' }),
    { installId: INSTALL, events: [event] },
    { installId: INSTALL, appVersion: '1.0', events: 'session_started' },
    batch(['session_started']),
    batch([null]),
    'not json',
    [],
  ];
  for (const body of bad) {
    const { response, calls } = await call(body);
    assertEquals(response.status, 400, JSON.stringify(body));
    assertEquals(calls.rate.length, 0);
  }
});

Deno.test('GET is a bad request', async () => {
  const { deps } = makeDeps();
  const response = await handleRequest(new Request('http://localhost/'), deps);
  assertEquals(response.status, 400);
});

Deno.test('a body that declares more than 64 KB is refused before it is read', async () => {
  const { deps, calls } = makeDeps();
  let pulls = 0;
  const stream = new ReadableStream<Uint8Array>({
    pull(controller) {
      pulls++;
      controller.enqueue(new Uint8Array(16 * 1024).fill(0x20));
    },
  });
  const request = new Request('http://localhost/', {
    method: 'POST',
    headers: { 'Content-Length': String(65 * 1024), 'x-forwarded-for': CLIENT_IP },
    body: stream,
  });
  const response = await handleRequest(request, deps);
  assertEquals(response.status, 400);
  assert(pulls <= 1, `pulled ${pulls} chunks`);
  assertEquals(calls.inserted.length, 0);
});

// ---------------------------------------------------------------------------
// Rate limits
// ---------------------------------------------------------------------------

Deno.test('IP limits, install limits and the global cap are charged together; day caps count events', async () => {
  const events = Array(7).fill({ type: 'question_answered', ts: TS });
  const { calls } = await call(batch(events));
  assertEquals(calls.rate, [
    { key: `e:ip:${IP_HASH}`, window: '2026-12-10T14:03', limit: IP_PER_MINUTE, cost: 1 },
    { key: `e:ipd:${IP_HASH}`, window: '2026-12-10', limit: IP_EVENTS_PER_DAY, cost: 7 },
    { key: `e:i:${INSTALL_HASH}`, window: '2026-12-10T14:03', limit: INSTALL_PER_MINUTE, cost: 1 },
    { key: `e:id:${INSTALL_HASH}`, window: '2026-12-10', limit: INSTALL_EVENTS_PER_DAY, cost: 7 },
    { key: GLOBAL_EVENTS_KEY, window: '2026-12-10', limit: EVENTS_PER_DAY, cost: 7 },
  ]);
  assertEquals([EVENTS_PER_DAY, IP_EVENTS_PER_DAY, INSTALL_EVENTS_PER_DAY], [50_000, 5_000, 2_000]);
});

/** Each rate bucket and the `Retry-After` it answers when full. */
const FULL_WINDOWS = [
  ['e:ip:', MINUTE_LEFT],
  ['e:ipd:', DAY_LEFT],
  ['e:i:', MINUTE_LEFT],
  ['e:id:', DAY_LEFT],
  [GLOBAL_EVENTS_KEY, DAY_LEFT],
] as const;

for (const [prefix, retryAfter] of FULL_WINDOWS) {
  Deno.test(`a full ${prefix} window is 429 until it ends and stores nothing`, async () => {
    const { response, json, calls } = await call(batch([{ type: 'session_started', ts: TS }]), {
      rate: (c) => Promise.resolve(!c.key.startsWith(prefix)),
    });
    assertEquals(response.status, 429);
    assertEquals(json, { error: 'rate_limited' });
    assertEquals(response.headers.get('retry-after'), retryAfter);
    assertEquals(calls.inserted.length, 0);
    assertEquals(calls.rate, [], 'a refusal charges no limit');
  });
}

/** Install IDs a caller might rotate through, one per request. */
const rotatingInstalls = (n: number) =>
  Array.from({ length: n }, (_, i) => `abcdef12-3456-4789-8abc-${String(i).padStart(12, '0')}`);

Deno.test('against a full IP day cap, batches from ever-new install IDs leave the stored rows unchanged', async () => {
  const rates = memoryRates();
  rates.fill(`e:ipd:${IP_HASH}`, '2026-12-10', IP_EVENTS_PER_DAY);
  for (const installId of rotatingInstalls(5)) {
    const { response } = await call(batch([{ type: 'session_started', ts: TS }], { installId }), { rates });
    assertEquals(response.status, 429, installId);
  }
  assertEquals(rates.charged, []);
});

Deno.test('a 50-event batch the global cap cannot hold charges nothing, though every other limit has room', async () => {
  const rates = memoryRates();
  rates.fill(GLOBAL_EVENTS_KEY, '2026-12-10', EVENTS_PER_DAY - MAX_EVENTS + 1);
  const events = Array(MAX_EVENTS).fill({ type: 'question_answered', ts: TS });
  const { response, calls } = await call(batch(events), { rates });
  assertEquals(MAX_EVENTS, 50);
  assertEquals(response.status, 429);
  assertEquals(response.headers.get('retry-after'), DAY_LEFT);
  assertEquals(calls.rate, []);
  assertEquals(calls.inserted.length, 0);
});

Deno.test('a broken rate limiter fails closed with upstream and stores nothing', async () => {
  const { response, json, calls } = await call(batch([{ type: 'session_started', ts: TS }]), {
    rate: () => Promise.reject(new Error('db down')),
  });
  assertEquals(response.status, 502);
  assertEquals(json, { error: 'upstream' });
  assertEquals(calls.inserted.length, 0);
});

Deno.test('without the hash secret the function is not_configured and stores nothing', async () => {
  const { response, json, calls } = await call(batch([{ type: 'session_started', ts: TS }]), { env: {} });
  assertEquals(response.status, 503);
  assertEquals(json, { error: 'not_configured' });
  assertEquals(calls.rate.length, 0);
  assertEquals(calls.inserted.length, 0);
});

Deno.test('a request with no client IP is a bad request', async () => {
  const { deps, calls } = makeDeps();
  const request = new Request('http://localhost/', {
    method: 'POST',
    body: JSON.stringify(batch([{ type: 'session_started', ts: TS }])),
  });
  const response = await handleRequest(request, deps);
  assertEquals(response.status, 400);
  assertEquals(calls.rate.length, 0);
  assertEquals(calls.inserted.length, 0);
});

Deno.test('a failed insert is 502 upstream', async () => {
  const { response, json } = await call(batch([{ type: 'session_started', ts: TS }]), {
    insertEvents: () => Promise.reject(new Error('insert failed')),
  });
  assertEquals(response.status, 502);
  assertEquals(json, { error: 'upstream' });
});

// ---------------------------------------------------------------------------
// Logs
// ---------------------------------------------------------------------------

Deno.test('log lines carry no raw install ID, IP, dish ID or database message', async () => {
  const body = batch([{ ...minimal('dish_shown'), dishId: 'pho-bo' }]);
  const scenarios: StubOptions[] = [
    {},
    { rate: () => Promise.reject(new Error(`db down for ${INSTALL} at ${CLIENT_IP}`)) },
    { rate: () => Promise.resolve(false) },
    { insertEvents: () => Promise.reject(new Error(`duplicate key for ${INSTALL} pho-bo`)) },
  ];
  for (const options of scenarios) {
    const { logs } = await captureLogs(() => call(body, options));
    assert(logs.length > 0);
    for (const secret of [INSTALL, CLIENT_IP, 'pho-bo', 'db down', 'duplicate key']) {
      assertFalse(logs.includes(secret), `log leaked ${secret}: ${logs}`);
    }
  }
  const { logs } = await captureLogs(() => call(body));
  assertStringIncludes(logs, `"user":"${INSTALL_HASH.slice(0, 12)}"`);
  assertStringIncludes(logs, '"accepted":1');
});
