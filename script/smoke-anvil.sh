#!/bin/sh
# End-to-end smoke test on a local Anvil node. Deploys and records with script/Deploy.s.sol,
# checks the record against the chain, then walks the release, dispute and refund paths with
# cast and checks every result on-chain.
#
# Needs forge, cast and anvil on the PATH, and nothing else: no secrets, no network beyond
# localhost. Run it from the repository root, or with `make smoke`.
#
# It removes what is kept for chain 31337 (deployments/31337.json and Forge's broadcast files)
# when it starts and when it exits, because the chain those files describe stops with the
# script.
set -eu

ETH=0x0000000000000000000000000000000000000000
DEPLOYMENT=deployments/31337.json
BROADCAST_DIR=broadcast/Deploy.s.sol/31337
# Forge's notes on a broadcast that did not finish. With those of an interrupted run left in
# place, Forge refuses to broadcast to the next node.
RECOVERY_DIR=cache/Deploy.s.sol/31337

ETH_AMOUNT=1000000000000000000 # 1 ETH
TOKEN_MINT=1000000000          # 1,000 fUSD (six decimals)
TOKEN_AMOUNT=250000000         # 250 fUSD
CONTRACTOR_BPS=6000            # the arbiter's split: 60% to the contractor
TOKEN_TO_CONTRACTOR=150000000
TOKEN_TO_CUSTOMER=100000000

# JobEscrow.State
FUNDED=1
RELEASED=4
REFUNDED=5
RESOLVED=6

CREATE='create(address,address,uint256,uint64,bytes32)'

anvil_pid=
deployed=
tmp=$(mktemp -d)

forget_local_chain() {
    rm -rf "$BROADCAST_DIR" "$RECOVERY_DIR"
    rm -f "$DEPLOYMENT"
}

cleanup() {
    status=$?
    trap - EXIT
    if [ -n "$anvil_pid" ]; then
        kill "$anvil_pid" 2>/dev/null || true
        wait "$anvil_pid" 2>/dev/null || true
    fi
    rm -rf "$tmp"
    [ -z "$deployed" ] || forget_local_chain
    [ "$status" -eq 0 ] || echo "SMOKE FAILED (exit $status)" >&2
    exit "$status"
}
trap cleanup EXIT
# A signal does not run the EXIT trap by itself in every shell.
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

eth_balance() {
    cast balance --rpc-url "$rpc" "$1"
}

token_balance() {
    call "$token" 'balanceOf(address)(uint256)' "$1"
}

withdrawable() {
    call "$escrow" 'withdrawable(address,address)(uint256)' "$1" "$2"
}

# The struct is all static fields, so it decodes as a flat list, one field per line.
state_of() {
    cast call --rpc-url "$rpc" "$escrow" \
        'getEscrow(uint256)(address,uint64,uint8,address,address,uint256,bytes32)' "$1" | sed -n 3p
}

last_id() {
    call "$escrow" 'escrowCount()(uint256)'
}

# A deadline <seconds> after the latest block.
deadline_in() {
    now=$(cast block latest --field timestamp --rpc-url "$rpc")
    echo $((now + $1))
}

# ------------------------------------------------------------------------- node

# Port 0: the system picks a free port and Anvil prints it.
anvil --host 127.0.0.1 --port 0 >"$tmp/anvil.log" 2>&1 &
anvil_pid=$!

port=
tries=0
while [ -z "$port" ]; do
    kill -0 "$anvil_pid" 2>/dev/null || {
        cat "$tmp/anvil.log" >&2
        fail "anvil stopped before it was listening"
    }
    tries=$((tries + 1))
    [ "$tries" -le 30 ] || fail "anvil was not listening after 30 seconds"
    port=$(sed -n 's/^Listening on 127\.0\.0\.1:\([0-9][0-9]*\)$/\1/p' "$tmp/anvil.log")
    [ -n "$port" ] || sleep 1
done
rpc=http://127.0.0.1:$port
assert_eq "chain id of the local node" "$(cast chain-id --rpc-url "$rpc")" 31337

