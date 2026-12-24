#!/bin/sh
# Sets up the local demo on a running Anvil node: deploys and records with script/Deploy.s.sol,
# seeds one escrow in each state, and writes the front end's config.json. The `setup` service
# in compose.yml runs it; `make demo` starts the whole stack.
#
# Needs forge and cast on the PATH, and nothing else: no secrets, no network beyond the node
# (and, the first time, the download of the Solidity compiler).
#
#   DEMO_CONFIG_OUT      file to write the front end's config.json to (required)
#   DEMO_NODE_URL        the node's JSON-RPC URL as this script reaches it
#                        (default http://127.0.0.1:8545)
#   DEMO_PUBLIC_RPC_URL  the same node as a browser reaches it, written to config.json
#                        (default: DEMO_NODE_URL)
#
# It works on a copy of the sources in a scratch directory and removes it when it exits. So
# it writes nothing in the repository (no deployments/31337.json, no broadcast/ or cache/
# files), reads no .env, and can run next to `make smoke` or `make check`.
#
# The chain lives in the node's memory. On a fresh node the script deploys and seeds; run
# again on a node it has already set up, it changes nothing.
set -eu

ETH=0x0000000000000000000000000000000000000000
WEEK=604800

# JobEscrow.State
FUNDED=1
CONFIRMED=2
DISPUTED=3
RELEASED=4
REFUNDED=5
RESOLVED=6

CREATE='create(address,address,uint256,uint64,bytes32)'

rpc=${DEMO_NODE_URL:-http://127.0.0.1:8545}
public_rpc=${DEMO_PUBLIC_RPC_URL:-$rpc}
config_out=${DEMO_CONFIG_OUT:?set DEMO_CONFIG_OUT to the file to write config.json to}
# The script changes directory before it writes the file.
case $config_out in
    /*) ;;
    *) config_out=$PWD/$config_out ;;
esac

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)

cleanup() {
    status=$?
    trap - EXIT
    rm -rf "$work"
    rm -f "$config_out.tmp"
    [ "$status" -eq 0 ] || echo "DEMO SETUP FAILED (exit $status)" >&2
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# assert_eq <what> <actual> <expected>
assert_eq() {
    [ "$2" = "$3" ] || fail "$1: got '$2', expected '$3'"
}

# send <from> [--value <wei>] <to> <signature> [args...]: a transaction from an unlocked account.
send() {
    from=$1
    shift
    cast send --rpc-url "$rpc" --unlocked --from "$from" "$@" >/dev/null
}

# call <to> <signature> [args...]: one value. cast prints large numbers as `1000 [1e3]`.
call() {
    out=$(cast call --rpc-url "$rpc" "$@")
    echo "${out%% *}"
}

# The struct is all static fields, so it decodes as a flat list, one field per line.
state_of() {
    cast call --rpc-url "$rpc" "$escrow" \
        'getEscrow(uint256)(address,uint64,uint8,address,address,uint256,bytes32)' "$1" | sed -n 3p
}

# A deadline <seconds> after the latest block.
deadline_in() {
    now=$(cast block latest --field timestamp --rpc-url "$rpc")
    echo $((now + $1))
}

# json_address <key> <file>, json_number <key> <file>: a value from a JSON file (the Foundry
# image has no jq).
json_address() {
    sed -n 's/.*"'"$1"'": *"\(0x[0-9a-fA-F]\{40\}\)".*/\1/p' "$2"
}
json_number() {
    sed -n 's/.*"'"$1"'": *\([0-9][0-9]*\).*/\1/p' "$2"
}

# The URL goes into a JSON string as it is.
case $public_rpc in
    http://* | https://*) ;;
    *) fail "DEMO_PUBLIC_RPC_URL must be an http or https URL" ;;
esac
case $public_rpc in
    *[!A-Za-z0-9.:/_-]*) fail "DEMO_PUBLIC_RPC_URL holds a character other than letters, digits and . : / _ -" ;;
esac

# ------------------------------------------------------------------------- node

tries=0
until chain_id=$(cast chain-id --rpc-url "$rpc" 2>/dev/null); do
    tries=$((tries + 1))
    [ "$tries" -le 30 ] || fail "no node answered at $rpc after 30 seconds"
    sleep 1
done
# The deploy script would refuse any other chain but Sepolia; this script is for a local node only.
assert_eq "chain id of the node" "$chain_id" 31337

# Anvil's own unlocked accounts: the node signs for them, so no key appears anywhere.
accounts=$(cast rpc --rpc-url "$rpc" eth_accounts | tr -d '[]" ' | tr ',' '\n')
account() {
    echo "$accounts" | sed -n "$(($1 + 1))p"
}
admin=$(account 0)
customer=$(account 1)
contractor=$(account 2)
arbiter=$(account 3)
# Sends the deployments and is given no role.
deployer=$(account 5)
[ -n "$deployer" ] || fail "the node returned fewer than six accounts"

# ------------------------------------------------------------------ already set up

# When the stack is started again without the node having stopped, the config.json of the
# first run still describes the chain.
if [ -f "$config_out" ]; then
    escrow=$(json_address escrow "$config_out")
    if [ -n "$escrow" ] && [ "$(cast code --rpc-url "$rpc" "$escrow")" != 0x ]; then
        echo "ok  already set up: escrow $escrow holds $(call "$escrow" 'escrowCount()(uint256)') escrows"
        echo "DEMO READY"
        exit 0
    fi
