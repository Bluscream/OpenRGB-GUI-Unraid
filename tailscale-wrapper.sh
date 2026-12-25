#!/bin/sh
# Installed as /usr/bin/tailscale and /usr/bin/tailscaled; the real binaries are in /usr/lib/tailscale.
#
# Unraid's Tailscale hook starts tailscaled before the base image's /init, and /init
# (cont-init.d/08-clear-tmp-dir.sh) empties /run, deleting the default socket
# /run/tailscale/tailscaled.sock. Both commands therefore default to a socket outside /run, so
# `docker exec <container> tailscale status` keeps working. The directory is root-only (0700):
# the app user and its plugins cannot talk to tailscaled.
#
# Because /usr/bin/tailscale and /usr/bin/tailscaled exist, the hook skips its own install step
# (apt-get plus an unverified download of the newest release on every container creation).
set -eu

TS_SOCKET="${TS_SOCKET:-/var/lib/tailscale-run/tailscaled.sock}"
name="$(basename "$0")"
case "$name" in
    tailscale | tailscaled) ;;
    *) echo "tailscale-wrapper: unexpected name: $name" >&2; exit 2 ;;
esac

# An explicit --socket/-socket from the caller wins.
for arg in "$@"; do
    case "$arg" in
        --socket | --socket=* | -socket | -socket=*) exec "/usr/lib/tailscale/${name}" "$@" ;;
    esac
done

if [ "$name" = tailscaled ]; then
    dir="$(dirname "$TS_SOCKET")"
    mkdir -p "$dir"
    chmod 0700 "$dir"
fi
exec "/usr/lib/tailscale/${name}" --socket="$TS_SOCKET" "$@"