# Anvil's own unlocked accounts: the node signs for them, so no key appears anywhere.
accounts=$(cast rpc --rpc-url "$rpc" eth_accounts | tr -d '[]" ' | tr ',' '\n')
account() {
    echo "$accounts" | sed -n "$(($1 + 1))p"
}
admin=$(account 0)
customer=$(account 1)
contractor=$(account 2)
arbiter=$(account 3)
stranger=$(account 4)
# Sends the deployments and is given no role.
deployer=$(account 5)
[ -n "$deployer" ] || fail "the node returned fewer than six accounts"

# forge_script [args...]: script/Deploy.s.sol against the local node, output in $tmp/forge.log.
# The key is set to empty on purpose: Forge also reads .env, and the smoke test must use the
# node's account even when a real key is configured there.
forge_script() {
    ESCROW_ADMIN=$admin ESCROW_ARBITER=$arbiter DEPLOYER_PRIVATE_KEY='' \
        forge script script/Deploy.s.sol:Deploy --rpc-url "$rpc" "$@" >"$tmp/forge.log" 2>&1
}

# forge_failed <what>: stop, showing what Forge printed.
forge_failed() {
    cat "$tmp/forge.log" >&2
    fail "$1"
}

deployer_nonce() {
    cast nonce --rpc-url "$rpc" "$deployer"
}

# ---------------------------------------------------------------------- dry run

deployed=1
forget_local_chain

forge_script --unlocked --sender "$deployer" || forge_failed "the dry run of the deploy script failed"
assert_eq "deployer's nonce after a dry run" "$(deployer_nonce)" 0
[ ! -e "$DEPLOYMENT" ] || fail "a dry run wrote $DEPLOYMENT"

# Nothing was broadcast, so there is nothing to record.
if forge_script --sig 'record()'; then
    forge_failed "the record step succeeded after a dry run"
fi
grep -q 'BroadcastNotFound' "$tmp/forge.log" ||
    forge_failed "the record step failed after a dry run, but not with BroadcastNotFound"
[ ! -e "$DEPLOYMENT" ] || fail "a record step that failed wrote $DEPLOYMENT"
echo "ok  dry run: nothing sent and nothing recorded (BroadcastNotFound)"

# ------------------------------------------------------------------ chain guard

# The node reports the mainnet id for a moment. The script must stop before it sends anything,
# also when Forge is told an allowed id, which is what block.chainid then holds.
cast rpc --rpc-url "$rpc" anvil_setChainId 1 >/dev/null
if forge_script --broadcast --unlocked --sender "$deployer"; then
    forge_failed "the deploy script broadcast to chain id 1"
fi
grep -q 'ChainNotAllowed(1)' "$tmp/forge.log" ||
    forge_failed "the deploy script failed on chain id 1, but not with ChainNotAllowed(1)"
if forge_script --broadcast --unlocked --sender "$deployer" --chain 31337; then
    forge_failed "the deploy script broadcast to chain id 1 when told it was 31337"
fi
grep -q 'NodeIsAnotherChain(1, 31337' "$tmp/forge.log" ||
    forge_failed "the deploy script failed on a node of another chain, but not with NodeIsAnotherChain"
cast rpc --rpc-url "$rpc" anvil_setChainId 31337 >/dev/null
assert_eq "chain id of the local node, set back" "$(cast chain-id --rpc-url "$rpc")" 31337
assert_eq "deployer's nonce after the refused broadcasts" "$(deployer_nonce)" 0
echo "ok  negative: the deploy script refuses chain id 1 (ChainNotAllowed, NodeIsAnotherChain)"

# ------------------------------------------------------------ deploy and record

# A few empty blocks first, so that the block of the deployment is not simply the first one.
cast rpc --rpc-url "$rpc" anvil_mine 3 >/dev/null
block_before=$(cast block-number --rpc-url "$rpc")

