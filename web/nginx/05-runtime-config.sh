#!/bin/sh
# Runs when the container starts, before nginx: the scripts in /docker-entrypoint.d run in
# name order, and the container stops when one fails.
#
# Writes the two files that nginx needs, under /tmp (the root file system may be read-only):
#
#   site.conf    the site, with the page's Content-Security-Policy
#   config.json  what the page fetches as /config.json
#
# With none of the deployment variables set, config.json is a copy of /config/config.json:
# the not-deployed file of the image, or one from a volume mounted there. With any of them
# set it is built from them:
#
#   CHAIN_ID        11155111 (Sepolia) or 31337 (local Anvil). Required with any of the others
#   RPC_URL         http or https URL of the JSON-RPC endpoint the page reads from. Required
#                   with CHAIN_ID. It is public: every visitor's browser fetches it
#   ESCROW_ADDRESS  the two contract addresses: both or neither. Neither means not deployed
#   TOKEN_ADDRESS   yet, and the page says so
#   DEPLOY_BLOCK    block the history is read from (default 0)
#   CHAIN_NAME      name shown on the page (default by chain id)
#   EXPLORER_URL    block explorer (default https://sepolia.etherscan.io on Sepolia, none
#                   on the local chain)
#
# RPC_ORIGIN is the origin the page may connect to besides its own (connect-src). Left
# unset, it is the origin of RPC_URL. Set both and they must agree.
#
# An empty variable counts as unset. Every value is checked against a short list of
# characters before it is used, so none can add a directive to the policy, a directive to
# the nginx configuration or a member to the JSON. A message names the variable and never
# shows its value: a URL pasted here by mistake may carry a key.
#
# The three arguments are for the tests, which run this script outside the image.
set -eu

# Letters are the ASCII ones, whatever the locale.
LC_ALL=C
export LC_ALL

source_config=${1:-/config/config.json}
output_dir=${2:-/tmp/nginx}
template=${3:-/etc/nginx/site.conf.template}

fail() {
    echo "runtime-config: ERROR: $*" >&2
    exit 1
}

# check_host <NAME> <host>: a host name whose last label starts with a letter, or a dotted
# IPv4 address. Anything else (a number, 0x7f.1, an IPv6 literal) a browser reads another way
# or not at all.
check_host() {
    case $2 in
        '' | .* | -* | *. | *- | *..* | *[!A-Za-z0-9.-]*) fail "$1 has no valid host name" ;;
    esac
    case ${2##*.} in
        [A-Za-z]*) return 0 ;;
    esac
    parts=0
    rest=$2.
    while [ -n "$rest" ]; do
        part=${rest%%.*}
        rest=${rest#*.}
        parts=$((parts + 1))
        case $part in
            '' | *[!0-9]* | 0?* | ????*) fail "$1 has no valid host name" ;;
        esac
        [ "$part" -le 255 ] || fail "$1 has no valid host name"
    done
    [ "$parts" -eq 4 ] || fail "$1 has no valid host name"
}

