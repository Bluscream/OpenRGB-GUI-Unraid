#!/usr/bin/env bash
# Sourced by startapp.sh and healthcheck.sh: resolves OPENRGB_SERVER_HOST to the address the SDK
# server binds to.
#
# auto-bridge (default): the container's own Docker network address (Docker writes it into
# /etc/hosts, which `hostname -i` reads). The published port reaches it through Docker's DNAT,
# but connections to 127.0.0.1 are refused. That matters with Unraid's Tailscale hook: userspace
# tailscaled forwards every tailnet port of the container's node to 127.0.0.1, so a localhost or
# 0.0.0.0 bind would expose the unauthenticated SDK at <tailscale-hostname>:6742.
# Any other value is passed to --server-host unchanged (e.g. 0.0.0.0 or 127.0.0.1).

# resolve_sdk_host: print the bind address, or fail with a message on stderr.
resolve_sdk_host() {
    local want="${OPENRGB_SERVER_HOST:-auto-bridge}" addr
    if [[ "$want" != auto-bridge ]]; then
        printf '%s\n' "$want"
        return 0
    fi
    for addr in $(hostname -i 2>/dev/null); do
        if [[ "$addr" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ && "$addr" != 127.* ]]; then
            printf '%s\n' "$addr"
            return 0
        fi
    done
    printf 'OPENRGB_SERVER_HOST=auto-bridge: no container IPv4 address found (hostname -i: %s)\n' \
        "$(hostname -i 2>&1)" >&2
    return 1
}
