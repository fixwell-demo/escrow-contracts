// Runs the image's start script (05-runtime-config.sh) with the local `sh` and gives the
// config.json it writes to the page's own parser. scripts/smoke-image.sh checks the same
// fixtures against the script as it runs inside the image.
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { parseConfig } from '../src/lib/config.ts';

const here = import.meta.dirname;
const script = join(here, '05-runtime-config.sh');
const template = join(here, 'site.conf.template');
const committedConfig = join(here, '../public/config.json');

// Put in every refused value that has room for it: no message may repeat it.
const MARKER = 'kept-out-of-the-logs';

let out: string;
beforeEach(() => {
  out = mkdtempSync(join(tmpdir(), 'runtime-config-'));
});
afterEach(() => {
  rmSync(out, { recursive: true, force: true });
});

function run(env: Record<string, string>, source = committedConfig) {
  const result = spawnSync('sh', [script, source, out, template], {
    env: { PATH: process.env.PATH, ...env },
    encoding: 'utf8',
  });
  return { status: result.status, log: result.stdout + result.stderr };
}

// The lines of an env file as `docker run --env-file` reads them.
function readEnvFile(file: string): Record<string, string> {
  const env: Record<string, string> = {};
  for (const line of readFileSync(file, 'utf8').split('\n')) {
    const at = line.indexOf('=');
    if (line.startsWith('#') || at < 1) continue;
    env[line.slice(0, at)] = line.slice(at + 1);
  }
  return env;
}

function written(): unknown {
  return JSON.parse(readFileSync(join(out, 'config.json'), 'utf8'));
}

function connectSrc(): string | undefined {
  return /; connect-src ([^;]*);/.exec(readFileSync(join(out, 'site.conf'), 'utf8'))?.[1];
}

function fixture(name: string) {
  return {
    env: readEnvFile(join(here, 'testdata', `${name}.env`)),
    expected: JSON.parse(readFileSync(join(here, 'testdata', `${name}.json`), 'utf8')) as Record<string, unknown>,
  };
}

describe('with no deployment variable', () => {
  it('copies the committed not-deployed file and lets the page connect to itself only', () => {
    expect(run({}).status).toBe(0);
    expect(readFileSync(join(out, 'config.json'), 'utf8')).toBe(readFileSync(committedConfig, 'utf8'));
    expect(parseConfig(written()).ok).toBe(false);
    expect(connectSrc()).toBe("'self'");
  });

  it('treats deploy/.env.example as committed, every line empty, the same way', () => {
    const env = readEnvFile(join(here, '../../deploy/.env.example'));
    expect(Object.keys(env).sort()).toEqual(
      ['CHAIN_ID', 'CHAIN_NAME', 'DEPLOY_BLOCK', 'ESCROW_ADDRESS', 'EXPLORER_URL', 'RPC_URL', 'TOKEN_ADDRESS'].sort(),
    );
    expect(run(env).status).toBe(0);
    expect(readFileSync(join(out, 'config.json'), 'utf8')).toBe(readFileSync(committedConfig, 'utf8'));
    expect(connectSrc()).toBe("'self'");
  });

  it('copies a mounted file as it is and adds RPC_ORIGIN to connect-src', () => {
    const mounted = join(here, 'testdata', 'anvil.json');
    expect(run({ RPC_ORIGIN: 'http://127.0.0.1:8545' }, mounted).status).toBe(0);
    expect(readFileSync(join(out, 'config.json'), 'utf8')).toBe(readFileSync(mounted, 'utf8'));
    expect(connectSrc()).toBe("'self' http://127.0.0.1:8545");
  });

  it('stops when there is no file to copy', () => {
    const { status, log } = run({}, join(out, 'missing.json'));
    expect(status).not.toBe(0);
    expect(log).toContain('runtime-config: ERROR: there is no readable');
    expect(existsSync(join(out, 'site.conf'))).toBe(false);
  });
});

