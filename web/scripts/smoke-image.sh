#!/bin/sh
# Smoke test of the front-end image: runs it the way the compose files do (read-only root,
# no capabilities) and checks
#
#   - with an empty environment: the status codes, the cache rules, the security headers,
#     the not-deployed config.json and a policy that lets the page connect to itself only
#   - with a config.json in a volume and RPC_ORIGIN, as the local demo runs it
#   - with the deployment variables of nginx/testdata/*.env: the config.json built from them
#     against the *.json next to each, and the RPC origin in the policy
#   - that a value which is invalid, inconsistent or an attempt to inject something stops
#     the container, with a message that names the variable and does not show the value
#
#   docker build -t escrow-contracts web
#   sh web/scripts/smoke-image.sh escrow-contracts
#
# Needs docker, curl and jq. Removes the containers it starts.
set -eu

image=${1:?usage: smoke-image.sh <image>}
origin=https://rpc.example.test
here=$(cd "$(dirname "$0")" && pwd)
default_config=$here/../public/config.json
testdata=$here/../nginx/testdata
env_example=$here/../../deploy/.env.example

name=escrow-web-smoke-$$
tmp=$(mktemp -d)
checks=0

cleanup() {
    status=$?
    trap - EXIT
    docker rm --force "$name" "$name-refused" >/dev/null 2>&1 || true
    rm -rf "$tmp"
    [ "$status" -eq 0 ] || echo "IMAGE SMOKE FAILED (exit $status)" >&2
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
    checks=$((checks + 1))
}

# hardened [docker run options...] -- [command...]: the image with the hardening of the
# compose files.
hardened() {
    docker run --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges:true "$@"
}

# start [docker run options...]: the container $name, detached.
start() {
    hardened --detach --name "$name" --publish 127.0.0.1::8080 "$@" "$image" >/dev/null
}

stop() {
    docker rm --force "$name" >/dev/null
}

# wait_healthy: until the image's own health check passes.
wait_healthy() {
    tries=0
    while [ "$(docker inspect --format '{{.State.Health.Status}}' "$name")" != healthy ]; do
        tries=$((tries + 1))
        if [ "$tries" -gt 30 ] || [ "$(docker inspect --format '{{.State.Running}}' "$name")" != true ]; then
            docker logs "$name" >&2 || true
            fail "the container was not healthy after $tries seconds"
        fi
        sleep 1
    done
    url=http://$(docker port "$name" 8080/tcp | sed -n 1p)
}

# get <url>: status in $status, headers in $tmp/headers, body in $tmp/body.
get() {
    status=$(curl --silent --show-error --output "$tmp/body" --dump-header "$tmp/headers" \
        --write-out '%{http_code}' "$1")
}

# header <name>: the value of a response header of the last get, or nothing.
header() {
    tr -d '\r' <"$tmp/headers" | awk -v name="$1" '
        BEGIN { name = tolower(name) ":" }
        tolower($1) == name { sub(/^[^:]*:[ ]*/, ""); print; exit }'
}

# csp <connect-src>: the whole policy.
csp() {
    echo "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src $1; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
}

# assert_security_headers <what> <connect-src>: the headers every response carries, also an
# error response.
assert_security_headers() {
    assert_eq "$1 Content-Security-Policy" "$(header Content-Security-Policy)" "$(csp "$2")"
    assert_eq "$1 X-Robots-Tag" "$(header X-Robots-Tag)" "noindex, nofollow, noarchive"
    assert_eq "$1 X-Content-Type-Options" "$(header X-Content-Type-Options)" "nosniff"
    assert_eq "$1 Referrer-Policy" "$(header Referrer-Policy)" "no-referrer"
    assert_eq "$1 Permissions-Policy" "$(header Permissions-Policy)" \
        "camera=(), microphone=(), geolocation=(), payment=()"
    assert_eq "$1 Cross-Origin-Opener-Policy" "$(header Cross-Origin-Opener-Policy)" "same-origin"
    # server_tokens off: the name without a version.
    assert_eq "$1 Server" "$(header Server)" "nginx"
}

# assert_config <what> <expected file> <connect-src>: /config.json holds the same values as
# the file, is never stored, and comes with the policy.
assert_config() {
    get "$url/config.json"
    assert_eq "$1: /config.json status" "$status" 200
    assert_eq "$1: /config.json Content-Type" "$(header Content-Type)" "application/json"
    assert_eq "$1: /config.json Cache-Control" "$(header Cache-Control)" "no-store"
    assert_security_headers "$1: /config.json" "$3"
    served=$(jq --sort-keys --compact-output . "$tmp/body") || fail "$1: /config.json is not JSON"
    assert_eq "$1: /config.json" "$served" "$(jq --sort-keys --compact-output . "$2")"
}

