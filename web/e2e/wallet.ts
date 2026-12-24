// A minimal EIP-1193 wallet for the page: it holds one of the node's unlocked accounts and
// forwards everything else to the node. Like a real wallet, it refuses to send for an
// account it is not connected to, or on a network it is not on.
import type { Page } from '@playwright/test';
import { getAddress, type Address } from 'viem';

export interface TestWallet {
  /** Number of transactions forwarded to the node. */
  sent: number;
  /** Number of prompts the person declined. */
  rejected: number;
  /** Number of networks added through `wallet_addEthereumChain`. */
  added: number;
  /** True while a transaction waits in the wallet. */
  held: boolean;
  setAccount: (account: string) => void;
  /** Decline the next transaction, as a person closing the wallet prompt would. */
  rejectNext: () => void;
  /** Leave the next transaction waiting until `releaseHeld`, then send it with a fixed gas limit. */
  holdNext: () => void;
  releaseHeld: () => void;
  /** How the next network switch fails: a network the wallet does not know, or a refusal. */
  failNextSwitch: (how: 'unknown-chain' | 'reject') => void;
}

export async function installWallet(page: Page, rpcUrl: string, account: Address, chainId: number): Promise<void> {
  await page.addInitScript(
    (options) => {
      let { account, chainId } = options;
      let connected = false;
      let requestId = 0;
      let decline = false;
      let hold = false;
      let resume: (() => void) | undefined;
      let switchFailure: 'unknown-chain' | 'reject' | undefined;
      const listeners = new Map<string, Set<(value: unknown) => void>>();
      const emit = (event: string, value: unknown) => {
        listeners.get(event)?.forEach((listener) => {
          listener(value);
        });
      };
      const refuse = (code: number, message: string) => Object.assign(new Error(message), { code });
      const hex = (value: number) => `0x${value.toString(16)}`;
      const setChain = (next: number) => {
        chainId = next;
        emit('chainChanged', hex(next));
      };
      const control: TestWallet = {
        sent: 0,
        rejected: 0,
        added: 0,
        held: false,
        setAccount: (next) => {
          account = next as typeof account;
          emit('accountsChanged', [next]);
        },
        rejectNext: () => {
          decline = true;
        },
        holdNext: () => {
          hold = true;
        },
        releaseHeld: () => {
          resume?.();
        },
        failNextSwitch: (how) => {
          switchFailure = how;
        },
      };

      const forward = async (method: string, params: unknown) => {
        requestId += 1;
        const response = await fetch(options.rpcUrl, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ jsonrpc: '2.0', id: requestId, method, params: params ?? [] }),
        });
        const body = (await response.json()) as { result?: unknown; error?: { code: number; message: string } };
        if (body.error) throw Object.assign(new Error(body.error.message), body.error);
        return body.result;
      };

      const send = async (params: unknown) => {
        const [transaction] = params as [{ from: string; chainId?: string }];
        if (!connected || transaction.from.toLowerCase() !== account.toLowerCase()) {
          throw refuse(4100, 'The wallet is not connected to the sending account.');
        }
        const wanted = transaction.chainId === undefined ? chainId : Number(transaction.chainId);
        if (chainId !== options.nodeChainId || wanted !== chainId) {
          throw refuse(4901, 'The wallet is not on the network of this transaction.');
        }
        if (decline) {
          decline = false;
          control.rejected += 1;
          throw refuse(4001, 'User rejected the request.');
        }
        let toSend = transaction;
        if (hold) {
          hold = false;
          control.held = true;
          await new Promise<void>((resolve) => {
            resume = resolve;
          });
          control.held = false;
          // With a gas limit the node does not estimate, so a call that now fails is still mined.
          toSend = Object.assign({}, transaction, { gas: hex(500_000) });
        }
        control.sent += 1;
        return forward('eth_sendTransaction', [toSend]);
      };

      const ethereum = {
        on: (event: string, listener: (value: unknown) => void) => {
          listeners.set(event, (listeners.get(event) ?? new Set()).add(listener));
        },
        removeListener: (event: string, listener: (value: unknown) => void) => {
          listeners.get(event)?.delete(listener);
        },
        request: async ({ method, params }: { method: string; params?: unknown }): Promise<unknown> => {
          switch (method) {
            case 'eth_requestAccounts':
              connected = true;
              return [account];
            case 'eth_accounts':
              return connected ? [account] : [];
            case 'eth_chainId':
              return hex(chainId);
            case 'wallet_switchEthereumChain': {
              const [target] = params as [{ chainId: string }];
              const failure = switchFailure;
              switchFailure = undefined;
              if (failure === 'reject') throw refuse(4001, 'User rejected the request.');
              if (failure === 'unknown-chain') throw refuse(4902, 'Unrecognized chain ID.');
              setChain(Number(target.chainId));
              return null;
            }
            case 'wallet_addEthereumChain': {
              const [target] = params as [{ chainId: string }];
              control.added += 1;
              setChain(Number(target.chainId));
              return null;
            }
            case 'wallet_requestPermissions':
              connected = true;
              return [{ parentCapability: 'eth_accounts' }];
            case 'wallet_revokePermissions':
              connected = false;
              return null;
            case 'eth_sendTransaction':
              return send(params);
            default:
              return forward(method, params);
          }
        },
      };
      Object.assign(window, { ethereum, testWallet: control });
    },
    // Wallets hand out checksummed addresses.
    { rpcUrl, account: getAddress(account), chainId, nodeChainId: 31337 },
  );
}
