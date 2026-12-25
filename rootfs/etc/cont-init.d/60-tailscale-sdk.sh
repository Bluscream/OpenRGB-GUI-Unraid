#!/bin/sh
# Expose the OpenRGB SDK port (raw TCP) on the tailnet when Unraid's Tailscale hook is in use.
#
# The hook runs tailscaled with userspace networking by default and only configures an HTTPS
# Serve for one port (the noVNC GUI). It also resets all Serve config before applying its own,
# so the TCP forward is added here, after the hook and before the app starts. This runs as
# root (cont-init), which `tailscale serve` needs. Set TAILSCALE_SDK_SERVE=0 to skip.
set -u

[ "${TAILSCALE_SDK_SERVE:-1}" = 1 ] || exit 0
command -v tailscale >/dev/null 2>&1 || exit 0
tailscale status >/dev/null 2>&1 || {
    echo "tailscaled not running; skipping the SDK TCP forward"
    exit 0
}

port="${OPENRGB_SERVER_PORT:-6742}"
if tailscale serve --bg --tcp "$port" "tcp://localhost:${port}" >/dev/null 2>&1; then
    echo "tailnet TCP ${port} -> localhost:${port} (OpenRGB SDK)"
else
    echo "WARNING: could not add the tailnet TCP forward for port ${port}"
fi
exit 0
