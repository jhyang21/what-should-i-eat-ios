// Tests for the database wiring that can run without a database: how the
// rate function's answer is read.
//
// Run: deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/

import { assertEquals, assertThrows } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { fullChargeIndex } from './db.ts';

Deno.test("the rate function's 0 means all charged, and n means the n-th charge was full", () => {
  assertEquals(fullChargeIndex(0, 3), null);
  assertEquals(fullChargeIndex(1, 3), 0);
  assertEquals(fullChargeIndex(3, 3), 2);
});

Deno.test('any other answer is a broken limiter, so the caller fails closed', () => {
  for (const data of [4, -1, 1.5, '1', null, true]) {
    assertThrows(() => fullChargeIndex(data, 3), Error, 'bad wsie_consume_rates result', String(data));
  }
});
