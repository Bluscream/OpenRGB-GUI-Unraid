#!/usr/bin/env bash
# Started by the baseimage's app service: installs plugins, then runs OpenRGB with its SDK server.
set -euo pipefail

/init-openrgb-plugins.sh

# Mark the "I2C/SMBus interfaces failed" box as "don't show again": nobody sits in front of a
# container to close it, and OpenRGB loads plugins only once it is closed.
hide_i2c_warning() {
    local hash config tmp
    hash="$(cat /usr/share/openrgb-container/i2c-dialog-hash 2>/dev/null)"
    [[ "$hash" =~ ^[0-9]+$ ]] || return 0
    config="${XDG_CONFIG_HOME:-/config/xdg/config}/OpenRGB/OpenRGB.json"
    mkdir -p "$(dirname "$config")"
    [[ -s "$config" ]] || printf '{}\n' >"$config"
    tmp="$(mktemp)"
    # The hash is a 64-bit integer: jq 1.7 keeps the precision of number literals in the
    # filter, but not of numbers passed through --arg/--argjson.
    if jq ".LogManager.dialog_no_show_hashes |= ((. // []) + [${hash}] | unique)" "$config" >"$tmp"; then
        cat "$tmp" >"$config"
    else
        printf '[startapp] could not update %s; the I2C warning may block plugin loading\n' "$config" >&2
    fi
    rm -f "$tmp"
}
[[ "${OPENRGB_HIDE_I2C_WARNING:-1}" == 1 ]] && hide_i2c_warning

# The modal "resize unconfigured zones" dialog after detection likewise blocks plugin loading
# until someone closes it in the web GUI. Zones stay resizable per device in the GUI.
skip_zone_checks() {
    local config tmp
    config="${XDG_CONFIG_HOME:-/config/xdg/config}/OpenRGB/OpenRGB.json"
    [[ -s "$config" ]] || printf '{}\n' >"$config"
    tmp="$(mktemp)"
    if jq '.UserInterface.run_zone_checks = false' "$config" >"$tmp"; then
        cat "$tmp" >"$config"
    else
        printf '[startapp] could not update %s; the zone check may block plugin loading\n' "$config" >&2
    fi
    rm -f "$tmp"
}
[[ "${OPENRGB_SKIP_ZONE_CHECKS:-1}" == 1 ]] && skip_zone_checks

port="${OPENRGB_SERVER_PORT:-6742}"
# openrgb --help documents the server port range as 1024-65535.
if ! [[ "$port" =~ ^[0-9]+$ ]] || ((port < 1024 || port > 65535)); then
    printf '[startapp] invalid OPENRGB_SERVER_PORT: %s\n' "$port" >&2
    exit 1
fi

args=(--gui --server --server-host "${OPENRGB_SERVER_HOST:-0.0.0.0}" --server-port "$port")
[[ "${OPENRGB_NOAUTOCONNECT:-1}" == 1 ]] && args+=(--noautoconnect)
# verbose (the image default) logs each plugin load / rejection to the container log.
[[ -n "${OPENRGB_LOGLEVEL:-}" ]] && args+=(--loglevel "$OPENRGB_LOGLEVEL" -v)
[[ -n "${OPENRGB_INITIAL_PROFILE:-}" ]] && args+=(--profile "$OPENRGB_INITIAL_PROFILE")
if [[ -n "${OPENRGB_EXTRA_ARGS:-}" ]]; then
    read -r -a extra <<<"$OPENRGB_EXTRA_ARGS"
    args+=("${extra[@]}")
fi

printf '[startapp] %s\n' "$(openrgb --version 2>/dev/null | head -n 1)" >&2
printf '[startapp] exec openrgb %s\n' "${args[*]}" >&2
exec /usr/bin/openrgb "${args[@]}"