# ------------------------------------------------------------------ the image

# The server refuses an image that carries routing labels of its own.
labels=$(docker image inspect --format '{{json .Config.Labels}}' "$image" |
    jq --raw-output '(. // {}) | keys[] | select(ascii_downcase | startswith("traefik"))')
assert_eq "Traefik labels on the image" "$labels" ""
assert_eq "user of the image" "$(docker image inspect --format '{{.Config.User}}' "$image")" 101

# ---------------------------------------------------------- empty environment

start
wait_healthy
assert_eq "user the container runs as" "$(docker exec "$name" id -u)" 101

get "$url/"
assert_eq "/ status" "$status" 200
assert_eq "/ Content-Type" "$(header Content-Type)" "text/html"
assert_eq "/ Cache-Control" "$(header Cache-Control)" "no-cache"
assert_security_headers / "'self'"
grep -q '<div id="root">' "$tmp/body" || fail "/ is not the page"
script=$(sed -n 's/.*<script[^>]* src="\(\/assets\/[^"]*\.js\)".*/\1/p' "$tmp/body" | sed -n 1p)
[ -n "$script" ] || fail "/ names no script under /assets/"
cp "$tmp/body" "$tmp/index.html"
echo "ok  /: the page, not cached, with the security headers and connect-src 'self' alone"

get "$url$script"
assert_eq "$script status" "$status" 200
assert_eq "$script Content-Type" "$(header Content-Type)" "application/javascript"
assert_eq "$script Cache-Control" "$(header Cache-Control)" "public, max-age=31536000, immutable"
assert_security_headers "$script" "'self'"
echo "ok  $script: cached as immutable"

assert_config "empty environment" "$default_config" "'self'"
cmp -s "$tmp/body" "$default_config" || fail "/config.json is not the committed public/config.json"
checks=$((checks + 1))
echo "ok  /config.json: the committed not-deployed file, never stored"

get "$url/assets/missing-00000000.js"
assert_eq "missing asset status" "$status" 404
assert_eq "missing asset Cache-Control" "$(header Cache-Control)" ""
assert_security_headers "missing asset" "'self'"
get "$url/assets/"
assert_eq "/assets/ status" "$status" 404
get "$url/missing.txt"
assert_eq "/missing.txt status" "$status" 404
echo "ok  a missing file is a 404 with the security headers, and /assets/ is not listed"

get "$url/escrows/42"
assert_eq "unknown path status" "$status" 200
assert_eq "unknown path Cache-Control" "$(header Cache-Control)" "no-cache"
assert_security_headers "unknown path" "'self'"
cmp -s "$tmp/body" "$tmp/index.html" || fail "an unknown path did not return the page"
checks=$((checks + 1))
echo "ok  an unknown path returns the page"

stop

# The example file copied to the server as it is, every line empty.
start --env-file "$env_example"
wait_healthy
assert_config "deploy/.env.example" "$default_config" "'self'"
stop
echo "ok  deploy/.env.example as committed, every line empty, gives the same not-deployed page"

# ------------------------------------------------- config.json from a volume

# The local demo: a config.json mounted at /config, and the origin in RPC_ORIGIN.
printf '{"chainId":31337,"chainName":"Smoke","rpcUrl":"%s","escrow":null,"token":null,"deployBlock":7,"explorerUrl":""}\n' \
    "$origin" >"$tmp/config.json"
chmod 644 "$tmp/config.json"
start --env RPC_ORIGIN="$origin" --volume "$tmp/config.json:/config/config.json:ro"
wait_healthy
assert_config "mounted file" "$tmp/config.json" "'self' $origin"
cmp -s "$tmp/body" "$tmp/config.json" || fail "/config.json is not the mounted file"
checks=$((checks + 1))
get "$url/missing.txt"
assert_eq "/missing.txt status with RPC_ORIGIN" "$status" 404
assert_security_headers "a 404 with RPC_ORIGIN" "'self' $origin"
stop
echo "ok  a config.json mounted at /config/config.json is the one served, with RPC_ORIGIN in connect-src"

# ------------------------------------------------- config.json from variables

