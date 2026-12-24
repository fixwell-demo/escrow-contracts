import { describe, expect, it } from 'vitest';
import committed from '../../public/config.json';
import { parseConfig } from './config.ts';

const valid = {
  chainId: 31337,
  chainName: 'Anvil (local)',
  rpcUrl: 'http://127.0.0.1:8545',
  escrow: '0x5FbDB2315678afecb367f032d93F642f64180aa3',
  token: '0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512',
  deployBlock: 0,
  explorerUrl: '',
};

describe('parseConfig', () => {
  it('accepts a local deployment', () => {
    expect(parseConfig(valid)).toEqual({ ok: true, config: valid });
  });

  it('accepts Sepolia with an explorer and trims its trailing slash', () => {
    const result = parseConfig({ ...valid, chainId: 11155111, explorerUrl: 'https://explorer.example/' });
    expect(result.ok && result.config.explorerUrl).toBe('https://explorer.example');
  });

  it.each(['https://explorer.example/base', 'https://explorer.example/base/', 'https://explorer.example/base//'])(
    'normalises %s',
    (explorerUrl) => {
      const result = parseConfig({ ...valid, explorerUrl });
      expect(result.ok && result.config.explorerUrl).toBe('https://explorer.example/base');
    },
  );

  it('treats the committed file as not deployed', () => {
    expect(parseConfig(committed).ok).toBe(false);
  });

  it.each([null, undefined, 'text', 5, []])('rejects %j as a document', (input) => {
    expect(parseConfig(input).ok).toBe(false);
  });

  it.each([
    ['chainId', 1],
    ['chainId', '31337'],
    ['chainId', -1],
    ['chainName', ''],
    ['chainName', 7],
    ['rpcUrl', 'ws://127.0.0.1:8545'],
    ['rpcUrl', 'not a url'],
    ['rpcUrl', 'javascript:alert(1)'],
    ['rpcUrl', 'http://user:pass@127.0.0.1:8545'],
    ['escrow', null],
    ['escrow', '0x123'],
    ['escrow', '0x0000000000000000000000000000000000000000'],
    ['escrow', '0x5fbDB2315678afecb367f032d93F642f64180aa3'], // bad checksum
    ['token', undefined],
    ['deployBlock', -1],
    ['deployBlock', 1.5],
    ['deployBlock', '0'],
    ['explorerUrl', null],
    ['explorerUrl', 'javascript:alert(1)'],
    ['explorerUrl', 'https://explorer.example/?network=test'],
    ['explorerUrl', 'https://explorer.example/?'],
    ['explorerUrl', 'https://explorer.example/#/tx'],
  ])('rejects %s = %j', (key, value) => {
    expect(parseConfig({ ...valid, [key]: value }).ok).toBe(false);
  });
});
