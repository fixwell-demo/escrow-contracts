import { useQueryClient } from '@tanstack/react-query';
import { createContext, useCallback, useContext, useMemo, useRef, useState } from 'react';
import type { Hex, ReplacementReturnType } from 'viem';
import { errorMessage, revertReason } from '../lib/errors.ts';
import {
  isLocked,
  transition,
  type ReplacementReason,
  type TransactionEvent,
  type Transactions,
} from '../lib/txState.ts';
import { useDeployment } from './context.ts';

/** How long one wait lasts before the outcome is reported as unknown. */
const RECEIPT_TIMEOUT_MS = 90_000;
const FIRST_RETRY_MS = 2_000;
const MAX_RETRY_MS = 30_000;

/** `send` simulates and then submits, returning the transaction hash. */
export type Run = (scope: string, label: string, send: () => Promise<Hex>) => Promise<void>;

export interface TransactionControls {
  transactions: Transactions;
  run: Run;
  isLocked: (scope: string) => boolean;
  /** Unlocks a scope whose transaction is still unconfirmed. */
  release: (scope: string) => void;
}

export const TransactionContext = createContext<TransactionControls | null>(null);

export function useTransactions(): TransactionControls {
  const controls = useContext(TransactionContext);
  if (!controls) throw new Error('No transaction context');
  return controls;
}

export function useTransactionState(): TransactionControls {
  const { publicClient } = useDeployment();
  const queryClient = useQueryClient();
  const [transactions, setTransactions] = useState<Transactions>({});
  // State updates are not visible to a second click in the same frame.
  const latest = useRef<Transactions>({});
  const lastId = useRef(0);

  const dispatch = useCallback((event: TransactionEvent) => {
    latest.current = transition(latest.current, event);
    setTransactions(latest.current);
  }, []);

  const track = useCallback(
    async (id: number, scope: string, submitted: Hex) => {
      // The sender and nonce let a replacement be found even after the original is dropped.
      const lookUp = () =>
        publicClient
          .getTransaction({ hash: submitted })
          .then(({ from, nonce, to, value, input }) => ({ from, nonce, to, value, input }))
          .catch(() => undefined);
      let sent = await lookUp();

      for (let delay = FIRST_RETRY_MS; ; delay = Math.min(delay * 2, MAX_RETRY_MS)) {
        const seen: { replacement?: ReplacementReason } = {};
        try {
          const receipt = await publicClient.waitForTransactionReceipt({
            hash: submitted,
            timeout: RECEIPT_TIMEOUT_MS,
            ...(sent ? { replacement: sent } : {}),
            onReplaced: ({ reason }: ReplacementReturnType) => {
              seen.replacement = reason;
            },
          });
          let reason: string | undefined;
          if (receipt.status === 'reverted') {
            // Receipts carry no reason, so the call is run again at the block it failed in.
            try {
              const failed = await publicClient.getTransaction({ hash: receipt.transactionHash });
              await publicClient.call({
                account: failed.from,
                to: failed.to,
                data: failed.input,
                value: failed.value,
                blockNumber: receipt.blockNumber,
              });
            } catch (error) {
              reason = revertReason(error);
            }
          }
          await queryClient.invalidateQueries();
          dispatch({
            type: 'mined',
            id,
            scope,
            hash: receipt.transactionHash,
            status: receipt.status,
            ...(seen.replacement ? { replacement: seen.replacement } : {}),
            ...(reason ? { revertReason: reason } : {}),
          });
          return;
        } catch {
          // A timeout or a transport error says nothing about the transaction itself.
          dispatch({ type: 'waitFailed', id, scope });
          await new Promise((resolve) => setTimeout(resolve, delay));
          sent ??= await lookUp();
        }
      }
    },
    [publicClient, queryClient, dispatch],
  );

  const run = useCallback<Run>(
    async (scope, label, send) => {
      if (isLocked(latest.current, scope)) return;
      const id = (lastId.current += 1);
      dispatch({ type: 'start', id, scope, label });
      let hash: Hex;
      try {
        hash = await send();
      } catch (error) {
        dispatch({ type: 'sendFailed', id, scope, message: errorMessage(error) });
        return;
      }
      dispatch({ type: 'submitted', id, scope, hash });
      await track(id, scope, hash);
    },
    [dispatch, track],
  );

  const release = useCallback(
    (scope: string) => {
      const current = latest.current[scope];
      if (current) dispatch({ type: 'release', id: current.id, scope });
    },
    [dispatch],
  );

  return useMemo(
    () => ({ transactions, run, release, isLocked: (scope: string) => isLocked(transactions, scope) }),
    [transactions, run, release],
  );
}
