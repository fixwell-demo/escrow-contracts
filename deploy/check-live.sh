#!/bin/sh
# Checks the deployed page from outside, the way a visitor's browser reaches it. The deploy
# job runs it after a deploy; it can be run by hand at any time. It only reads public URLs.
#
#   sh deploy/check-live.sh [base URL]      default: https://chain.fixwelldemo.com
#
# It passes when
#   - /config.json answers 200 with a JSON object for Sepolia or the local chain, with both
#     contract addresses or neither (neither is the "not connected to a deployment" page)
#   - / answers 200 with the page and the page's own Content-Security-Policy, which lets it
#     connect to the RPC endpoint named in config.json when there is a deployment
#   - both carry an X-Robots-Tag with noindex
#
# A new container takes a moment to be routed, so it tries up to CHECK_LIVE_ATTEMPTS times
# (default 6), CHECK_LIVE_DELAY seconds apart (default 10).
#
# Needs curl and jq.
set -eu

base=${1:-https://chain.fixwelldemo.com}
base=${base%/}
attempts=${CHECK_LIVE_ATTEMPTS:-6}
delay=${CHECK_LIVE_DELAY:-10}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# get <path>: status in $status, headers in $tmp/headers, body in $tmp/body. A request that
# gets no answer has status 000.
get() {
    status=$(curl --silent --max-time 20 --output "$tmp/body" --dump-header "$tmp/headers" \
        --write-out '%{http_code}' "$base$1" 2>/dev/null) || status=000
}

# header <name>: every value of a response header of the last get, one per line.
header() {
    tr -d '\r' <"$tmp/headers" | awk -v name="$1" '
        BEGIN { name = tolower(name) ":" }
        tolower($1) == name { sub(/^[^:]*:[ ]*/, ""); print }'
}

# check: one pass over the checks. Sets $problem and returns 1 at the first that fails.
check() {
    get /config.json
    [ "$status" = 200 ] || { problem="/config.json answered $status, not 200"; return 1; }
    jq --exit-status '
        type == "object"
        and (.chainId == 11155111 or .chainId == 31337)
        and (.rpcUrl | type == "string")
        and ((.escrow == null and .token == null)
             or ((.escrow | type == "string") and (.token | type == "string")))
    ' "$tmp/body" >/dev/null 2>&1 || { problem="/config.json is not a configuration of the page"; return 1; }
    header X-Robots-Tag | grep -qi noindex || { problem="/config.json has no X-Robots-Tag with noindex"; return 1; }
    chain_id=$(jq --raw-output .chainId "$tmp/body")
    escrow=$(jq --raw-output '.escrow // ""' "$tmp/body")
    rpc_origin=$(jq --raw-output '.rpcUrl | capture("^(?<origin>https?://[^/]+)").origin // ""' "$tmp/body" 2>/dev/null) || rpc_origin=

    get /
    [ "$status" = 200 ] || { problem="/ answered $status, not 200"; return 1; }
    grep -q '<div id="root">' "$tmp/body" || { problem="/ is not the page"; return 1; }
    header X-Robots-Tag | grep -qi noindex || { problem="/ has no X-Robots-Tag with noindex"; return 1; }
    policy=$(header Content-Security-Policy)
    # The parts that only the page's own policy has: a proxy's fallback policy has neither.
    case $policy in
        *"connect-src 'self'"*"frame-ancestors 'none'"*) ;;
        '') problem="/ has no Content-Security-Policy"; return 1 ;;
        *) problem="/ does not carry the page's own Content-Security-Policy"; return 1 ;;
    esac
    if [ -n "$escrow" ]; then
        case $policy in
            *"connect-src 'self' $rpc_origin;"*) ;;
            *) problem="the Content-Security-Policy does not let the page connect to the RPC endpoint in config.json"; return 1 ;;
        esac
    fi
}

attempt=1
until check; do
    echo "attempt $attempt of $attempts: $problem"
    [ "$attempt" -lt "$attempts" ] || {
        echo "LIVE CHECK FAILED: $base" >&2
        exit 1
    }
    attempt=$((attempt + 1))
    sleep "$delay"
done

if [ -n "$escrow" ]; then
    echo "ok  $base/config.json: chain $chain_id, escrow $escrow"
else
    echo "ok  $base/config.json: chain $chain_id, not connected to a deployment"
fi
echo "ok  $base/: the page, with its own Content-Security-Policy"
echo "ok  both carry X-Robots-Tag with noindex"
echo "LIVE CHECK OK: $base"
