// Tests for the smoke run's gateway check.
//
// Run: deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/

import { assertEquals, assertStringIncludes } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { gatewayVerdict } from './gateway.ts';

Deno.test("only the function's own 400 bad_request passes the gateway check", () => {
  assertEquals(gatewayVerdict('wsie_nearby', 400, { error: 'bad_request' }), null);
});

Deno.test('a 401 is the gateway refusing the key, and the message names the fallback', () => {
  for (const json of [null, { error: 'attest_failed' }, { msg: 'Invalid JWT' }]) {
    const verdict = gatewayVerdict('wsie_event', 401, json);
    assertStringIncludes(verdict ?? '', 'GATEWAY REFUSED');
    assertStringIncludes(verdict ?? '', 'verify_jwt = false');
  }
});

/** Answers that prove nothing about the gateway. */
const OTHER_ANSWERS = [
  [404, null],
  [500, null],
  [502, { error: 'upstream' }],
  [200, {}],
  [400, { error: 'payload_too_large' }],
] as const;

Deno.test('a 404, a 5xx, a 200 or another 400 fails the check instead of passing it', () => {
  for (const [status, json] of OTHER_ANSWERS) {
    assertStringIncludes(gatewayVerdict('wsie_nearby', status, json) ?? 'passed', `unexpected HTTP ${status}`);
  }
});
