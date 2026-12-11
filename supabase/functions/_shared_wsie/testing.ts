// Test helpers shared by the wsie_ function tests. Never imported by a
// function, so it is never deployed.

/** The clock every handler test runs at. */
export const FIXED_NOW = new Date('2026-12-10T14:03:22.000Z');
/** Seconds from FIXED_NOW to the end of its minute, its hour and its UTC day:
 * the `Retry-After` for a full window of each length. */
export const MINUTE_LEFT = '38';
export const HOUR_LEFT = String(56 * 60 + 38);
export const DAY_LEFT = String(9 * 3600 + 56 * 60 + 38);

/** One rate charge, as the test doubles record it. */
export type RateCall = { key: string; window: string; limit: number; cost: number };

/**
 * An in-memory `consumeRates` with the database function's contract: all or
 * nothing, reporting the first full charge in the order given. A charge is
 * full when `room` says so (a test's way to declare a counter full, to see
 * each charge offered up to the first full one, or to break the limiter by
 * rejecting) or when its counter would pass its limit. `charged` lists every charge added, in order; `counts` holds
 * each counter by `key|window`, so a refused charge leaves no entry.
 */
export function memoryRates(room?: (charge: RateCall) => Promise<boolean>) {
  const counts = new Map<string, number>();
  const charged: RateCall[] = [];
  const id = (c: RateCall) => `${c.key}|${c.window}`;
  async function consumeRates(charges: readonly RateCall[]): Promise<number | null> {
    for (const [i, c] of charges.entries()) {
      if ((room && !(await room(c))) || (counts.get(id(c)) ?? 0) + c.cost > c.limit) return i;
    }
    for (const c of charges) {
      counts.set(id(c), (counts.get(id(c)) ?? 0) + c.cost);
      charged.push({ ...c });
    }
    return null;
  }
  return { consumeRates, counts, charged };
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
