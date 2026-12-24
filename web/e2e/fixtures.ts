import { expect, test as base, type Page } from '@playwright/test';
import type { Address } from 'viem';
import { startAnvil } from './anvil.ts';
import { deploy, type TestChain } from './chain.ts';
import { installWallet, type TestWallet } from './wallet.ts';

export interface App {
  /** Opens the page with a wallet holding `account`, or without any wallet. */
  open: (wallet?: { account: Address; chainId?: number }) => Promise<void>;
  /** Console messages a test expects to see and the guard should ignore. */
  allowedErrors: RegExp[];
}

export const test = base.extend<{ app: App; guard: undefined }, { chain: TestChain }>({
  chain: [
    // Playwright requires the destructuring pattern, even when it takes nothing.
    // eslint-disable-next-line no-empty-pattern
    async ({}, use) => {
      const node = await startAnvil();
      try {
        await use(await deploy(node.rpcUrl));
      } finally {
        node.stop();
      }
    },
    { scope: 'worker', timeout: 120_000 },
  ],

  app: async ({ page, context, chain, baseURL }, use) => {
    const snapshot = await chain.testClient.snapshot();
    const origin = new URL(baseURL ?? '').origin;
    const allowedErrors: RegExp[] = [];
    const problems: string[] = [];

    page.on('console', (message) => {
      const text = `${message.text()} ${message.location().url}`;
      if (message.type() === 'error' && !allowedErrors.some((pattern) => pattern.test(text))) {
        problems.push(`console: ${text}`);
      }
    });
    page.on('pageerror', (error) => problems.push(`page error: ${error.message}`));
    page.on('request', (request) => {
      const url = new URL(request.url());
      if (url.protocol !== 'data:' && url.origin !== origin && url.origin !== new URL(chain.rpcUrl).origin) {
        problems.push(`unexpected request: ${url.href}`);
      }
    });

    // Chromium gives a document served by `route.fulfill` no address space, and then treats
    // its calls to the local node as public-to-loopback.
    await context.grantPermissions(['local-network-access', 'clipboard-read', 'clipboard-write'], { origin });

    // Serve the document with the policy the web server will set, so a violation fails the test.
    const csp = [
      "default-src 'self'",
      "script-src 'self'",
      "style-src 'self'",
      "img-src 'self' data:",
      `connect-src 'self' ${new URL(chain.rpcUrl).origin}`,
      "frame-ancestors 'none'",
      "base-uri 'self'",
      "form-action 'self'",
    ].join('; ');
    await page.route(`${origin}/`, async (route) => {
      const response = await route.fetch();
      await route.fulfill({ response, headers: { ...response.headers(), 'content-security-policy': csp } });
    });
    await page.route('**/config.json', (route) =>
      route.fulfill({
        json: {
          chainId: 31337,
          chainName: 'Anvil (local)',
          rpcUrl: chain.rpcUrl,
          escrow: chain.escrow,
          token: chain.token,
          deployBlock: 0,
          explorerUrl: '',
        },
      }),
    );

    await use({
      allowedErrors,
      open: async (wallet) => {
        if (wallet) await installWallet(page, chain.rpcUrl, wallet.account, wallet.chainId ?? 31337);
        await page.goto('/');
      },
    });

    await chain.testClient.revert({ id: snapshot });
    expect(problems).toEqual([]);
  },
});

export async function connect(page: Page): Promise<void> {
  await page.getByRole('button', { name: 'Connect wallet' }).click();
  await expect(page.getByRole('button', { name: 'Disconnect' })).toBeVisible();
}

export async function expectNoHorizontalScroll(page: Page): Promise<void> {
  const { scrollWidth, clientWidth } = await page.evaluate(() => ({
    scrollWidth: document.documentElement.scrollWidth,
    clientWidth: document.documentElement.clientWidth,
  }));
  expect(scrollWidth).toBeLessThanOrEqual(clientWidth);
}

/** Reads from, or drives, the wallet injected into the page. */
export function wallet<T>(page: Page, use: (control: TestWallet) => T): Promise<T> {
  return page.evaluate(`(${use.toString()})(window.testWallet)`);
}

export interface RpcCall {
  id: number;
  method: string;
  params?: unknown[];
}

interface RpcReply {
  id: number;
}

/**
 * Makes the page's chosen JSON-RPC calls fail, also when they travel inside a batch with
 * others. Returns every call seen.
 */
export async function failRpc(page: Page, chain: TestChain, fails: (call: RpcCall) => boolean): Promise<RpcCall[]> {
  const seen: RpcCall[] = [];
  const rpcOrigin = new URL(chain.rpcUrl).origin;
  await page.route(
    (url) => url.origin === rpcOrigin,
    async (route) => {
      if (route.request().method() !== 'POST') return route.continue();
      const sent = route.request().postDataJSON() as RpcCall | RpcCall[];
      const calls = Array.isArray(sent) ? sent : [sent];
      seen.push(...calls);
      const response = await route.fetch();
      const received = (await response.json()) as RpcReply | RpcReply[];
      const answer = (reply: RpcReply) => {
        const call = calls.find((candidate) => candidate.id === reply.id);
        return call && fails(call)
          ? { jsonrpc: '2.0', id: reply.id, error: { code: -32005, message: 'rate limit exceeded' } }
          : reply;
      };
      await route.fulfill({ response, json: Array.isArray(received) ? received.map(answer) : answer(received) });
    },
  );
  return seen;
}

/** True for an `eth_call` of the function with this selector (and, optionally, argument prefix). */
export function isCallTo(call: RpcCall, prefix: string): boolean {
  const request = call.params?.[0] as { data?: string } | undefined;
  return call.method === 'eth_call' && (request?.data?.startsWith(prefix) ?? false);
}

export { expect };
