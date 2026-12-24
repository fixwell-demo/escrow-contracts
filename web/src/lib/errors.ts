import {
  BaseError,
  ContractFunctionRevertedError,
  decodeErrorResult,
  isHex,
  InsufficientFundsError,
  UserRejectedRequestError,
} from 'viem';
import { fixwellTestTokenAbi } from '../abi/fixwellTestToken.ts';
import { jobEscrowAbi } from '../abi/jobEscrow.ts';
import { formatDateTime } from './deadline.ts';
import { stateName } from './escrow.ts';

type ContractErrorName = Extract<
  (typeof jobEscrowAbi)[number] | (typeof fixwellTestTokenAbi)[number],
  { type: 'error' }
>['name'];

type Describe = (args: readonly unknown[]) => string;

function big(value: unknown): bigint {
  return typeof value === 'bigint' || typeof value === 'number' ? BigInt(value) : 0n;
}

// Typed by the ABIs: a new contract error fails the typecheck until it has a sentence.
const MESSAGES: Record<ContractErrorName, Describe> = {
  ZeroAddress: () => 'An address is missing: the zero address is not allowed.',
  ZeroAmount: () => 'The amount must be greater than zero.',
  UnsupportedAsset: () => 'The escrow accepts only ETH and fUSD.',
  InvalidDeadline: () => 'The deadline must be in the future and at most 365 days away.',
  ValueMismatch: () => 'The amount received does not match the escrow amount.',
  EscrowNotFound: (args) => `Escrow #${big(args[0]).toString()} does not exist.`,
  NotCustomer: () => 'Only the customer of this escrow can do that.',
  NotContractor: () => 'Only the contractor of this escrow can do that.',
  NotParty: () => 'Only the customer or the contractor of this escrow can do that.',
  InvalidState: (args) => `This escrow is ${stateName(Number(big(args[1])))}, so that move is not possible.`,
  DeadlineNotReached: (args) => `This escrow can be refunded from ${formatDateTime(big(args[1]))}.`,
  InvalidBps: () => 'The contractor share cannot be more than 100%.',
  NothingToWithdraw: () => 'There is nothing to withdraw for this asset.',
  AccessControlUnauthorizedAccount: () => 'This account does not have the role needed for that.',
  AccessControlBadConfirmation: () => 'A role can only be given up by the account that holds it.',
  ReentrancyGuardReentrantCall: () => 'The contract blocked a repeated call. Try again.',
  SafeERC20FailedOperation: () => 'The token transfer failed.',
  FailedCall: () => 'The payment could not be delivered to this account.',
  InsufficientBalance: () => 'The contract does not hold enough to make this payment.',
  FaucetLimitExceeded: () => 'The test token faucet gives at most 10,000 fUSD at a time.',
  ERC20InsufficientBalance: () => 'You do not have enough fUSD.',
  ERC20InsufficientAllowance: () => 'The escrow is not approved to take that much fUSD. Approve it first.',
  ERC20InvalidApprover: () => 'This account cannot approve token spending.',
  ERC20InvalidReceiver: () => 'The token cannot be sent to that address.',
  ERC20InvalidSender: () => 'The token cannot be sent from that address.',
  ERC20InvalidSpender: () => 'That address cannot be approved to spend the token.',
};

function isContractError(name: string): name is ContractErrorName {
  return Object.hasOwn(MESSAGES, name);
}

export function describeContractError(name: string, args: readonly unknown[] = []): string {
  return isContractError(name) ? MESSAGES[name](args) : `The contract refused the transaction (${name}).`;
}

const ERRORS_ABI = [...jobEscrowAbi, ...fixwellTestTokenAbi].filter((item) => item.type === 'error');

function unknownError(selector: string): string {
  return `The contract refused the transaction (unknown error ${selector}).`;
}

// wagmi's errors are not viem errors, and their message lists versions and documentation.
const WALLET_ERRORS: Record<string, string> = {
  ConnectorAccountNotFoundError: 'The wallet account changed. Check which account is connected and try again.',
  ConnectorChainMismatchError: 'The wallet is on another network. Switch it and try again.',
  ConnectorNotConnectedError: 'The wallet is not connected. Connect it and try again.',
};

function isWagmiError(error: Error): boolean {
  return /\nVersion: @wagmi\//.test(error.message);
}

/** The reason in the failure of a plain `eth_call`, or `undefined` when it carries none. */
export function revertReason(error: unknown): string | undefined {
  let cause: unknown = error;
  while (typeof cause === 'object' && cause !== null) {
    const { data } = cause as { data?: unknown };
    const hex = typeof data === 'object' && data !== null ? (data as { data?: unknown }).data : data;
    if (isHex(hex) && hex.length >= 10) {
      try {
        const decoded = decodeErrorResult({ abi: ERRORS_ABI, data: hex });
        return describeContractError(decoded.errorName, decoded.args);
      } catch {
        return unknownError(hex.slice(0, 10));
      }
    }
    cause = (cause as { cause?: unknown }).cause;
  }
  return undefined;
}

/** A plain sentence for a failed write, or `null` when the person declined it in the wallet. */
export function errorMessage(error: unknown): string | null {
  if (!(error instanceof BaseError)) {
    if (!(error instanceof Error)) return 'Something went wrong.';
    const known = WALLET_ERRORS[error.name];
    if (known) return known;
    return isWagmiError(error) ? 'The wallet connection failed. Reconnect the wallet and try again.' : error.message;
  }
  const rejected = error.walk(
    (cause) => cause instanceof UserRejectedRequestError || (cause as { code?: unknown }).code === 4001,
  );
  if (rejected) return null;

  const revert = error.walk((cause) => cause instanceof ContractFunctionRevertedError);
  if (revert instanceof ContractFunctionRevertedError) {
    if (revert.data) return describeContractError(revert.data.errorName, revert.data.args);
    if (revert.signature) return unknownError(revert.signature);
    return revert.reason ?? 'The contract refused the transaction.';
  }
  if (error.walk((cause) => cause instanceof InsufficientFundsError)) {
    return 'There is not enough ETH in this account for the amount and the gas.';
  }
  return error.shortMessage;
}
