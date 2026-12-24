import { getAddress, parseEther, parseUnits, stringToHex, toFunctionSelector, zeroAddress, type Address } from 'viem';
import { jobEscrowAbi } from '../src/abi/jobEscrow.ts';
import type { Page } from '@playwright/test';
import type { TestChain } from './chain.ts';
import type { TestWallet } from './wallet.ts';
import {
  connect,
  expect,
  expectNoHorizontalScroll,
  failRpc,
  isCallTo,
  test,
  wallet,
} from './fixtures.ts';

async function fillEthEscrow(page: Page, reference: string) {
  await page.getByRole('button', { name: 'Use my own address' }).click();
  await page.getByLabel('Amount (ETH)').fill('0.5');
  await page.getByLabel('Job reference').fill(reference);
}

const read = (chain: TestChain) => ({
  escrow: (id: bigint) =>
    chain.publicClient.readContract({ address: chain.escrow, abi: jobEscrowAbi, functionName: 'getEscrow', args: [id] }),
  count: () =>
    chain.publicClient.readContract({ address: chain.escrow, abi: jobEscrowAbi, functionName: 'escrowCount' }),
  credit: (account: Address, asset: Address) =>
    chain.publicClient.readContract({
      address: chain.escrow,
      abi: jobEscrowAbi,
      functionName: 'withdrawable',
      args: [account, asset],
    }),
});

test('one wallet deposits, confirms, releases and withdraws ETH', async ({ page, app, chain }) => {
  await app.open({ account: chain.user });
  await connect(page);

  await page.getByRole('button', { name: 'Use my own address' }).click();
  await page.getByLabel('Amount (ETH)').fill('0.5');
  await page.getByLabel('Job reference').fill('Leaky tap ü');
  await page.getByLabel('Deadline (minutes from now)').fill('90');
  await expect(page.getByText('Unconfirmed work can be refunded from about')).toBeVisible();
  const chainTime = async () => (await chain.publicClient.getBlock({ blockTag: 'pending' })).timestamp;
  const before = await chainTime();
  await page.getByRole('button', { name: 'Create escrow' }).click();

  const item = page.getByTestId('escrow-5');
  await expect(item).toContainText('Leaky tap ü');
  await expect(item.getByText('0.5 ETH', { exact: true })).toBeVisible();
  await item.getByRole('button', { name: 'Show details of #5' }).click();

  const created = await read(chain).escrow(5n);
  expect(created).toMatchObject({
    customer: getAddress(chain.user),
    contractor: getAddress(chain.user),
    asset: zeroAddress,
    amount: parseEther('0.5'),
    jobId: stringToHex('Leaky tap ü', { size: 32 }),
  });
  expect(created.deadline).toBeGreaterThanOrEqual(before + 90n * 60n);
  expect(created.deadline).toBeLessThanOrEqual((await chainTime()) + 90n * 60n);

  await item.getByRole('button', { name: 'Confirm work' }).click();
  await expect(item.getByText('Confirmed', { exact: true })).toBeVisible();
  // The button is gone: focus goes to the escrow instead of being lost.
  await expect(item.getByRole('heading', { level: 3 })).toBeFocused();
  await item.getByRole('button', { name: 'Release payment' }).click();
  await expect(item.getByText('Released', { exact: true })).toBeVisible();
  await expect(item.getByText("Released 0.5 ETH to the contractor's balance")).toBeVisible();

  await expect(page.getByTestId('withdrawable-ETH')).toHaveText('0.5 ETH');
  await page.getByRole('button', { name: 'Withdraw ETH' }).click();
  await expect(page.getByTestId('withdrawable-ETH')).toHaveText('0 ETH');
  await expectNoHorizontalScroll(page);

  expect((await read(chain).escrow(5n)).state).toBe(4);
  expect((await read(chain).escrow(5n)).amount).toBe(parseEther('0.5'));
  expect(await read(chain).credit(chain.user, zeroAddress)).toBe(0n);
});

