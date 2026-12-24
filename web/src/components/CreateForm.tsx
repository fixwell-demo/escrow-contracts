import { useState, type SyntheticEvent } from 'react';
import { simulateContract, writeContract } from 'wagmi/actions';
import { fixwellTestTokenAbi } from '../abi/fixwellTestToken.ts';
import { escrowCallAbi } from '../chain/abi.ts';
import { useDeployment } from '../chain/context.ts';
import { readChainTime, useAllowance, useChainTime } from '../chain/queries.ts';
import { useTransactions } from '../chain/transactions.ts';
import { useWallet } from '../chain/wallet.ts';
import { parseAddress } from '../lib/address.ts';
import { formatAmount, parseAmount } from '../lib/amounts.ts';
import {
  clockWarning,
  computeDeadline,
  formatDateTime,
  minimumMinutes,
  parseMinutes,
} from '../lib/deadline.ts';
import { ETH, fusd } from '../lib/escrow.ts';
import { encodeJobReference } from '../lib/jobReference.ts';
import { Field, fieldProps, ReadError, TransactionStatus } from './common.tsx';

export function CreateForm() {
  const deployment = useDeployment();
  const { config, wagmiConfig } = deployment;
  const { account, ready } = useWallet();
  const allowance = useAllowance(account);
  const time = useChainTime();
  const { run, isLocked } = useTransactions();
  const [contractorText, setContractor] = useState('');
  const [assetKey, setAsset] = useState<'eth' | 'fusd'>('eth');
  const [amountText, setAmount] = useState('');
  const [minutesText, setMinutes] = useState('1440');
  const [referenceText, setReference] = useState('');
  const [submitted, setSubmitted] = useState(false);

  const asset = assetKey === 'eth' ? ETH : fusd(config.token);
  const contractor = parseAddress(contractorText);
  const amount = parseAmount(amountText, asset.decimals);
  const minimum = minimumMinutes(config.chainId);
  const minutes = parseMinutes(minutesText, minimum);
  const reference = encodeJobReference(referenceText);
  const errorOf = (result: { ok: true } | { ok: false; error: string }) =>
    submitted && !result.ok ? result.error : undefined;

  const valid = contractor.ok && amount.ok && minutes.ok && reference.ok;
  const needsToken = assetKey === 'fusd';
  const approved = valid && allowance.data !== undefined && allowance.data >= amount.value;
  // Which step comes next is unknown until the allowance has been read.
  const allowanceUnknown = needsToken && account !== undefined && allowance.data === undefined;
  const disabled = !ready || isLocked('create') || (valid && allowanceUnknown);
  const deadline = minutes.ok && time.data ? computeDeadline(minutes.value, time.data.now) : undefined;
  const skew = time.data ? clockWarning(time.data.wallClock, time.data.now) : undefined;

  const approve = () => {
    setSubmitted(true);
    if (!valid) return;
    void run('create', `Approve ${formatAmount(amount.value, asset)}`, async () => {
      const { request } = await simulateContract(wagmiConfig, {
        address: config.token,
        abi: fixwellTestTokenAbi,
        functionName: 'approve',
        args: [config.escrow, amount.value],
        account,
        chainId: config.chainId,
      });
      return writeContract(wagmiConfig, request);
    });
  };

  const create = (event: SyntheticEvent) => {
    event.preventDefault();
    setSubmitted(true);
    // Pressing Enter before the approval must not send a transaction bound to fail.
    if (!valid || disabled || (needsToken && !approved)) return;
    void run('create', `Create escrow of ${formatAmount(amount.value, asset)}`, async () => {
      const until = computeDeadline(minutes.value, await readChainTime(deployment));
      const { request } = await simulateContract(wagmiConfig, {
        address: config.escrow,
        abi: escrowCallAbi,
        functionName: 'create',
        args: [contractor.value, asset.address, amount.value, until, reference.value],
        value: needsToken ? 0n : amount.value,
        account,
        chainId: config.chainId,
        blockTag: 'pending',
      });
      return writeContract(wagmiConfig, request);
    });
  };

  return (
    <section className="card" aria-labelledby="create-title">
      <h2 id="create-title">Create an escrow</h2>
      <p className="hint">You become the customer and pay the deposit now.</p>
      <form onSubmit={create} noValidate>
        <Field
          id="contractor"
          label="Contractor address"
          error={errorOf(contractor)}
          hint="Use your own address to walk the whole flow with one wallet."
        >
          <input
            {...fieldProps('contractor', errorOf(contractor), true)}
            className="mono"
            autoComplete="off"
            spellCheck={false}
            value={contractorText}
            onChange={(event) => {
              setContractor(event.target.value);
            }}
          />
          <button
            type="button"
            className="secondary"
            disabled={!account}
            onClick={() => {
              if (account) setContractor(account);
            }}
          >
            Use my own address
          </button>
        </Field>
        <Field id="asset" label="Asset">
          <select
            id="asset"
            value={assetKey}
            onChange={(event) => {
              setAsset(event.target.value === 'fusd' ? 'fusd' : 'eth');
            }}
          >
            <option value="eth">ETH</option>
            <option value="fusd">fUSD</option>
          </select>
        </Field>
        <Field id="amount" label={`Amount (${asset.symbol})`} error={errorOf(amount)}>
          <input
            {...fieldProps('amount', errorOf(amount))}
            inputMode="decimal"
            autoComplete="off"
            value={amountText}
            onChange={(event) => {
              setAmount(event.target.value);
            }}
          />
        </Field>
        <Field
          id="minutes"
          label="Deadline (minutes from now)"
          error={errorOf(minutes)}
          hint={
            deadline === undefined
              ? `At least ${minimum} minutes.`
              : `Unconfirmed work can be refunded from about ${formatDateTime(deadline)}.`
          }
        >
          <input
            {...fieldProps('minutes', errorOf(minutes), true)}
            inputMode="numeric"
            autoComplete="off"
            value={minutesText}
            onChange={(event) => {
              setMinutes(event.target.value);
            }}
          />
        </Field>
        {skew && <p className="warning">{skew}</p>}
        {time.isError && !time.data && (
          <ReadError what="The chain time could not be read." retry={time.refetch} />
        )}
        <Field id="reference" label="Job reference" error={errorOf(reference)} hint="Up to 31 bytes. It is public on-chain.">
          <input
            {...fieldProps('reference', errorOf(reference), true)}
            autoComplete="off"
            value={referenceText}
            onChange={(event) => {
              setReference(event.target.value);
            }}
          />
        </Field>
        {allowanceUnknown && !allowance.isError && <p className="hint">Reading the current approval…</p>}
        {allowanceUnknown && allowance.isError && (
          <ReadError what="The current fUSD approval could not be read." retry={allowance.refetch} />
        )}
        <div className="buttons">
          {needsToken && (
            <button type="button" disabled={disabled || approved} onClick={approve}>
              Step 1 of 2: Approve fUSD
            </button>
          )}
          <button type="submit" disabled={disabled || (needsToken && valid && !approved)}>
            {needsToken ? 'Step 2 of 2: Create escrow' : 'Create escrow'}
          </button>
        </div>
      </form>
      {!account && <p className="hint">Connect a wallet to create an escrow.</p>}
      <TransactionStatus scope="create" />
    </section>
  );
}
