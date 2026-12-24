# Fixwell escrow contracts

[![CI](https://github.com/fixwell-demo/escrow-contracts/actions/workflows/ci.yml/badge.svg)](https://github.com/fixwell-demo/escrow-contracts/actions/workflows/ci.yml)

A job-deposit escrow as Solidity smart contracts on a public testnet, with a small web front end. Testnet only.

> **Testnet only.** These contracts are for public test networks. They are unaudited and must never be used with real funds.

Part of the **Fixwell demo lab** by Andrei Hurjui. Fixwell is a fictional company
and all data is made up.

## What is in here

- **Solidity** escrow `JobEscrow`: a customer deposit is held for a job and released to the contractor when the job is confirmed, refunded after a deadline, or split by an arbiter after a dispute. Accepts ETH and one ERC-20 token.
- **Foundry** unit, fuzz, reentrancy and invariant tests
- Scripted deployment with a local end-to-end smoke test. The testnet deployment and its verified source are planned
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
| `test/Deploy.t.sol` | unit and fuzz | Deploy script wiring and roles, the chain allow-list, and the `deployments/<chainId>.json` record with its failure cases | 28 |

`make smoke` is an end-to-end check outside `forge test`. It deploys to a local Anvil
node and walks the paths listed under [Deploying](#deploying).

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

## Deploying

`script/Deploy.s.sol` has two entry points. `run()` sends the two deployments and writes no
file. `record()` runs afterwards: it reads the receipts Forge saved, checks them on the chain
and writes `deployments/<chainId>.json`. Both revert unless the chain is Sepolia (11155111)
or a local Anvil node (31337). They go by the chain id the node itself reports, so setting
`FOUNDRY_CHAIN_ID` or passing `--chain` does not get past the check.

### Local node

`make smoke` starts a local Anvil node and checks the deployment end to end:

- A dry run (no `--broadcast`) sends nothing, and the record step then fails with
  `BroadcastNotFound` and writes nothing.
- While the node reports chain id 1, the script refuses to broadcast (`ChainNotAllowed`), also
  when Forge is told the chain is 31337 (`NodeIsAnotherChain`).
- After the real deployment, the record matches the chain: both addresses have code from the
  recorded block on, the escrow holds the token, the admin and the arbiter hold one role each,
  and the deploying account holds none.

It then walks three paths with `cast` and checks each result on-chain:

- ETH escrow: created, confirmed, released and withdrawn. A stranger's confirm is refused
  with `NotCustomer`.
- Token escrow: disputed, resolved 60/40 and withdrawn by both parties.
- ETH escrow: refunded after its deadline and withdrawn.

It prints `SMOKE OK` when every check passes. It uses Anvil's unlocked accounts, so no
key is involved. It removes `deployments/31337.json` and Forge's broadcast files for chain
31337 when it starts and when it exits. CI runs it on every pull request and on pushes to
`main`.

### Sepolia testnet

1. Copy `.env.example` to `.env`.
2. Fill in `RPC_URL`, `ETHERSCAN_API_KEY` and `DEPLOYER_PRIVATE_KEY`. Optionally fill in
   `ESCROW_ADMIN` and `ESCROW_ARBITER`.
3. Run `make deploy-sepolia`.
4. Commit `deployments/11155111.json` and `broadcast/Deploy.s.sol/11155111/run-latest.json`.

Use a throwaway key that only ever holds testnet ETH.

| Variable | Required | Meaning |
|---|---|---|
| `DEPLOYER_PRIVATE_KEY` | to deploy | 0x-prefixed private key of the account that sends the deployment transactions. A secret |
| `RPC_URL` | to deploy | JSON-RPC URL of a Sepolia node, read through the `sepolia` alias in `foundry.toml`. Treat it as a secret, since provider URLs usually carry a key |
| `ETHERSCAN_API_KEY` | yes | Etherscan API key, used to verify the source of both contracts. A secret |
| `ESCROW_ADMIN` | no | Address that receives `DEFAULT_ADMIN_ROLE` on the escrow. Defaults to the deployer |
| `ESCROW_ARBITER` | no | Address that receives `ARBITER_ROLE` on the escrow. Defaults to the deployer |

The targets take these five values from `.env` and from nowhere else: a variable set in the
shell is not used, and other lines in `.env` are ignored. Each line is read literally as
`NAME=value`. A quoted value, an `export` prefix, blanks around the name or the value, or
Windows line endings stop the target with a message that names the variable and never shows
its value. An empty value counts as unset. No value is passed on a command line.

There are three targets:

| Target | What it does |
|---|---|
| `make deploy-sepolia` | Sends the two deployments, writes the record, verifies the source |
| `make resume-sepolia` | Finishes a broadcast that was interrupted (`forge script --resume`), then writes the record and verifies the source |
| `make verify-sepolia` | Verifies the source of the recorded contracts on Etherscan. Sends no transaction and can be run again |

`make deploy-sepolia` runs these steps and stops at the first that fails:

1. It checks that `.env` exists, that `RPC_URL`, `DEPLOYER_PRIVATE_KEY` and
   `ETHERSCAN_API_KEY` are set, and that the key is 0x-prefixed. The Etherscan key is only
   used in the last step, and is asked for here so that a deployment does not start when its
   verification cannot follow.
2. It refuses to run if `deployments/11155111.json` exists (already deployed), or if
   `broadcast/Deploy.s.sol/11155111/run-latest.json` exists without it (an earlier broadcast
   is not recorded). Deploying a new pair takes deleting both files on purpose.
3. It asks the node for its chain id and stops unless that is 11155111 (Sepolia). The id is
   a constant of the script, which nothing in `.env` or in the shell changes.
4. It sends the two deployments (`forge script --broadcast`).
5. It writes the record (`record()`, see below).
6. It verifies both contracts (`forge verify-contract`) with the recorded addresses and the
   escrow's constructor arguments.

The record, `deployments/11155111.json`, has these fields: `chainId`, `token`, `escrow`,
`admin`, `arbiter`, `deployer` and `blockNumber`. It is written only after the broadcast, from
the receipts in Forge's broadcast file and not from the simulation. Before writing it,
`record()` checks on the chain that both addresses have code, that the escrow holds this
token, and that the admin and the arbiter hold their roles. `blockNumber` is the block the
token was created in, the first of the two, so it is the block to start reading events from.
If the broadcast file is missing, a receipt is missing or a check fails, it writes nothing.

What to do when a step fails:

- The broadcast stops part way (the node drops out, the account runs out of test ETH):
  nothing is recorded, and `make deploy-sepolia` refuses to run again. Run
  `make resume-sepolia`. It sends what was not sent, then records and verifies. It is also the
  target to run when the broadcast finished and only the record step failed.
- Only the verification fails: the target prints `deployed and recorded` and exits with an
  error. Both contracts are live and the record is right. Run `make verify-sepolia` until it
  passes. It needs `ETHERSCAN_API_KEY` only.

From `broadcast/`, only `run-latest.json` of a public testnet is committed. It holds the
transactions and receipts of the deployment, and neither the key nor the RPC URL (Forge
keeps the URL in `cache/`, which is ignored). The timestamped copy of each run, the recovery
lock files, dry runs and everything for chain 31337 are gitignored.

Status: the contracts are not deployed to Sepolia yet, and Etherscan verification has not
been run. The three targets have only been run against local Anvil nodes that report
Sepolia's chain id, where the verification step cannot reach Etherscan.

## Running it locally

Clone with the library submodules:

```sh
git clone --recurse-submodules https://github.com/fixwell-demo/escrow-contracts.git
```

In an existing clone, run `git submodule update --init` instead.

One command runs the format check, build, tests and gas snapshot check. CI's first job
runs these steps and then the smoke test, which `make check` does not include:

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
- `make smoke`: deploy to a local Anvil node and walk the escrow paths (see [Deploying](#deploying))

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
- `script/`:
  - `Deploy.s.sol`: the deployment script. `run()` deploys the token and the escrow, and `record()` writes the record from the mined receipts
  - `deploy-sepolia.sh`: the Sepolia targets (deploy, resume, verify), with their checks
  - `smoke-anvil.sh`: the end-to-end smoke test on a local Anvil node
- `deployments/`: one JSON record per deployed chain, named by chain id. `31337.json` (local) is gitignored
- `lib/`: pinned dependencies (git submodules)
- `.gas-snapshot`: the expected gas of the unit tests, checked by `make snapshot-check`
- `slither.config.json`: Slither settings, which exclude `lib/` and `test/`
- `.github/workflows/ci.yml`: CI, with two jobs on every pull request and on pushes to `main`: format check, build, tests, gas snapshot check and the smoke test on a local Anvil node; and Slither static analysis, which fails on findings of medium severity or higher in `src/`

## Configuration

Settings come from environment variables. The deployment variables are listed in the
table under [Sepolia testnet](#sepolia-testnet). Copy `.env.example` to `.env` and fill it
in. No secret is stored in this repository.

## Licence

MIT
