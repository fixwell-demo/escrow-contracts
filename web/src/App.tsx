import { TransactionContext, useTransactionState } from './chain/transactions.ts';
import { CreateForm } from './components/CreateForm.tsx';
import { EscrowList } from './components/EscrowList.tsx';
import { Faucet } from './components/Faucet.tsx';
import { Header } from './components/Header.tsx';
import { NetworkLine } from './components/NetworkLine.tsx';
import { WalletBar } from './components/WalletBar.tsx';
import { Withdraw } from './components/Withdraw.tsx';

export function App() {
  const controls = useTransactionState();
  return (
    <TransactionContext value={controls}>
      <Header />
      <main>
        <NetworkLine />
        <WalletBar />
        <div className="columns">
          <EscrowList />
          <div className="side">
            <CreateForm />
            <Withdraw />
            <Faucet />
          </div>
        </div>
      </main>
    </TransactionContext>
  );
}
