import { useInfiniteQuery, useQuery, useQueryClient } from '@tanstack/react-query';
import { formatLog, keccak256, numberToHex, parseEventLogs, toBytes, type Address } from 'viem';
import { fixwellTestTokenAbi } from '../abi/fixwellTestToken.ts';
import { jobEscrowAbi } from '../abi/jobEscrow.ts';
import { timeBlockTag } from '../lib/deadline.ts';
import { ETH, type AssetInfo, type Escrow } from '../lib/escrow.ts';
import { describeEvent, scanBackwards, type EscrowEvent, type TimelineEntry } from '../lib/history.ts';
import { useDeployment } from './context.ts';
import type { Deployment } from './setup.ts';

export const ARBITER_ROLE = keccak256(toBytes('ARBITER_ROLE'));

export const PAGE_SIZE = 25;

const REFRESH_MS = 8_000;
/** Recent blocks are read again, in case the chain reorganised them. */
const REORG_BLOCKS = 12n;

const ESCROW_EVENTS: EscrowEvent['eventName'][] = [
  'EscrowFunded',
  'EscrowConfirmed',
  'EscrowReleased',
  'EscrowRefunded',
  'EscrowDisputed',
  'EscrowResolved',
];

/** The time the chain is at, in seconds. */
export async function readChainTime({ publicClient, config }: Deployment): Promise<bigint> {
  const block = await publicClient.getBlock({ blockTag: timeBlockTag(config.chainId) });
  return block.timestamp;
}

export function useChainTime() {
  const deployment = useDeployment();
  return useQuery({
    queryKey: ['time'],
    retry: 1,
    queryFn: async () => {
      const now = await readChainTime(deployment);
      return { now, wallClock: Math.floor(Date.now() / 1000) };
    },
    refetchInterval: 4_000,
  });
}

/** Newest first. A page starts at an id, so new escrows cannot shift what a later page holds. */
export function useEscrows() {
  const { publicClient, config } = useDeployment();
  return useInfiniteQuery({
    queryKey: ['escrows'],
    retry: 1,
    refetchInterval: REFRESH_MS,
    initialPageParam: null as bigint | null,
    queryFn: async ({ pageParam }) => {
      const contract = { address: config.escrow, abi: jobEscrowAbi } as const;
      const top = pageParam ?? (await publicClient.readContract({ ...contract, functionName: 'escrowCount' }));
      const length = top < BigInt(PAGE_SIZE) ? Number(top) : PAGE_SIZE;
      const escrows: Escrow[] = await Promise.all(
        Array.from({ length }, async (_, index) => {
          const id = top - BigInt(index);
          const escrow = await publicClient.readContract({ ...contract, functionName: 'getEscrow', args: [id] });
          return { id, ...escrow };
        }),
      );
      return { escrows };
    },
    getNextPageParam: (page) => {
      const last = page.escrows.at(-1);
      return last && last.id > 1n ? last.id - 1n : undefined;
    },
  });
}

interface History {
  entries: TimelineEntry[];
  scannedTo: bigint;
}

export function useHistory(id: bigint, asset: AssetInfo) {
  const { publicClient, config } = useDeployment();
  const queryClient = useQueryClient();
  const queryKey = ['history', id.toString()];

  const fetchEvents = async (from: bigint, to: bigint) => {
    // Every escrow event has the id as its first indexed topic, so one query gets them all.
    const raw = await publicClient.request({
      method: 'eth_getLogs',
      params: [
        {
          address: config.escrow,
          topics: [null, numberToHex(id, { size: 32 })],
          fromBlock: numberToHex(from),
          toBlock: numberToHex(to),
        },
      ],
    });
    return parseEventLogs({ abi: jobEscrowAbi, eventName: ESCROW_EVENTS, logs: raw.map((log) => formatLog(log)) });
  };

  return useQuery({
    queryKey,
    retry: 1,
    refetchInterval: REFRESH_MS,
    queryFn: async (): Promise<History> => {
      const known = queryClient.getQueryData<History>(queryKey);
      const latest = await publicClient.getBlockNumber({ cacheTime: 0 });
      // A node behind the last answer has nothing to add.
      if (known && latest < known.scannedTo) return known;

      const deployBlock = BigInt(config.deployBlock);
      const rescan = known ? known.scannedTo - REORG_BLOCKS : deployBlock;
      const from = rescan > deployBlock ? rescan : deployBlock;
      const events = await scanBackwards(from, latest, fetchEvents, (event) => event.eventName === 'EscrowFunded');
      const added = await Promise.all(
        events.map(async (event) => {
          const block = await publicClient.getBlock({ blockNumber: event.blockNumber });
          return {
            key: `${event.transactionHash}-${String(event.logIndex)}`,
            blockNumber: event.blockNumber,
            text: describeEvent(event, asset),
            timestamp: block.timestamp,
            transactionHash: event.transactionHash,
          };
        }),
      );
      const kept = known?.entries.filter((entry) => entry.blockNumber < from) ?? [];
      return { entries: [...kept, ...added], scannedTo: latest };
    },
  });
}

// Each account value is its own query: one failing read must not blank or falsify the others.

export function useFusdBalance(account: Address | undefined) {
  const { publicClient, config } = useDeployment();
  return useQuery({
    queryKey: ['fusdBalance', account],
    enabled: account !== undefined,
    retry: 1,
    refetchInterval: REFRESH_MS,
    queryFn: () =>
      publicClient.readContract({
        address: config.token,
        abi: fixwellTestTokenAbi,
        functionName: 'balanceOf',
        args: [account ?? ETH.address],
      }),
  });
}

export function useAllowance(account: Address | undefined) {
  const { publicClient, config } = useDeployment();
  return useQuery({
    queryKey: ['allowance', account],
    enabled: account !== undefined,
    retry: 1,
    refetchInterval: REFRESH_MS,
    queryFn: () =>
      publicClient.readContract({
        address: config.token,
        abi: fixwellTestTokenAbi,
        functionName: 'allowance',
        args: [account ?? ETH.address, config.escrow],
      }),
  });
}

export function useWithdrawable(account: Address | undefined, asset: Address) {
  const { publicClient, config } = useDeployment();
  return useQuery({
    queryKey: ['withdrawable', account, asset],
    enabled: account !== undefined,
    retry: 1,
    refetchInterval: REFRESH_MS,
    queryFn: () =>
      publicClient.readContract({
        address: config.escrow,
        abi: jobEscrowAbi,
        functionName: 'withdrawable',
        args: [account ?? ETH.address, asset],
      }),
  });
}

export function useIsArbiter(account: Address | undefined) {
  const { publicClient, config } = useDeployment();
  return useQuery({
    queryKey: ['isArbiter', account],
    enabled: account !== undefined,
    retry: 1,
    refetchInterval: REFRESH_MS,
    queryFn: () =>
      publicClient.readContract({
        address: config.escrow,
        abi: jobEscrowAbi,
        functionName: 'hasRole',
        args: [ARBITER_ROLE, account ?? ETH.address],
      }),
  });
}
