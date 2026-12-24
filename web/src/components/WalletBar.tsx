import { useConnect, useConnectors, useDisconnect, useSwitchChain } from 'wagmi';
import { useDeployment } from '../chain/context.ts';
import { useWallet } from '../chain/wallet.ts';
import { errorMessage } from '../lib/errors.ts';
import { Address } from './common.tsx';

function walletError(error: Error | null): string | null {
  if (!error) return null;
  if (error.name === 'ProviderNotFoundError') return 'No browser wallet was found. You can still read the escrows below.';
  return errorMessage(error);
}

export function WalletBar() {
  const { chain } = useDeployment();
  const { account, wrongChain } = useWallet();
  const connectors = useConnectors();
  const connect = useConnect();
  const disconnect = useDisconnect();
  const switchChain = useSwitchChain();
  const [connector] = connectors;
  const message = walletError(connect.error) ?? walletError(switchChain.error);

  return (
    <section className="card wallet" aria-labelledby="wallet-title">
      <h2 id="wallet-title">Wallet</h2>
      {account ? (
        <div className="row">
          <span>
            Connected: <Address value={account} name="wallet" />
          </span>
          <button
            type="button"
            className="secondary"
            onClick={() => {
              disconnect.mutate();
            }}
          >
            Disconnect
          </button>
        </div>
      ) : (
        <div className="row">
          <span>No wallet is needed to read the escrows.</span>
          <button
            type="button"
            disabled={!connector || connect.isPending}
            onClick={() => {
              if (connector) connect.mutate({ connector });
            }}
          >
            Connect wallet
          </button>
        </div>
      )}
      <div aria-live="polite">
        {wrongChain && (
          <div className="row warning">
            <span>Your wallet is on another network. Actions are off until it matches.</span>
            <button
              type="button"
              disabled={switchChain.isPending}
              onClick={() => {
                switchChain.mutate({ chainId: chain.id });
              }}
            >
              Switch to {chain.name}
            </button>
          </div>
        )}
        {message && <p className="error">{message}</p>}
      </div>
    </section>
  );
}