test('a fUSD escrow is disputed and an arbiter splits it', async ({ page, app, chain }) => {
  await app.open({ account: chain.user });
  await connect(page);

  await page.getByRole('button', { name: 'Get 1,000 test fUSD' }).click();
  await expect(page.getByText('Your balance: 1,000 fUSD')).toBeVisible();

  await page.getByRole('textbox', { name: 'Contractor address' }).fill(chain.other);
  await page.getByLabel('Asset').selectOption('fusd');
  await page.getByLabel('Amount (fUSD)').fill('100');
  await page.getByLabel('Job reference').fill('JOB-FUSD');
  const createStep = page.getByRole('button', { name: 'Step 2 of 2: Create escrow' });
  await expect(createStep).toBeDisabled();
  await page.getByRole('button', { name: 'Step 1 of 2: Approve fUSD' }).click();
  await expect(createStep).toBeEnabled();
  await createStep.click();

  const item = page.getByTestId('escrow-5');
  await expect(item.getByText('100 fUSD', { exact: true })).toBeVisible();
  await item.getByRole('button', { name: 'Show details of #5' }).click();
  await expect(item.getByText('Only a disputed escrow can be resolved.')).toBeVisible();
  await item.getByRole('button', { name: 'Open dispute' }).click();
  await expect(item.getByText('Disputed', { exact: true })).toBeVisible();
  await expect(item.getByText('Only an arbiter can resolve a dispute.')).toBeVisible();

  await page.evaluate((next) => {
    (window as unknown as { testWallet: TestWallet }).testWallet.setAccount(next);
  }, chain.arbiter);
  await item.getByLabel('Contractor share (%)').fill('60.00');
  await expect(item.getByText('Contractor gets 60 fUSD; customer gets 40 fUSD.')).toBeVisible();
  await item.getByRole('button', { name: 'Resolve dispute' }).click();
  await expect(item.getByText('Resolved', { exact: true })).toBeVisible();
  await expectNoHorizontalScroll(page);

  expect((await read(chain).escrow(5n)).state).toBe(6);
  expect(await read(chain).credit(chain.other, chain.token)).toBe(parseUnits('60', 6));
  expect(await read(chain).credit(chain.user, chain.token)).toBe(parseUnits('40', 6));
});

test('a refund opens only at the deadline', async ({ page, app, chain }) => {
  await app.open({ account: chain.customer });
  await connect(page);
  const item = page.getByTestId('escrow-1');
  await item.getByRole('button', { name: 'Show details of #1' }).click();

  await expect(item.getByText('This escrow can be refunded from')).toBeVisible();
  await expect(item.getByRole('button', { name: 'Refund' })).toHaveCount(0);

  // The customer already holds a credit from the seeded dispute.
  const creditBefore = await read(chain).credit(chain.customer, zeroAddress);
  await chain.testClient.increaseTime({ seconds: 8 * 24 * 60 * 60 });
  await chain.testClient.mine({ blocks: 1 });

  await item.getByRole('button', { name: 'Refund' }).click();
  await expect(item.getByText('Refunded', { exact: true })).toBeVisible();
  expect((await read(chain).escrow(1n)).state).toBe(5);
  expect(await read(chain).credit(chain.customer, zeroAddress)).toBe(creditBefore + parseEther('1.5'));
});

test('a wallet on another network cannot act until it switches', async ({ page, app, chain }) => {
  await app.open({ account: chain.customer, chainId: 1 });
  await connect(page);

  const switchButton = page.getByRole('button', { name: 'Switch to Anvil (local)' });
  await expect(switchButton).toBeVisible();
  await expect(page.getByRole('button', { name: 'Create escrow' })).toBeDisabled();
  await expect(page.getByRole('button', { name: 'Get 1,000 test fUSD' })).toBeDisabled();
  await page.getByRole('button', { name: 'Show details of #1' }).click();
  const dispute = page.getByTestId('escrow-1').getByRole('button', { name: 'Open dispute' });
  await expect(dispute).toBeDisabled();
  await expectNoHorizontalScroll(page);

  await switchButton.click();
  await expect(switchButton).toHaveCount(0);
  await expect(dispute).toBeEnabled();
  await expect(page.getByRole('button', { name: 'Create escrow' })).toBeEnabled();
});

test('a declined wallet prompt is not an error and sends nothing', async ({ page, app, chain }) => {
  await app.open({ account: chain.user });
  await connect(page);
  await fillEthEscrow(page, 'JOB-DECLINED');
  await wallet(page, (control) => {
    control.rejectNext();
  });
  const create = page.getByRole('button', { name: 'Create escrow' });
  await create.click();

  await expect.poll(() => wallet(page, (control) => control.rejected)).toBe(1);
  await expect(create).toBeEnabled();
  await expect(page.getByRole('alert')).toHaveCount(0);
  await expect(page.locator('.error, .tx')).toHaveCount(0);
  expect(await wallet(page, (control) => control.sent)).toBe(0);
  expect(await read(chain).count()).toBe(4n);

  // The page is not left locked: the same button works on the next try.
  await create.click();
  await expect(page.getByTestId('escrow-5')).toContainText('JOB-DECLINED');
});

