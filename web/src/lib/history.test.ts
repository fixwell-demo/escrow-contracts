import { describe, expect, it } from 'vitest';
import { parseAddress, shortAddress } from './address.ts';
import { assetInfo, ETH, stateName } from './escrow.ts';
import { describeEvent, HISTORY_CHUNK_BLOCKS, scanBackwards } from './history.ts';

const account = '0x5FbDB2315678afecb367f032d93F642f64180aa3';

describe('addresses', () => {
  it('normalises a valid address', () => {
    expect(parseAddress(` ${account.toLowerCase()} `)).toEqual({ ok: true, value: account });
  });

  it.each(['', '0x12', 'name.eth', `0x${'0'.repeat(40)}`, `${account}00`])('rejects %j', (text) => {
    expect(parseAddress(text).ok).toBe(false);
  });

  it('shortens', () => {
    expect(shortAddress(account)).toBe('0x5FbD…0aa3');
  });
});

describe('escrow values', () => {
  it('maps state numbers', () => {
    expect([stateName(1), stateName(6), stateName(99)]).toEqual(['Funded', 'Resolved', 'None']);
  });

  it('tells ETH from the token', () => {
    expect(assetInfo(ETH.address, account).decimals).toBe(18);
    expect(assetInfo(account, account)).toEqual({ symbol: 'fUSD', decimals: 6, address: account });
  });

  it('describes a split', () => {
    const event = { eventName: 'EscrowResolved', args: { toContractor: 6n * 10n ** 17n, toCustomer: 4n * 10n ** 17n } } as const;
    expect(describeEvent(event, ETH)).toBe('Resolved: 0.6 ETH to the contractor, 0.4 ETH to the customer');
  });
});

describe('scanBackwards', () => {
  const run = async (from: bigint, to: bigint, events: bigint[]) => {
    const ranges: [bigint, bigint][] = [];
    const found = await scanBackwards(
      from,
      to,
      (a, b) => {
        ranges.push([a, b]);
        return Promise.resolve(events.filter((block) => block >= a && block <= b));
      },
      (block) => block === events[0],
      10n,
    );
    return { ranges, found };
  };

  it('walks from the newest range and stops at the creation', async () => {
    const { ranges, found } = await run(0n, 100n, [75n, 80n, 100n]);
    expect(ranges).toEqual([[91n, 100n], [81n, 90n], [71n, 80n]]);
    expect(found).toEqual([75n, 80n, 100n]);
  });

  it('covers every block down to the start, without gaps or overlap', async () => {
    const { ranges } = await run(5n, 30n, []);
    expect(ranges).toEqual([[21n, 30n], [11n, 20n], [5n, 10n]]);
  });

  it('handles a single block and an empty span', async () => {
    expect((await run(7n, 7n, [])).ranges).toEqual([[7n, 7n]]);
    expect((await run(8n, 7n, [])).ranges).toEqual([]);
    expect((await run(0n, 0n, [])).ranges).toEqual([[0n, 0n]]);
  });

  it('keeps ranges within what providers accept', () => {
    expect(HISTORY_CHUNK_BLOCKS).toBeLessThanOrEqual(10_000n);
  });
});
