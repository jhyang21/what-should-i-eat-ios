// Test helpers shared by the wsie_ function tests. Never imported by a
// function, so it is never deployed.

/** The clock every handler test runs at. */
export const FIXED_NOW = new Date('2026-12-10T14:03:22.000Z');
/** Seconds from FIXED_NOW to the end of its minute, its hour and its UTC day:
 * the `Retry-After` for a full window of each length. */
export const MINUTE_LEFT = '38';
export const HOUR_LEFT = String(56 * 60 + 38);
export const DAY_LEFT = String(9 * 3600 + 56 * 60 + 38);

/** One `consumeRate` call, as the test doubles record it. */
export type RateCall = { key: string; window: string; limit: number; cost: number };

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
