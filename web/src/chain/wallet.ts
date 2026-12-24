import { useConnection } from 'wagmi';
import { useDeployment } from './context.ts';

/** `account` is set once connected; `ready` only when the wallet is also on the right chain. */
export function useWallet() {
  const { chain } = useDeployment();
  const { address, chainId, status } = useConnection();
  const account = status === 'connected' ? address : undefined;
  return { account, wrongChain: account !== undefined && chainId !== chain.id, ready: account !== undefined && chainId === chain.id };
}
