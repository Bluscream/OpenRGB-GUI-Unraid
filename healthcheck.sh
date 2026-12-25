#!/usr/bin/env bash
# Docker HEALTHCHECK: a real OpenRGB SDK handshake plus a web GUI request.
#
# SDK: send a REQUEST_PROTOCOL_VERSION packet (header "ORGB", device 0, packet id 40, size 4,
# payload = client protocol version) and expect a reply starting with "ORGB". A bare TCP connect
# would make OpenRGB log "recv_select failed receiving magic" on every probe.
# Web: any HTTP status from the noVNC port (401 with web authentication counts as up).
set -uo pipefail

port="${OPENRGB_SERVER_PORT:-6742}"
web="${WEB_LISTENING_PORT:-5800}"
host=127.0.0.1
[[ "${OPENRGB_SERVER_HOST:-0.0.0.0}" =~ ^(0\.0\.0\.0|::|127\.0\.0\.1)$ ]] || host="$OPENRGB_SERVER_HOST"

sdk_ok() {
    local reply
    exec 3<>"/dev/tcp/${host}/${port}" || return 1
    printf 'ORGB\x00\x00\x00\x00\x28\x00\x00\x00\x04\x00\x00\x00\x04\x00\x00\x00' >&3
    reply="$(timeout 5 head -c 4 <&3 2>/dev/null)"
    exec 3>&-
    [[ "$reply" == ORGB ]]
}

web_ok() {
    [[ "$web" == -1 ]] && return 0
    local scheme=http code
    [[ "${SECURE_CONNECTION:-0}" == 1 ]] && scheme=https
    code="$(curl -sk -o /dev/null -m 5 -w '%{http_code}' "${scheme}://127.0.0.1:${web}/")"
    [[ "$code" =~ ^[1-5][0-9][0-9]$ ]]
}

sdk_ok || { echo "OpenRGB SDK server on ${host}:${port} did not answer the handshake"; exit 1; }
web_ok || { echo "web GUI on port ${web} did not answer"; exit 1; }
echo ok
