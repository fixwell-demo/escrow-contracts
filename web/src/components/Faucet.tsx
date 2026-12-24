import { simulateContract, writeContract } from 'wagmi/actions';
import { fixwellTestTokenAbi } from '../abi/fixwellTestToken.ts';
import { useDeployment } from '../chain/context.ts';
import { useFusdBalance } from '../chain/queries.ts';
import { useTransactions } from '../chain/transactions.ts';
import { useWallet } from '../chain/wallet.ts';
import { formatAmount } from '../lib/amounts.ts';
import { fusd } from '../lib/escrow.ts';
import { ReadError, TransactionStatus } from './common.tsx';

const FAUCET_AMOUNT = 1_000_000_000n; // 1,000 fUSD

export function Faucet() {
  const { config, wagmiConfig } = useDeployment();
  const { account, ready } = useWallet();
  const balance = useFusdBalance(account);
  const { run, isLocked } = useTransactions();

  const mint = () => {
    if (account === undefined) return;
    void run('faucet', 'Mint 1,000 test fUSD', async () => {
      const { request } = await simulateContract(wagmiConfig, {
        address: config.token,
        abi: fixwellTestTokenAbi,
        functionName: 'mint',
        args: [account, FAUCET_AMOUNT],
        account,
        chainId: config.chainId,
      });
      return writeContract(wagmiConfig, request);
    });
  };

  return (
    <section className="card" aria-labelledby="faucet-title">
      <h2 id="faucet-title">Test tokens</h2>
      <p>fUSD is a valueless test token.</p>
      {account && balance.data !== undefined && <p>Your balance: {formatAmount(balance.data, fusd(config.token))}</p>}
      {account && balance.data === undefined && !balance.isError && <p className="hint">Reading your balance…</p>}
      {account && balance.data === undefined && balance.isError && (
        <ReadError what="Your fUSD balance could not be read." retry={balance.refetch} />
      )}
      <button type="button" disabled={!ready || isLocked('faucet')} onClick={mint}>
        Get 1,000 test fUSD
      </button>
      {!account && <p className="hint">Connect a wallet to get test tokens.</p>}
      <TransactionStatus scope="faucet" />
    </section>
  );
}