fi
assert_eq "deployer's nonce on a fresh node (restart the node to set the demo up again)" \
    "$(cast nonce --rpc-url "$rpc" "$deployer")" 0

# ------------------------------------------------------------ deploy and record

cp -R "$repo/foundry.toml" "$repo/src" "$repo/script" "$repo/lib" "$work/"
cd "$work"

# The key is set to empty on purpose, so that the node's account is used even when a real
# key is set in the environment.
# forge_script <step> [args...]: script/Deploy.s.sol against the node. Shows what Forge
# printed only when it fails.
forge_script() {
    step=$1
    shift
    ESCROW_ADMIN=$admin ESCROW_ARBITER=$arbiter DEPLOYER_PRIVATE_KEY='' \
        forge script script/Deploy.s.sol:Deploy --rpc-url "$rpc" "$@" >"$work/forge.log" 2>&1 || {
        cat "$work/forge.log" >&2
        fail "the $step step of the deploy script failed"
    }
}

echo "compiling and deploying (the first run downloads the Solidity compiler)"
forge_script deploy --broadcast --unlocked --sender "$deployer"
forge_script record --sig 'record()'

record=deployments/31337.json
token=$(json_address token "$record")
escrow=$(json_address escrow "$record")
deploy_block=$(json_number blockNumber "$record")
[ -n "$token" ] || fail "no token address in the deployment record"
[ -n "$escrow" ] || fail "no escrow address in the deployment record"
[ -n "$deploy_block" ] || fail "no block number in the deployment record"
assert_eq "token recorded on the escrow" "$(call "$escrow" 'token()(address)')" "$token"
echo "ok  deploy: token $token, escrow $escrow, from block $deploy_block"

# ------------------------------------------------------------------------- seed

# create_escrow <asset> <amount> <reference> <seconds to the deadline>: sets $id.
create_escrow() {
    job_id=$(cast format-bytes32-string "$3")
    if [ "$1" = "$ETH" ]; then
        send "$customer" --value "$2" "$escrow" "$CREATE" "$contractor" "$ETH" "$2" "$(deadline_in "$4")" "$job_id"
    else
        send "$customer" "$token" 'mint(address,uint256)' "$customer" "$2"
        send "$customer" "$token" 'approve(address,uint256)' "$escrow" "$2"
        send "$customer" "$escrow" "$CREATE" "$contractor" "$token" "$2" "$(deadline_in "$4")" "$job_id"
    fi
    id=$(call "$escrow" 'escrowCount()(uint256)')
}

# seeded <state> <name> <description>
seeded() {
    assert_eq "state of escrow $id" "$(state_of "$id")" "$1"
    echo "ok  escrow $id: $2, $3"
}

# Amounts: ETH in wei, fUSD with six decimals.
create_escrow "$ETH" 1500000000000000000 JOB-1001 "$WEEK"
seeded "$FUNDED" Funded "1.5 ETH, waiting for the customer"

create_escrow "$token" 250000000 JOB-1002 "$WEEK"
send "$customer" "$escrow" 'confirm(uint256)' "$id"
send "$contractor" "$escrow" 'release(uint256)' "$id"
seeded "$RELEASED" Released "250 fUSD, not withdrawn by the contractor yet"

create_escrow "$ETH" 2000000000000000000 JOB-1003 "$WEEK"
send "$contractor" "$escrow" 'dispute(uint256)' "$id"
send "$arbiter" "$escrow" 'resolve(uint256,uint256)' "$id" 6000
seeded "$RESOLVED" Resolved "2 ETH split 60/40 by the arbiter"

# The only step that moves the node's clock: by two minutes, past this escrow's deadline.
# Every later block is that much ahead of the wall clock, which the page allows for.
create_escrow "$token" 100000000 JOB-1004 60
cast rpc --rpc-url "$rpc" evm_increaseTime 120 >/dev/null
cast rpc --rpc-url "$rpc" evm_mine >/dev/null
send "$customer" "$escrow" 'refund(uint256)' "$id"
seeded "$REFUNDED" Refunded "100 fUSD, after its deadline"

create_escrow "$ETH" 750000000000000000 JOB-1005 "$WEEK"
send "$customer" "$escrow" 'confirm(uint256)' "$id"
seeded "$CONFIRMED" Confirmed "0.75 ETH, waiting for the contractor to release"

create_escrow "$token" 400000000 JOB-1006 "$WEEK"
send "$customer" "$escrow" 'dispute(uint256)' "$id"
seeded "$DISPUTED" Disputed "400 fUSD, waiting for the arbiter"

assert_eq "number of escrows" "$id" 6
echo "    account 1 of the node is the customer, 2 the contractor, 3 the arbiter (0 is the admin)"

# ----------------------------------------------------------------------- config

# Written whole, then moved into place: the web server never reads half a file.
umask 022
mkdir -p "$(dirname "$config_out")"
cat >"$config_out.tmp" <<JSON
{
  "chainId": 31337,
  "chainName": "Anvil (local)",
  "rpcUrl": "$public_rpc",
  "escrow": "$escrow",
  "token": "$token",
  "deployBlock": $deploy_block,
  "explorerUrl": ""
}
JSON
mv "$config_out.tmp" "$config_out"
echo "ok  config: $config_out points the page at $public_rpc"

echo "DEMO READY"
