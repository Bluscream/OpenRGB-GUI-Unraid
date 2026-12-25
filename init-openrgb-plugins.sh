#!/usr/bin/env bash
# Install OpenRGB plugins before OpenRGB starts. Never fails container startup.
#
#   PLUGIN_URLS     pipe-delimited .so or .deb URLs (a .deb's plugin .so is extracted).
#                   Unset: the official Effects plugin matching the image's OpenRGB version.
#                   "none": download nothing.
#   /config/plugins drop-in folder: every *.so here is copied into OpenRGB's plugin folder on
#                   each start (newer files replace older copies).
#   PLUGIN_DEST     OpenRGB's plugin folder (default $XDG_CONFIG_HOME/OpenRGB/plugins).
set -uo pipefail

readonly PLUGIN_DEST="${PLUGIN_DEST:-${XDG_CONFIG_HOME:-/config/xdg/config}/OpenRGB/plugins}"
readonly DROPIN_DIR="${PLUGIN_DROPIN_DIR:-/config/plugins}"
readonly BUILD_ENV=/usr/share/openrgb-container/build.env

log() { printf '%s [init-openrgb-plugins] %s\n' "$(date '+%F %T')" "$*" >&2; }

installed=0 skipped=0 failed=0

default_urls() {
    sed -n 's/^DEFAULT_PLUGIN_URLS=//p' "$BUILD_ENV" 2>/dev/null
}

install_url() {
    local url="$1" file tmp so dest
    file="$(basename "${url%%\?*}")"
    case "$file" in
        *.deb) dest="${PLUGIN_DEST}/${file%.deb}.so" ;;
        *.so) dest="${PLUGIN_DEST}/${file}" ;;
        *) log "skipping (not a .so or .deb): $url"; failed=$((failed + 1)); return ;;
    esac
    if [[ -f "$dest" ]]; then
        log "already present: $(basename "$dest")"
        skipped=$((skipped + 1))
        return
    fi
    tmp="$(mktemp -d)"
    log "downloading $url"
    if ! curl --fail --location --silent --show-error --connect-timeout 10 --retry 3 \
        --retry-delay 2 -o "${tmp}/${file}" "$url"; then
        log "download failed, continuing without it: $url"
        failed=$((failed + 1))
        rm -rf "$tmp"
        return
    fi
    if [[ "$file" == *.deb ]]; then
        mkdir "${tmp}/x"
        dpkg-deb -x "${tmp}/${file}" "${tmp}/x"
        so="$(find "${tmp}/x" -type f -name '*.so' -print -quit)"
        if [[ -z "$so" ]]; then
            log "no .so inside $file"
            failed=$((failed + 1))
            rm -rf "$tmp"
            return
        fi
    else
        so="${tmp}/${file}"
    fi
    install -m 0644 "$so" "$dest" && log "installed $(basename "$dest")" && installed=$((installed + 1))
    rm -rf "$tmp"
}

main() {
    mkdir -p "$PLUGIN_DEST" "$DROPIN_DIR" 2>/dev/null

    local urls="${PLUGIN_URLS-}" url
    [[ -n "$urls" ]] || urls="$(default_urls)"
    if [[ "$urls" != none ]]; then
        local -a list
        IFS='|' read -r -a list <<<"$urls"
        for url in "${list[@]}"; do
            url="${url#"${url%%[![:space:]]*}"}"
            url="${url%"${url##*[![:space:]]}"}"
            [[ -n "$url" ]] && install_url "$url"
        done
    fi

    local so
    for so in "$DROPIN_DIR"/*.so; do
        [[ -f "$so" ]] || continue
        if [[ "$so" -nt "${PLUGIN_DEST}/$(basename "$so")" ]]; then
            install -m 0644 "$so" "$PLUGIN_DEST/" && log "copied from ${DROPIN_DIR}: $(basename "$so")" \
                && installed=$((installed + 1))
        else
            skipped=$((skipped + 1))
        fi
    done

    log "plugins in ${PLUGIN_DEST}: $(find "$PLUGIN_DEST" -maxdepth 1 -name '*.so' -printf '%f ' 2>/dev/null)"
    log "summary: ${installed} installed, ${skipped} unchanged, ${failed} failed"
}

main
exit 0
