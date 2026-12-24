import { formatUnits, maxUint256, parseUnits } from 'viem';

export type Parsed<T> = { ok: true; value: T } | { ok: false; error: string };

const DECIMAL = /^(\d+(\.\d*)?|\.\d+)$/;

/** A positive amount typed by a person, in the asset's smallest unit. Never rounds. */
export function parseAmount(text: string, decimals: number): Parsed<bigint> {
  const input = text.trim();
  if (input === '') return { ok: false, error: 'Enter an amount.' };
  if (input.startsWith('-')) return { ok: false, error: 'The amount must be greater than zero.' };
  if (input.length > 100 || !DECIMAL.test(input)) {
    return { ok: false, error: 'Use digits with a dot for decimals, for example 1.5.' };
  }
  const fraction = input.split('.')[1] ?? '';
  // parseUnits would round the extra digits away.
  if (fraction.length > decimals) return { ok: false, error: `Use at most ${decimals} decimal places.` };
  const value = parseUnits(input, decimals);
  if (value === 0n) return { ok: false, error: 'The amount must be greater than zero.' };
  if (value > maxUint256) return { ok: false, error: 'The amount is too large.' };
  return { ok: true, value };
}

export function formatAmount(value: bigint, asset: { symbol: string; decimals: number }): string {
  const [whole = '0', fraction] = formatUnits(value, asset.decimals).split('.');
  const grouped = whole.replace(/\B(?=(\d{3})+$)/g, ',');
  return `${grouped}${fraction === undefined ? '' : `.${fraction}`} ${asset.symbol}`;
}
