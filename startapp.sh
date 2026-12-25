#!/usr/bin/env bash
# Started by the baseimage's app service: installs plugins, then runs OpenRGB with its SDK server.
set -euo pipefail

readonly CONFIG_DIR="${XDG_CONFIG_HOME:-/config/xdg/config}/OpenRGB"
readonly CONFIG="${CONFIG_DIR}/OpenRGB.json"

warn() { printf '[startapp] %s\n' "$*" >&2; }

/init-openrgb-plugins.sh

mkdir -p "$CONFIG_DIR"
[[ -s "$CONFIG" ]] || printf '{}\n' >"$CONFIG"
# UMASK=0077 only covers new files; configs from older images (with plugin tokens) stay 0644.
chmod -R go-rwx "$CONFIG_DIR" 2>/dev/null || warn "could not restrict permissions on ${CONFIG_DIR}"

# edit_config JQ_FILTER WHAT: rewrite OpenRGB.json atomically (temp file in the same directory, then
# rename), so a crash or full disk never leaves a truncated config.
edit_config() {
    local filter="$1" what="$2" tmp
    tmp="$(mktemp "${CONFIG}.XXXXXX")"
    if jq "$filter" "$CONFIG" >"$tmp" && [[ -s "$tmp" ]]; then
        chmod 600 "$tmp"
        mv -f "$tmp" "$CONFIG"
    else
        rm -f "$tmp"
        warn "could not update ${CONFIG}; ${what} may block plugin loading"
    fi
}

# Mark the "I2C/SMBus interfaces failed" box as "don't show again": nobody sits in front of a
# container to close it, and OpenRGB loads plugins only once it is closed.
if [[ "${OPENRGB_HIDE_I2C_WARNING:-1}" == 1 ]]; then
    hash="$(cat /usr/share/openrgb-container/i2c-dialog-hash 2>/dev/null || true)"
    if [[ "$hash" =~ ^[0-9]+$ ]]; then
        # The hash is a 64-bit integer: jq 1.7 keeps the precision of number literals in the
        # filter, but not of numbers passed through --arg/--argjson.
        edit_config ".LogManager.dialog_no_show_hashes |= ((. // []) + [${hash}] | unique)" "the I2C warning"
    else
        warn "no I2C dialog hash in this image; the I2C warning may block plugin loading"
    fi
fi

# The modal "resize unconfigured zones" dialog after detection likewise blocks plugin loading
# until someone closes it in the web GUI. Zones stay resizable per device in the GUI.
[[ "${OPENRGB_SKIP_ZONE_CHECKS:-1}" == 1 ]] \
    && edit_config '.UserInterface.run_zone_checks = false' "the zone check"

# OpenRGB writes one log file per start and never prunes them.
keep="${OPENRGB_KEEP_LOGS:-20}"
if [[ "$keep" =~ ^[0-9]+$ && -d "${CONFIG_DIR}/logs" ]]; then
    find "${CONFIG_DIR}/logs" -maxdepth 1 -type f -printf '%T@ %p\n' | sort -rn | tail -n +"$((keep + 1))" \
        | cut -d' ' -f2- | xargs -r -d '\n' rm -f --
fi

port="${OPENRGB_SERVER_PORT:-6742}"
# openrgb --help documents the server port range as 1024-65535.
if ! [[ "$port" =~ ^[0-9]+$ ]] || ((port < 1024 || port > 65535)); then
    warn "invalid OPENRGB_SERVER_PORT: $port"
    exit 1
fi

# shellcheck source=sdk-host.sh
source /usr/local/lib/openrgb-container/sdk-host.sh
host="$(resolve_sdk_host)" || exit 1

args=(--gui --server --server-host "$host" --server-port "$port")
[[ "${OPENRGB_NOAUTOCONNECT:-1}" == 1 ]] && args+=(--noautoconnect)
# verbose (the image default) logs each plugin load / rejection to the container log.
[[ -n "${OPENRGB_LOGLEVEL:-}" ]] && args+=(--loglevel "$OPENRGB_LOGLEVEL" -v)
[[ -n "${OPENRGB_INITIAL_PROFILE:-}" ]] && args+=(--profile "$OPENRGB_INITIAL_PROFILE")
if [[ -n "${OPENRGB_EXTRA_ARGS:-}" ]]; then
    # xargs splits like a shell (single/double quotes group words) without evaluating anything.
    # Command substitution (not process substitution) so xargs' exit status is checked.
    if ! raw="$(xargs -n 1 printf '%s\n' <<<"$OPENRGB_EXTRA_ARGS")"; then
        warn "cannot parse OPENRGB_EXTRA_ARGS (unbalanced quotes?): $OPENRGB_EXTRA_ARGS"
        exit 1
    fi
    # Whitespace only: xargs prints nothing, and mapfile would turn that into one empty argument.
    if [[ -n "$raw" ]]; then
        mapfile -t extra <<<"$raw"
        args+=("${extra[@]}")
    fi
fi

# Watchdog: if no plugin was loaded within OPENRGB_PLUGIN_WATCHDOG seconds, a modal dialog is most
# likely blocking OpenRGB (e.g. upstream reworded the I2C warning). Say so loudly in the log.
# "Loaded plugin" is only logged at verbose level or above, so skip it at quieter levels.
watchdog="${OPENRGB_PLUGIN_WATCHDOG:-120}"
# Numeric levels: 0 fatal ... 4 verbose, 5 debug, 6 trace.
case "${OPENRGB_LOGLEVEL:-}" in verbose | debug | trace | 4 | 5 | 6) ;; *) watchdog=0 ;; esac
if [[ "$watchdog" =~ ^[1-9][0-9]*$ && -n "$(find "${CONFIG_DIR}/plugins" -maxdepth 1 -name '*.so' -print -quit 2>/dev/null)" ]]; then
    marker="$(mktemp)"
    (
        sleep "$watchdog"
        log="$(find "${CONFIG_DIR}/logs" -maxdepth 1 -type f -newer "$marker" -printf '%T@ %p\n' 2>/dev/null \
            | sort -rn | head -n 1 | cut -d' ' -f2-)"
        rm -f "$marker"
        if [[ -n "$log" ]] && ! grep -q 'PluginManager\] Loaded plugin' "$log"; then
            warn "WARNING: no plugin loaded ${watchdog}s after start; a dialog may be open in the web GUI"
        fi
    ) &
fi

printf '[startapp] %s\n' "$(openrgb --version 2>/dev/null | head -n 1)" >&2
printf '[startapp] exec openrgb %s\n' "${args[*]}" >&2
# OpenRGB loads plugins (native code) into its own process: keep the login secrets out of its
# environment. The base image's services read them before this script runs.
exec env -u WEB_AUTHENTICATION_PASSWORD -u VNC_PASSWORD /usr/bin/openrgb "${args[@]}"
