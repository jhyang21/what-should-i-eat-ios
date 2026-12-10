// Tests for wsie_event. Every dependency is injected, so nothing here opens a
// socket or needs a database.
//
// Run: deno test --allow-net --allow-env supabase/functions/

import { assert, assertEquals, assertFalse } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import {
  type Deps,
  EVENT_TYPES,
  type EventRow,
  handleRequest,
  INSTALL_PER_MINUTE,
  IP_PER_MINUTE,
  MAX_EVENTS,
} from './index.ts';
import { _resetIpHashKeyWarning } from '../_shared_wsie/guard.ts';

const INSTALL = 'wsie:11111111-2222-3333-4444-555555555555';
const FIXED_NOW = new Date('2026-12-10T14:03:22.000Z');
const TS = '2026-12-10T14:01:00Z';

interface StubOptions {
  env?: Record<string, string | undefined>;
  rate?: (key: string, window: string, limit: number) => Promise<boolean>;
  insert?: (rows: EventRow[]) => Promise<void>;
}

function makeDeps(options: StubOptions = {}) {
  const calls = { rate: [] as { key: string; window: string; limit: number }[], inserted: [] as EventRow[][] };
  const env = options.env ?? { WSIE_IP_HASH_KEY: 'test-ip-hash-secret' };
  const deps: Deps = {
    env: (key) => env[key],
    now: () => FIXED_NOW,
    consumeRate: (key, window, limit) => {
      calls.rate.push({ key, window, limit });
      return options.rate ? options.rate(key, window, limit) : Promise.resolve(true);
    },
    insertEvents: (rows) => {
      calls.inserted.push(rows);
      return options.insert ? options.insert(rows) : Promise.resolve();
    },
  };
  return { deps, calls };
}

function batch(events: unknown[], overrides: Record<string, unknown> = {}) {
  return { installId: INSTALL, appVersion: '1.0.0 (12)', events, ...overrides };
}

async function call(body: unknown, options: StubOptions = {}) {
  _resetIpHashKeyWarning();
  const harness = makeDeps(options);
  const request = new Request('http://localhost/wsie_event', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-forwarded-for': '203.0.113.7' },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
  const response = await handleRequest(request, harness.deps);
  return { ...harness, response, json: await response.json() };
}

// ---------------------------------------------------------------------------
// Accepting events
// ---------------------------------------------------------------------------

Deno.test('a valid batch is stored row for row and acknowledged', async () => {
  const { response, json, calls } = await call(
    batch([
      { type: 'session_started', ts: TS, mode: 'guided' },
      { type: 'dish_shown', ts: '2026-12-10T14:01:05.250Z', dishId: 'pho-bo', mode: 'guided', ms: 5250, questions: 4 },
      { type: 'places_shown', ts: TS, dishId: 'pho-bo', rung: 1, source: 'yelp' },
    ]),
  );
  assertEquals(response.status, 200);
  assertEquals(json, { ok: true, accepted: 3 });
  assertEquals(response.headers.get('cache-control'), 'no-store');
  assertEquals(calls.inserted.length, 1);
  assertEquals(calls.inserted[0][0], {
    install_id: INSTALL,
    app_version: '1.0.0 (12)',
    type: 'session_started',
    ts: TS,
    dish_id: null,
    mode: 'guided',
    ms: null,
    questions: null,
    rung: null,
    source: null,
  });
  assertEquals(calls.inserted[0][1].ms, 5250);
  assertEquals(calls.inserted[0][1].questions, 4);
  assertEquals(calls.inserted[0][2].rung, 1);
  assertEquals(calls.inserted[0][2].source, 'yelp');
});

Deno.test('every one of the thirteen event types is accepted', async () => {
  assertEquals(EVENT_TYPES.length, 13);
  const { response, json } = await call(batch(EVENT_TYPES.map((type) => ({ type, ts: TS }))));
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
    const { response, calls } = await call(batch([{ type: 'dish_shown', ts: TS, ...extra }]));
    assertEquals(response.status, 400, JSON.stringify(extra));
    assertEquals(calls.inserted.length, 0);
  }
  for (const extra of [{ location: 'x' }, { lat: 1 }, { deviceModel: 'iPhone' }]) {
    const { response } = await call(batch([{ type: 'dish_shown', ts: TS }], extra));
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
    { dishId: 'x'.repeat(65) },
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
  ];
  for (const fields of bad) {
    const { response, calls } = await call(batch([{ type: 'dish_shown', ts: TS, ...fields }]));
    assertEquals(response.status, 400, JSON.stringify(fields));
    assertEquals(calls.inserted.length, 0);
  }
});

Deno.test('the batch envelope is checked too', async () => {
  const bad: unknown[] = [
    batch([{ type: 'dish_shown', ts: TS }], { installId: 'x' }),
    batch([{ type: 'dish_shown', ts: TS }], { appVersion: 'v1' }),
    batch([{ type: 'dish_shown', ts: TS }], { appVersion: '1.0.0 beta' }),
    { installId: INSTALL, events: [{ type: 'dish_shown', ts: TS }] },
    { installId: INSTALL, appVersion: '1.0', events: 'dish_shown' },
    batch(['dish_shown']),
    batch([null]),
    'not json',
    [],
  ];
  for (const body of bad) {
    const { response } = await call(body);
    assertEquals(response.status, 400, JSON.stringify(body));
  }
});

Deno.test('GET is a bad request', async () => {
  const { deps } = makeDeps();
  const response = await handleRequest(new Request('http://localhost/'), deps);
  assertEquals(response.status, 400);
});

Deno.test('a body that declares more than 64 KB is refused before it is read', async () => {
  const { deps, calls } = makeDeps();
  const request = new Request('http://localhost/', {
    method: 'POST',
    headers: { 'Content-Length': String(65 * 1024) },
    body: JSON.stringify(batch([{ type: 'dish_shown', ts: TS }])),
  });
  assertEquals((await handleRequest(request, deps)).status, 400);
  assertEquals(calls.inserted.length, 0);
});

// ---------------------------------------------------------------------------
// Rate limits and failures
// ---------------------------------------------------------------------------

Deno.test('per-install and per-IP limits use the right keys, windows and ceilings', async () => {
  const { calls } = await call(batch([{ type: 'dish_shown', ts: TS }]));
  assertEquals(calls.rate[0], { key: `e:i:${INSTALL}`, window: '2026-12-10T14:03', limit: INSTALL_PER_MINUTE });
  assertEquals(calls.rate[1].limit, IP_PER_MINUTE);
  assert(/^e:ip:[0-9a-f]{64}$/.test(calls.rate[1].key));
  assertFalse(calls.rate[1].key.includes('203.0.113.7'));
});

for (const prefix of ['e:i:', 'e:ip:']) {
  Deno.test(`a full ${prefix} window is 429 and stores nothing`, async () => {
    const { response, json, calls } = await call(batch([{ type: 'dish_shown', ts: TS }]), {
      rate: (key) => Promise.resolve(!key.startsWith(prefix)),
    });
    assertEquals(response.status, 429);
    assertEquals(json, { error: 'rate_limited' });
    assertEquals(calls.inserted.length, 0);
  });
}

Deno.test('a bad batch spends no rate window', async () => {
  const { calls } = await call(batch([{ type: 'nope', ts: TS }]));
  assertEquals(calls.rate.length, 0);
});

Deno.test('a failed insert is 502 upstream', async () => {
  const { response, json } = await call(batch([{ type: 'dish_shown', ts: TS }]), {
    insert: () => Promise.reject(new Error('db down')),
  });
  assertEquals(response.status, 502);
  assertEquals(json, { error: 'upstream' });
});
