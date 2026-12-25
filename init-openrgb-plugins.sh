#!/usr/bin/env bash
# Install OpenRGB plugins before OpenRGB starts. Never fails container startup.
#
#   PLUGIN_URLS     pipe-delimited https .so or .deb URLs (a .deb's plugin .so is extracted).
#                   Append #sha256=<64 hex> to a URL to pin it: a mismatching download is refused.
#                   Unset: the official Effects plugin matching the image's OpenRGB version.
#                   "none": download nothing.
#   /config/plugins drop-in folder: every *.so here is mirrored into OpenRGB's plugin folder on
#                   each start (any content change, including a downgrade, replaces the copy).
#   PLUGIN_DEST     OpenRGB's plugin folder (default $XDG_CONFIG_HOME/OpenRGB/plugins).
#   PLUGIN_DOWNLOAD_TIMEOUT  seconds per download, retries included (default 180).
#
# Two sources must not share a file name: the first one wins (URLs before drop-ins), later ones
# are skipped with a log line.
#
# Every file installed from either source is recorded in a manifest (/config/.openrgb-plugins.tsv:
# source, file, sha256 of the installed .so, sha256 pin). A managed file whose source is gone (URL removed from PLUGIN_URLS,
# replaced by a new version, or deleted from the drop-in folder) is moved to
# /config/plugins-removed/<timestamp>/ rather than deleted. Files you put into PLUGIN_DEST by hand
# are never touched.
set -uo pipefail

readonly PLUGIN_DEST="${PLUGIN_DEST:-${XDG_CONFIG_HOME:-/config/xdg/config}/OpenRGB/plugins}"
readonly DROPIN_DIR="${PLUGIN_DROPIN_DIR:-/config/plugins}"
readonly MANIFEST="${PLUGIN_MANIFEST:-/config/.openrgb-plugins.tsv}"
readonly REMOVED_DIR="${PLUGIN_REMOVED_DIR:-/config/plugins-removed}"
readonly BUILD_ENV=/usr/share/openrgb-container/build.env
readonly TIMEOUT="${PLUGIN_DOWNLOAD_TIMEOUT:-180}"

log() { printf '%s [init-openrgb-plugins] %s\n' "$(date '+%F %T')" "$*" >&2; }

installed=0 skipped=0 failed=0 removed=0
declare -A old_file=() old_sha=() old_pin=()   # previous manifest: source -> file / sha256 / pin
declare -A new_file=() new_sha=() new_pin=()   # this run
declare -a new_order=()

default_urls() {
    sed -n 's/^DEFAULT_PLUGIN_URLS=//p' "$BUILD_ENV" 2>/dev/null
}

sha_of() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }

