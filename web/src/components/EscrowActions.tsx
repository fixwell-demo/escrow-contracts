import { useState, type SyntheticEvent } from 'react';
import { simulateContract, writeContract } from 'wagmi/actions';
import { escrowCallAbi } from '../chain/abi.ts';
import { useDeployment } from '../chain/context.ts';
import { useIsArbiter } from '../chain/queries.ts';
import { useTransactions } from '../chain/transactions.ts';
import { useWallet } from '../chain/wallet.ts';
import { availableActions, isSettled, SETTLED_REASON, type ActionName } from '../lib/actions.ts';
import { formatAmount } from '../lib/amounts.ts';
import { formatDateTime } from '../lib/deadline.ts';
import { assetInfo, type Escrow } from '../lib/escrow.ts';
import { parsePercentToBps, splitByBps } from '../lib/split.ts';
import { Field, fieldProps, ReadError, TransactionStatus } from './common.tsx';

const LABELS: Record<ActionName, string> = {
  confirm: 'Confirm work',
  release: 'Release payment',
  refund: 'Refund',
  dispute: 'Open dispute',
  resolve: 'Resolve dispute',
};

export function EscrowActions({ escrow, now }: { escrow: Escrow; now: bigint | undefined }) {
  const { config, wagmiConfig } = useDeployment();
  const { account, ready } = useWallet();
  const arbiter = useIsArbiter(account);
  const { run, isLocked } = useTransactions();
  const scope = `escrow-${escrow.id.toString()}`;
  const statuses = availableActions(escrow, account, now, arbiter.data, formatDateTime);
  const unavailable = statuses.flatMap((status) => (status.allowed ? [] : [status]));
  const allowed = statuses.filter((status) => status.allowed).map((status) => status.action);
  const disabled = !ready || isLocked(scope);

  const send = (action: Exclude<ActionName, 'resolve'>) =>
    void run(scope, `${LABELS[action]} for escrow #${escrow.id.toString()}`, async () => {
      const { request } = await simulateContract(wagmiConfig, {
        address: config.escrow,
        abi: escrowCallAbi,
        functionName: action,
        args: [escrow.id],
        account,
        chainId: config.chainId,
        // Judge time-dependent rules against the next block, not the last one.
        blockTag: 'pending',
      });
      return writeContract(wagmiConfig, request);
    });

  return (
    <div className="actions">
      <h4>Actions</h4>
      {isSettled(escrow.state) ? (
        <p className="hint">{SETTLED_REASON}</p>
      ) : account === undefined ? (
        <p className="hint">Connect a wallet to act on this escrow.</p>
      ) : (
        <>
          <div className="buttons">
            {allowed.map((action) =>
              action === 'resolve' ? null : (
                <button
                  key={action}
                  type="button"
                  disabled={disabled}
                  onClick={() => {
                    send(action);
                  }}
                >
                  {LABELS[action]}
                </button>
              ),
            )}
          </div>
          {arbiter.isError && arbiter.data === undefined && !isSettled(escrow.state) && (
            <ReadError what="The arbiter role of this account could not be read." retry={arbiter.refetch} />
          )}
          {allowed.includes('resolve') && <ResolveForm escrow={escrow} scope={scope} />}
          <ul className="unavailable">
            {unavailable.map((status) => (
              <li key={status.action}>
                <strong>{LABELS[status.action]}:</strong> {status.reason}
              </li>
            ))}
          </ul>
        </>
      )}
      <TransactionStatus scope={scope} />
    </div>
  );
}

function ResolveForm({ escrow, scope }: { escrow: Escrow; scope: string }) {
  const { config, wagmiConfig } = useDeployment();
  const { account, ready } = useWallet();
  const { run, isLocked } = useTransactions();
  const [percent, setPercent] = useState('');
  const [submitted, setSubmitted] = useState(false);
  const bps = parsePercentToBps(percent);
  const error = !bps.ok && (submitted || percent !== '') ? bps.error : undefined;
  const asset = assetInfo(escrow.asset, config.token);
  const split = bps.ok ? splitByBps(escrow.amount, bps.value) : undefined;
  const id = `share-${escrow.id.toString()}`;

  const submit = (event: SyntheticEvent) => {
    event.preventDefault();
    setSubmitted(true);
    if (!bps.ok) return;
    void run(scope, `Resolve dispute for escrow #${escrow.id.toString()}`, async () => {
      const { request } = await simulateContract(wagmiConfig, {
        address: config.escrow,
        abi: escrowCallAbi,
        functionName: 'resolve',
        args: [escrow.id, bps.value],
        account,
        chainId: config.chainId,
      });
      return writeContract(wagmiConfig, request);
    });
  };

  return (
    <form onSubmit={submit} noValidate>
      <Field id={id} label="Contractor share (%)" error={error}>
        <input
          {...fieldProps(id, error)}
          inputMode="decimal"
          autoComplete="off"
          value={percent}
          onChange={(event) => {
            setPercent(event.target.value);
          }}
        />
      </Field>
      <p aria-live="polite" className="hint">
        {split &&
          `Contractor gets ${formatAmount(split.toContractor, asset)}; customer gets ${formatAmount(split.toCustomer, asset)}.`}
      </p>
      <button type="submit" disabled={!ready || isLocked(scope)}>
        Resolve dispute
      </button>
    </form>
  );
}
