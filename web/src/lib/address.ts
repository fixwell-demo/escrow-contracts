import { getAddress, isAddress, zeroAddress, type Address } from 'viem';
import type { Parsed } from './amounts.ts';

export function parseAddress(text: string): Parsed<Address> {
  const input = text.trim();
  if (input === '') return { ok: false, error: 'Enter the contractor address.' };
  if (!isAddress(input)) {
    return { ok: false, error: 'That is not a valid address (0x and 40 hex characters, checksum included).' };
  }
  if (input === zeroAddress) return { ok: false, error: 'The zero address is not allowed.' };
  return { ok: true, value: getAddress(input) };
}

export function shortAddress(address: string): string {
  return `${address.slice(0, 6)}…${address.slice(-4)}`;
}
