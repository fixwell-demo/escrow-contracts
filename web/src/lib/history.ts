import type { Address, Hex } from 'viem';
import { formatAmount } from './amounts.ts';
import { shortAddress } from './address.ts';
import type { AssetInfo } from './escrow.ts';

export type EscrowEvent =
  | { eventName: 'EscrowFunded'; args: { customer: Address; amount: bigint } }
  | { eventName: 'EscrowConfirmed' }
  | { eventName: 'EscrowReleased'; args: { contractor: Address; amount: bigint } }
  | { eventName: 'EscrowRefunded'; args: { customer: Address; amount: bigint } }
  | { eventName: 'EscrowDisputed'; args: { by: Address } }
  | { eventName: 'EscrowResolved'; args: { toContractor: bigint; toCustomer: bigint } };

/** Providers cap how many blocks one log query may cover. */
export const HISTORY_CHUNK_BLOCKS = 2_000n;

/**
 * Collects the items between `from` and `to` in bounded ranges, newest range first, and
 * stops at the range holding the first item that can exist. Returns them oldest first.
 */
export async function scanBackwards<T>(
  from: bigint,
  to: bigint,
  fetchRange: (from: bigint, to: bigint) => Promise<T[]>,
  isOrigin: (item: T) => boolean,
  chunk: bigint = HISTORY_CHUNK_BLOCKS,
): Promise<T[]> {
  const found: T[] = [];
  for (let end = to; end >= from; end -= chunk) {
    const start = end - chunk + 1n > from ? end - chunk + 1n : from;
    const items = await fetchRange(start, end);
    found.unshift(...items);
    if (items.some(isOrigin)) break;
  }
  return found;
}

export interface TimelineEntry {
  key: string;
  blockNumber: bigint;
  text: string;
  timestamp: bigint | undefined;
  transactionHash: Hex;
}

export function describeEvent(event: EscrowEvent, asset: AssetInfo): string {
  switch (event.eventName) {
    case 'EscrowFunded':
      return `Funded with ${formatAmount(event.args.amount, asset)} by ${shortAddress(event.args.customer)}`;
    case 'EscrowConfirmed':
      return 'Work confirmed by the customer';
    case 'EscrowReleased':
      return `Released ${formatAmount(event.args.amount, asset)} to the contractor's balance`;
    case 'EscrowRefunded':
      return `Refunded ${formatAmount(event.args.amount, asset)} to the customer's balance`;
    case 'EscrowDisputed':
      return `Disputed by ${shortAddress(event.args.by)}`;
    case 'EscrowResolved':
      return `Resolved: ${formatAmount(event.args.toContractor, asset)} to the contractor, ${formatAmount(event.args.toCustomer, asset)} to the customer`;
  }
}
