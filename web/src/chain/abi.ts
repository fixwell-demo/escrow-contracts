import { fixwellTestTokenAbi } from '../abi/fixwellTestToken.ts';
import { jobEscrowAbi } from '../abi/jobEscrow.ts';

// A failing token transfer reverts through the escrow with the token's own error,
// which can only be decoded if the call's ABI declares it.
export const escrowCallAbi = [...jobEscrowAbi, ...fixwellTestTokenAbi.filter((item) => item.type === 'error')];
