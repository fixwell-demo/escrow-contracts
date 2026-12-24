import { maxUint256 } from 'viem';
import { describe, expect, it } from 'vitest';
import { formatAmount, parseAmount } from './amounts.ts';

describe('parseAmount', () => {
  it.each([
    ['1', 18, 10n ** 18n],
    ['1.5', 6, 1_500_000n],
    ['.5', 6, 500_000n],
    ['2.', 6, 2_000_000n],
    ['  0.000001 ', 6, 1n],
    ['0.000000000000000001', 18, 1n],
    ['007', 6, 7_000_000n],
    [maxUint256.toString(), 0, maxUint256],
  ])('accepts %j with %i decimals', (text, decimals, value) => {
    expect(parseAmount(text, decimals)).toEqual({ ok: true, value });
  });

  it.each([
    ['', 18],
    ['   ', 18],
    ['.', 18],
    ['-1', 18],
    ['-0.5', 18],
    ['+1', 18],
    ['0', 18],
    ['0.000', 6],
    ['1.0000001', 6],
    ['0.0000001', 6],
    ['1.0000000', 6],
    ['1,5', 6],
    ['1e3', 18],
    ['0x10', 18],
    ['abc', 18],
    ['1.2.3', 18],
    [(maxUint256 + 1n).toString(), 0],
    ['9'.repeat(100), 18],
    ['9'.repeat(5000), 18],
  ])('rejects %j with %i decimals', (text, decimals) => {
    expect(parseAmount(text, decimals).ok).toBe(false);
  });
});

describe('formatAmount', () => {
  it.each([
    [1_500_000_000_000_000_000n, 18, 'ETH', '1.5 ETH'],
    [1_234_567_000_001n, 6, 'fUSD', '1,234,567.000001 fUSD'],
    [1_000_000_000n, 6, 'fUSD', '1,000 fUSD'],
    [0n, 18, 'ETH', '0 ETH'],
    [1n, 18, 'ETH', '0.000000000000000001 ETH'],
  ])('%s', (value, decimals, symbol, text) => {
    expect(formatAmount(value, { decimals, symbol })).toBe(text);
  });
});