forge_script --broadcast --unlocked --sender "$deployer" || forge_failed "the deploy script failed"
[ ! -e "$DEPLOYMENT" ] || fail "the deploy step wrote $DEPLOYMENT: only the record step may"
forge_script --sig 'record()' || forge_failed "the record step failed"
[ -f "$DEPLOYMENT" ] || fail "the record step did not write $DEPLOYMENT"

# json_address <key>, json_number <key>: a value from the deployment record (the image has no jq).
json_address() {
    sed -n 's/.*"'"$1"'": *"\(0x[0-9a-fA-F]\{40\}\)".*/\1/p' "$DEPLOYMENT"
}
json_number() {
    sed -n 's/.*"'"$1"'": *\([0-9][0-9]*\).*/\1/p' "$DEPLOYMENT"
}
# The node lists its accounts in lower case and the record is checksummed.
checksum() {
    cast to-check-sum-address "$1"
}
has_role() {
    call "$escrow" 'hasRole(bytes32,address)(bool)' "$1" "$2"
}

token=$(json_address token)
escrow=$(json_address escrow)
[ -n "$token" ] || fail "no token address in $DEPLOYMENT"
[ -n "$escrow" ] || fail "no escrow address in $DEPLOYMENT"

# The record against the chain: both contracts exist, from the recorded block on.
assert_eq "chainId in the record" "$(json_number chainId)" 31337
assert_eq "admin in the record" "$(json_address admin)" "$(checksum "$admin")"
assert_eq "arbiter in the record" "$(json_address arbiter)" "$(checksum "$arbiter")"
assert_eq "deployer in the record" "$(json_address deployer)" "$(checksum "$deployer")"
assert_eq "blockNumber in the record" "$(json_number blockNumber)" "$((block_before + 1))"
assert_eq "token code before the recorded block" \
    "$(cast code --rpc-url "$rpc" --block "$block_before" "$token")" 0x
[ "$(cast code --rpc-url "$rpc" --block "$((block_before + 1))" "$token")" != 0x ] ||
    fail "the token has no code in the recorded block"
[ "$(cast code --rpc-url "$rpc" "$escrow")" != 0x ] || fail "the recorded escrow has no code"
assert_eq "token recorded on the escrow" "$(call "$escrow" 'token()(address)')" "$token"

# Roles: the admin and the arbiter hold one each, and the account that deployed holds none.
admin_role=$(call "$escrow" 'DEFAULT_ADMIN_ROLE()(bytes32)')
arbiter_role=$(call "$escrow" 'ARBITER_ROLE()(bytes32)')
assert_eq "admin holds DEFAULT_ADMIN_ROLE" "$(has_role "$admin_role" "$admin")" true
assert_eq "admin holds ARBITER_ROLE" "$(has_role "$arbiter_role" "$admin")" false
assert_eq "arbiter holds ARBITER_ROLE" "$(has_role "$arbiter_role" "$arbiter")" true
assert_eq "arbiter holds DEFAULT_ADMIN_ROLE" "$(has_role "$admin_role" "$arbiter")" false
assert_eq "deployer holds DEFAULT_ADMIN_ROLE" "$(has_role "$admin_role" "$deployer")" false
assert_eq "deployer holds ARBITER_ROLE" "$(has_role "$arbiter_role" "$deployer")" false
echo "ok  deploy: token $token, escrow $escrow, recorded from block $((block_before + 1)) (anvil on port $port)"

job_id=$(cast keccak 'fixwell-job-1042')
eth_start=$(eth_balance "$escrow")

# --------------------------------------- ETH: create, confirm, release, withdraw

send "$customer" --value "$ETH_AMOUNT" "$escrow" "$CREATE" \
    "$contractor" "$ETH" "$ETH_AMOUNT" "$(deadline_in 3600)" "$job_id"
id=$(last_id)
assert_eq "state of ETH escrow $id after create" "$(state_of "$id")" "$FUNDED"
assert_eq "ETH held after create" "$(eth_balance "$escrow")" "$((eth_start + ETH_AMOUNT))"

