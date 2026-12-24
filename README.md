# Fixwell escrow contracts

A job-deposit escrow as Solidity smart contracts on a public testnet, with a small web front end. Testnet only.

Part of the **Fixwell demo lab** by Andrei Hurjui. Fixwell is a fictional company
and all data is made up.

## What is in here

- **Solidity** escrow: a customer deposit is held and released to the contractor when the job is confirmed, or refunded
- **Foundry** unit, fuzz and invariant tests
- Deployed and verified on a public **testnet**
- A small front end to walk through deposit → confirm → release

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

Coming with the first slice: one command to start it and one to run all tests.

## Configuration

Settings come from environment variables. Copy `.env.example` to `.env` and fill it
in. No secret is stored in this repository.

## Licence

MIT
