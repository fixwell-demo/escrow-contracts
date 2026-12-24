import { describe, expect, it } from 'vitest';
import { decodeJobReference, encodeJobReference } from './jobReference.ts';

function roundTrip(text: string): string | undefined {
  const encoded = encodeJobReference(text);
  return encoded.ok ? decodeJobReference(encoded.value) : undefined;
}

describe('job reference', () => {
  it.each([
    'JOB-1001',
    'Boiler repair, flat 4',
    'x'.repeat(31),
    'é'.repeat(15) + 'x', // 31 bytes
    '€'.repeat(10) + 'x', // 31 bytes
    '🔧'.repeat(7) + 'abc', // 31 bytes
  ])('round-trips %j', (text) => {
    expect(roundTrip(text)).toBe(text);
  });

  it.each(['x'.repeat(32), 'é'.repeat(16), '€'.repeat(11), '🔧'.repeat(8)])('rejects more than 31 bytes: %j', (text) => {
    expect(encodeJobReference(text).ok).toBe(false);
  });

  it.each(['', '  ', 'a\u0000b', 'line\nbreak', 'a\u202Eb', '\uD800'])('rejects %j', (text) => {
    expect(encodeJobReference(text).ok).toBe(false);
  });

  it('pads to 32 bytes', () => {
    expect(encodeJobReference('A')).toEqual({ ok: true, value: `0x41${'0'.repeat(62)}` });
  });

  it.each([
    `0x${'0'.repeat(64)}`,
    `0x${'f'.repeat(64)}`,
    `0xc3${'0'.repeat(62)}`, // cut-off UTF-8 sequence
    `0x410042${'0'.repeat(58)}`, // zero byte in the middle
    `0xe280ae${'0'.repeat(58)}`, // right-to-left override
  ] as const)('shows non-text reference %s as hex', (reference) => {
    expect(decodeJobReference(reference)).toBe(reference);
  });
});