# check_url <NAME> <value>: http or https, a host, an optional port and an optional path of
# letters, digits and . _ - /. So no credentials, no query, no fragment, no wildcard and no
# blank. Sets $origin (scheme, host and port as written) and $path.
check_url() {
    [ "${#2}" -le 255 ] || fail "$1 is longer than 255 characters"
    case $2 in
        *[!A-Za-z0-9.:/_-]*)
            fail "$1 holds a character other than letters, digits and . : / _ - (no credentials, query or blank)"
            ;;
    esac
    case $2 in
        http://*) scheme=http ;;
        https://*) scheme=https ;;
        *) fail "$1 must start with http:// or https://" ;;
    esac
    rest=${2#"$scheme"://}
    authority=${rest%%/*}
    path=${rest#"$authority"}
    case $path in
        *:*) fail "$1 has a colon in its path" ;;
    esac
    check_host "$1" "${authority%%:*}"
    case $authority in
        *:*)
            port=${authority#*:}
            case $port in
                '' | 0* | *[!0-9]* | ??????*) fail "$1 has no valid port" ;;
            esac
            [ "$port" -le 65535 ] || fail "$1 has no valid port"
            ;;
    esac
    origin=$scheme://$authority
}

# check_address <NAME> <value>: sets $address, in lower case. The checksum that the case of
# the letters carries cannot be verified here, and the page refuses a wrong one.
check_address() {
    case $2 in
        0x*) ;;
        *) fail "$1 must be 0x and 40 hexadecimal digits" ;;
    esac
    digits=${2#0x}
    case $digits in
        *[!0-9A-Fa-f]*) fail "$1 must be 0x and 40 hexadecimal digits" ;;
    esac
    [ "${#digits}" -eq 40 ] || fail "$1 must be 0x and 40 hexadecimal digits"
    address=0x$(printf '%s' "$digits" | tr 'ABCDEF' 'abcdef')
    [ "$address" != 0x0000000000000000000000000000000000000000 ] || fail "$1 must not be the zero address"
}

chain_id=${CHAIN_ID:-}
rpc_url=${RPC_URL:-}
escrow=${ESCROW_ADDRESS:-}
token=${TOKEN_ADDRESS:-}
deploy_block=${DEPLOY_BLOCK:-}
chain_name=${CHAIN_NAME:-}
explorer_url=${EXPLORER_URL:-}
rpc_origin=${RPC_ORIGIN:-}

# ------------------------------------------------------------------------ check

connect_origin=
if [ -n "$rpc_origin" ]; then
    check_url RPC_ORIGIN "$rpc_origin"
    [ -z "$path" ] || fail "RPC_ORIGIN must be an origin with no path and no trailing slash"
    connect_origin=$origin
fi

from_environment=
if [ -n "$chain_id$rpc_url$escrow$token$deploy_block$chain_name$explorer_url" ]; then
    from_environment=1

    case $chain_id in
        11155111) default_name=Sepolia default_explorer=https://sepolia.etherscan.io ;;
        31337) default_name='Anvil (local)' default_explorer= ;;
        '') fail "CHAIN_ID is not set, and another deployment variable is: set it to 11155111 or 31337" ;;
        *) fail "CHAIN_ID must be 11155111 (Sepolia) or 31337 (local Anvil)" ;;
    esac

    [ -n "$rpc_url" ] || fail "RPC_URL is not set: with CHAIN_ID it is required"
    check_url RPC_URL "$rpc_url"
    if [ -z "$connect_origin" ]; then
        connect_origin=$origin
    elif [ "$connect_origin" != "$origin" ]; then
        fail "RPC_ORIGIN is not the origin of RPC_URL: leave it unset, or make the two agree"
    fi

    if [ -n "$escrow" ] && [ -n "$token" ]; then
        check_address ESCROW_ADDRESS "$escrow"
        escrow_json=\"$address\"
        check_address TOKEN_ADDRESS "$token"
        token_json=\"$address\"
    elif [ -n "$escrow" ]; then
        fail "TOKEN_ADDRESS is not set, and ESCROW_ADDRESS is: set both or neither"
    elif [ -n "$token" ]; then
        fail "ESCROW_ADDRESS is not set, and TOKEN_ADDRESS is: set both or neither"
    else
        escrow_json=null
        token_json=null
    fi

    # A JSON number, and one that JavaScript holds exactly.
    deploy_block=${deploy_block:-0}
    case $deploy_block in
        *[!0-9]* | 0?* | ????????????????*)
            fail "DEPLOY_BLOCK must be a whole number, 0 or more, with no leading zero and at most 15 digits"
            ;;
    esac

    if [ -n "$chain_name" ]; then
        case $chain_name in
            *[!A-Za-z0-9._-]*) fail "CHAIN_NAME holds a character other than letters, digits and . _ - (no blank)" ;;
        esac
        [ "${#chain_name}" -le 32 ] || fail "CHAIN_NAME is longer than 32 characters"
    else
        chain_name=$default_name
    fi

    if [ -n "$explorer_url" ]; then
        check_url EXPLORER_URL "$explorer_url"
    else
        explorer_url=$default_explorer
    fi
else
    [ -f "$source_config" ] && [ -r "$source_config" ] ||
        fail "there is no readable $source_config, and no deployment variable is set"
fi

[ -r "$template" ] || fail "there is no readable $template"
mkdir -p "$output_dir" 2>/dev/null || fail "$output_dir cannot be made: mount a tmpfs on /tmp"
[ -w "$output_dir" ] || fail "$output_dir is not writable: mount a tmpfs on /tmp"

# ------------------------------------------------------------------------ write

umask 022

if [ -n "$from_environment" ]; then
    cat >"$output_dir/config.json" <<JSON
{
  "chainId": $chain_id,
  "chainName": "$chain_name",
  "rpcUrl": "$rpc_url",
  "escrow": $escrow_json,
  "token": $token_json,
  "deployBlock": $deploy_block,
  "explorerUrl": "$explorer_url"
}
JSON
    if [ "$escrow_json" = null ]; then
        echo "runtime-config: config.json is built from the environment: chain $chain_id, no contract addresses yet"
    else
        echo "runtime-config: config.json is built from the environment: chain $chain_id"
    fi
else
    cp "$source_config" "$output_dir/config.json"
    echo "runtime-config: no deployment variable is set: config.json is a copy of $source_config"
fi

connect_src="'self'${connect_origin:+ $connect_origin}"
# The value holds none of the characters that sed reads in a replacement (| & \).
sed "s|__CONNECT_SRC__|$connect_src|" "$template" >"$output_dir/site.conf"
grep -q "connect-src $connect_src;" "$output_dir/site.conf" ||
    fail "$template has no connect-src to fill in"

if [ -n "$connect_origin" ]; then
    echo "runtime-config: the page may connect to itself and to $connect_origin"
else
    echo "runtime-config: the page may connect to itself only"
fi
