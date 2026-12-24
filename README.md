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
- A web front end in `web/` (Vite, TypeScript, React, wagmi, viem). Without a wallet it lists the escrows and their history. With a browser wallet it walks through deposit, confirm, release and withdraw, plus refund, dispute and the arbiter's split. `make demo` runs it against a local chain, and CI is set up to deploy it to `chain.fixwelldemo.com` (see [Server](#server))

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

## Front end

`web/` is a single page for `JobEscrow`. `web/README.md` lists its scripts.

Without a wallet the page is read-only. It lists the escrows, newest first, with state,
amount, parties, deadline and job reference, and shows the history of an escrow from the
contract's events. It reads the chain through one JSON-RPC endpoint.

With a browser wallet (an extension that injects itself into the page) it can also send
transactions:

- create an escrow in ETH or in fUSD, with the token approval as a separate step
- confirm work, release the payment, refund from the deadline on, open a dispute
- resolve a dispute as an arbiter, with the contractor's share in basis points
- withdraw a credited balance, and mint test fUSD

A wallet on another network is asked to switch before it can act. The page states that it
is testnet only. An escrow's history is read in ranges of 2,000 blocks, newest first, and
refreshes periodically. Account data, "Load more" and chain time each show their own loading,
error and retry state. Form fields have labels and linked hints, focus moves after an
action, and full addresses can be reached and copied from the keyboard.

Testing so far is against local Anvil nodes with an injected test wallet. A real wallet
extension and Sepolia have not been tested.

### Runtime configuration

The page fetches `/config.json` when it starts, so one build serves any network.

| Field | Meaning |
|---|---|
| `chainId` | `31337` (Anvil) or `11155111` (Sepolia). Anything else is rejected |
| `chainName` | Name shown on the page |
| `rpcUrl` | JSON-RPC endpoint used for reading. It is public: never a URL that carries a secret key |
| `escrow`, `token` | The two contract addresses |
| `deployBlock` | Block the history is read from (`blockNumber` in `deployments/<chainId>.json`) |
| `explorerUrl` | Block explorer base URL, or `""` for no links |

The committed `web/public/config.json` has no addresses. With it, or with a missing or
invalid file, the page shows a "not connected to a deployment yet" screen.

