import { hexToBytes, stringToBytes, toHex, type Hex } from 'viem';
import type { Parsed } from './amounts.ts';

export const MAX_REFERENCE_BYTES = 31;

// Control, format (including bidirectional overrides), surrogate and unassigned characters.
const UNPRINTABLE = /\p{C}/u;

export function encodeJobReference(text: string): Parsed<Hex> {
  const input = text.trim();
  if (input === '') return { ok: false, error: 'Enter a job reference.' };
  if (UNPRINTABLE.test(input)) return { ok: false, error: 'Use printable characters only.' };
  const bytes = stringToBytes(input);
  if (bytes.length > MAX_REFERENCE_BYTES) {
    return { ok: false, error: `The reference is ${bytes.length} bytes; the limit is ${MAX_REFERENCE_BYTES}.` };
  }
  return { ok: true, value: toHex(bytes, { size: 32 }) };
}

/** The text of a reference, or the raw hex when it does not hold readable text. */
export function decodeJobReference(reference: Hex): string {
  const bytes = hexToBytes(reference);
  let end = bytes.length;
  while (end > 0 && bytes[end - 1] === 0) end -= 1;
  if (end === 0) return reference;
  try {
    const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes.subarray(0, end));
    return UNPRINTABLE.test(text) ? reference : text;
  } catch {
    // Not UTF-8: an identifier or a hash rather than text.
    return reference;
  }
}
