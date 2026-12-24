import { isAddressEqual, type Address } from 'viem';
import { isPassed } from './deadline.ts';
import { stateName, type Escrow, type StateName } from './escrow.ts';

export const ACTIONS = ['confirm', 'release', 'refund', 'dispute', 'resolve'] as const;
export type ActionName = (typeof ACTIONS)[number];

/** Why a move is unavailable, from the most general cause to the most specific. */
export type BlockCategory = 'settled' | 'wallet' | 'state' | 'role' | 'time' | 'unknown';

export interface Block {
  category: BlockCategory;
  reason: string;
}

export type ActionStatus = { action: ActionName; allowed: true } | ({ action: ActionName; allowed: false } & Block);

export const SETTLED_REASON = 'This escrow is settled. Nothing more can be done with it.';

const FINAL_STATES: readonly StateName[] = ['Released', 'Refunded', 'Resolved'];

export function isSettled(state: number): boolean {
  return FINAL_STATES.includes(stateName(state));
}

const REQUIRED_STATE: Record<ActionName, StateName> = {
  confirm: 'Funded',
  release: 'Confirmed',
  refund: 'Funded',
  dispute: 'Funded',
  resolve: 'Disputed',
};

/** Why nobody at all can make this move from a state that is not final. */
function stateReason(action: ActionName, state: StateName): string {
  if (state === 'Disputed') return 'Not available while the escrow is disputed.';
  if (state === 'Confirmed') {
    if (action === 'confirm') return 'The work is already confirmed.';
    return 'Not available once the work is confirmed.';
  }
  return action === 'release'
    ? 'Available once the customer has confirmed the work.'
    : 'Only a disputed escrow can be resolved.';
}

/** What each move of `JobEscrow` would do for this account right now. */
export function availableActions(
  escrow: Pick<Escrow, 'customer' | 'contractor' | 'state' | 'deadline'>,
  account: Address | undefined,
  /** `undefined` while the chain time or the role has not been read. */
  now: bigint | undefined,
  isArbiter: boolean | undefined,
  formatDate: (seconds: bigint) => string,
): ActionStatus[] {
  const state = stateName(escrow.state);
  const isCustomer = account !== undefined && isAddressEqual(account, escrow.customer);
  const isContractor = account !== undefined && isAddressEqual(account, escrow.contractor);

  const roleReason: Record<ActionName, string | undefined> = {
    confirm: isCustomer ? undefined : 'Only the customer can confirm the work.',
    release: isContractor ? undefined : 'Only the contractor can release the payment.',
    refund: isCustomer ? undefined : 'Only the customer can take a refund.',
    dispute: isCustomer || isContractor ? undefined : 'Only the customer or the contractor can open a dispute.',
    resolve: isArbiter === false ? 'Only an arbiter can resolve a dispute.' : undefined,
  };

  const blocker = (action: ActionName): Block | undefined => {
    if (isSettled(escrow.state)) return { category: 'settled', reason: SETTLED_REASON };
    if (account === undefined) return { category: 'wallet', reason: 'Connect a wallet to act on this escrow.' };
    if (state !== REQUIRED_STATE[action]) return { category: 'state', reason: stateReason(action, state) };
    const role = roleReason[action];
    if (role !== undefined) return { category: 'role', reason: role };
    if (action === 'resolve' && isArbiter === undefined) {
      return { category: 'unknown', reason: 'Not known yet whether this account is an arbiter.' };
    }
    if (action === 'refund' && now === undefined) {
      return { category: 'unknown', reason: 'Not known yet whether the deadline has passed.' };
    }
    if (action === 'refund' && now !== undefined && !isPassed(escrow.deadline, now)) {
      return { category: 'time', reason: `This escrow can be refunded from ${formatDate(escrow.deadline)}.` };
    }
    return undefined;
  };

  return ACTIONS.map((action) => {
    const block = blocker(action);
    return block === undefined ? { action, allowed: true } : { action, allowed: false, ...block };
  });
}