The image writes this file when it starts, from environment variables or from a file in a
volume (see [Image](#image)).

### Local demo

```sh
make demo
```

This is `docker compose up --build` and needs only Docker. When the `web` service is up,
open <http://127.0.0.1:8080>. `compose.yml` starts three services:

- `chain`: an Anvil node with chain id 31337, published on `127.0.0.1:8545` only.
- `setup`: runs `script/local-demo.sh` once. It deploys and records with
  `script/Deploy.s.sol` from one of the node's unlocked accounts, seeds six escrows and
  writes the page's `config.json` into a volume. No key is involved.
- `web`: the front-end image, published on `127.0.0.1:8080` only.

| Escrow | State | Amount | Job reference |
|---|---|---|---|
| 1 | Funded | 1.5 ETH | JOB-1001 |
| 2 | Released, not withdrawn yet | 250 fUSD | JOB-1002 |
| 3 | Resolved 60/40 by the arbiter | 2 ETH | JOB-1003 |
| 4 | Refunded after its deadline | 100 fUSD | JOB-1004 |
| 5 | Confirmed | 0.75 ETH | JOB-1005 |
| 6 | Disputed | 400 fUSD | JOB-1006 |

Nothing is kept. The chain lives in the node's memory, so stopping and starting the stack
gives a new chain that is deployed and seeded again. `make demo-down` removes the
containers and volumes. The setup works on a copy of the sources inside its container: it
writes nothing in the working tree and can run next to `make smoke` or `make check`.
If port 8080 or 8545 is taken, set `DEMO_WEB_PORT` or `DEMO_RPC_PORT`.

To send transactions on the local chain, add it to a browser wallet as a network with RPC
URL `http://127.0.0.1:8545` and chain id 31337, and import one of the accounts that Anvil
prints when it starts:

```sh
docker compose logs chain
```

These are Anvil's public development accounts, the same on every Anvil node. Use them on
the local chain only and never send real funds to them. Account 1 in that list is the
customer of the seeded escrows, account 2 the contractor, account 3 the arbiter and
account 0 the admin. After the stack has been restarted the chain is new, so clear the
account's transaction history in the wallet, which still remembers the old nonces.

### Front-end tests

| Where | Kind | What it covers | Count |
|---|---|---|---|
| `web/src/lib/*.test.ts` | unit (Vitest) | Config parsing, amounts, deadlines, job references, the arbiter's split, error messages, history, transaction state and which actions an account may take | 394 in 9 files |
| `web/nginx/runtime-config.test.ts` | unit (Vitest) | The image's start script, run with the local `sh`: the `config.json` it builds from environment variables is accepted by the page's own parser, and each invalid value is refused without being shown | 63 |
| `web/e2e/config.spec.ts` | end-to-end (Playwright) | The not-connected screen for the committed, a missing and an unreadable `config.json` | 3 |
| `web/e2e/flows.spec.ts` | end-to-end (Playwright) | Deposit to withdrawal in ETH, a disputed fUSD escrow split by an arbiter, a refund only at the deadline, a wallet on another network, a declined wallet prompt and a declined network switch, adding an unknown network, an unreadable receipt keeping the action locked, a mined revert naming its reason, a fast browser clock not lengthening the deadline, unreadable account values not shown as answers, invalid input | 12 |
| `web/e2e/read-only.spec.ts` | end-to-end (Playwright) | The list and a history without a wallet, the history when it cannot be read, an old history read in bounded ranges, the list when chain time cannot be read, loading more pages and keeping what is loaded when that fails, copying a full address from the keyboard | 6 |

There are 21 end-to-end tests, each run in Chromium at 1280x800 and at 375x812, so 42 runs.
The harness starts its own Anvil node, deploys from the Foundry artifacts and seeds four
escrows. The page under test is the production build, served with the content security
policy below. The wallet is a small EIP-1193 provider that uses the node's unlocked
accounts, so no key is involved. A test fails on a console error or on a request to any
origin other than the page and the node.

```sh
make web-check   # lint, typecheck, unit tests, ABI check, build
make web-e2e     # Playwright
```

Both need Node 22, and build the contracts first: the ABI check compares `web/src/abi/`
with the Foundry artifacts, and the end-to-end harness deploys from them.

### Image

`web/Dockerfile` builds the page with Node 22 and serves it with
`nginx/nginx-unprivileged`. The ABI modules are committed, so the image build needs no
Foundry. The container runs as uid 101, listens on 8080, has a health check, and works on
a read-only root file system with a tmpfs on `/tmp`.

- `/config.json` is written when the container starts and served with
  `Cache-Control: no-store`.
- Files under `/assets/` are named by a hash of their content and are cached as immutable
  for a year. The page itself is `no-cache`.
- An unknown path returns the page. A missing file returns 404. Directories are not listed.

The deployment the page shows comes from environment variables, read once at start by
`web/nginx/05-runtime-config.sh`:

| Variable | Required | Value |
|---|---|---|
| `CHAIN_ID` | with any other variable below | `11155111` (Sepolia) or `31337` (local Anvil) |
| `RPC_URL` | with `CHAIN_ID` | http or https URL of the JSON-RPC endpoint the page reads from: a host, an optional port and an optional path. No credentials, query or fragment. It is public |
| `ESCROW_ADDRESS`, `TOKEN_ADDRESS` | both or neither | `0x` and 40 hexadecimal digits, not the zero address. Neither gives `null` for both, which the page shows as not deployed yet |
| `DEPLOY_BLOCK` | no, default `0` | Whole number, at most 15 digits, no leading zero |
| `CHAIN_NAME` | no, default `Sepolia` or `Anvil (local)` | Letters, digits and `. _ -`, at most 32 characters |
| `EXPLORER_URL` | no, default `https://sepolia.etherscan.io` on Sepolia and none on the local chain | http or https URL under the same rules as `RPC_URL` |
| `RPC_ORIGIN` | no | The origin the page may connect to, with no path: `https://rpc.example.org`. Defaults to the origin of `RPC_URL`. With both set, they must be the same |

- With none of them set, `RPC_ORIGIN` aside, `/config.json` is a copy of `/config/config.json`.
  The image holds the committed not-deployed file there, so the page shows its
  "not connected to a deployment yet" screen. A volume mounted at `/config` puts another
  file in its place, which is how the local demo configures the page, together with
  `RPC_ORIGIN`.
- With any of those set, `/config.json` is built from them. The addresses are written in
  lower case, which the page accepts: the script cannot verify the checksum that mixed
  case carries, and the page refuses an address whose checksum is wrong.
- An empty variable counts as unset, so a line `NAME=` in an environment file is ignored.
- Every value is checked against a short list of characters before it is used. A quote,
  a backslash, a blank, a line break, a semicolon, `$`, `{` or `}` is refused, so a value
  cannot add a directive to the policy or to the nginx configuration, or a member to the
  JSON. An invalid value, or an inconsistent set, stops the container with a log line that
  names the variable and does not show its value.

`RPC_URL` reaches every visitor's browser. It must be an endpoint that needs no key, or
one whose key the provider restricts to the page's origin. It is not the `RPC_URL` of the
repository's `.env`, which is used for deploying the contracts and usually carries a key.

Every response, error responses included, carries these headers:

| Header | Value |
|---|---|
| `Content-Security-Policy` | `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self' <RPC origin>; frame-ancestors 'none'; base-uri 'self'; form-action 'self'` |
| `X-Robots-Tag` | `noindex, nofollow, noarchive` |
| `X-Content-Type-Options` | `nosniff` |
| `Referrer-Policy` | `no-referrer` |
| `Permissions-Policy` | `camera=(), microphone=(), geolocation=(), payment=()` |
| `Cross-Origin-Opener-Policy` | `same-origin` |

The RPC origin in `connect-src` is `RPC_ORIGIN`, or the origin of `RPC_URL`. With neither
set, `connect-src` is `'self'` alone. `Strict-Transport-Security` is left to the proxy
that terminates TLS.

```sh
docker build -t escrow-contracts web
sh web/scripts/smoke-image.sh escrow-contracts
```

The smoke script needs Docker, curl and jq. It runs the image read-only and without
capabilities and checks:

- with an empty environment, the status codes, the cache rules, the headers above, the
  not-deployed `config.json` and a `connect-src` of `'self'` alone
- with a mounted `config.json` and `RPC_ORIGIN`, that file and that origin
- with the variables in `web/nginx/testdata/*.env`, the `config.json` built from them
  against the `*.json` next to each, and the origin of `RPC_URL` in `connect-src`
- that 47 invalid, inconsistent or injected values stop the start without appearing in
  the output, and that the image carries no Traefik label

It prints `IMAGE SMOKE OK`. `web/nginx/runtime-config.test.ts` runs the same start script
on the same files outside the image and gives each result to the page's parser
(`web/src/lib/config.ts`), so the files the smoke script compares with are ones the page
accepts.

### Server

`deploy/compose.yml` runs the published image (`ghcr.io/fixwell-demo/escrow-contracts`)
on the Fixwell server behind its reverse proxy, for `chain.fixwelldemo.com`, with the
same hardening and a memory limit. It follows the server's contract for projects
([`docs/deploying-a-project.md`](https://github.com/fixwell-demo/infra/blob/main/docs/deploying-a-project.md)
in the infra repository): no published port and no bind mount, so the deployment
variables come from an environment file on the server. `make deploy-check` checks the
file against the server's policy.

CI's `deploy` job deploys every commit on `main` and then checks the live page with
`deploy/check-live.sh`. With no variable set on the server the page shows its
not-connected screen. There is no Sepolia deployment for it to show yet.
`deploy/README.md` has the variables, how a deploy happens and how to check one.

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
- `make web-check`: front end lint, typecheck, unit tests, ABI check and build (needs Node 22)
- `make web-e2e`: front end Playwright tests (needs Node 22)
- `make demo`: the whole demo in Docker (see [Local demo](#local-demo))
- `make demo-down`: stop the demo and remove its containers and volumes
- `make deploy-check`: check `deploy/compose.yml` against the server's policy (needs curl, bash, jq and Docker Compose 5 or later; downloads the server's deploy script from the infra repository)

`make check` does not include the front-end targets.

The gas snapshot covers unit tests only, because fuzz and invariant gas varies with the
random inputs. Slither runs in CI only; there is no local target for it. Its
dependencies are pinned in `.github/slither-requirements.txt`.

Slither does not trace calls made through OpenZeppelin's `Address` and `SafeERC20`
helpers, which use inline assembly, so it cannot report reentrancy in this contract.
The reentrancy tests cover that, not the static analysis.

The Makefile uses a local Foundry install if `forge` is on the PATH. Otherwise it runs
the pinned Foundry Docker image, so only Docker is needed for the contracts. The front-end
targets run on the local Node.

## Toolchain

| Tool | Version |
|---|---|
| Foundry (forge, cast, anvil) | v1.11.0 |
| Solidity | 0.8.39 |
| OpenZeppelin Contracts | v5.7.0 (`lib/openzeppelin-contracts`) |
| forge-std | v1.18.0 (`lib/forge-std`) |
| Slither (CI only) | 0.11.6 |
| Node | 22 |
| TypeScript | 7.1 |
| React | 19.3 |
| Vite | 8.4 |
| wagmi | 3.7 |
| viem | 2.58 |
| TanStack Query | 5.108 |
| ESLint | 10.17 |
| Vitest | 5.1 |
| Playwright | 1.66 |
| nginx (`nginx/nginx-unprivileged`) | 1.30.9 |

Solidity is pinned to 0.8.39 rather than 0.9.0 because OpenZeppelin Contracts 5.7 declares
`^0.8.20`, so it does not compile with 0.9 yet.

Libraries are git submodules under `lib/`, and the remappings are set in `foundry.toml`.
The front-end versions are the ranges in `web/package.json`, pinned by
`web/package-lock.json`. The two base images in `web/Dockerfile` are pinned by tag and
digest.

## Layout

- `src/JobEscrow.sol`: the escrow contract, with its state machine in the NatSpec header
- `src/FixwellTestToken.sol`: `FixwellTestToken` (fUSD), a valueless 6-decimal ERC-20 that anyone can mint, up to 10,000 fUSD per call. The escrow accepts it as its one token.
- `test/`: Foundry tests (`*.t.sol`), with `test/utils/` for the shared base and `test/mocks/` for the test doubles
- `test/invariant/`: the invariant campaign and its handler
- `script/`:
  - `Deploy.s.sol`: the deployment script. `run()` deploys the token and the escrow, and `record()` writes the record from the mined receipts
  - `deploy-sepolia.sh`: the Sepolia targets (deploy, resume, verify), with their checks
  - `smoke-anvil.sh`: the end-to-end smoke test on a local Anvil node
  - `local-demo.sh`: deploys to a running local node, seeds six escrows and writes the front end's `config.json`. Run by `compose.yml`
- `deployments/`: one JSON record per deployed chain, named by chain id. `31337.json` (local) is gitignored
- `lib/`: pinned dependencies (git submodules)
- `.gas-snapshot`: the expected gas of the unit tests, checked by `make snapshot-check`
- `slither.config.json`: Slither settings, which exclude `lib/` and `test/`
- `web/`: the front end
  - `src/`: the page. `src/lib/` holds the rules with their unit tests, `src/abi/` the ABI modules generated from the Foundry artifacts
  - `e2e/`: the Playwright tests and their harness
  - `public/config.json`: the committed not-deployed configuration
  - `Dockerfile`, `nginx/`: the image, its nginx configuration, the start script that turns the environment into `config.json` and the policy, and that script's test with its fixtures in `nginx/testdata/`
  - `scripts/`: `generate-abi.mjs` and `smoke-image.sh`
- `compose.yml`: the local demo (chain, setup, web)
- `deploy/`: the server's Compose file, the names of the variables for the server's `.env`, the check of the live page and the steps
- `.github/workflows/ci.yml`: CI, five jobs. Three run on every pull request and on pushes to `main`:
  - `check`: format check, build, tests, gas snapshot check and the smoke test on a local Anvil node
  - `slither`: Slither static analysis, which fails on findings of medium severity or higher in `src/`
  - `web`: the front end: lint, typecheck, unit tests, ABI check, build, `npm audit`, the Playwright tests, then the image build, its smoke test and a check that Compose can read `deploy/compose.yml`

  Two more run on `main` only, on a push or a manual run, after those three pass:
  - `build`: builds the image, runs the smoke test on it and pushes it to `ghcr.io/fixwell-demo/escrow-contracts`, tagged with the commit SHA and `latest`
  - `deploy`: sends `deploy/compose.yml` and the commit SHA to the server over SSH with a key that can do only that, then checks the live page with `deploy/check-live.sh`

  A newer run cancels an older one on a pull request or a branch, never on `main`
- `.github/dependabot.yml`: weekly updates for the GitHub Actions, the npm packages in `web/` and the base images of `web/Dockerfile`

## Configuration

Settings come from environment variables. The deployment variables are listed in the
table under [Sepolia testnet](#sepolia-testnet). Copy `.env.example` to `.env` and fill it
in. No secret is stored in this repository.

The front end has no secrets. It reads `config.json` at run time (see
[Runtime configuration](#runtime-configuration)), and its image builds that file from
environment variables (see [Image](#image)). `deploy/.env.example` lists the ones the
server's `.env` takes.

## Licence

MIT