test('an unreadable receipt keeps the action locked until the outcome is known', async ({ page, app, chain }) => {
  let failing = true;
  await failRpc(page, chain, (call) => failing && call.method === 'eth_getTransactionReceipt');
  await app.open({ account: chain.user });
  await connect(page);
  await fillEthEscrow(page, 'JOB-SLOW');
  const create = page.getByRole('button', { name: 'Create escrow' });
  await create.click();

  const panel = page.getByRole('region', { name: 'Create an escrow' });
  await expect(panel.getByText('Submitted, not confirmed yet:')).toBeVisible();
  await expect(panel.getByText(/^0x[0-9a-f]{64}$/)).toBeVisible();
  await expect(panel.getByText('Failed:')).toHaveCount(0);
  await expect(create).toBeDisabled();
  // Other actions are not held up.
  await expect(page.getByRole('button', { name: 'Get 1,000 test fUSD' })).toBeEnabled();
  await expectNoHorizontalScroll(page);

  await panel.getByRole('button', { name: 'I want to send it again' }).click();
  await expect(panel.getByText('Sending again could do this twice and pay twice.')).toBeVisible();
  await expect(create).toBeDisabled();
  await panel.getByRole('button', { name: 'Keep waiting' }).click();
  await expect(create).toBeDisabled();

  failing = false;
  await expect(panel.getByText('Confirmed:')).toBeVisible({ timeout: 30_000 });
  await expect(create).toBeEnabled();
  await expect(page.getByTestId('escrow-5')).toContainText('JOB-SLOW');
  expect(await wallet(page, (control) => control.sent)).toBe(1);
  expect(await read(chain).count()).toBe(5n);
});

test('a transaction that fails once mined says why', async ({ page, app, chain }) => {
  await app.open({ account: chain.user });
  await connect(page);
  await fillEthEscrow(page, 'JOB-LATE');
  await page.getByLabel('Deadline (minutes from now)').fill('1');
  await wallet(page, (control) => {
    control.holdNext();
  });
  await page.getByRole('button', { name: 'Create escrow' }).click();
  await expect.poll(() => wallet(page, (control) => control.held)).toBe(true);

  // The deadline passes while the wallet prompt is open.
  await chain.testClient.increaseTime({ seconds: 120 });
  await chain.testClient.mine({ blocks: 1 });
  await wallet(page, (control) => {
    control.releaseHeld();
  });

  const panel = page.getByRole('region', { name: 'Create an escrow' });
  await expect(panel.getByText('Failed:')).toBeVisible();
  await expect(panel.getByText('The transaction was included but failed. The deadline must be in the future')).toBeVisible();
  expect(await read(chain).count()).toBe(4n);
});

