import { describe, expect, it } from 'vitest';
import {
  clockWarning,
  computeDeadline,
  formatDateTime,
  isPassed,
  MAX_MINUTES,
  minimumMinutes,
  parseMinutes,
  relativeDeadline,
  timeBlockTag,
} from './deadline.ts';

describe('parseMinutes', () => {
  it.each(['1', '60', String(MAX_MINUTES)])('accepts %j', (text) => {
    expect(parseMinutes(text, 1)).toEqual({ ok: true, value: Number(text) });
  });

  it.each(['', '0', '-5', '1.5', '1e3', 'ten', String(MAX_MINUTES + 1)])('rejects %j', (text) => {
    expect(parseMinutes(text, 1).ok).toBe(false);
  });

  it('asks for a margin on a public network only', () => {
    expect(minimumMinutes(31337)).toBe(1);
    expect(minimumMinutes(11155111)).toBe(5);
    expect(parseMinutes('4', minimumMinutes(11155111)).ok).toBe(false);
    expect(parseMinutes('5', minimumMinutes(11155111))).toEqual({ ok: true, value: 5 });
  });

  it('allows exactly 365 days', () => {
    expect(MAX_MINUTES).toBe(525_600);
  });
});

describe('chain time', () => {
  it('reads the pending block on a local node and the latest elsewhere', () => {
    expect(timeBlockTag(31337)).toBe('pending');
    expect(timeBlockTag(11155111)).toBe('latest');
  });

  it('adds the minutes to chain time', () => {
    expect(computeDeadline(60, 1_000n)).toBe(4_600n);
    expect(computeDeadline(MAX_MINUTES, 1_000n)).toBe(1_000n + 31_536_000n);
  });

  it.each([0, 120, -120])('accepts a clock %i seconds off', (difference) => {
    expect(clockWarning(10_000 + difference, 10_000n)).toBeUndefined();
  });

  it('warns about a fast or a slow browser clock', () => {
    expect(clockWarning(10_000 + 86_400, 10_000n)).toContain('1440 minutes ahead of');
    expect(clockWarning(10_000 - 600, 10_000n)).toContain('10 minutes behind');
  });

  it('counts the deadline itself as passed, like the contract', () => {
    expect(isPassed(10n, 9n)).toBe(false);
    expect(isPassed(10n, 10n)).toBe(true);
  });

  it.each([
    [0n, 'passed'],
    [-5n, 'passed'],
    [59n, 'in less than a minute'],
    [60n, 'in 1 minute'],
    [7_200n, 'in 2 hours'],
    [86_400n * 3n + 5n, 'in 3 days'],
  ])('describes %s seconds ahead', (ahead, text) => {
    expect(relativeDeadline(1_000n + ahead, 1_000n)).toBe(text);
  });

  it('does not throw on a time Date cannot hold', () => {
    expect(formatDateTime(2n ** 64n - 1n)).toBe(`Unix time ${(2n ** 64n - 1n).toString()}`);
  });
});
