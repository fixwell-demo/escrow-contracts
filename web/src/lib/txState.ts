// What is known about each transaction the page has sent, and which of them block another send.
import type { Hex } from 'viem';

export type Phase =
  | 'checking' // simulating, or waiting for the wallet
  | 'pending' // submitted, waiting for the receipt
  | 'unconfirmed' // submitted, outcome unknown: the receipt could not be read in time
  | 'confirmed'
  | 'failed';

export interface Transaction {
  /** Tells a late answer about an earlier send apart from the current one. */
  id: number;
  scope: string;
  label: string;
  phase: Phase;
  hash?: Hex;
  message?: string;
  /** The person accepted the risk of sending again while the outcome is unknown. */
  released?: boolean;
}

/** At most one transaction per scope: a panel, or one escrow. */
export type Transactions = Readonly<Record<string, Transaction>>;

export type ReplacementReason = 'repriced' | 'cancelled' | 'replaced';

export type TransactionEvent = { id: number; scope: string } & (
  | { type: 'start'; label: string }
  | { type: 'submitted'; hash: Hex }
  /** `message` is null when the person declined the wallet prompt. */
  | { type: 'sendFailed'; message: string | null }
  | { type: 'waitFailed' }
  | {
      type: 'mined';
      hash: Hex;
      status: 'success' | 'reverted';
      replacement?: ReplacementReason;
      revertReason?: string;
    }
  | { type: 'release' }
);

const inFlight = (phase: Phase) => phase === 'checking' || phase === 'pending';

/** A wallet prompt or a fresh submission is in progress; nothing else starts meanwhile. */
export function isBusy(state: Transactions): boolean {
  return Object.values(state).some((transaction) => inFlight(transaction.phase));
}

export function isLocked(state: Transactions, scope: string): boolean {
  const own = state[scope];
  return isBusy(state) || (own?.phase === 'unconfirmed' && own.released !== true);
}

type Mined = Extract<TransactionEvent, { type: 'mined' }>;

export function outcome({ status, replacement, revertReason }: Mined): Pick<Transaction, 'phase' | 'message'> {
  // A repriced transaction is the same call with another fee.
  if (replacement === 'cancelled') return { phase: 'failed', message: 'The transaction was cancelled in the wallet.' };
  if (replacement === 'replaced') {
    return { phase: 'failed', message: 'The transaction was replaced by a different one in the wallet.' };
  }
  if (status === 'success') return { phase: 'confirmed' };
  return {
    phase: 'failed',
    message: revertReason
      ? `The transaction was included but failed. ${revertReason}`
      : 'The transaction was included but failed.',
  };
}

export function transition(state: Transactions, event: TransactionEvent): Transactions {
  const { id, scope } = event;
  if (event.type === 'start') {
    if (isLocked(state, scope)) return state;
    // Finished results make way for the new one; unresolved ones stay.
    const kept = Object.entries(state).filter(([, value]) => value.phase === 'unconfirmed');
    return { ...Object.fromEntries(kept), [scope]: { id, scope, label: event.label, phase: 'checking' } };
  }

  const current = state[scope];
  if (current?.id !== id) return state;
  const set = (change: Partial<Transaction>): Transactions => ({ ...state, [scope]: { ...current, ...change } });

  switch (event.type) {
    case 'submitted':
      return current.phase === 'checking' ? set({ phase: 'pending', hash: event.hash }) : state;
    case 'sendFailed': {
      if (current.phase !== 'checking') return state;
      if (event.message !== null) return set({ phase: 'failed', message: event.message });
      return Object.fromEntries(Object.entries(state).filter(([key]) => key !== scope));
    }
    case 'waitFailed':
      return current.phase === 'pending' ? set({ phase: 'unconfirmed' }) : state;
    case 'mined':
      return current.phase === 'pending' || current.phase === 'unconfirmed'
        ? set({ hash: event.hash, ...outcome(event) })
        : state;
    case 'release':
      return current.phase === 'unconfirmed' ? set({ released: true }) : state;
  }
}
