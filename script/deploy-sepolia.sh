#!/bin/sh
# Deploys the token and the escrow to the Sepolia testnet with script/Deploy.s.sol and
# verifies the source on Etherscan. Run it with `make deploy-sepolia`.
#
# TESTNET ONLY. It reads the chain id from the node first and sends nothing unless that is
# Sepolia's.
#
# Configuration comes from .env (see .env.example). No secret is passed on a command line:
# the RPC URL is the `sepolia` alias in foundry.toml, and Forge reads the Etherscan key and
# the deployer key from the environment.
set -eu

SEPOLIA_CHAIN_ID=11155111

fail() {
    echo "deploy-sepolia: $*" >&2
    exit 1
}

[ -f .env ] || fail ".env is missing: copy .env.example to .env and fill it in"

# Read .env the way `docker run --env-file` does, so a local Foundry and the Docker image
# see the same values: NAME=value lines taken literally, without quotes or expansion.
while IFS= read -r line || [ -n "$line" ]; do
    name=${line%%=*}
    case $name in
        # No `=` on the line, a comment, or not a variable name.
        "$line" | '' | [0-9]* | *[!A-Za-z0-9_]*) continue ;;
    esac
    export "$line"
done <.env

[ -n "${RPC_URL:-}" ] || fail "RPC_URL is empty in .env"
[ -n "${ETHERSCAN_API_KEY:-}" ] || fail "ETHERSCAN_API_KEY is empty in .env: it is needed to verify the source"
case ${DEPLOYER_PRIVATE_KEY:-} in
    '') fail "DEPLOYER_PRIVATE_KEY is empty in .env" ;;
    0x*) ;;
    *) fail "DEPLOYER_PRIVATE_KEY must be 0x-prefixed hex" ;;
esac

# cast's own error is dropped: it prints the URL, which usually contains the provider's key.
chain_id=$(cast chain-id --rpc-url sepolia 2>/dev/null) ||
    fail "could not read the chain id from RPC_URL: is the URL right and the node reachable?"
[ "$chain_id" = "$SEPOLIA_CHAIN_ID" ] ||
    fail "RPC_URL is chain $chain_id, not Sepolia ($SEPOLIA_CHAIN_ID): nothing was sent"

forge script script/Deploy.s.sol:Deploy --rpc-url sepolia --broadcast --verify --verifier etherscan
