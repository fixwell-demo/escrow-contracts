import { maxUint256 } from 'viem';
import { describe, expect, it } from 'vitest';
import { parsePercentToBps, splitByBps } from './split.ts';

describe('parsePercentToBps', () => {
  it.each([
    ['0', 0n],
    ['100', 10_000n],
    ['100.00', 10_000n],
    ['60', 6_000n],
    ['33.33', 3_333n],
    ['0.01', 1n],
    ['12.5', 1_250n],
    ['7.', 700n],
  ])('accepts %j', (text, value) => {
    expect(parsePercentToBps(text)).toEqual({ ok: true, value });
  });

  it.each(['', '-1', '100.01', '101', '1000', '1.234', 'abc', '5,5', '.5', '1e2'])('rejects %j', (text) => {
    expect(parsePercentToBps(text).ok).toBe(false);
  });
});

describe('splitByBps', () => {
  it.each([
    [100n, 6_000n, 60n, 40n],
    [1n, 5_000n, 0n, 1n],
    [3n, 5_000n, 1n, 2n],
    [10n, 3_333n, 3n, 7n],
    [999_999n, 6_000n, 599_999n, 400_000n],
    [1_000_000n, 3_333n, 333_300n, 666_700n],
    [1_000_000_000_000_000_001n, 9_999n, 999_900_000_000_000_000n, 100_000_000_000_001n],
    [5n, 0n, 0n, 5n],
    [5n, 10_000n, 5n, 0n],
  ])('%s at %s bps', (amount, bps, toContractor, toCustomer) => {
    expect(splitByBps(amount, bps)).toEqual({ toContractor, toCustomer });
  });

  it('handles the largest amount the contract can hold', () => {
    const { toContractor, toCustomer } = splitByBps(maxUint256, 10_000n);
    expect([toContractor, toCustomer]).toEqual([maxUint256, 0n]);
  });
});
