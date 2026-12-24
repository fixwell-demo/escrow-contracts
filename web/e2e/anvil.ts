// A throwaway Anvil node: the binary from the PATH when there is one, otherwise Docker.
import { spawn, spawnSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { createServer } from 'node:net';
import { setTimeout as sleep } from 'node:timers/promises';

const IMAGE = 'ghcr.io/foundry-rs/foundry:v1.11.0';

export interface Node {
  rpcUrl: string;
  stop: () => void;
}

function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const server = createServer();
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const address = server.address();
      server.close(() => {
        if (address && typeof address === 'object') resolve(address.port);
        else reject(new Error('No free port'));
      });
    });
  });
}

function launch(port: number): () => void {
  if (spawnSync('anvil', ['--version'], { stdio: 'ignore' }).status === 0) {
    const child = spawn('anvil', ['--host', '127.0.0.1', '--port', String(port)], { stdio: 'ignore' });
    return () => {
      child.kill('SIGTERM');
    };
  }
  const name = `fixwell-web-anvil-${randomBytes(4).toString('hex')}`;
  const run = spawnSync(
    'docker',
    ['run', '--detach', '--rm', '--init', '--name', name, '--publish', `127.0.0.1:${port}:8545`, IMAGE,
      'anvil --host 0.0.0.0 --port 8545'],
    { encoding: 'utf8' },
  );
  if (run.status !== 0) throw new Error(`Could not start Anvil in Docker: ${run.stderr}`);
  return () => {
    spawnSync('docker', ['rm', '--force', name], { stdio: 'ignore' });
  };
}

async function isUp(rpcUrl: string): Promise<boolean> {
  try {
    const response = await fetch(rpcUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_chainId', params: [] }),
    });
    return response.ok;
  } catch {
    return false;
  }
}

export async function startAnvil(): Promise<Node> {
  const port = await freePort();
  const kill = launch(port);
  let stopped = false;
  const stop = () => {
    if (stopped) return;
    stopped = true;
    process.off('exit', stop);
    kill();
  };
  // Covers a runner that exits without reaching the fixture's teardown.
  process.on('exit', stop);

  const rpcUrl = `http://127.0.0.1:${port}`;
  for (let attempt = 0; attempt < 150; attempt += 1) {
    if (await isUp(rpcUrl)) return { rpcUrl, stop };
    await sleep(200);
  }
  stop();
  throw new Error('Anvil did not answer within 30 seconds');
}