describe('with deployment variables', () => {
  it.each([
    ['sepolia', "'self' https://rpc.example.test"],
    ['anvil', "'self' http://127.0.0.1:8545"],
  ])('%s: writes the expected file, which the page accepts', (name, connect) => {
    const { env, expected } = fixture(name);
    expect(run(env).status).toBe(0);
    expect(written()).toEqual(expected);
    expect(parseConfig(written())).toEqual({ ok: true, config: expected });
    expect(connectSrc()).toBe(connect);
  });

  it('without addresses: writes nulls, which the page reads as not deployed and nothing else', () => {
    const { env, expected } = fixture('sepolia-no-addresses');
    expect(run(env).status).toBe(0);
    expect(written()).toEqual(expected);
    expect(expected.escrow).toBeNull();
    expect(expected.token).toBeNull();
    expect(parseConfig(written())).toEqual({ ok: false, error: 'escrow must be a contract address' });
    // Every other field is one the page accepts.
    const { escrow, token } = fixture('sepolia').expected;
    expect(parseConfig({ ...expected, escrow, token }).ok).toBe(true);
    expect(connectSrc()).toBe("'self' https://rpc.example.test");
  });

  it('takes the largest block number the page accepts', () => {
    const { env } = fixture('sepolia');
    expect(run({ ...env, DEPLOY_BLOCK: '999999999999999' }).status).toBe(0);
    const result = parseConfig(written());
    expect(result.ok && result.config.deployBlock).toBe(999999999999999);
  });

  it('accepts an RPC_ORIGIN that is the origin of RPC_URL', () => {
    const { env } = fixture('sepolia');
    expect(run({ ...env, RPC_ORIGIN: 'https://rpc.example.test' }).status).toBe(0);
    expect(connectSrc()).toBe("'self' https://rpc.example.test");
  });
});

