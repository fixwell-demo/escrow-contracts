import { useDeployment } from '../chain/context.ts';
import { Address } from './common.tsx';

export function NetworkLine() {
  const { config } = useDeployment();
  return (
    <dl className="network">
      <div>
        <dt>Network</dt>
        <dd>{config.chainName}</dd>
      </div>
      <div>
        <dt>Escrow contract</dt>
        <dd>
          <Address value={config.escrow} name="escrow contract" />
        </dd>
      </div>
      <div>
        <dt>fUSD token</dt>
        <dd>
          <Address value={config.token} name="token" />
        </dd>
      </div>
    </dl>
  );
}
