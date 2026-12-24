import { isAddress, zeroAddress, type Address } from 'viem';

export const SUPPORTED_CHAIN_IDS = [31337, 11155111] as const;

export interface AppConfig {
  chainId: (typeof SUPPORTED_CHAIN_IDS)[number];
  chainName: string;
  rpcUrl: string;
  escrow: Address;
  token: Address;
  deployBlock: number;
  explorerUrl: string;
}

export type ConfigResult = { ok: true; config: AppConfig } | { ok: false; error: string };

function isHttpUrl(value: unknown): value is string {
  if (typeof value !== 'string') return false;
  try {
    const { protocol, username, password } = new URL(value);
    // fetch refuses URLs that carry credentials.
    return (protocol === 'http:' || protocol === 'https:') && username === '' && password === '';
  } catch {
    return false;
  }
}

function isContractAddress(value: unknown): value is Address {
  return typeof value === 'string' && isAddress(value) && value !== zeroAddress;
}

export function parseConfig(input: unknown): ConfigResult {
  const fail = (error: string): ConfigResult => ({ ok: false, error });
  if (typeof input !== 'object' || input === null || Array.isArray(input)) {
    return fail('config.json must hold an object');
  }
  const raw = input as Record<string, unknown>;
  const { chainName, rpcUrl, escrow, token, deployBlock, explorerUrl } = raw;

  const chainId = SUPPORTED_CHAIN_IDS.find((id) => id === raw.chainId);
  if (chainId === undefined) return fail(`chainId must be one of ${SUPPORTED_CHAIN_IDS.join(', ')}`);
  if (typeof chainName !== 'string' || chainName.trim() === '') return fail('chainName must be a non-empty string');
  if (!isHttpUrl(rpcUrl)) return fail('rpcUrl must be an http or https URL');
  if (!isContractAddress(escrow)) return fail('escrow must be a contract address');
  if (!isContractAddress(token)) return fail('token must be a contract address');
  if (typeof deployBlock !== 'number' || !Number.isSafeInteger(deployBlock) || deployBlock < 0) {
    return fail('deployBlock must be a non-negative whole number');
  }
  if (explorerUrl !== '' && !isHttpUrl(explorerUrl)) return fail('explorerUrl must be empty or an http or https URL');
  // Paths are appended to it, which a query or a fragment would swallow.
  if (/[?#]/.test(explorerUrl)) return fail('explorerUrl must not have a query or a fragment');

  return {
    ok: true,
    config: {
      chainId,
      chainName: chainName.trim(),
      rpcUrl,
      escrow,
      token,
      deployBlock,
      explorerUrl: explorerUrl.replace(/\/+$/, ''),
    },
  };
}