describe('refuses', () => {
  const base = fixture('sepolia').env;
  const url = `https://${MARKER}.example.test`;
  const address = '0x5fbdb2315678afecb367f032d93f642f64180aa3';

  it.each<[string, string, Record<string, string>]>([
    ['another chain', 'CHAIN_ID', { CHAIN_ID: '1' }],
    ['a chain id with more after it', 'CHAIN_ID', { CHAIN_ID: `11155111${MARKER}` }],
    ['a chain id in hexadecimal', 'CHAIN_ID', { CHAIN_ID: '0x7a69' }],
    ['a missing chain id', 'CHAIN_ID', { CHAIN_ID: '' }],
    ['a missing RPC URL', 'RPC_URL', { RPC_URL: '' }],
    ['an RPC URL with credentials', 'RPC_URL', { RPC_URL: `https://user:${MARKER}@rpc.example.test` }],
    ['an RPC URL with a query', 'RPC_URL', { RPC_URL: `${url}/?key=1` }],
    ['an RPC URL with a fragment', 'RPC_URL', { RPC_URL: `${url}/#a` }],
    ['an RPC URL with another scheme', 'RPC_URL', { RPC_URL: `wss://${MARKER}.example.test` }],
    ['an RPC URL with no scheme', 'RPC_URL', { RPC_URL: `${MARKER}.example.test` }],
    ['an RPC URL with no host', 'RPC_URL', { RPC_URL: `https:///${MARKER}` }],
    ['an RPC URL with a port out of range', 'RPC_URL', { RPC_URL: `${url}:65536` }],
    ['an RPC URL with an empty port', 'RPC_URL', { RPC_URL: `${url}:/` }],
    ['an RPC URL with a numeric host that is not an address', 'RPC_URL', { RPC_URL: 'http://127.0.0.256:8545' }],
    ['an RPC URL with a host ending in a number', 'RPC_URL', { RPC_URL: `http://${MARKER}.1` }],
    ['an RPC URL with a wildcard', 'RPC_URL', { RPC_URL: `https://*.${MARKER}.example.test` }],
    ['an RPC URL with an IPv6 literal', 'RPC_URL', { RPC_URL: 'http://[::1]:8545' }],
    ['an RPC URL with a double quote', 'RPC_URL', { RPC_URL: `${url}/","escrow":"0x00` }],
    ['an RPC URL with a single quote and a directive', 'RPC_URL', { RPC_URL: `${url}'; script-src *` }],
    ['an RPC URL with a semicolon', 'RPC_URL', { RPC_URL: `${url};` }],
    ['an RPC URL with a line break', 'RPC_URL', { RPC_URL: `${url}\nhttps://other.example.test` }],
    ['an RPC URL with a command substitution', 'RPC_URL', { RPC_URL: `${url}/$(id)` }],
    ['an RPC URL with a variable', 'RPC_URL', { RPC_URL: `${url}/\${HOME}` }],
    ['an RPC URL with a backslash', 'RPC_URL', { RPC_URL: `${url}\\` }],
    ['an RPC URL with a letter outside ASCII', 'RPC_URL', { RPC_URL: `https://${MARKER}.exämple.test` }],
    ['an RPC URL of 256 characters', 'RPC_URL', { RPC_URL: `${url}/${'a'.repeat(256 - url.length - 1)}` }],
    ['an escrow address without a token address', 'TOKEN_ADDRESS', { TOKEN_ADDRESS: '' }],
    ['a token address without an escrow address', 'ESCROW_ADDRESS', { ESCROW_ADDRESS: '' }],
    ['a short address', 'ESCROW_ADDRESS', { ESCROW_ADDRESS: address.slice(0, -1) }],
    ['a long address', 'TOKEN_ADDRESS', { TOKEN_ADDRESS: `${address}0` }],
    ['an address that is not hexadecimal', 'ESCROW_ADDRESS', { ESCROW_ADDRESS: `0x${'g'.repeat(40)}` }],
    ['an address without 0x', 'TOKEN_ADDRESS', { TOKEN_ADDRESS: address.slice(2) }],
    ['the zero address', 'ESCROW_ADDRESS', { ESCROW_ADDRESS: `0x${'0'.repeat(40)}` }],
    ['an address followed by a JSON member', 'TOKEN_ADDRESS', { TOKEN_ADDRESS: `${address}","${MARKER}":"` }],
    ['a negative block', 'DEPLOY_BLOCK', { DEPLOY_BLOCK: '-1' }],
    ['a fractional block', 'DEPLOY_BLOCK', { DEPLOY_BLOCK: '1.5' }],
    ['a block with a leading zero', 'DEPLOY_BLOCK', { DEPLOY_BLOCK: '007' }],
    ['a block too large for the page', 'DEPLOY_BLOCK', { DEPLOY_BLOCK: '1000000000000000' }],
    ['a block followed by a JSON member', 'DEPLOY_BLOCK', { DEPLOY_BLOCK: `1,"${MARKER}":1` }],
    ['a chain name with a quote', 'CHAIN_NAME', { CHAIN_NAME: `${MARKER}"` }],
    ['a chain name with a blank', 'CHAIN_NAME', { CHAIN_NAME: `${MARKER} testnet` }],
    ['a chain name with a brace', 'CHAIN_NAME', { CHAIN_NAME: `${MARKER}}` }],
    ['a chain name of 33 characters', 'CHAIN_NAME', { CHAIN_NAME: 'a'.repeat(33) }],
    ['an explorer URL with a query', 'EXPLORER_URL', { EXPLORER_URL: `${url}/?network=test` }],
    ['an explorer URL with a fragment', 'EXPLORER_URL', { EXPLORER_URL: `${url}/#/tx` }],
    ['an explorer URL with another scheme', 'EXPLORER_URL', { EXPLORER_URL: `javascript:alert(${MARKER})` }],
    ['an RPC origin that is not the origin of the RPC URL', 'RPC_ORIGIN', { RPC_ORIGIN: url }],
    ['an RPC origin with another port', 'RPC_ORIGIN', { RPC_ORIGIN: 'https://rpc.example.test:8443' }],
    ['an RPC origin with a path', 'RPC_ORIGIN', { RPC_ORIGIN: `https://rpc.example.test/${MARKER}` }],
    ['an RPC origin with a trailing slash', 'RPC_ORIGIN', { RPC_ORIGIN: 'https://rpc.example.test/' }],
    ['two RPC origins', 'RPC_ORIGIN', { RPC_ORIGIN: `https://rpc.example.test ${url}` }],
    ['an RPC origin with a directive', 'RPC_ORIGIN', { RPC_ORIGIN: `https://rpc.example.test; script-src ${url}` }],
  ])('%s', (_what, variable, change) => {
    const { status, log } = run({ ...base, ...change });
    expect(status).not.toBe(0);
    expect(log).toContain(`runtime-config: ERROR: ${variable} `);
    expect(log).not.toContain(MARKER);
    // Nothing is written before every value has been checked.
    expect(existsSync(join(out, 'config.json'))).toBe(false);
    expect(existsSync(join(out, 'site.conf'))).toBe(false);
  });

  it('a bad RPC_ORIGIN with no deployment variable', () => {
    const { status, log } = run({ RPC_ORIGIN: `https://rpc.example.test/${MARKER}` });
    expect(status).not.toBe(0);
    expect(log).toContain('runtime-config: ERROR: RPC_ORIGIN ');
    expect(log).not.toContain(MARKER);
  });

  it('a lone optional variable, which needs CHAIN_ID', () => {
    const { status, log } = run({ DEPLOY_BLOCK: '5' });
    expect(status).not.toBe(0);
    expect(log).toContain('runtime-config: ERROR: CHAIN_ID ');
  });
});
