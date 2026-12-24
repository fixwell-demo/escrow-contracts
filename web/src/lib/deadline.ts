import type { Parsed } from './amounts.ts';

export const MAX_DURATION_SECONDS = 365 * 24 * 60 * 60;
export const MAX_MINUTES = MAX_DURATION_SECONDS / 60;
const LOCAL_CHAIN_ID = 31337;
const CLOCK_TOLERANCE_SECONDS = 120;

/**
 * The deadline is fixed before the wallet prompt, and a transaction included after it
 * reverts. A local node includes at once; a public network needs a margin.
 */
export function minimumMinutes(chainId: number): number {
  return chainId === LOCAL_CHAIN_ID ? 1 : 5;
}

/**
 * Which block's time stands for "now". A local node mines only when asked, so its latest
 * block can be old, while its pending block carries the node's own clock.
 */
export function timeBlockTag(chainId: number): 'latest' | 'pending' {
  return chainId === LOCAL_CHAIN_ID ? 'pending' : 'latest';
}

export function parseMinutes(text: string, minimum: number): Parsed<number> {
  const input = text.trim();
  const error = `Enter whole minutes from ${minimum} to ${MAX_MINUTES} (365 days).`;
  if (!/^\d{1,7}$/.test(input)) return { ok: false, error };
  const value = Number(input);
  return value >= minimum && value <= MAX_MINUTES ? { ok: true, value } : { ok: false, error };
}

/** `now` is chain time: the browser's clock plays no part in what gets signed. */
export function computeDeadline(minutes: number, now: bigint): bigint {
  return now + BigInt(minutes) * 60n;
}

/** A warning when the browser's clock is far from the chain's, else `undefined`. */
export function clockWarning(wallClockSeconds: number, chainSeconds: bigint): string | undefined {
  const difference = wallClockSeconds - Number(chainSeconds);
  if (Math.abs(difference) <= CLOCK_TOLERANCE_SECONDS) return undefined;
  const minutes = Math.round(Math.abs(difference) / 60);
  const direction = difference > 0 ? 'ahead of' : 'behind';
  return `Your computer's clock is ${minutes} minutes ${direction} the chain. Deadlines follow the chain's clock.`;
}

export function isPassed(deadline: bigint, now: bigint): boolean {
  return now >= deadline;
}

export function relativeDeadline(deadline: bigint, now: bigint): string {
  if (isPassed(deadline, now)) return 'passed';
  const seconds = Number(deadline - now);
  const units = [
    ['day', 86_400],
    ['hour', 3_600],
    ['minute', 60],
  ] as const;
  for (const [unit, size] of units) {
    const count = Math.floor(seconds / size);
    if (count >= 1) return `in ${count} ${unit}${count === 1 ? '' : 's'}`;
  }
  return 'in less than a minute';
}

export function formatDateTime(seconds: bigint): string {
  const date = new Date(Number(seconds) * 1000);
  // The contract allows any uint64, which can be outside what Date represents.
  if (Number.isNaN(date.getTime())) return `Unix time ${seconds.toString()}`;
  return new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(date);
}
