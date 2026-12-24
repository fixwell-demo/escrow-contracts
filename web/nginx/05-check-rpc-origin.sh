#!/bin/sh
# Runs before the image's template step: the scripts in /docker-entrypoint.d run in name
# order, and the container stops when one fails.
#
# RPC_ORIGIN is written into the Content-Security-Policy header, so it must be a bare http or
# https origin. A value with a blank or a semicolon would add directives to the policy.
# The messages do not show the value: a URL pasted here by mistake may carry a key.
set -eu

fail() {
    echo "rpc-origin: ERROR: $*" >&2
    exit 1
}

usage='set it to the origin of the JSON-RPC endpoint in config.json, such as https://rpc.example.org or http://127.0.0.1:8545'

origin=${RPC_ORIGIN:-}
[ -n "$origin" ] || fail "RPC_ORIGIN is not set: $usage"

# Letters, digits, dots, hyphens, colons and slashes only. This also refuses blanks, line
# breaks, semicolons, quotes, credentials (@), wildcards and IPv6 literals.
case $origin in
    *[!A-Za-z0-9.:/-]*) fail "RPC_ORIGIN holds a character that an origin cannot: $usage" ;;
esac

case $origin in
    http://*) rest=${origin#http://} ;;
    https://*) rest=${origin#https://} ;;
    *) fail "RPC_ORIGIN must start with http:// or https://: $usage" ;;
esac

case $rest in
    */*) fail "RPC_ORIGIN must be an origin with no path and no trailing slash: $usage" ;;
esac

host=${rest%%:*}
case $host in
    '' | .* | -* | *. | *- | *..*) fail "RPC_ORIGIN has no valid host name: $usage" ;;
esac

case $rest in
    *:*)
        port=${rest#*:}
        case $port in
            '' | *[!0-9]* | ??????*) fail "RPC_ORIGIN has no valid port: $usage" ;;
        esac
        [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || fail "RPC_ORIGIN has no valid port: $usage"
        ;;
esac

# The template step skips a directory that is missing or not writable without failing.
output_dir=${NGINX_ENVSUBST_OUTPUT_DIR:?}
mkdir -p "$output_dir"
[ -w "$output_dir" ] || fail "$output_dir is not writable: mount a tmpfs on /tmp"

echo "rpc-origin: the page may connect to $origin"
