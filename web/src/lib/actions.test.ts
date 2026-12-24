import { describe, expect, it } from 'vitest';
import { ACTIONS, availableActions, type ActionName, type BlockCategory } from './actions.ts';
import { STATE_NAMES, type StateName } from './escrow.ts';

const CUSTOMER = '0x1111111111111111111111111111111111111111';
const CONTRACTOR = '0x2222222222222222222222222222222222222222';
const STRANGER = '0x3333333333333333333333333333333333333333';
const DEADLINE = 1_000n;

const roles = {
  disconnected: { account: undefined, customer: false, contractor: false },
  customer: { account: CUSTOMER, customer: true, contractor: false },
  contractor: { account: CONTRACTOR, customer: false, contractor: true },
  stranger: { account: STRANGER, customer: false, contractor: false },
  both: { account: CUSTOMER, customer: true, contractor: true },
} as const;

const times = { before: DEADLINE - 1n, at: DEADLINE, after: DEADLINE + 1n };

const cases = STATE_NAMES.slice(1).flatMap((state) =>
  Object.entries(roles).flatMap(([role, who]) =>
    Object.entries(times).flatMap(([time, now]) =>
      [false, true].map((isArbiter) => ({ state, role, who, time, now, isArbiter })),
    ),
  ),
);

type Outcome = 'allowed' | BlockCategory;

function expected(
  action: ActionName,
  state: StateName,
  who: (typeof roles)[keyof typeof roles],
  now: bigint,
  isArbiter: boolean,
): Outcome {
  if (state === 'Released' || state === 'Refunded' || state === 'Resolved') return 'settled';
  if (who.account === undefined) return 'wallet';
  const rules: Record<ActionName, { state: StateName; role: boolean }> = {
    confirm: { state: 'Funded', role: who.customer },
    release: { state: 'Confirmed', role: who.contractor },
    refund: { state: 'Funded', role: who.customer },
    dispute: { state: 'Funded', role: who.customer || who.contractor },
    resolve: { state: 'Disputed', role: isArbiter },
  };
  if (rules[action].state !== state) return 'state';
  if (!rules[action].role) return 'role';
  return action === 'refund' && now < DEADLINE ? 'time' : 'allowed';
}

// What the text of each category may say.
const WORDING: Record<BlockCategory, RegExp> = {
  settled: /^This escrow is settled\. Nothing more can be done with it\.$/,
  wallet: /^Connect a wallet/,
  state: /^(Not available|The work is already|Available once|Only a disputed)/,
  role: /^Only (the|an) (customer|contractor|arbiter)/,
  time: /can be refunded from/,
  unknown: /^Not known yet/,
};

describe('availableActions', () => {
  it.each(cases)('$state, $role, $time deadline, arbiter=$isArbiter', ({ state, who, now, isArbiter }) => {
    const escrow = {
      customer: CUSTOMER,
      contractor: who === roles.both ? CUSTOMER : CONTRACTOR,
      state: STATE_NAMES.indexOf(state),
      deadline: DEADLINE,
    } as const;
    const result = availableActions(escrow, who.account, now, isArbiter, String);
    expect(result.map((entry) => entry.action)).toEqual([...ACTIONS]);
    for (const entry of result) {
      const outcome = entry.allowed ? 'allowed' : entry.category;
      expect([entry.action, outcome]).toEqual([entry.action, expected(entry.action, state, who, now, isArbiter)]);
      if (!entry.allowed) expect(entry.reason).toMatch(WORDING[entry.category]);
    }
  });

  it.each([
    ['refund', 'Confirmed', 'Not available once the work is confirmed.'],
    ['confirm', 'Confirmed', 'The work is already confirmed.'],
    ['dispute', 'Disputed', 'Not available while the escrow is disputed.'],
    ['release', 'Funded', 'Available once the customer has confirmed the work.'],
    ['resolve', 'Funded', 'Only a disputed escrow can be resolved.'],
  ] as const)('explains %s on a %s escrow by its state, even to a stranger', (action, state, reason) => {
    const escrow = {
      customer: CUSTOMER,
      contractor: CONTRACTOR,
      state: STATE_NAMES.indexOf(state),
      deadline: DEADLINE,
    } as const;
    const found = availableActions(escrow, STRANGER, 0n, false, String).find((entry) => entry.action === action);
    expect(found).toEqual({ action, allowed: false, category: 'state', reason });
  });

  it('draws no conclusion from a role or a time that has not been read', () => {
    const base = { customer: CUSTOMER, contractor: CONTRACTOR, deadline: DEADLINE } as const;
    const disputed = { ...base, state: STATE_NAMES.indexOf('Disputed') };
    expect(availableActions(disputed, STRANGER, 0n, undefined, String)[4]).toMatchObject({ category: 'unknown' });
    const funded = { ...base, state: STATE_NAMES.indexOf('Funded') };
    expect(availableActions(funded, CUSTOMER, undefined, false, String)[2]).toMatchObject({ category: 'unknown' });
    expect(availableActions(funded, CUSTOMER, undefined, false, String)[0]).toMatchObject({ allowed: true });
  });

  it('says when a refund opens', () => {
    const escrow = { customer: CUSTOMER, contractor: CONTRACTOR, state: 1, deadline: DEADLINE } as const;
    const refund = availableActions(escrow, CUSTOMER, 0n, false, () => 'Friday').find((a) => a.action === 'refund');
    expect(refund).toEqual({
      action: 'refund',
      allowed: false,
      category: 'time',
      reason: 'This escrow can be refunded from Friday.',
    });
  });

  it('matches addresses regardless of letter case', () => {
    const lower = '0xabcdefabcdefabcdefabcdefabcdefabcdefabcd';
    const escrow = { customer: '0xABCDEFABCDEFABCDEFABCDEFABCDEFABCDEFABCD', contractor: CONTRACTOR, state: 1, deadline: 1n } as const;
    expect(availableActions(escrow, lower, 0n, false, String)[0]).toEqual({ action: 'confirm', allowed: true });
  });
});
