import { useDeployment } from '../chain/context.ts';
import { useHistory } from '../chain/queries.ts';
import { formatDateTime } from '../lib/deadline.ts';
import { assetInfo, type Escrow } from '../lib/escrow.ts';
import { ExplorerLink } from './common.tsx';
import { EscrowActions } from './EscrowActions.tsx';

export function EscrowDetails({ escrow, now }: { escrow: Escrow; now: bigint | undefined }) {
  const { config } = useDeployment();
  const history = useHistory(escrow.id, assetInfo(escrow.asset, config.token));

  return (
    <div className="details">
      <h4>History</h4>
      {history.isPending && <p>Loading history…</p>}
      {history.isError && !history.data && <p role="status">The history is unavailable right now. The state shown above is current.</p>}
      {history.data && (
        <ol className="timeline">
          {history.data.entries.map((entry) => (
            <li key={entry.key}>
              <span>{entry.text}</span>
              <span className="hint">
                <ExplorerLink path={`tx/${entry.transactionHash}`}>
                  {entry.timestamp === undefined ? 'Transaction' : formatDateTime(entry.timestamp)}
                </ExplorerLink>
              </span>
            </li>
          ))}
        </ol>
      )}
      <EscrowActions escrow={escrow} now={now} />
    </div>
  );
}
