import { useEffect, useRef, useState } from 'react';
import { useDeployment } from '../chain/context.ts';
import { useChainTime, useEscrows } from '../chain/queries.ts';
import { useTransactions } from '../chain/transactions.ts';
import { formatAmount } from '../lib/amounts.ts';
import { formatDateTime, relativeDeadline } from '../lib/deadline.ts';
import { assetInfo, stateName, type Escrow } from '../lib/escrow.ts';
import { decodeJobReference } from '../lib/jobReference.ts';
import { Address, ReadError } from './common.tsx';
import { EscrowDetails } from './EscrowDetails.tsx';

export function StateBadge({ state }: { state: number }) {
  const name = stateName(state);
  return <span className={`badge badge-${name.toLowerCase()}`}>{name}</span>;
}

function EscrowItem({ escrow, now }: { escrow: Escrow; now: bigint | undefined }) {
  const { config } = useDeployment();
  const { transactions } = useTransactions();
  const [open, setOpen] = useState(false);
  const item = useRef<HTMLLIElement>(null);
  const heading = useRef<HTMLHeadingElement>(null);
  const id = escrow.id.toString();
  const transaction = transactions[`escrow-${id}`];
  const done = transaction?.phase === 'confirmed' ? transaction.id : undefined;

  // The button that was used is usually gone once its action succeeds.
  useEffect(() => {
    if (done === undefined) return;
    const focused = document.activeElement;
    // Leave focus alone if the person has moved on to something else.
    if (focused === null || focused === document.body || item.current?.contains(focused)) heading.current?.focus();
  }, [done]);

  return (
    <li className="card escrow" data-testid={`escrow-${id}`} ref={item}>
      <div className="row">
        <h3 ref={heading} tabIndex={-1}>
          Escrow #{id} <span className="reference">{decodeJobReference(escrow.jobId)}</span>
          <span className="sr-only">, {stateName(escrow.state)}</span>
        </h3>
        <StateBadge state={escrow.state} />
      </div>
      <p className="amount">{formatAmount(escrow.amount, assetInfo(escrow.asset, config.token))}</p>
      <dl>
        <div>
          <dt>Customer</dt>
          <dd>
            <Address value={escrow.customer} name="customer" />
          </dd>
        </div>
        <div>
          <dt>Contractor</dt>
          <dd>
            <Address value={escrow.contractor} name="contractor" />
          </dd>
        </div>
        <div>
          <dt>Deadline</dt>
          <dd>
            {formatDateTime(escrow.deadline)}
            {now !== undefined && ` (${relativeDeadline(escrow.deadline, now)})`}
          </dd>
        </div>
      </dl>
      <button
        type="button"
        className="secondary"
        aria-expanded={open}
        onClick={() => {
          setOpen(!open);
        }}
      >
        {open ? 'Hide' : 'Show'} details of #{id}
      </button>
      {open && <EscrowDetails escrow={escrow} now={now} />}
    </li>
  );
}

export function EscrowList() {
  const escrows = useEscrows();
  const time = useChainTime();
  const list = escrows.data?.pages.flatMap((page) => page.escrows);

  return (
    <section aria-labelledby="escrows-title" className="escrows">
      <h2 id="escrows-title">Escrows</h2>
      {!list && escrows.isError && (
        <ReadError what="The escrows could not be read from the network." retry={escrows.refetch} />
      )}
      {!list && !escrows.isError && <p>Loading escrows…</p>}
      {list && time.isError && !time.data && (
        <ReadError what="The chain time could not be read, so deadlines are not judged." retry={time.refetch} />
      )}
      {list && list.length === 0 && <p>No escrows yet.</p>}
      {list && (
        <ul className="list">
          {list.map((escrow) => (
            <EscrowItem key={escrow.id.toString()} escrow={escrow} now={time.data?.now} />
          ))}
        </ul>
      )}
      {list && escrows.isError && (
        <ReadError
          what={
            escrows.isFetchNextPageError
              ? 'More escrows could not be loaded.'
              : 'The list could not be refreshed and may be out of date.'
          }
          retry={escrows.isFetchNextPageError ? escrows.fetchNextPage : escrows.refetch}
        />
      )}
      {escrows.hasNextPage && !escrows.isFetchNextPageError && (
        <button
          type="button"
          className="secondary"
          disabled={escrows.isFetchingNextPage}
          onClick={() => void escrows.fetchNextPage()}
        >
          {escrows.isFetchingNextPage ? 'Loading…' : 'Load more'}
        </button>
      )}
    </section>
  );
}