is_elf() { [[ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" == 7f454c46 ]]; }

load_manifest() {
    [[ -f "$MANIFEST" ]] || return 0
    local line src file sha pin
    while IFS= read -r line; do
        # Tab is IFS whitespace (empty fields would collapse), so split on a non-whitespace byte.
        IFS=$'\x1f' read -r src file sha pin <<<"${line//$'\t'/$'\x1f'}"
        [[ -n "$src" && -n "$file" && "$file" != */* ]] || continue
        old_file["$src"]="$file"
        old_sha["$src"]="$sha"
        old_pin["$src"]="$pin"
    done <"$MANIFEST"
}

record() {
    local src="$1" file="$2" sha="$3" pin="${4:-}"
    [[ -n "${new_file[$src]+x}" ]] || new_order+=("$src")
    new_file["$src"]="$file"
    new_sha["$src"]="$sha"
    new_pin["$src"]="$pin"
}

# claimed_by_other KEY NAME: another source already installed NAME in this run
claimed_by_other() {
    local k
    for k in "${!new_file[@]}"; do
        [[ "$k" != "$1" && "${new_file[$k]}" == "$2" ]] && return 0
    done
    return 1
}

# place SRC_FILE NAME: atomically install a verified file into PLUGIN_DEST
place() {
    local src="$1" name="$2" part="${PLUGIN_DEST}/.${2}.part"
    install -m 0644 "$src" "$part" && mv -f "$part" "${PLUGIN_DEST}/${name}" && return 0
    rm -f "$part"
    return 1
}

# up_to_date KEY NAME DEST PIN: the installed DEST can stay. For a .deb the installed .so differs
# from the download, so a pin is checked against the manifest's record of the download, never the
# .so itself.
up_to_date() {
    local key="$1" name="$2" dest="$3" pin="$4" got k
    got="$(sha_of "$dest")"
    if [[ -n "${old_file[$key]+x}" ]]; then
        [[ "${old_file[$key]}" == "$name" && "${old_sha[$key]}" == "$got" ]] || return 1
        [[ -z "$pin" || "${old_pin[$key]:-}" == "$pin" ]]
        return
    fi
    # First run with a manifest: adopt a file no other source owns. A pinned URL is adopted only
    # when the file itself matches the pin (a plain .so).
    for k in "${!old_file[@]}"; do
        [[ "${old_file[$k]}" == "$name" ]] && return 1
    done
    [[ -z "$pin" || "$got" == "$pin" ]] || return 1
    log "adopting existing $name into the manifest"
}

install_url() {
    local spec="$1" url pin="" file name tmp so got
    url="${spec%%#*}"
    if [[ "$spec" == *#sha256=* ]]; then
        pin="${spec##*#sha256=}"
        pin="${pin,,}"
        if ! [[ "$pin" =~ ^[0-9a-f]{64}$ ]]; then
            log "invalid #sha256= pin, skipping: $url"
            failed=$((failed + 1))
            return
        fi
    fi
    if [[ "$url" != https://* ]]; then
        log "skipping (only https URLs are allowed): $url"
        failed=$((failed + 1))
        return
    fi
    file="$(basename "${url%%\?*}")"
    case "$file" in
        *.deb) name="${file%.deb}.so" ;;
        *.so) name="$file" ;;
        *) log "skipping (not a .so or .deb): $url"; failed=$((failed + 1)); return ;;
    esac
    if [[ ! "$name" =~ ^[A-Za-z0-9._+-]+$ ]]; then
        log "skipping (unsafe file name): $url"
        failed=$((failed + 1))
        return
    fi

    local dest="${PLUGIN_DEST}/${name}" key="url:${url}"
    if claimed_by_other "$key" "$name"; then
        log "skipping (another source already provides ${name}): $url"
        failed=$((failed + 1))
        return
    fi
    if [[ -f "$dest" ]] && up_to_date "$key" "$name" "$dest" "$pin"; then
        log "already present: $name"
        record "$key" "$name" "$(sha_of "$dest")" "$pin"
        skipped=$((skipped + 1))
        return
    fi

    tmp="$(mktemp -d)"
    log "downloading $url"
    if ! curl --fail --location --silent --show-error --proto '=https' --proto-redir '=https' \
        --connect-timeout 10 --max-time "$TIMEOUT" --retry 3 --retry-delay 2 --retry-all-errors --retry-max-time "$TIMEOUT" \
        -o "${tmp}/${file}" "$url"; then
        log "download failed, continuing without it: $url"
        failed=$((failed + 1))
        rm -rf "$tmp"
        # keep a previous copy (and its manifest entry) so a flaky server does not uninstall it
        [[ -f "$dest" && -n "${old_file[$key]+x}" ]] && record "$key" "$name" "${old_sha[$key]}" "${old_pin[$key]}"
        return
    fi
    if [[ -n "$pin" ]]; then
        got="$(sha_of "${tmp}/${file}")"
        if [[ "$got" != "$pin" ]]; then
            log "sha256 mismatch for $url (got $got, pinned $pin); refusing it"
            failed=$((failed + 1))
            rm -rf "$tmp"
            return
        fi
    fi
    if [[ "$file" == *.deb ]]; then
        mkdir "${tmp}/x"
        if ! dpkg-deb -x "${tmp}/${file}" "${tmp}/x" 2>/dev/null; then
            log "not a valid .deb: $url"
            failed=$((failed + 1))
            rm -rf "$tmp"
            return
        fi
        so="$(find "${tmp}/x" -type f -name '*.so' -print -quit)"
    else
        so="${tmp}/${file}"
    fi
    if [[ -z "$so" ]] || ! is_elf "$so"; then
        log "no ELF plugin .so in $file; refusing it"
        failed=$((failed + 1))
        rm -rf "$tmp"
        return
    fi
    if place "$so" "$name"; then
        log "installed $name"
        record "$key" "$name" "$(sha_of "$dest")" "$pin"
        installed=$((installed + 1))
    else
        log "could not write $dest"
        failed=$((failed + 1))
    fi
    rm -rf "$tmp"
}

mirror_dropins() {
    local so name dest
    for so in "$DROPIN_DIR"/*.so; do
        [[ -f "$so" ]] || continue
        name="$(basename "$so")"
        dest="${PLUGIN_DEST}/${name}"
        if claimed_by_other "dropin:${name}" "$name"; then
            log "ignoring drop-in ${name}: a PLUGIN_URLS entry already provides that file"
            failed=$((failed + 1))
            continue
        elif [[ -f "$dest" ]] && cmp -s "$so" "$dest"; then
            skipped=$((skipped + 1))
        elif ! is_elf "$so"; then
            log "not an ELF file, ignoring drop-in: $name"
            failed=$((failed + 1))
            continue
        elif place "$so" "$name"; then
            log "copied from ${DROPIN_DIR}: $name"
            installed=$((installed + 1))
        else
            log "could not copy drop-in $name"
            failed=$((failed + 1))
            continue
        fi
        record "dropin:${name}" "$name" "$(sha_of "$dest")"
    done
}

# Move managed files whose source disappeared; never touches a file another source still owns.
prune() {
    local src file keep stamp="" k
    for src in "${!old_file[@]}"; do
        [[ -n "${new_file[$src]+x}" ]] && continue
        file="${old_file[$src]}"
        keep=0
        for k in "${!new_file[@]}"; do
            [[ "${new_file[$k]}" == "$file" ]] && keep=1 && break
        done
        ((keep)) && continue
        [[ -f "${PLUGIN_DEST}/${file}" ]] || continue
        [[ -n "$stamp" ]] || { stamp="$(date '+%Y%m%d-%H%M%S')"; mkdir -p "${REMOVED_DIR}/${stamp}"; }
        if mv -f "${PLUGIN_DEST}/${file}" "${REMOVED_DIR}/${stamp}/"; then
            log "removed stale plugin $file (source gone: $src) -> ${REMOVED_DIR}/${stamp}/"
            removed=$((removed + 1))
        fi
    done
}

write_manifest() {
    local tmp="${MANIFEST}.tmp" src
    {
        for src in "${new_order[@]}"; do
            printf '%s\t%s\t%s\t%s\n' "$src" "${new_file[$src]}" "${new_sha[$src]}" "${new_pin[$src]}"
        done
    } >"$tmp" && mv -f "$tmp" "$MANIFEST"
}

main() {
    mkdir -p "$PLUGIN_DEST" "$DROPIN_DIR" 2>/dev/null
    rm -f "${PLUGIN_DEST}"/.*.part 2>/dev/null
    load_manifest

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

    mirror_dropins
    prune
    write_manifest

    log "plugins in ${PLUGIN_DEST}: $(find "$PLUGIN_DEST" -maxdepth 1 -name '*.so' -printf '%f ' 2>/dev/null)"
    log "summary: ${installed} installed, ${skipped} unchanged, ${removed} removed, ${failed} failed"
}

main
exit 0
