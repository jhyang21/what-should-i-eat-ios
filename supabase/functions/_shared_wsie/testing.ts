// Test helpers shared by the wsie_ function tests. Never imported by a
// function, so it is never deployed.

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
