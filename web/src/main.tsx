import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { WagmiProvider } from 'wagmi';
import { App } from './App.tsx';
import { DeploymentContext } from './chain/context.ts';
import { createDeployment } from './chain/setup.ts';
import { NotConnected } from './components/NotConnected.tsx';
import { parseConfig, type ConfigResult } from './lib/config.ts';
import './styles.css';

async function loadConfig(): Promise<ConfigResult> {
  try {
    const response = await fetch('/config.json', { cache: 'no-store' });
    if (!response.ok) return { ok: false, error: `config.json could not be loaded (HTTP ${response.status})` };
    return parseConfig(await response.json());
  } catch {
    return { ok: false, error: 'config.json is missing or is not valid JSON' };
  }
}

async function start(): Promise<void> {
  const container = document.getElementById('root');
  if (!container) throw new Error('The page has no #root element');
  const root = createRoot(container);
  const result = await loadConfig();

  if (!result.ok) {
    root.render(<NotConnected reason={result.error} />);
    return;
  }
  const deployment = createDeployment(result.config);
  root.render(
    <StrictMode>
      <WagmiProvider config={deployment.wagmiConfig}>
        <QueryClientProvider client={new QueryClient()}>
          <DeploymentContext value={deployment}>
            <App />
          </DeploymentContext>
        </QueryClientProvider>
      </WagmiProvider>
    </StrictMode>,
  );
}

void start();
