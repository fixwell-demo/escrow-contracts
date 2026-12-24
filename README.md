# Fixwell escrow contracts

[![CI](https://github.com/fixwell-demo/escrow-contracts/actions/workflows/ci.yml/badge.svg)](https://github.com/fixwell-demo/escrow-contracts/actions/workflows/ci.yml)

A job-deposit escrow as Solidity smart contracts on a public testnet, with a small web front end. Testnet only.

> **Testnet only.** These contracts are for public test networks. They are unaudited and must never be used with real funds.

Part of the **Fixwell demo lab** by Andrei Hurjui. Fixwell is a fictional company
and all data is made up.

## What is in here

- **Solidity** escrow `JobEscrow`: a customer deposit is held for a job and released to the contractor when the job is confirmed, refunded after a deadline, or split by an arbiter after a dispute. Accepts ETH and one ERC-20 token.
- **Foundry** unit, fuzz, reentrancy and invariant tests
- Deployed and verified on a public **testnet** (planned)
- A small front end to walk through deposit → confirm → release (planned)

## Demonstrated features

| Feature | Status |
|---|---|
| Escrow smart contract in Solidity with roles and dispute path | planned |
| Foundry unit, fuzz and invariant tests | planned |
| Scripted testnet deployment with verified source | planned |
| Front end that reads and writes the contract from a wallet | planned |

`showcase.yml` lists each feature with its live address, how to try it, and where
its source and tests are.

## How the escrow works

A customer creates an escrow for one job and pays the amount in, in ETH or in the
token. The customer then confirms the work, or the escrow ends another way: the
customer refunds after the deadline, or either party opens a dispute that an arbiter
settles. Every move that ends an escrow credits balances in a ledger, and the account
withdraws its balance separately.

```
  create       confirm                    release
 [customer]   [customer]                [contractor]
 ---------> Funded ---------> Confirmed -------------> Released
              |
              |  refund [customer, from the deadline on]
              +--------------------------------------> Refunded
              |
              |  dispute [customer or contractor]        resolve [arbiter]
              +------------------------------> Disputed ----------------> Resolved
```

| Function | Who may call it | From state | To state | Effect |
|---|---|---|---|---|
| `create` | anyone (becomes the customer) | none | Funded | Takes the ETH sent, or pulls the token with `transferFrom` and measures what arrived |
| `confirm` | customer | Funded | Confirmed | Allowed at any time while funded, also after the deadline. No value moves |
| `release` | contractor | Confirmed | Released | Credits the amount to the contractor's withdrawable balance |
| `refund` | customer | Funded | Refunded | Only from the deadline on. Credits the amount to the customer's withdrawable balance |
| `dispute` | customer or contractor | Funded | Disputed | Locks the escrow until an arbiter resolves it. No value moves |
| `resolve` | arbiter (`ARBITER_ROLE`) | Disputed | Resolved | Credits the contractor `amount × contractorBps / 10 000`, rounded down, and the customer the rest |
| `withdraw` | any account with a credit | none | none | Zeroes the caller's balance of one asset, then sends it. The only function that sends value out |

Design points:

- Pull payments: no move sends value directly. Each one credits the `withdrawable`
  ledger, and `withdraw` is the only function that pays out, so a recipient that cannot
  receive value only blocks itself.
- Checks-effects-interactions, with a reentrancy guard on the two functions that make
  external calls (`create` and `withdraw`).
- The amount actually received is measured, so a fee-on-transfer token cannot leave an
  escrow backed by less than the amount recorded for it.
- The arbiter's split is in basis points, and the two shares always add up to the amount.
- Custom errors, and an event for every transition.
- Not upgradeable. No pause, no fee. No role can move funds except an arbiter splitting
  a disputed escrow between its two parties.

Known limitations:

- A disputed escrow stays locked until an account with `ARBITER_ROLE` resolves it. There
  is no timeout on a dispute. The holder of `DEFAULT_ADMIN_ROLE` appoints the arbiters.
- A customer who never confirms can refund from the deadline on, so a contractor who has
  done the work and is not confirmed must open a dispute before the deadline.
- A confirmed escrow can only be released by its contractor. If that address cannot
  make the call (a mistyped address, or a contract that has no way to), the deposit
  stays locked: there is no dispute, timeout or arbiter path out of Confirmed.
- ETH forced into the contract (it has no `receive`, but a self-destruct or a block
  reward can still credit it) and tokens transferred to it directly belong to no ledger
  and cannot be taken out.
- The admin and arbiter roles are trusted.

## Tests

| File | Kind | What it covers | Count |
|---|---|---|---|
| `test/FixwellTestToken.t.sol` | unit | Token minting limit and metadata | 6 |
| `test/JobEscrow.t.sol` | unit | Each transition, its guards and reverts, ledger credits, withdrawals | 80 |
| `test/JobEscrow.fuzz.t.sol` | fuzz | Amounts, deadlines, token and ETH settlement, and callers for each move | 17 |
| `test/JobEscrow.reentrancy.t.sol` | reentrancy | Re-entry from a recipient or a hostile token into `create`, `withdraw` and the other moves | 16 |
| `test/invariant/JobEscrow.invariant.t.sol` | invariant | Nine invariants over random sequences of moves (one campaign) | 1 campaign |

The invariants checked are:

- The ETH held by the contract equals the ETH owed to open escrows plus unpaid credits.
- The token held by the contract equals the token owed to open escrows plus unpaid credits.
- Each asset held equals total deposits minus total withdrawals.
- Escrow ids run from 1 to `escrowCount` with no gaps, and ids outside that range do not exist.
- The creation fields (customer, contractor, asset, amount, deadline, job id) never change.
- An escrow the handler has settled still reads as that same final state.
- The arbiter, a stranger, the handler, the escrow contract and the token itself never hold a credit.
- Each actor's credit in each asset equals what the handler's own record of releases,
  refunds and resolved shares adds up to since that actor's last withdrawal.
- Every probed move or withdrawal succeeded if the rules allow it and reverted if they
  do not.

The handler in `test/invariant/JobEscrowHandler.sol` keeps its own record of every
escrow and credit. Its normal actions make only valid calls, and the campaign fails if
one of them reverts. Its probe actions try any move on any id from any caller, including
the arbiter and a stranger, and the campaign fails if an illegal move succeeds or a legal
one reverts. The reentrancy tests use attacker contracts in `test/mocks/`:
`ReentrantParty` calls back into the escrow when it receives ETH, and `ReentrantToken`
calls back from inside `transferFrom` and `transfer`.

## Running it locally

Clone with the library submodules:

```sh
git clone --recurse-submodules https://github.com/fixwell-demo/escrow-contracts.git
```

In an existing clone, run `git submodule update --init` instead.

One command runs the same steps as CI's first job (format check, build, tests, gas
snapshot check):

```sh
make check
```

CI uses the `ci` profile in `foundry.toml`, which runs more fuzz and invariant cases.
`FOUNDRY_PROFILE=ci make check` does the same locally.

Other targets:

- `make fmt`: format the Solidity sources (`forge fmt`)
- `make fmt-check`: check formatting without changing files (`forge fmt --check`)
- `make build`: compile and print contract sizes (`forge build --sizes`)
- `make test`: run the Foundry tests (`forge test -vvv`)
- `make snapshot`: rewrite `.gas-snapshot` after an intended gas change
- `make snapshot-check`: fail if `.gas-snapshot` differs from the current gas use

The gas snapshot covers unit tests only, because fuzz and invariant gas varies with the
random inputs. Slither runs in CI only; there is no local target for it. Its
dependencies are pinned in `.github/slither-requirements.txt`.

Slither does not trace calls made through OpenZeppelin's `Address` and `SafeERC20`
helpers, which use inline assembly, so it cannot report reentrancy in this contract.
The reentrancy tests cover that, not the static analysis.

The Makefile uses a local Foundry install if `forge` is on the PATH. Otherwise it runs
the pinned Foundry Docker image, so only Docker is needed.

## Toolchain

| Tool | Version |
|---|---|
| Foundry (forge, cast, anvil) | v1.11.0 |
| Solidity | 0.8.39 |
| OpenZeppelin Contracts | v5.7.0 (`lib/openzeppelin-contracts`) |
| forge-std | v1.18.0 (`lib/forge-std`) |
| Slither (CI only) | 0.11.6 |

Solidity is pinned to 0.8.39 rather than 0.9.0 because OpenZeppelin Contracts 5.7 declares
`^0.8.20`, so it does not compile with 0.9 yet.

Libraries are git submodules under `lib/`, and the remappings are set in `foundry.toml`.

## Layout

- `src/JobEscrow.sol`: the escrow contract, with its state machine in the NatSpec header
- `src/FixwellTestToken.sol`: `FixwellTestToken` (fUSD), a valueless 6-decimal ERC-20 that anyone can mint, up to 10,000 fUSD per call. The escrow accepts it as its one token.
- `test/`: Foundry tests (`*.t.sol`), with `test/utils/` for the shared base and `test/mocks/` for the test doubles
- `test/invariant/`: the invariant campaign and its handler
- `lib/`: pinned dependencies (git submodules)
- `.gas-snapshot`: the expected gas of the unit tests, checked by `make snapshot-check`
- `slither.config.json`: Slither settings, which exclude `lib/` and `test/`
- `.github/workflows/ci.yml`: CI, with two jobs on every pull request and on pushes to `main`: format check, build, tests and gas snapshot check; and Slither static analysis, which fails on findings of medium severity or higher in `src/`

## Configuration

Settings come from environment variables. Copy `.env.example` to `.env` and fill it
in. No secret is stored in this repository.

## Licence

MIT
