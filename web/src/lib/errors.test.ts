import {
  BaseError,
  ContractFunctionRevertedError,
  encodeErrorResult,
  type Abi,
  UserRejectedRequestError,
  type AbiParameter,
} from 'viem';
import { describe, expect, it } from 'vitest';
import { ConnectorAccountNotFoundError, ConnectorChainMismatchError, ProviderNotFoundError } from 'wagmi';
import { fixwellTestTokenAbi } from '../abi/fixwellTestToken.ts';
import { jobEscrowAbi } from '../abi/jobEscrow.ts';
import { formatDateTime } from './deadline.ts';
import { describeContractError, errorMessage, revertReason } from './errors.ts';

const abi = [...jobEscrowAbi, ...fixwellTestTokenAbi];
const declared = abi.filter((item) => item.type === 'error');

function sample({ type }: AbiParameter): unknown {
  if (type === 'address') return '0x1111111111111111111111111111111111111111';
  if (type === 'bytes32') return `0x${'00'.repeat(32)}`;
  return 1n;
}

function revert(data: `0x${string}`): BaseError {
  const inner = new ContractFunctionRevertedError({ abi, data, functionName: 'create' });
  return new BaseError('call failed', { cause: inner });
}

describe('error messages', () => {
  it('finds custom errors in the ABIs', () => {
    expect(declared.length).toBeGreaterThan(10);
  });

  it.each(declared.map((item) => [item.name, item] as const))('has a sentence for %s', (name, item) => {
    const data = encodeErrorResult({ abi: [item] as Abi, errorName: name, args: item.inputs.map(sample) });
    const message = errorMessage(revert(data));
    expect(message).toMatch(/\.$/);
    expect(message).not.toContain(name);
    expect(message).not.toContain('The contract refused the transaction');
  });

  it('names the date for an early refund', () => {
    expect(describeContractError('DeadlineNotReached', [1n, 2_000_000_000n])).toBe(
      `This escrow can be refunded from ${formatDateTime(2_000_000_000n)}.`,
    );
  });

  it('names the current state', () => {
    expect(describeContractError('InvalidState', [1n, 4])).toContain('Released');
  });

  it('keeps the name of an error it does not know', () => {
    expect(describeContractError('SomethingNew')).toContain('SomethingNew');
  });

  it('is silent when the wallet prompt is declined', () => {
    const declined = new UserRejectedRequestError(new Error('no'));
    expect(errorMessage(new BaseError('write failed', { cause: declined }))).toBeNull();
  });

  it.each([
    [new ConnectorAccountNotFoundError({ address: '0x1111111111111111111111111111111111111111', connector: { name: 'Test' } as never }), 'account changed'],
    [new ConnectorChainMismatchError({ connectionChainId: 1, connectorChainId: 2 }), 'another network'],
    // Not exported by wagmi, so built with the name its class sets.
    [Object.assign(new Error('Connector not connected.\n\nVersion: @wagmi/core@3'), { name: 'ConnectorNotConnectedError' }), 'not connected'],
    [new ProviderNotFoundError(), 'connection failed'],
  ])('turns a wallet library error into one short sentence: %s', (error, words) => {
    const message = errorMessage(error);
    expect(message).toContain(words);
    expect(message).not.toContain('\n');
    expect(message).not.toContain('wagmi');
  });

  it('keeps the selector of an error it cannot decode', () => {
    expect(errorMessage(revert('0xdeadbeef'))).toBe('The contract refused the transaction (unknown error 0xdeadbeef).');
  });

  it('reads the reason from the data of a failed call', () => {
    const data = encodeErrorResult({ abi: jobEscrowAbi, errorName: 'InvalidDeadline', args: [1n] });
    for (const carried of [data, { data }]) {
      const error = new Error('call failed', { cause: Object.assign(new Error('execution reverted'), { data: carried }) });
      expect(revertReason(error)).toContain('deadline must be in the future');
    }
    expect(revertReason(Object.assign(new Error('x'), { data: '0xdeadbeef' }))).toContain('0xdeadbeef');
    expect(revertReason(new Error('timed out'))).toBeUndefined();
  });

  it('falls back for other failures', () => {
    expect(errorMessage(new BaseError('The request timed out.'))).toBe('The request timed out.');
    expect(errorMessage(new Error('boom'))).toBe('boom');
    expect(errorMessage('boom')).toBe('Something went wrong.');
  });
});
