// Tests for the shared guard: the address bucket, the header probe and the
// all-or-nothing rate charge. The handler tests prove each function wires these in.
//
// Run: deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/

import { assertEquals, assertRejects } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { type Caller, consumeRules, type GuardDeps, ipBucket, ipProbe, type RateRule } from './guard.ts';
import { hmacHex, WsieError } from './http.ts';
import { FIXED_NOW, memoryRates, type RateCall } from './testing.ts';

const BUCKETS: [string, string | null][] = [
  ['203.0.113.7', '203.0.113.7'],
  [' 203.0.113.7 ', '203.0.113.7'],
  ['2001:db8:0:1::1', '2001:db8:0:1::/64'],
  ['2001:DB8:0:1:ffff:ffff:ffff:ffff', '2001:db8:0:1::/64'],
  ['2001:0db8:0000:0001:0:0:0:7', '2001:db8:0:1::/64'],
  ['2001:db8::1:abcd:0:0:7', '2001:db8:0:1::/64'],
  ['fe80::1%en0', 'fe80:0:0:0::/64'],
  ['::ffff:203.0.113.7', '203.0.113.7'],
  ['::ffff:cb00:7107', '203.0.113.7'],
  ['::1', '0:0:0:0::/64'],
  ['junk', null],
  ['256.1.1.1', null],
  ['1.2.3.4:80', null],
  ['1::2::3', null],
  ['1:2:3:4:5:6:7:8:9', null],
  ['1:2:3:4:5:6:7', null],
  ['12345::1', null],
  ['::ffff:300.0.0.1', null],
  ['', null],
];

for (const [raw, bucket] of BUCKETS) {
  Deno.test(`the address ${JSON.stringify(raw)} is bucketed as ${bucket}`, () => {
    assertEquals(ipBucket(raw), bucket);
  });
}

const SECRET = 'test-ip-hash-secret';

Deno.test('the probe reports each header as absent, not_ip or a short hash, and counts the hops', async () => {
  const request = new Request('http://localhost/', {
    headers: { 'x-forwarded-for': 'junk, , 2001:db8:0:1::9', 'x-real-ip': '2001:db8:0:1::5' },
  });
  const net = (await hmacHex(SECRET, 'ip:2001:db8:0:1::/64')).slice(0, 8);
  assertEquals(await ipProbe(request, SECRET), {
    xff_hops: 2,
    xff_first: 'not_ip',
    xff_last: net,
    x_real_ip: net,
    cf_connecting_ip: 'absent',
  });
});

Deno.test("the probe's first hop is the one the code reads, even when the header starts empty", async () => {
  const request = new Request('http://localhost/', { headers: { 'x-forwarded-for': ', 203.0.113.7' } });
  const probe = await ipProbe(request, SECRET);
  assertEquals([probe.xff_first, probe.xff_hops], ['absent', 1]);
});

Deno.test('the probe of a request with no address headers says so', async () => {
  assertEquals(await ipProbe(new Request('http://localhost/'), SECRET), {
    xff_hops: 0,
    xff_first: 'absent',
    xff_last: 'absent',
    x_real_ip: 'absent',
    cf_connecting_ip: 'absent',
  });
});

const CALLER: Caller = { install: 'i'.repeat(64), ip: 'p'.repeat(64), tag: 'tag' };

/** The rules, as the handler would pass them: IP, install, then shared. */
const RULES = [
  { prefix: 'x:ip', by: 'ip', window: 'w', limit: 5 },
  { prefix: 'x:i', by: 'install', window: 'w', limit: 5, cost: 3 },
  { prefix: 'x:g', window: 'w', limit: 5 },
] as const;

/** One all-or-nothing call through `consumeRules`, with every charge it
 * offered recorded and `full` declared full. */
async function consume(full: string | null, rules: readonly RateRule[] = RULES) {
  const offered: RateCall[][] = [];
  const rates = memoryRates((c) => Promise.resolve(c.key !== full));
  const deps: GuardDeps = {
    env: () => undefined,
    now: () => FIXED_NOW,
    consumeRates: (charges) => {
      offered.push([...charges]);
      return rates.consumeRates(charges);
    },
  };
  const result = await consumeRules(deps, 'tag', CALLER, rules);
  return { result, offered, charged: rates.charged };
}

Deno.test('every rule goes to one call, keyed by its owner, with its cost', async () => {
  const { result, offered, charged } = await consume(null);
  assertEquals(result, null);
  assertEquals(offered, [[
    { key: `x:ip:${CALLER.ip}`, window: 'w', limit: 5, cost: 1 },
    { key: `x:i:${CALLER.install}`, window: 'w', limit: 5, cost: 3 },
    { key: 'x:g', window: 'w', limit: 5, cost: 1 },
  ]]);
  assertEquals(charged, offered[0]);
});

for (const [i, full] of [`x:ip:${'p'.repeat(64)}`, `x:i:${'i'.repeat(64)}`, 'x:g'].entries()) {
  Deno.test(`a full rule ${i + 1} of 3 is reported and nothing is charged`, async () => {
    const { result, charged } = await consume(full);
    assertEquals(result, RULES[i]);
    assertEquals(charged, []);
  });
}

Deno.test('the first full rule in the order given is the one reported', async () => {
  const rates = memoryRates((c) => Promise.resolve(c.key === `x:ip:${CALLER.ip}`));
  const deps: GuardDeps = { env: () => undefined, now: () => FIXED_NOW, consumeRates: rates.consumeRates };
  assertEquals(await consumeRules(deps, 'tag', CALLER, RULES), RULES[1]);
});

Deno.test('a broken limiter fails closed with upstream', async () => {
  const deps: GuardDeps = {
    env: () => undefined,
    now: () => FIXED_NOW,
    consumeRates: () => Promise.reject(new Error('db down')),
  };
  await assertRejects(() => consumeRules(deps, 'tag', CALLER, RULES), WsieError, 'rate limiter unavailable');
});
