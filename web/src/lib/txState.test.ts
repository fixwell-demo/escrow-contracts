import { describe, expect, it } from 'vitest';
import { isBusy, isLocked, transition, type TransactionEvent, type Transactions } from './txState.ts';

const hash = `0x${'ab'.repeat(32)}` as const;
const start = { type: 'start', id: 1, scope: 'create', label: 'Create' } as const;
const submitted = { type: 'submitted', id: 1, scope: 'create', hash } as const;
// A timeout and a transport error reach the state function as the same event.
const waitFailed = { type: 'waitFailed', id: 1, scope: 'create' } as const;
const mined = { type: 'mined', id: 1, scope: 'create', hash, status: 'success' } as const;

const after = (...events: TransactionEvent[]): Transactions => events.reduce(transition, {});

describe('transaction state', () => {
  it('goes from the wallet prompt to confirmed', () => {
    expect(after(start).create?.phase).toBe('checking');
    expect(after(start, submitted).create).toMatchObject({ phase: 'pending', hash });
    expect(after(start, submitted, mined).create?.phase).toBe('confirmed');
    expect(isLocked(after(start, submitted, mined), 'create')).toBe(false);
  });

  it.each(['a timeout', 'a transport error'])('keeps the action locked after %s', () => {
    const state = after(start, submitted, waitFailed);
    expect(state.create).toMatchObject({ phase: 'unconfirmed', hash });
    expect(isLocked(state, 'create')).toBe(true);
    // Other actions stay usable.
    expect(isBusy(state)).toBe(false);
    expect(isLocked(state, 'faucet')).toBe(false);
  });

  it('stays unconfirmed through repeated failures, then resolves either way', () => {
    const state = after(start, submitted, waitFailed, waitFailed);
    expect(state.create?.phase).toBe('unconfirmed');
    expect(transition(state, mined).create?.phase).toBe('confirmed');
    expect(transition(state, { ...mined, status: 'reverted' }).create?.phase).toBe('failed');
    expect(isLocked(transition(state, mined), 'create')).toBe(false);
  });

  it('reports an on-chain revert with its reason when there is one', () => {
    const reverted = { ...mined, status: 'reverted' } as const;
    expect(after(start, submitted, reverted).create).toMatchObject({
      phase: 'failed',
      message: 'The transaction was included but failed.',
    });
    expect(after(start, submitted, { ...reverted, revertReason: 'Too late.' }).create?.message).toBe(
      'The transaction was included but failed. Too late.',
    );
  });

  it.each([
    ['cancelled', 'failed', 'cancelled'],
    ['replaced', 'failed', 'replaced'],
    ['repriced', 'confirmed', undefined],
  ] as const)('handles a %s transaction', (replacement, phase, word) => {
    const result = after(start, submitted, { ...mined, replacement }).create;
    expect(result?.phase).toBe(phase);
    if (word) expect(result?.message).toContain(word);
  });

  it('refuses a second submission while one is unresolved', () => {
    const again = { ...start, id: 2 };
    for (const state of [after(start), after(start, submitted), after(start, submitted, waitFailed)]) {
      expect(transition(state, again)).toBe(state);
    }
    // While a wallet prompt is open, no other action starts either.
    expect(transition(after(start), { ...again, scope: 'faucet' }).faucet).toBeUndefined();
  });

  it('allows a resend only after an explicit release, and ignores the old one afterwards', () => {
    const released = after(start, submitted, waitFailed, { type: 'release', id: 1, scope: 'create' });
    expect(released.create).toMatchObject({ phase: 'unconfirmed', released: true });
    expect(isLocked(released, 'create')).toBe(false);
    const again = transition(released, { ...start, id: 2 });
    expect(again.create).toMatchObject({ id: 2, phase: 'checking' });
    expect(transition(again, mined)).toBe(again);
  });

  it('cannot release a transaction that is not unconfirmed', () => {
    const state = after(start, submitted);
    expect(transition(state, { type: 'release', id: 1, scope: 'create' })).toBe(state);
  });

  it('forgets a declined prompt and shows other send failures', () => {
    expect(after(start, { type: 'sendFailed', id: 1, scope: 'create', message: null })).toEqual({});
    expect(after(start, { type: 'sendFailed', id: 1, scope: 'create', message: 'No.' }).create).toMatchObject({
      phase: 'failed',
      message: 'No.',
    });
  });

  it('keeps unresolved transactions and drops finished ones when another starts', () => {
    const faucet = { ...start, id: 2, scope: 'faucet' };
    expect(Object.keys(after(start, submitted, waitFailed, faucet))).toEqual(['create', 'faucet']);
    expect(Object.keys(after(start, submitted, mined, faucet))).toEqual(['faucet']);
  });
});