test('a fast browser clock does not lengthen the deadline', async ({ page, app, chain }) => {
  await page.clock.install({ time: Date.now() + 24 * 60 * 60 * 1000 });
  await app.open({ account: chain.user });
  await connect(page);
  await expect(page.getByText(/Your computer's clock is \d+ minutes ahead of the chain/)).toBeVisible();
  await expectNoHorizontalScroll(page);
  await fillEthEscrow(page, 'JOB-CLOCK');
  await page.getByLabel('Deadline (minutes from now)').fill('60');
  await page.getByRole('button', { name: 'Create escrow' }).click();
  await expect(page.getByTestId('escrow-5')).toContainText('JOB-CLOCK');

  const { deadline } = await read(chain).escrow(5n);
  const { timestamp } = await chain.publicClient.getBlock();
  expect(deadline - timestamp).toBeGreaterThan(3_500n);
  expect(deadline - timestamp).toBeLessThanOrEqual(3_600n);
});

test('account values that cannot be read are not presented as answers', async ({ page, app, chain }) => {
  await chain.move(chain.customer, 'dispute', 1n);
  let failing = true;
  const selectors = [
    toFunctionSelector('hasRole(bytes32,address)'),
    toFunctionSelector('withdrawable(address,address)'),
    toFunctionSelector('allowance(address,address)'),
  ];
  await failRpc(page, chain, (call) => failing && selectors.some((selector) => isCallTo(call, selector)));
  await app.open({ account: chain.arbiter });
  await connect(page);

  const item = page.getByTestId('escrow-1');
  await item.getByRole('button', { name: 'Show details of #1' }).click();
  await expect(item.getByText('The arbiter role of this account could not be read.')).toBeVisible();
  await expect(item.getByText('Only an arbiter can resolve a dispute.')).toHaveCount(0);

  const withdraw = page.getByRole('region', { name: 'Withdraw' });
  await expect(withdraw.getByText('Your ETH balance could not be read.')).toBeVisible();
  await expect(withdraw.getByText('Your fUSD balance could not be read.')).toBeVisible();

  const create = page.getByRole('region', { name: 'Create an escrow' });
  await fillEthEscrow(page, 'JOB-UNREAD');
  await page.getByLabel('Asset').selectOption('fusd');
  await expect(create.getByText('The current fUSD approval could not be read.')).toBeVisible();
  await expect(create.getByRole('button', { name: 'Step 1 of 2: Approve fUSD' })).toBeDisabled();
  await expect(create.getByRole('button', { name: 'Step 2 of 2: Create escrow' })).toBeDisabled();
  await expectNoHorizontalScroll(page);

  failing = false;
  await item.getByRole('button', { name: 'Try again' }).click();
  await expect(item.getByLabel('Contractor share (%)')).toBeVisible();
  // The other values are also read again on their own schedule.
  await expect(withdraw.getByTestId('withdrawable-ETH')).toHaveText('0 ETH');
  await expect(create.getByRole('button', { name: 'Step 1 of 2: Approve fUSD' })).toBeEnabled();
});

test('a network the wallet does not know is added', async ({ page, app, chain }) => {
  await app.open({ account: chain.customer, chainId: 1 });
  await connect(page);
  await wallet(page, (control) => {
    control.failNextSwitch('unknown-chain');
  });
  const switchButton = page.getByRole('button', { name: 'Switch to Anvil (local)' });
  await switchButton.click();
  await expect(switchButton).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Create escrow' })).toBeEnabled();
  expect(await wallet(page, (control) => control.added)).toBe(1);
});

test('a declined network switch leaves the page as it was', async ({ page, app, chain }) => {
  await app.open({ account: chain.customer, chainId: 1 });
  await connect(page);
  await wallet(page, (control) => {
    control.failNextSwitch('reject');
  });
  const switchButton = page.getByRole('button', { name: 'Switch to Anvil (local)' });
  await switchButton.click();
  await expect(switchButton).toBeEnabled();
  await expect(page.locator('.error')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Create escrow' })).toBeDisabled();
  expect(await wallet(page, (control) => control.added)).toBe(0);

  // The test wallet itself would refuse to send from here.
  const refusal = await page.evaluate(async (from) => {
    const { ethereum } = window as unknown as { ethereum: { request: (request: object) => Promise<unknown> } };
    return ethereum
      .request({ method: 'eth_sendTransaction', params: [{ from, to: from }] })
      .then(() => 'sent', (error: unknown) => String((error as { code: number }).code));
  }, chain.customer);
  expect(refusal).toBe('4901');
});

test('invalid input shows field errors and sends nothing', async ({ page, app, chain }) => {
  await app.open({ account: chain.user });
  await connect(page);
  const create = page.getByRole('button', { name: 'Create escrow' });

  await create.click();
  await expect(page.getByText('Enter the contractor address.')).toBeVisible();
  await expect(page.getByText('Enter an amount.')).toBeVisible();
  await expect(page.getByText('Enter a job reference.')).toBeVisible();

  await page.getByRole('textbox', { name: 'Contractor address' }).fill('0x1234');
  await page.getByLabel('Amount (ETH)').fill('1.0000000000000000001');
  await page.getByLabel('Deadline (minutes from now)').fill('0');
  await page.getByLabel('Job reference').fill('x'.repeat(32));
  await create.click();
  await expect(page.getByText('That is not a valid address')).toBeVisible();
  await expect(page.getByText('Use at most 18 decimal places.')).toBeVisible();
  await expect(page.getByText('Enter whole minutes from 1 to 525600')).toBeVisible();
  await expect(page.getByText('The reference is 32 bytes; the limit is 31.')).toBeVisible();
  await expect(page.getByLabel('Amount (ETH)')).toHaveAttribute('aria-invalid', 'true');
  // Both the hint and the error are tied to the field.
  const contractor = page.getByRole('textbox', { name: 'Contractor address' });
  await expect(contractor).toHaveAccessibleDescription(/walk the whole flow.*not a valid address/);
  await expectNoHorizontalScroll(page);

  expect(await wallet(page, (control) => control.sent)).toBe(0);
  expect(await read(chain).count()).toBe(4n);
});
