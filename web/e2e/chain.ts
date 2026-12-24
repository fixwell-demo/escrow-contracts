// Deploys the contracts to the test node and seeds escrows. Every transaction is sent with
// eth_sendTransaction from one of the node's unlocked accounts, so no key is involved.
import { readFile } from 'node:fs/promises';
import { setTimeout as sleep } from 'node:timers/promises';
import {
  createPublicClient,
  createTestClient,
  createWalletClient,
  http,
  isHex,
  parseEther,
  parseUnits,
  stringToHex,
  zeroAddress,
  type Address,
  type Hex,
} from 'viem';
import { foundry } from 'viem/chains';
import { fixwellTestTokenAbi } from '../src/abi/fixwellTestToken.ts';
import { jobEscrowAbi } from '../src/abi/jobEscrow.ts';

// Forge may be rewriting an artifact at the moment it is read.
async function bytecode(name: string, attempts = 30): Promise<Hex> {
  const url = new URL(`../../out/${name}.sol/${name}.json`, import.meta.url);
  for (let attempt = 1; ; attempt += 1) {
    try {
      const artifact = JSON.parse(await readFile(url, 'utf8')) as { bytecode?: { object?: unknown } };
      const object = artifact.bytecode?.object;
      if (isHex(object) && object.length > 2) return object;
      throw new Error('artifact has no bytecode');
    } catch (error) {
      if (attempt >= attempts) throw new Error(`Cannot read the ${name} artifact`, { cause: error });
      await sleep(2000);
    }
  }
}

function account(accounts: readonly Address[], index: number): Address {
  const found = accounts[index];
  if (!found) throw new Error(`The node has no account ${index}`);
  return found;
}

export async function deploy(rpcUrl: string) {
  const transport = http(rpcUrl);
  const publicClient = createPublicClient({ chain: foundry, transport, pollingInterval: 50 });
  const wallet = createWalletClient({ chain: foundry, transport });
  const testClient = createTestClient({ chain: foundry, mode: 'anvil', transport });
  const accounts = await wallet.getAddresses();
  const admin = account(accounts, 0);
  const customer = account(accounts, 1);
  const contractor = account(accounts, 2);
  const arbiter = account(accounts, 3);
  const user = account(accounts, 4);
  const other = account(accounts, 5);

  const mined = async (hash: Hex) => {
    const receipt = await publicClient.waitForTransactionReceipt({ hash });
    if (receipt.status !== 'success') throw new Error(`Transaction ${hash} failed`);
    return receipt;
  };
  const created = async (hash: Hex) => {
    const { contractAddress } = await mined(hash);
    if (!contractAddress) throw new Error('No contract was created');
    return contractAddress;
  };

  const token = await created(
    await wallet.deployContract({
      account: admin,
      abi: fixwellTestTokenAbi,
      bytecode: await bytecode('FixwellTestToken'),
    }),
  );
  const escrow = await created(
    await wallet.deployContract({
      account: admin,
      abi: jobEscrowAbi,
      bytecode: await bytecode('JobEscrow'),
      args: [token, admin, arbiter],
    }),
  );

  const escrowCall = { address: escrow, abi: jobEscrowAbi } as const;
  const tokenCall = { address: token, abi: fixwellTestTokenAbi } as const;

  const create = async (asset: Address, amount: bigint, reference: string, duration: bigint) => {
    if (asset !== zeroAddress) {
      await mined(await wallet.writeContract({ ...tokenCall, account: customer, functionName: 'mint', args: [customer, amount] }));
      await mined(await wallet.writeContract({ ...tokenCall, account: customer, functionName: 'approve', args: [escrow, amount] }));
    }
    const { timestamp } = await publicClient.getBlock();
    await mined(
      await wallet.writeContract({
        ...escrowCall,
        account: customer,
        functionName: 'create',
        args: [contractor, asset, amount, timestamp + duration, stringToHex(reference, { size: 32 })],
        value: asset === zeroAddress ? amount : 0n,
      }),
    );
    return publicClient.readContract({ ...escrowCall, functionName: 'escrowCount' });
  };
  const move = async (from: Address, functionName: 'confirm' | 'release' | 'dispute' | 'refund', id: bigint) =>
    mined(await wallet.writeContract({ ...escrowCall, account: from, functionName, args: [id] }));

  const week = 7n * 24n * 60n * 60n;
  await create(zeroAddress, parseEther('1.5'), 'JOB-1001', week); // #1 stays Funded
  const released = await create(token, parseUnits('250', 6), 'JOB-1002', week); // #2
  await move(customer, 'confirm', released);
  await move(contractor, 'release', released);
  const resolved = await create(zeroAddress, parseEther('2'), 'JOB-1003', week); // #3
  await move(contractor, 'dispute', resolved);
  await mined(await wallet.writeContract({ ...escrowCall, account: arbiter, functionName: 'resolve', args: [resolved, 6_000n] }));
  const refunded = await create(token, parseUnits('100', 6), 'JOB-1004', 60n); // #4
  await testClient.increaseTime({ seconds: 120 });
  await testClient.mine({ blocks: 1 });
  await move(customer, 'refund', refunded);

  return { rpcUrl, escrow, token, publicClient, testClient, create, move, customer, contractor, arbiter, user, other };
}

export type TestChain = Awaited<ReturnType<typeof deploy>>;
