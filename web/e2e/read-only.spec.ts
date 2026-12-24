import { numberToHex, toFunctionSelector, zeroAddress } from 'viem';
import { connect, expect, expectNoHorizontalScroll, failRpc, isCallTo, test } from './fixtures.ts';

test('lists the escrows and a history without a wallet', async ({ page, app }) => {
  await app.open();
  await expect(page.getByText('Testnet only: never send real funds.')).toBeVisible();

  const seeded = [
    ['1', 'JOB-1001', 'Funded', '1.5 ETH'],
    ['2', 'JOB-1002', 'Released', '250 fUSD'],
    ['3', 'JOB-1003', 'Resolved', '2 ETH'],
    ['4', 'JOB-1004', 'Refunded', '100 fUSD'],
  ] as const;
  for (const [id, reference, state, amount] of seeded) {
    const item = page.getByTestId(`escrow-${id}`);
    await expect(item).toContainText(reference);
    await expect(item.getByText(state, { exact: true })).toBeVisible();
    await expect(item.getByText(amount, { exact: true })).toBeVisible();
  }
  await expect(page.getByRole('listitem').filter({ hasText: /Escrow #/ }).first()).toContainText('Escrow #4');
  await expect(page.getByTestId('escrow-4')).toContainText('passed');

  await page.getByRole('button', { name: 'Show details of #3' }).click();
  const details = page.getByTestId('escrow-3');
  await expect(details.getByText('Funded with 2 ETH')).toBeVisible();
  await expect(details.getByText('Disputed by')).toBeVisible();
  await expect(details.getByText('Resolved: 1.2 ETH to the contractor, 0.8 ETH to the customer')).toBeVisible();
  await expect(details.getByText('This escrow is settled. Nothing more can be done with it.')).toBeVisible();
  await expect(details.getByText('Only the customer')).toHaveCount(0);
  await expectNoHorizontalScroll(page);
});

test('keeps showing the state when the history cannot be read', async ({ page, app, chain }) => {
  const calls = await failRpc(page, chain, (call) => call.method === 'eth_getLogs');
  await app.open();

  const item = page.getByTestId('escrow-1');
  await item.getByRole('button', { name: 'Show details of #1' }).click();
  await expect(item.getByText('The history is unavailable right now.')).toBeVisible();
  await expect(item.getByText('Funded', { exact: true })).toBeVisible();
  await expect(item.getByText('1.5 ETH', { exact: true })).toBeVisible();
  expect(calls.some((call) => call.method === 'eth_getLogs')).toBe(true);
});

test('reads an old history in bounded ranges and keeps it current', async ({ page, app, chain }) => {
  await chain.testClient.mine({ blocks: 5_000 });
  const calls = await failRpc(page, chain, () => false);
  await app.open();

  const item = page.getByTestId('escrow-1');
  await item.getByRole('button', { name: 'Show details of #1' }).click();
  await expect(item.getByText('Funded with 1.5 ETH')).toBeVisible();

  const ranges = calls
    .filter((call) => call.method === 'eth_getLogs')
    .map((call) => call.params?.[0] as { fromBlock: string; toBlock: string })
    .map(({ fromBlock, toBlock }) => ({ from: BigInt(fromBlock), to: BigInt(toBlock) }));
  expect(ranges.length).toBeGreaterThanOrEqual(3);
  for (const { from, to } of ranges) expect(to - from).toBeLessThan(2_000n);
  // Newest first.
  expect(ranges[0]?.to).toBeGreaterThan(ranges[1]?.to ?? 0n);

  // Someone else acts: the open escrow follows without a reload.
  await chain.move(chain.customer, 'confirm', 1n);
  await expect(item.getByText('Work confirmed by the customer')).toBeVisible({ timeout: 25_000 });
  await expect(item.getByText('Confirmed', { exact: true })).toBeVisible();
  await expect(item.getByText('Funded with 1.5 ETH')).toHaveCount(1);
});

test('lists the escrows even when the chain time cannot be read', async ({ page, app, chain }) => {
  let failing = true;
  await failRpc(page, chain, (call) => failing && call.method === 'eth_getBlockByNumber');
  await app.open();

  await expect(page.getByText('The chain time could not be read, so deadlines are not judged.')).toBeVisible();
  await expect(page.getByTestId('escrow-4')).toContainText('JOB-1004');
  await expect(page.getByTestId('escrow-4')).not.toContainText('passed');

  failing = false;
  await page.getByRole('region', { name: 'Escrows' }).getByRole('button', { name: 'Try again' }).click();
  await expect(page.getByTestId('escrow-4')).toContainText('passed');
});

test('loads more than one page and keeps what is loaded when that fails', async ({ page, app, chain }) => {
  for (let index = 5; index <= 31; index += 1) {
    await chain.create(zeroAddress, 1n, `JOB-${index}`, 3_600n);
  }
  let failing = true;
  const getEscrow = toFunctionSelector('getEscrow(uint256)');
  const older = new Set(Array.from({ length: 6 }, (_, index) => numberToHex(index + 1, { size: 32 }).slice(2)));
  await failRpc(page, chain, (call) => {
    const request = call.params?.[0] as { data?: string } | undefined;
    return failing && isCallTo(call, getEscrow) && older.has(request?.data?.slice(10) ?? '');
  });
  await app.open({ account: chain.user });
  await connect(page);

  const items = page.locator('[data-testid^="escrow-"]');
  const ids = () => items.evaluateAll((nodes) => nodes.map((node) => Number(node.getAttribute('data-testid')?.slice(7))));
  const countDown = (from: number, to: number) => Array.from({ length: from - to + 1 }, (_, index) => from - index);
  await expect(items).toHaveCount(25);
  expect(await ids()).toEqual(countDown(31, 7));
  await page.getByRole('button', { name: 'Show details of #31' }).click();
  await page.getByLabel('Job reference').fill('half typed');

  await page.getByRole('button', { name: 'Load more' }).click();
  await expect(page.getByText('More escrows could not be loaded.')).toBeVisible();
  await expect(items).toHaveCount(25);
  await expect(page.getByRole('button', { name: 'Hide details of #31' })).toBeVisible();
  await expect(page.getByLabel('Job reference')).toHaveValue('half typed');

  failing = false;
  await page.getByRole('region', { name: 'Escrows' }).getByRole('button', { name: 'Try again' }).click();
  await expect(items).toHaveCount(31);
  expect(await ids()).toEqual(countDown(31, 1));
  await expect(page.getByRole('button', { name: 'Load more' })).toHaveCount(0);
});

test('shows and copies a full address without a pointer', async ({ page, app, chain }) => {
  await app.open();
  const item = page.getByTestId('escrow-1');
  const reveal = item.getByRole('button', { name: /show full customer address/ });
  await reveal.focus();
  await page.keyboard.press('Enter');
  await expect(item.getByRole('button', { name: /shorten customer address/ })).toContainText(chain.customer);
  await expectNoHorizontalScroll(page);

  await item.getByRole('button', { name: 'Copy customer address' }).click();
  await expect(item.getByRole('status').filter({ hasText: 'customer address copied' })).toHaveCount(1);
  await expect(item.getByRole('button', { name: 'Copied customer address' })).toBeVisible();
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(chain.customer);
});
