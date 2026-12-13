// Test helpers shared by the wsie_ function tests. Never imported by a
// function, so it is never deployed.

/** The clock every handler test runs at. */
export const FIXED_NOW = new Date('2026-12-10T14:03:22.000Z');
/** Seconds from FIXED_NOW to the end of its minute, its hour and its UTC day:
 * the `Retry-After` for a full window of each length. */
export const MINUTE_LEFT = '38';
export const HOUR_LEFT = String(56 * 60 + 38);
export const DAY_LEFT = String(9 * 3600 + 56 * 60 + 38);

import type { RateCharge } from './guard.ts';

/**
 * An in-memory `consumeRates` with the database function's contract: all or
 * nothing, reporting the first full charge in the order given, and refusing
 * (by throwing) a call the function would refuse: no charges, a cost under
 * 1, a missing or negative limit, or one key and window twice.
 *
 * A charge is full when `room` says so (a test's way to declare a counter
 * full, or to break the limiter by rejecting) or when its counter would pass
 * its limit. `offered` lists every call's charges as sent; `charged` lists
 * every charge added, in order, so it grows exactly when a counter row
 * changes. `fill` sets a counter as if earlier requests had spent it, without
 * counting as a charge.
 */
export function memoryRates(room?: (charge: RateCharge) => Promise<boolean>) {
  const counts = new Map<string, number>();
  const offered: RateCharge[][] = [];
  const charged: RateCharge[] = [];
  const id = (c: { key: string; window: string }) => `${c.key}|${c.window}`;
  async function consumeRates(charges: readonly RateCharge[]): Promise<number | null> {
    offered.push(charges.map((c) => ({ ...c })));
    const ids = new Set(charges.map(id));
    const bad = charges.some((c) => !(c.cost >= 1) || !(c.limit >= 0));
    if (charges.length === 0 || ids.size !== charges.length || bad) {
      throw new Error('wsie_consume_rates would refuse this call');
    }
    for (const [i, c] of charges.entries()) {
      if ((room && !(await room(c))) || (counts.get(id(c)) ?? 0) + c.cost > c.limit) return i;
    }
    for (const c of charges) {
      counts.set(id(c), (counts.get(id(c)) ?? 0) + c.cost);
      charged.push({ ...c });
    }
    return null;
  }
  const fill = (key: string, window: string, count: number) => counts.set(id({ key, window }), count);
  return { consumeRates, offered, charged, fill };
}

/** Runs `body` with console.log and console.error captured. */
export async function captureLogs<T>(body: () => Promise<T>): Promise<{ result: T; logs: string }> {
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
