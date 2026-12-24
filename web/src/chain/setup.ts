import { createPublicClient, defineChain, http, type Chain, type PublicClient } from 'viem';
import { createConfig, injected, type Config } from 'wagmi';
import type { AppConfig } from '../lib/config.ts';

export interface Deployment {
  config: AppConfig;
  chain: Chain;
  publicClient: PublicClient;
  wagmiConfig: Config;
}

export function createDeployment(config: AppConfig): Deployment {
  const chain: Chain = defineChain({
    id: config.chainId,
    name: config.chainName,
    nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
    rpcUrls: { default: { http: [config.rpcUrl] } },
    ...(config.explorerUrl ? { blockExplorers: { default: { name: 'Explorer', url: config.explorerUrl } } } : {}),
    testnet: true,
  });
  // JSON-RPC batching instead of multicall: a fresh local chain has no multicall contract.
  const transport = http(config.rpcUrl, { batch: true });
  return {
    config,
    chain,
    publicClient: createPublicClient({ chain, transport, pollingInterval: 1_000 }),
    wagmiConfig: createConfig({
      chains: [chain],
      connectors: [injected()],
      multiInjectedProviderDiscovery: false,
      transports: { [chain.id]: transport },
    }),
  };
}
