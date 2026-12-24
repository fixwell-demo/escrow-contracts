#!/bin/sh
# Smoke test of the front-end image: runs it the way the compose files do (read-only root,
# no capabilities) and checks the status codes, the cache rules and the security headers,
# then checks that it refuses to start with an RPC origin that is not a bare origin.
#
#   docker build -t escrow-contracts-web web
#   sh web/scripts/smoke-image.sh escrow-contracts-web
#
# Needs docker and curl. Removes the containers it starts.
set -eu

image=${1:?usage: smoke-image.sh <image>}
origin=https://rpc.example.test
here=$(cd "$(dirname "$0")" && pwd)
default_config=$here/../public/config.json

name=escrow-web-smoke-$$
tmp=$(mktemp -d)
checks=0

cleanup() {
    status=$?
    trap - EXIT
    docker rm --force "$name" "$name-config" "$name-refused" >/dev/null 2>&1 || true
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

# start <container> [docker run options...]: the image with the hardening of the compose files.
start() {
    container=$1
    shift
    docker run --detach --name "$container" \
        --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges:true \
        --publish 127.0.0.1::8080 "$@" "$image" >/dev/null
}

# wait_healthy <container>: until the image's own health check passes.
wait_healthy() {
    tries=0
    while [ "$(docker inspect --format '{{.State.Health.Status}}' "$1")" != healthy ]; do
        tries=$((tries + 1))
        if [ "$tries" -gt 30 ] || [ "$(docker inspect --format '{{.State.Running}}' "$1")" != true ]; then
            docker logs "$1" >&2 || true
            fail "$1 was not healthy after $tries seconds"
        fi
        sleep 1
    done
}

base_url() {
    echo "http://$(docker port "$1" 8080/tcp | sed -n 1p)"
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

csp="default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self' $origin; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"

# The headers every response carries, also an error response.
assert_security_headers() {
    assert_eq "$1 Content-Security-Policy" "$(header Content-Security-Policy)" "$csp"
    assert_eq "$1 X-Robots-Tag" "$(header X-Robots-Tag)" "noindex, nofollow, noarchive"
    assert_eq "$1 X-Content-Type-Options" "$(header X-Content-Type-Options)" "nosniff"
    assert_eq "$1 Referrer-Policy" "$(header Referrer-Policy)" "no-referrer"
    assert_eq "$1 Permissions-Policy" "$(header Permissions-Policy)" \
        "camera=(), microphone=(), geolocation=(), payment=()"
    assert_eq "$1 Cross-Origin-Opener-Policy" "$(header Cross-Origin-Opener-Policy)" "same-origin"
    # server_tokens off: the name without a version.
    assert_eq "$1 Server" "$(header Server)" "nginx"
}

# ------------------------------------------------------------- default config

start "$name" --env RPC_ORIGIN="$origin"
wait_healthy "$name"
url=$(base_url "$name")
assert_eq "user the container runs as" "$(docker exec "$name" id -u)" 101

get "$url/"
assert_eq "/ status" "$status" 200
assert_eq "/ Content-Type" "$(header Content-Type)" "text/html"
assert_eq "/ Cache-Control" "$(header Cache-Control)" "no-cache"
assert_security_headers /
grep -q '<div id="root">' "$tmp/body" || fail "/ is not the page"
script=$(sed -n 's/.*<script[^>]* src="\(\/assets\/[^"]*\.js\)".*/\1/p' "$tmp/body" | sed -n 1p)
[ -n "$script" ] || fail "/ names no script under /assets/"
cp "$tmp/body" "$tmp/index.html"
echo "ok  /: the page, not cached, with the security headers"

get "$url$script"
assert_eq "$script status" "$status" 200
assert_eq "$script Content-Type" "$(header Content-Type)" "application/javascript"
assert_eq "$script Cache-Control" "$(header Cache-Control)" "public, max-age=31536000, immutable"
assert_security_headers "$script"
echo "ok  $script: cached as immutable"

get "$url/config.json"
assert_eq "/config.json status" "$status" 200
assert_eq "/config.json Content-Type" "$(header Content-Type)" "application/json"
assert_eq "/config.json Cache-Control" "$(header Cache-Control)" "no-store"
assert_security_headers /config.json
cmp -s "$tmp/body" "$default_config" || fail "/config.json is not the committed public/config.json"
checks=$((checks + 1))
echo "ok  /config.json: the committed not-deployed file, never stored"

get "$url/assets/missing-00000000.js"
assert_eq "missing asset status" "$status" 404
assert_eq "missing asset Cache-Control" "$(header Cache-Control)" ""
assert_security_headers "missing asset"
get "$url/assets/"
assert_eq "/assets/ status" "$status" 404
get "$url/missing.txt"
assert_eq "/missing.txt status" "$status" 404
echo "ok  a missing file is a 404 with the security headers, and /assets/ is not listed"

get "$url/escrows/42"
assert_eq "unknown path status" "$status" 200
assert_eq "unknown path Cache-Control" "$(header Cache-Control)" "no-cache"
assert_security_headers "unknown path"
cmp -s "$tmp/body" "$tmp/index.html" || fail "an unknown path did not return the page"
checks=$((checks + 1))
echo "ok  an unknown path returns the page"

docker rm --force "$name" >/dev/null

# ------------------------------------------------------------- mounted config

printf '{"chainId":31337,"chainName":"Smoke","rpcUrl":"%s","escrow":null,"token":null,"deployBlock":7,"explorerUrl":""}\n' \
    "$origin" >"$tmp/config.json"
chmod 644 "$tmp/config.json"
start "$name-config" --env RPC_ORIGIN="$origin" --volume "$tmp/config.json:/config/config.json:ro"
wait_healthy "$name-config"
get "$(base_url "$name-config")/config.json"
assert_eq "mounted /config.json status" "$status" 200
cmp -s "$tmp/body" "$tmp/config.json" || fail "/config.json is not the mounted file"
checks=$((checks + 1))
docker rm --force "$name-config" >/dev/null
echo "ok  a config.json mounted at /config/config.json is the one served"

# ------------------------------------------------------------ refused origins

# refused <what> [docker run options...]: the container must stop by itself with an error
# that names RPC_ORIGIN.
refused() {
    what=$1
    shift
    start "$name-refused" "$@"
    tries=0
    while [ "$(docker inspect --format '{{.State.Running}}' "$name-refused")" = true ]; do
        tries=$((tries + 1))
        [ "$tries" -le 10 ] || fail "the container started with $what"
        sleep 1
    done
    code=$(docker inspect --format '{{.State.ExitCode}}' "$name-refused")
    [ "$code" -ne 0 ] || fail "the container exited with 0 with $what"
    docker logs "$name-refused" 2>&1 | grep -q 'rpc-origin: ERROR: RPC_ORIGIN' ||
        fail "the container stopped with $what, but not with the RPC_ORIGIN error"
    docker rm --force "$name-refused" >/dev/null
    checks=$((checks + 1))
}

newline='
'
refused "no RPC_ORIGIN"
refused "an empty RPC_ORIGIN" --env RPC_ORIGIN=
refused "a path" --env RPC_ORIGIN="$origin/v2/key"
refused "a trailing slash" --env RPC_ORIGIN="$origin/"
refused "credentials" --env RPC_ORIGIN="https://user:pass@rpc.example.test"
refused "a semicolon and a directive" --env RPC_ORIGIN="$origin; script-src *"
refused "two origins" --env RPC_ORIGIN="$origin https://other.example.test"
refused "a line break" --env RPC_ORIGIN="$origin${newline}https://other.example.test"
refused "a wildcard" --env RPC_ORIGIN="https://*.example.test"
refused "another scheme" --env RPC_ORIGIN="ws://rpc.example.test"
refused "no scheme" --env RPC_ORIGIN="rpc.example.test"
refused "a port out of range" --env RPC_ORIGIN="$origin:99999"
refused "an empty port" --env RPC_ORIGIN="$origin:"
refused "no host" --env RPC_ORIGIN="https://:8545"
echo "ok  the container refuses to start without a bare http(s) origin in RPC_ORIGIN (14 values)"

echo "IMAGE SMOKE OK ($checks checks)"