# from_variables <fixture> <connect-src>: nginx/testdata/<fixture>.env gives <fixture>.json.
from_variables() {
    start --env-file "$testdata/$1.env"
    wait_healthy
    assert_config "$1.env" "$testdata/$1.json" "$2"
    get "$url/"
    assert_eq "$1.env: / status" "$status" 200
    assert_security_headers "$1.env: /" "$2"
    stop
}

from_variables sepolia "'self' $origin"
assert_eq "sepolia.json escrow" "$(jq --raw-output .escrow "$testdata/sepolia.json")" \
    0x5fbdb2315678afecb367f032d93f642f64180aa3
echo "ok  Sepolia variables give the expected config.json, and the origin of RPC_URL in connect-src"

from_variables sepolia-no-addresses "'self' $origin"
assert_eq "sepolia-no-addresses.json escrow and token" \
    "$(jq --compact-output '[.escrow, .token]' "$testdata/sepolia-no-addresses.json")" "[null,null]"
echo "ok  without the two addresses config.json holds null for both"

from_variables anvil "'self' http://127.0.0.1:8545"
echo "ok  every variable set, with an RPC_ORIGIN that agrees with RPC_URL"

# -------------------------------------------------------------- refused values

# Put in every refused value that has room for it: no message may repeat it.
marker=kept-out-of-the-logs

# refused <what> <VARIABLE> [docker run options...]: with these options on top of a valid
# set of variables, the start script must fail with an error that names the variable, and
# the output must not hold the marker. The command is `nginx -t`: the image's entrypoint
# runs the start scripts for it as for the server, and a value that is wrongly accepted
# ends the test at once instead of leaving a server running.
refused() {
    what=$1
    variable=$2
    shift 2
    code=0
    hardened --rm --env-file "$testdata/sepolia.env" "$@" "$image" nginx -t >"$tmp/refused.log" 2>&1 || code=$?
    [ "$code" -ne 0 ] || fail "the container started with $what"
    grep -q "runtime-config: ERROR: $variable " "$tmp/refused.log" ||
        fail "the container stopped with $what, but not with an error that names $variable"
    if grep -q "$marker" "$tmp/refused.log"; then
        fail "the output shows the value with $what"
    fi
    checks=$((checks + 1))
    refusals=$((refusals + 1))
}
refusals=0

# The same command with nothing changed passes, so each refusal below is due to its value.
hardened --rm --env-file "$testdata/sepolia.env" "$image" nginx -t >"$tmp/accepted.log" 2>&1 ||
    fail "nginx -t failed with the valid variables"
checks=$((checks + 1))

newline='
'
bad=https://$marker.example.test
address=0x5fbdb2315678afecb367f032d93f642f64180aa3

