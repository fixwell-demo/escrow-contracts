#!/bin/sh
# The Sepolia testnet deployment, in three steps that the Makefile exposes:
#
#   deploy   send the two deployments with script/Deploy.s.sol, record them, verify the source
#   resume   finish an interrupted broadcast (forge script --resume), record, verify
#   verify   verify the source of the recorded contracts on Etherscan; can be run again
#
# TESTNET ONLY. `deploy` and `resume` read the chain id from the node first and send nothing
# unless it is Sepolia's. That id is a constant of this script: no line of .env and no
# variable of the caller changes it.
#
# Configuration comes from .env (see .env.example) and from nowhere else. No secret is passed
# on a command line: the RPC URL is the `sepolia` alias in foundry.toml, and Forge reads the
# Etherscan key and the deployer key from the environment.
set -eu

readonly SEPOLIA_CHAIN_ID=11155111
readonly RECORD=deployments/$SEPOLIA_CHAIN_ID.json
readonly BROADCAST=broadcast/Deploy.s.sol/$SEPOLIA_CHAIN_ID/run-latest.json

fail() {
    echo "deploy-sepolia: $*" >&2
    exit 1
}

# The variables this script takes from .env. Nothing else in the file is used.
is_setting() {
    case $1 in
        RPC_URL | ETHERSCAN_API_KEY | DEPLOYER_PRIVATE_KEY | ESCROW_ADMIN | ESCROW_ARBITER) return 0 ;;
    esac
    return 1
}

# Reads the five settings from .env as literal NAME=value lines: no quotes, no `export`, no
# expansion. A line written another way is refused with the name of its variable, and never
# with its value, which may be a secret.
load_env() {
    [ -f .env ] || fail ".env is missing: copy .env.example to .env and fill it in"

    # A setting that .env leaves out is empty, whatever the caller's environment holds.
    export RPC_URL='' ETHERSCAN_API_KEY='' DEPLOYER_PRIVATE_KEY='' ESCROW_ADMIN='' ESCROW_ARBITER=''

    cr=$(printf '\r')
    n=0
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        case $line in
            *"$cr") crlf=1 ;;
            *) crlf= ;;
        esac

        # The name is what stands before the first `=`, without blanks and without `export`.
        name=
        exported=
        case $line in
            *=*)
                before=${line%%=*}
                name=${before#"${before%%[![:blank:]]*}"}
                name=${name%"${name##*[![:blank:]]}"}
                case $name in
                    export[[:blank:]]*)
                        exported=1
                        name=${name#export}
                        name=${name#"${name%%[![:blank:]]*}"}
                        ;;
                esac
                ;;
        esac
        if ! is_setting "$name"; then
            [ -z "$crlf" ] ||
                fail ".env line $n ends with a carriage return: save the file with Unix (LF) line endings"
            continue
        fi

        value=${line#*=}
        [ -z "$crlf" ] ||
            fail "$name in .env ends with a carriage return: save the file with Unix (LF) line endings"
        [ -z "$exported" ] || fail "$name in .env starts with 'export': write the line as $name=value"
        [ "$before" = "$name" ] || fail "$name in .env has blanks around its name: write the line as $name=value"
        case $value in
            \"* | \'*) fail "$name in .env is quoted: write the value without quotes" ;;
            [[:blank:]]* | *[[:blank:]]) fail "$name in .env has a blank at the start or the end of its value" ;;
        esac
        export "$name=$value"
    done <.env
}

require_etherscan_key() {
    [ -n "$ETHERSCAN_API_KEY" ] || fail "ETHERSCAN_API_KEY is empty in .env: it is needed to verify the source"
}

# What `deploy` and `resume` need. The Etherscan key is only used by the last step, and is
# asked for here so that a deployment does not start when its verification cannot follow.
require_deploy_settings() {
    [ -n "$RPC_URL" ] || fail "RPC_URL is empty in .env"
    case $DEPLOYER_PRIVATE_KEY in
        '') fail "DEPLOYER_PRIVATE_KEY is empty in .env" ;;
        0x*) ;;
        *) fail "DEPLOYER_PRIVATE_KEY must be 0x-prefixed hex" ;;
    esac
    require_etherscan_key
}