# Negative check: only the customer may confirm.
not_customer=$(cast sig 'NotCustomer()')
if out=$(cast send --rpc-url "$rpc" --unlocked --from "$stranger" "$escrow" 'confirm(uint256)' "$id" 2>&1); then
    fail "a stranger confirmed escrow $id"
fi
case $out in
    *NotCustomer* | *"$not_customer"*) ;;
    *) fail "a stranger's confirm failed, but not with NotCustomer: $out" ;;
esac
assert_eq "state of escrow $id after a stranger's confirm" "$(state_of "$id")" "$FUNDED"
echo "ok  negative: a stranger cannot confirm escrow $id (NotCustomer)"

send "$customer" "$escrow" 'confirm(uint256)' "$id"
send "$contractor" "$escrow" 'release(uint256)' "$id"
assert_eq "contractor's withdrawable ETH after release" "$(withdrawable "$contractor" "$ETH")" "$ETH_AMOUNT"
send "$contractor" "$escrow" 'withdraw(address)' "$ETH"

assert_eq "state of ETH escrow $id" "$(state_of "$id")" "$RELEASED"
assert_eq "ETH held after the contractor withdrew" "$(eth_balance "$escrow")" "$eth_start"
assert_eq "contractor's withdrawable ETH after withdrawing" "$(withdrawable "$contractor" "$ETH")" 0
echo "ok  ETH: escrow $id created, confirmed, released and withdrawn"

# ------------------------------ token: create, dispute, resolve 60/40, withdraw

send "$customer" "$token" 'mint(address,uint256)' "$customer" "$TOKEN_MINT"
send "$customer" "$token" 'approve(address,uint256)' "$escrow" "$TOKEN_AMOUNT"
customer_before=$(token_balance "$customer")
contractor_before=$(token_balance "$contractor")

send "$customer" "$escrow" "$CREATE" \
    "$contractor" "$token" "$TOKEN_AMOUNT" "$(deadline_in 3600)" "$job_id"
id=$(last_id)
assert_eq "tokens held after create" "$(token_balance "$escrow")" "$TOKEN_AMOUNT"

send "$contractor" "$escrow" 'dispute(uint256)' "$id"
send "$arbiter" "$escrow" 'resolve(uint256,uint256)' "$id" "$CONTRACTOR_BPS"
send "$contractor" "$escrow" 'withdraw(address)' "$token"
send "$customer" "$escrow" 'withdraw(address)' "$token"

assert_eq "state of token escrow $id" "$(state_of "$id")" "$RESOLVED"
assert_eq "contractor's token balance" \
    "$(token_balance "$contractor")" "$((contractor_before + TOKEN_TO_CONTRACTOR))"
assert_eq "customer's token balance" \
    "$(token_balance "$customer")" "$((customer_before - TOKEN_AMOUNT + TOKEN_TO_CUSTOMER))"
assert_eq "tokens held after both withdrew" "$(token_balance "$escrow")" 0
echo "ok  token: escrow $id disputed, resolved 60/40 and withdrawn by both parties"

# ------------------------------------- refund: create, pass the deadline, refund

send "$customer" --value "$ETH_AMOUNT" "$escrow" "$CREATE" \
    "$contractor" "$ETH" "$ETH_AMOUNT" "$(deadline_in 600)" "$job_id"
id=$(last_id)

cast rpc --rpc-url "$rpc" evm_increaseTime 601 >/dev/null
cast rpc --rpc-url "$rpc" evm_mine >/dev/null
send "$customer" "$escrow" 'refund(uint256)' "$id"
send "$customer" "$escrow" 'withdraw(address)' "$ETH"

assert_eq "state of refunded escrow $id" "$(state_of "$id")" "$REFUNDED"
assert_eq "ETH held after the refund was withdrawn" "$(eth_balance "$escrow")" "$eth_start"
assert_eq "customer's withdrawable ETH after withdrawing" "$(withdrawable "$customer" "$ETH")" 0
echo "ok  refund: escrow $id refunded after its deadline and withdrawn"

echo "SMOKE OK"
