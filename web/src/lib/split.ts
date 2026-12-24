import type { Parsed } from './amounts.ts';

export const BPS = 10_000n;

/** A percentage with up to two decimals, as basis points (12.34 -> 1234). */
export function parsePercentToBps(text: string): Parsed<bigint> {
  const input = text.trim();
  if (input === '') return { ok: false, error: 'Enter the contractor share.' };
  const match = /^(\d{1,3})(?:\.(\d{0,2}))?$/.exec(input);
  if (!match) return { ok: false, error: 'Use a number from 0 to 100 with at most two decimals.' };
  const value = BigInt(match[1] ?? '0') * 100n + BigInt((match[2] ?? '').padEnd(2, '0'));
  if (value > BPS) return { ok: false, error: 'The share cannot be more than 100%.' };
  return { ok: true, value };
}

/** Same rounding as `JobEscrow.resolve`: the contractor is rounded down, the customer gets the rest. */
export function splitByBps(amount: bigint, contractorBps: bigint): { toContractor: bigint; toCustomer: bigint } {
  const toContractor = (amount * contractorBps) / BPS;
  return { toContractor, toCustomer: amount - toContractor };
}
