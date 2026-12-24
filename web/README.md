# Escrow web front end

A single page for `JobEscrow`: read the escrows and their history without a wallet, or
connect a browser wallet and walk through deposit, confirm, release and withdraw, plus
refund, dispute and the arbiter's split. Testnet only. Fixwell is a fictional company
and all data is made up.

Tested only against local Anvil nodes with an injected test wallet. A real wallet
extension and Sepolia have not been tested.

Vite, TypeScript, React, wagmi and viem. Node 22.

## Run

```sh
npm ci
npm run dev
```

## Configuration

The page fetches `/config.json` when it starts, so one build serves any network.

| Field | Meaning |
|---|---|
| `chainId` | `31337` (Anvil) or `11155111` (Sepolia). Anything else is rejected |
| `chainName` | Name shown on the page and on the switch-network button |
| `rpcUrl` | http or https JSON-RPC endpoint used for reading. **It is public**: never use a URL that carries a secret key |
| `escrow` | `JobEscrow` address |
| `token` | `FixwellTestToken` address |
| `deployBlock` | Block the escrow was deployed in; the history is read from here |
| `explorerUrl` | Block explorer base URL without a query or fragment, or `""` for no links |

`public/config.json` is committed with `escrow` and `token` set to `null`, which shows
the "not connected to a deployment yet" screen. A missing or invalid file does the same.
The values for a deployment are in `../deployments/<chainId>.json` (`blockNumber` there
is `deployBlock` here). The image writes the file from environment variables when it
starts (see [Image](#image)).

## Behaviour worth knowing

- Deadlines are counted from chain time (the latest block; the node's pending block on a
  local chain), never from the browser's clock. The form shows the resulting date and
  warns when the two clocks differ. The shortest deadline is 5 minutes, or 1 on a local
  chain, because it is fixed before the wallet prompt opens.
- When a submitted transaction's receipt cannot be read, the page says it is not confirmed
  yet, keeps that action off and keeps checking. Sending again takes a second, explicit
  step. This is held in memory: a reload forgets it.
- A mined transaction that reverts is run again at its block so the page can name the
  reason.
- An escrow's history is read in ranges of 2,000 blocks (`HISTORY_CHUNK_BLOCKS`), newest
  first, back to its creation, and refreshes periodically. An RPC that caps log queries
  below 2,000 blocks leaves the history shown as unavailable.
- Account data, "Load more" and chain time each have their own loading, error and retry
  states, so a failure in one does not hide the others.

## Scripts

| Script | What it does |
|---|---|
| `npm run dev` | Development server |
| `npm run build` | Typecheck and production build into `dist/` |
| `npm run preview` | Serve the build |
| `npm run lint` | ESLint |
| `npm run typecheck` | TypeScript 7 |
| `npm test` | Unit tests (Vitest) for the rules in `src/lib/`, and for the image's start script in `nginx/` (needs `sh`) |
| `npm run test:e2e` | Build, then the Playwright tests |
| `npm run abi` | Regenerate `src/abi/` from the Foundry artifacts in `../out` |
| `npm run abi:check` | Fail if `src/abi/` does not match the artifacts |
| `npm run check` | Lint, typecheck, unit tests, ABI check and build |

`abi`, `abi:check` and the end-to-end tests need the contracts built first
(`forge build` in the repository root).

The `typescript` dependency is the TypeScript 6 compatibility package, which
typescript-eslint needs for its API; `tsc` comes from TypeScript 7
(`@typescript/native`).

## End-to-end tests

Install the browser once with `npx playwright install chromium`. The tests need either
`anvil` on the `PATH` or Docker (image `ghcr.io/foundry-rs/foundry:v1.11.0`).

The harness in `e2e/` starts its own Anvil node on a free local port and stops it
afterwards, deploys both contracts from the artifacts and seeds a funded, a released, a
resolved and a refunded escrow. Failures of the RPC are produced by intercepting its
requests. The page under test is the production build, served by
`vite preview` with the content security policy below, and `config.json` is supplied by
intercepting the request. The wallet is a small EIP-1193 provider injected into the page
that uses the node's unlocked accounts, so no key is involved. Every test runs at
1280x800 and at 375x812, and fails on a console error or a request to any other origin.
There are 21 tests, so 42 runs.

## Content security policy

The build is made to run under this header, set by the web server:

```
default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:;
connect-src 'self' <rpc origin>; frame-ancestors 'none'; base-uri 'self'; form-action 'self'
```

(one line in the real header)

## Image

`Dockerfile` builds the page and serves it with nginx (`nginx/`). When the container
starts, `nginx/05-runtime-config.sh` writes what nginx serves as `/config.json` and the
site with the header above:

- With no deployment variable set, `/config.json` is a copy of `/config/config.json`: the
  committed not-deployed file, or one in a volume mounted there. `connect-src` is `'self'`,
  plus `RPC_ORIGIN` when that is set.
- With `CHAIN_ID` and `RPC_URL` set, and optionally `ESCROW_ADDRESS`, `TOKEN_ADDRESS`,
  `DEPLOY_BLOCK`, `CHAIN_NAME` and `EXPLORER_URL`, `/config.json` is built from them and
  `connect-src` names the origin of `RPC_URL`.

A value that is invalid stops the container with a message that names the variable and
does not show the value. The root `README.md` has the table of variables and their rules.

`nginx/runtime-config.test.ts`, part of `npm test`, runs the start script with the local
`sh` on the files in `nginx/testdata/` and gives each `config.json` it writes to
`parseConfig`. `scripts/smoke-image.sh` checks the image itself, on the same files:

```sh
docker build -t escrow-contracts .
sh scripts/smoke-image.sh escrow-contracts
```