require_sepolia() {
    # cast's own error is dropped: it prints the URL, which usually contains the provider's key.
    chain_id=$(cast chain-id --rpc-url sepolia 2>/dev/null) ||
        fail "could not read the chain id from RPC_URL: is the URL right and the node reachable?"
    [ "$chain_id" = "$SEPOLIA_CHAIN_ID" ] ||
        fail "RPC_URL is chain $chain_id, not Sepolia ($SEPOLIA_CHAIN_ID): nothing was sent"
}

# Writes the record from the receipts of the broadcast, after checking them on the chain.
record() {
    forge script script/Deploy.s.sol:Deploy --sig 'record()' --rpc-url sepolia ||
        fail "the broadcast is not recorded: $RECORD was not written. Run \`make resume-sepolia\`" \
            "to try again. Do not run \`make deploy-sepolia\`: it would deploy a second pair"
    [ -f "$RECORD" ] || fail "the record step did not write $RECORD"
}

# record_address <key>: an address from the record (the Foundry image has no jq).
record_address() {
    sed -n 's/.*"'"$1"'": *"\(0x[0-9a-fA-F]\{40\}\)".*/\1/p' "$RECORD"
}

# Verifies both recorded contracts. Sends no transaction, so it is safe to run again.
verify() {
    [ -f "$RECORD" ] || fail "$RECORD is missing: there is no recorded deployment to verify"
    token=$(record_address token)
    escrow=$(record_address escrow)
    admin=$(record_address admin)
    arbiter=$(record_address arbiter)
    [ -n "$token" ] && [ -n "$escrow" ] && [ -n "$admin" ] && [ -n "$arbiter" ] ||
        fail "$RECORD does not hold the token, escrow, admin and arbiter addresses"
    escrow_args=$(cast abi-encode 'constructor(address,address,address)' "$token" "$admin" "$arbiter")

    # Both are tried, so that one failure does not hide the state of the other.
    verified=1
    forge verify-contract "$token" src/FixwellTestToken.sol:FixwellTestToken \
        --chain "$SEPOLIA_CHAIN_ID" --verifier etherscan --watch || verified=
    forge verify-contract "$escrow" src/JobEscrow.sol:JobEscrow \
        --chain "$SEPOLIA_CHAIN_ID" --verifier etherscan --watch --constructor-args "$escrow_args" || verified=
    [ -n "$verified" ]
}

record_and_verify() {
    record
    verify || fail "deployed and recorded; run \`make verify-sepolia\` to retry the verification"
}

case ${1:-} in
    deploy)
        load_env
        require_deploy_settings
        [ ! -e "$RECORD" ] ||
            fail "already deployed: $RECORD exists. To deploy a new pair, delete that file and" \
                "$BROADCAST deliberately. To verify the recorded pair, run \`make verify-sepolia\`"
        [ ! -e "$BROADCAST" ] ||
            fail "an earlier broadcast to Sepolia is not recorded: $BROADCAST exists and $RECORD" \
                "does not. Run \`make resume-sepolia\`: it sends what was not sent" \
                "(forge script --resume), then records and verifies. Deploying again would" \
                "create a second pair"
        require_sepolia
        forge script script/Deploy.s.sol:Deploy --rpc-url sepolia --broadcast || {
            [ ! -e "$BROADCAST" ] || fail "the broadcast did not finish and nothing is recorded." \
                "Run \`make resume-sepolia\` to send what was not sent, then record and verify"
            fail "nothing was sent"
        }
        record_and_verify
        ;;
    resume)
        load_env
        require_deploy_settings
        [ ! -e "$RECORD" ] ||
            fail "already recorded: $RECORD exists. To verify the source, run \`make verify-sepolia\`"
        require_sepolia
        forge script script/Deploy.s.sol:Deploy --rpc-url sepolia --broadcast --resume ||
            fail "the broadcast is still not finished and nothing is recorded." \
                "Run \`make resume-sepolia\` again"
        record_and_verify
        ;;
    verify)
        load_env
        require_etherscan_key
        verify || fail "the verification failed; run \`make verify-sepolia\` to retry." \
            "Nothing was sent to the chain"
        ;;
    *)
        fail "usage: sh script/deploy-sepolia.sh deploy|resume|verify"
        ;;
esac
