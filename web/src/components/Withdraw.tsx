import type { Address as ViemAddress } from 'viem';
import { simulateContract, writeContract } from 'wagmi/actions';
import { escrowCallAbi } from '../chain/abi.ts';
import { useDeployment } from '../chain/context.ts';
import { useWithdrawable } from '../chain/queries.ts';
import { useTransactions } from '../chain/transactions.ts';
import { useWallet } from '../chain/wallet.ts';
import { formatAmount } from '../lib/amounts.ts';
import { ETH, fusd, type AssetInfo } from '../lib/escrow.ts';
import { ReadError, TransactionStatus } from './common.tsx';

export function Withdraw() {
  const { config, wagmiConfig } = useDeployment();
  const { account, ready } = useWallet();
  const { run, isLocked } = useTransactions();

  const withdraw = (asset: AssetInfo) =>
    void run('withdraw', `Withdraw ${asset.symbol}`, async () => {
      const { request } = await simulateContract(wagmiConfig, {
        address: config.escrow,
        abi: escrowCallAbi,
        functionName: 'withdraw',
        args: [asset.address],
        account,
        chainId: config.chainId,
      });
      return writeContract(wagmiConfig, request);
    });

  return (
    <section className="card" aria-labelledby="withdraw-title">
      <h2 id="withdraw-title">Withdraw</h2>
      <p className="hint">Settled escrows are credited here. Nothing is sent until you withdraw.</p>
      {!account && <p className="hint">Connect a wallet to see your balance.</p>}
      {account && (
        <ul className="balances">
          {[ETH, fusd(config.token)].map((asset) => (
            <Balance
              key={asset.symbol}
              account={account}
              asset={asset}
              disabled={!ready || isLocked('withdraw')}
              withdraw={withdraw}
            />
          ))}
        </ul>
      )}
      <TransactionStatus scope="withdraw" />
    </section>
  );
}

function Balance({
  account,
  asset,
  disabled,
  withdraw,
}: {
  account: ViemAddress;
  asset: AssetInfo;
  disabled: boolean;
  withdraw: (asset: AssetInfo) => void;
}) {
  const balance = useWithdrawable(account, asset.address);
  if (balance.data === undefined) {
    return (
      <li>
        {balance.isError ? (
          <ReadError what={`Your ${asset.symbol} balance could not be read.`} retry={balance.refetch} />
        ) : (
          <p className="hint">Reading your {asset.symbol} balance…</p>
        )}
      </li>
    );
  }
  return (
    <li className="row">
      <span data-testid={`withdrawable-${asset.symbol}`}>{formatAmount(balance.data, asset)}</span>
      <button
        type="button"
        disabled={disabled || balance.data === 0n}
        onClick={() => {
          withdraw(asset);
        }}
      >
        Withdraw {asset.symbol}
      </button>
    </li>
  );
}
