#!/usr/bin/env bash
# Docker HEALTHCHECK: OpenRGB SDK server plus web GUI.
#
# SDK: a real handshake, i.e. a REQUEST_PROTOCOL_VERSION packet (header "ORGB", device 0, packet
# id 40, size 4, payload = client protocol version) answered with a reply starting with "ORGB".
# OpenRGB logs "recv_select failed receiving magic" whenever any client disconnects, so the
# handshake runs on the first check and then every HEALTHCHECK_SDK_EVERY-th check (default 10);
# the checks in between only confirm the port is in LISTEN state (no connection, no log line).
# Web: any HTTP status from the noVNC port (a redirect to the login page counts as up).
set -uo pipefail

port="${OPENRGB_SERVER_PORT:-6742}"
web="${WEB_LISTENING_PORT:-5800}"
every="${HEALTHCHECK_SDK_EVERY:-10}"
[[ "$every" =~ ^[1-9][0-9]*$ ]] || every=10
state=/tmp/.healthcheck-count
# Same bind address as startapp.sh (auto-bridge: the container's Docker network address).
# shellcheck source=sdk-host.sh
source /usr/local/lib/openrgb-container/sdk-host.sh
host="$(resolve_sdk_host)" || exit 1
[[ "$host" =~ ^(0\.0\.0\.0|::)$ ]] && host=127.0.0.1

sdk_handshake() {
    local reply
    exec 3<>"/dev/tcp/${host}/${port}" || return 1
    printf 'ORGB\x00\x00\x00\x00\x28\x00\x00\x00\x04\x00\x00\x00\x04\x00\x00\x00' >&3
    reply="$(timeout 5 head -c 4 <&3 2>/dev/null)"
    exec 3>&-
    [[ "$reply" == ORGB ]]
}

# LISTEN (state 0A) on the SDK port in /proc/net/tcp or tcp6
sdk_listening() {
    local hex
    printf -v hex '%04X' "$port"
    awk -v p=":${hex}" '$2 ~ p"$" && $4 == "0A" { found = 1 } END { exit !found }' \
        /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

web_ok() {
    [[ "$web" == -1 ]] && return 0
    local scheme=http code
    [[ "${SECURE_CONNECTION:-0}" == 1 ]] && scheme=https
    code="$(curl -sk -o /dev/null -m 5 -w '%{http_code}' "${scheme}://127.0.0.1:${web}/")"
    [[ "$code" =~ ^[1-5][0-9][0-9]$ ]]
}

count="$(cat "$state" 2>/dev/null || echo 0)"
[[ "$count" =~ ^[0-9]+$ ]] || count=0
fail() {
    echo 0 >"$state" 2>/dev/null # the next check after a failure does the full handshake
    echo "$*"
    exit 1
}
if ((count % every == 0)); then
    sdk_handshake || fail "OpenRGB SDK server on ${host}:${port} did not answer the handshake"
    what="SDK handshake"
else
    sdk_listening || fail "OpenRGB SDK server is not listening on port ${port}"
    what="SDK listening"
fi
web_ok || fail "web GUI on port ${web} did not answer"
echo "$((count + 1))" >"$state" 2>/dev/null
echo "ok (${what})"
