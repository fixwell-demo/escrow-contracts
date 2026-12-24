import { isAddressEqual, zeroAddress, type Address, type Hex } from 'viem';

/** Mirrors `JobEscrow.State`; the index is the on-chain value. */
export const STATE_NAMES = ['None', 'Funded', 'Confirmed', 'Disputed', 'Released', 'Refunded', 'Resolved'] as const;
export type StateName = (typeof STATE_NAMES)[number];

export function stateName(state: number): StateName {
  return STATE_NAMES[state] ?? 'None';
}

export interface Escrow {
  id: bigint;
  customer: Address;
  contractor: Address;
  asset: Address;
  amount: bigint;
  deadline: bigint;
  state: number;
  jobId: Hex;
}

export interface AssetInfo {
  symbol: 'ETH' | 'fUSD';
  decimals: number;
  address: Address;
}

export const ETH: AssetInfo = { symbol: 'ETH', decimals: 18, address: zeroAddress };

export function fusd(token: Address): AssetInfo {
  return { symbol: 'fUSD', decimals: 6, address: token };
}

/** The contract accepts ETH and one token, so anything that is not ETH is that token. */
export function assetInfo(asset: Address, token: Address): AssetInfo {
  return isAddressEqual(asset, zeroAddress) ? ETH : fusd(token);
}
