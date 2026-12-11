// Tests for the shared guard: the address bucket, the header probe and the
// all-or-nothing rate charge. The handler tests prove each function wires these in.
//
// Run: deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/

import { assertEquals, assertRejects } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { type Caller, consumeRules, type GuardDeps, ipBucket, ipProbe, type RateRule } from './guard.ts';
import { hmacHex, WsieError } from './http.ts';
import { FIXED_NOW, memoryRates } from './testing.ts';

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
    client_ip: 'not_ip',
    xff_last: net,
    x_real_ip: net,
    cf_connecting_ip: 'absent',
  });
});

Deno.test("the probe's client_ip is the address the code reads, even when the header starts empty", async () => {
  const request = new Request('http://localhost/', { headers: { 'x-forwarded-for': ', 203.0.113.7' } });
  const probe = await ipProbe(request, SECRET);
  assertEquals([probe.client_ip, probe.xff_hops], ['absent', 1]);
});

Deno.test('the probe of a request with no address headers says so', async () => {
  assertEquals(await ipProbe(new Request('http://localhost/'), SECRET), {
    xff_hops: 0,
    client_ip: 'absent',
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

/** One all-or-nothing call through `consumeRules`, with `full` declared
 * full. */
async function consume(full: string | null, rules: readonly RateRule[] = RULES) {
  const rates = memoryRates((c) => Promise.resolve(c.key !== full));
  const deps: GuardDeps = { env: () => undefined, now: () => FIXED_NOW, consumeRates: rates.consumeRates };
  const result = await consumeRules(deps, 'tag', CALLER, rules);
  return { result, offered: rates.offered, charged: rates.charged };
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

for (const [i, full] of [`x:ip:${CALLER.ip}`, `x:i:${CALLER.install}`, 'x:g'].entries()) {
  Deno.test(`a full rule ${i + 1} of 3 is the one reported`, async () => {
    const { result, charged } = await consume(full);
    assertEquals(result, RULES[i]);
    assertEquals(charged, []);
  });
}

Deno.test('a rule list that names one counter twice fails closed, as the database would refuse it', async () => {
  await assertRejects(() => consume(null, [RULES[0], RULES[0]]), WsieError, 'rate limiter unavailable');
});

Deno.test('a broken limiter fails closed with upstream', async () => {
  const deps: GuardDeps = {
    env: () => undefined,
    now: () => FIXED_NOW,
    consumeRates: () => Promise.reject(new Error('db down')),
  };
  await assertRejects(() => consumeRules(deps, 'tag', CALLER, RULES), WsieError, 'rate limiter unavailable');
});