refused "another chain" CHAIN_ID --env CHAIN_ID=1
refused "a chain id with more after it" CHAIN_ID --env CHAIN_ID="11155111$marker"
refused "no chain id" CHAIN_ID --env CHAIN_ID=
refused "no RPC URL" RPC_URL --env RPC_URL=
refused "one address without the other" TOKEN_ADDRESS --env TOKEN_ADDRESS=
refused "the other address without the one" ESCROW_ADDRESS --env ESCROW_ADDRESS=
refused "a short address" ESCROW_ADDRESS --env ESCROW_ADDRESS=0x5fbdb2315678afecb367f032d93f642f64180aa
refused "an address that is not hexadecimal" TOKEN_ADDRESS --env TOKEN_ADDRESS=0xzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz
refused "the zero address" ESCROW_ADDRESS --env ESCROW_ADDRESS=0x0000000000000000000000000000000000000000
refused "an address followed by a JSON member" TOKEN_ADDRESS --env TOKEN_ADDRESS="$address\",\"$marker\":\""
refused "a negative block" DEPLOY_BLOCK --env DEPLOY_BLOCK=-1
refused "a block with a leading zero" DEPLOY_BLOCK --env DEPLOY_BLOCK=007
refused "a block followed by a JSON member" DEPLOY_BLOCK --env DEPLOY_BLOCK="1,\"$marker\":1"
refused "a chain name with a quote" CHAIN_NAME --env CHAIN_NAME="$marker\""
refused "a chain name with a blank" CHAIN_NAME --env CHAIN_NAME="$marker testnet"
refused "an explorer URL with a query" EXPLORER_URL --env EXPLORER_URL="$bad/?network=test"
refused "an explorer URL with another scheme" EXPLORER_URL --env EXPLORER_URL="javascript:alert($marker)"
refused "an RPC URL with credentials" RPC_URL --env RPC_URL="https://user:$marker@rpc.example.test"
refused "an RPC URL with a query" RPC_URL --env RPC_URL="$bad/?key=1"
refused "an RPC URL with another scheme" RPC_URL --env RPC_URL="wss://$marker.example.test"
refused "an RPC URL with no scheme" RPC_URL --env RPC_URL="$marker.example.test"
refused "an RPC URL with no host" RPC_URL --env RPC_URL="https:///$marker"
refused "an RPC URL with a port out of range" RPC_URL --env RPC_URL="$bad:99999"
refused "an RPC URL with an empty port" RPC_URL --env RPC_URL="$bad:"
refused "an RPC URL with a wildcard" RPC_URL --env RPC_URL="https://*.$marker.example.test"
refused "an RPC URL with a double quote" RPC_URL --env RPC_URL="$bad/\",\"escrow\":\"0x00"
refused "an RPC URL with a single quote and a directive" RPC_URL --env RPC_URL="$bad'; script-src *"
refused "an RPC URL with a semicolon and an nginx directive" RPC_URL --env RPC_URL="$bad\"; return 200 $marker; #"
refused "an RPC URL with a line break" RPC_URL --env RPC_URL="$bad${newline}https://other.example.test"
# shellcheck disable=SC2016 # the value is meant to reach the container unexpanded
refused "an RPC URL with a command substitution" RPC_URL --env RPC_URL="$bad"'/$(id)'
# shellcheck disable=SC2016
refused "an RPC URL with a variable" RPC_URL --env RPC_URL="$bad"'/${HOME}'
refused "an RPC URL with a backslash" RPC_URL --env RPC_URL="$bad\\"
refused "an RPC URL with a letter outside ASCII" RPC_URL --env RPC_URL="https://$marker.exämple.test"
refused "an RPC origin that is not the origin of the RPC URL" RPC_ORIGIN --env RPC_ORIGIN="$bad"
refused "an RPC origin with another port" RPC_ORIGIN --env RPC_ORIGIN="$origin:8443"
refused "an RPC origin with a path" RPC_ORIGIN --env RPC_ORIGIN="$origin/v2/$marker"
refused "an RPC origin with a trailing slash" RPC_ORIGIN --env RPC_ORIGIN="$origin/"
refused "an RPC origin with credentials" RPC_ORIGIN --env RPC_ORIGIN="https://user:$marker@rpc.example.test"
refused "an RPC origin with a semicolon and a directive" RPC_ORIGIN --env RPC_ORIGIN="$origin; script-src $bad"
refused "two RPC origins" RPC_ORIGIN --env RPC_ORIGIN="$origin $bad"
refused "an RPC origin with a line break" RPC_ORIGIN --env RPC_ORIGIN="$origin${newline}$bad"
refused "an RPC origin with a wildcard" RPC_ORIGIN --env RPC_ORIGIN="https://*.example.test"
refused "an RPC origin with another scheme" RPC_ORIGIN --env RPC_ORIGIN="ws://rpc.example.test"
refused "an RPC origin with no scheme" RPC_ORIGIN --env RPC_ORIGIN="rpc.example.test"
refused "an RPC origin with a port out of range" RPC_ORIGIN --env RPC_ORIGIN="$origin:99999"
refused "an RPC origin with an empty port" RPC_ORIGIN --env RPC_ORIGIN="$origin:"
refused "an RPC origin with no host" RPC_ORIGIN --env RPC_ORIGIN="https://:8545"
echo "ok  the start script refuses $refusals invalid, inconsistent or injected values without showing them"

# As the server runs it: a refused value stops the container by itself.
start --env CHAIN_ID=11155111 --env RPC_URL="$bad/?key=1"
tries=0
while [ "$(docker inspect --format '{{.State.Running}}' "$name")" = true ]; do
    tries=$((tries + 1))
    [ "$tries" -le 10 ] || fail "the container kept running with an invalid RPC_URL"
    sleep 1
done
code=$(docker inspect --format '{{.State.ExitCode}}' "$name")
[ "$code" -ne 0 ] || fail "the container exited with 0 with an invalid RPC_URL"
docker logs "$name" >"$tmp/refused.log" 2>&1
grep -q 'runtime-config: ERROR: RPC_URL ' "$tmp/refused.log" ||
    fail "the container stopped with an invalid RPC_URL, but not with the RPC_URL error"
if grep -q "$marker" "$tmp/refused.log"; then
    fail "the logs show the invalid RPC_URL"
fi
checks=$((checks + 1))
stop
echo "ok  a container started with an invalid value stops by itself, and its logs do not show the value"

echo "IMAGE SMOKE OK ($checks checks)"
