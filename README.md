# Fixwell escrow contracts

[![CI](https://github.com/fixwell-demo/escrow-contracts/actions/workflows/ci.yml/badge.svg)](https://github.com/fixwell-demo/escrow-contracts/actions/workflows/ci.yml)

A job-deposit escrow as Solidity smart contracts on a public testnet, with a small web front end. Testnet only.

> **Testnet only.** These contracts are for public test networks. They are unaudited and must never be used with real funds.

Part of the **Fixwell demo lab** by Andrei Hurjui. Fixwell is a fictional company
and all data is made up.

## What is in here

- **Solidity** escrow (planned): a customer deposit is held and released to the contractor when the job is confirmed, or refunded
- **Foundry** unit, fuzz and invariant tests (the escrow tests are planned; tests for the token exist)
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

## Running it locally

Clone with the library submodules:

```sh
git clone --recurse-submodules https://github.com/fixwell-demo/escrow-contracts.git
```

In an existing clone, run `git submodule update --init` instead.

One command runs the same steps as CI (format check, build, tests):

```sh
make check
```

CI uses the `ci` profile in `foundry.toml`, which runs more fuzz and invariant cases.
`FOUNDRY_PROFILE=ci make check` does the same locally.

Other targets:

- `make test`: run the Foundry tests (`forge test -vvv`)
- `make build`: compile and print contract sizes (`forge build --sizes`)
- `make fmt`: format the Solidity sources (`forge fmt`)

The Makefile uses a local Foundry install if `forge` is on the PATH. Otherwise it runs
the pinned Foundry Docker image, so only Docker is needed.

## Toolchain

| Tool | Version |
|---|---|
| Foundry (forge, cast, anvil) | v1.11.0 |
| Solidity | 0.8.39 |
| OpenZeppelin Contracts | v5.7.0 (`lib/openzeppelin-contracts`) |
| forge-std | v1.18.0 (`lib/forge-std`) |

Solidity is pinned to 0.8.39 rather than 0.9.0 because OpenZeppelin Contracts 5.7 declares
`^0.8.20`, so it does not compile with 0.9 yet.

Libraries are git submodules under `lib/`, and the remappings are set in `foundry.toml`.

## Layout

- `src/`: contracts. Today this holds `FixwellTestToken` (fUSD), a valueless 6-decimal ERC-20 that anyone can mint, up to 10,000 fUSD per call. The escrow will use it on testnets.
- `test/`: Foundry tests (`*.t.sol`)
- `lib/`: pinned dependencies (git submodules)
- `.github/workflows/ci.yml`: CI, which runs the format check, build and tests on every pull request and on pushes to `main`

## Configuration

Settings come from environment variables. Copy `.env.example` to `.env` and fill it
in. No secret is stored in this repository.

## Licence

MIT
