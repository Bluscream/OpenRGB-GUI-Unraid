#!/usr/bin/env bash
# Produce an installable OpenRGB .deb for Debian 13 (trixie) amd64 from an OPENRGB_VERSION selector,
# plus the hidapi-hotplug runtime packages it depends on. Every download is checked against
# checksums.txt.
#
#   fetch-openrgb.sh OUT_DIR
#
# Environment:
#   OPENRGB_VERSION  latest | beta | alpha | release tag / bare version | commit hash (default latest)
#   OPENRGB_BUILD    auto (default): the release's official trixie .deb, else build from source
#                    deb: official .deb only (fail if the release has none)
#                    source: always build the .deb from the resolved commit
#   HIDAPI_VERSION   hidapi-hotplug release (default 0.15.0)
#   CHECKSUMS        checksum list (default checksums.txt next to this script's parent dir)
#   ALLOW_UNVERIFIED 1: accept assets missing from CHECKSUMS (their hash is logged); a listed asset
#                    with a different hash always fails
#   REQUIRE_DEFAULT_PLUGIN 1: fail when no default Effects plugin is found (stable builds)
#   GITLAB_TOKEN     optional read_api token for GitLab lookups (alpha / commit selectors)
#
# Writes OUT_DIR/openrgb.deb, OUT_DIR/hidapi-*.deb and OUT_DIR/build.env (KEY=VALUE, see
# resolve-openrgb.sh, plus OPENRGB_BUILD_METHOD, OPENRGB_DEB_URL, OPENRGB_DEB_SHA256 and
# DEFAULT_PLUGIN_URLS).
#
# Version resolution is resolve-openrgb.sh (shared with Bluscream/unraid-openrgb). Its GitLab CI
# artifacts are AppImages; the container wants a trixie .deb (system Qt 6.8, which out-of-tree
# plugins link against), so a CI build is rebuilt from source at the same commit instead.

set -Eeuo pipefail

readonly CODEBERG_API="https://codeberg.org/api/v1/repos/OpenRGB/OpenRGB"
readonly CODEBERG_GIT="https://codeberg.org/OpenRGB/OpenRGB.git"
readonly EFFECTS_API="https://codeberg.org/api/v1/repos/OpenRGB/OpenRGBEffectsPlugin"
# The only place the hidapi-hotplug version is set (Dockerfile.gui passes HIDAPI_VERSION only when
# overridden on the command line).
readonly HIDAPI_VERSION="${HIDAPI_VERSION:-0.15.0}"
readonly HIDAPI_URL="https://codeberg.org/OpenRGB/hidapi-hotplug/releases/download/hidapi-hotplug-${HIDAPI_VERSION}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly CHECKSUMS="${CHECKSUMS:-${SCRIPT_DIR}/../checksums.txt}"

log() { printf '[fetch-openrgb] %s\n' "$*" >&2; }
die() {
    printf '[fetch-openrgb] error: %s\n' "$*" >&2
    exit 1
}

fetch_json() {
    curl --globoff --fail --location --proto '=https' --proto-redir '=https' --retry 3 \
        --retry-max-time 60 --max-time 120 --silent --show-error "$1"
}

# value of KEY in KEY=VALUE text (no shell evaluation of upstream data)
kv() { sed -n "s/^$1=//p" <<<"$2" | head -n 1; }

# Pinned sha256 of an asset name from CHECKSUMS, or nothing.
pinned_sha() {
    [[ -f "$CHECKSUMS" ]] || return 0
    awk -v n="$1" '$1 !~ /^#/ && $2 == n { print $1; exit }' "$CHECKSUMS"
}

# download URL DEST: fetch over https only and verify against CHECKSUMS by the URL's file name.
# Prints the file's sha256.
download() {
    local url="$1" dest="$2" name want got
    name="$(basename "${url%%\?*}")"
    log "downloading $url"
    curl --fail --location --proto '=https' --proto-redir '=https' --retry 3 --retry-max-time 120 \
        --max-time 900 --silent --show-error -o "$dest" "$url"
    got="$(sha256sum "$dest" | cut -d' ' -f1)"
    want="$(pinned_sha "$name")"
    if [[ -n "$want" ]]; then
        [[ "$got" == "$want" ]] || die "checksum mismatch for ${name}: got ${got}, pinned ${want}"
        log "verified ${name} (sha256 ${got})"
    elif [[ "${ALLOW_UNVERIFIED:-0}" == 1 ]]; then
        log "WARNING: ${name} is not in checksums.txt; accepted unverified (sha256 ${got})"
    else
        die "${name} is not in checksums.txt (sha256 ${got}); add it or set ALLOW_UNVERIFIED=1"
    fi
    printf '%s\n' "$got"
}

# Codeberg-only fallback when the GitLab lookups behind alpha / commit selectors fail
# (anonymous GitLab API calls are rate limited per IP). Prints resolver-style KEY=VALUE lines.
resolve_from_codeberg() {
    local selector="$1" json commit date channel
    if [[ "$selector" == alpha ]]; then
        json="$(fetch_json "${CODEBERG_API}/branches/master")"
        commit="$(jq -r '.commit.id' <<<"$json")"
        date="$(jq -r '.commit.timestamp' <<<"$json")"
        channel=alpha
    else
        json="$(fetch_json "${CODEBERG_API}/git/commits/${selector}")"
        commit="$(jq -r '.sha' <<<"$json")"
        date="$(jq -r '.commit.committer.date' <<<"$json")"
        channel=commit
    fi
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "could not resolve $selector on Codeberg"
    [[ "$date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.+Z-]+$ ]] || date=""
    log "GitLab lookup failed; using Codeberg ${selector} -> ${commit} (built from source)"
    printf 'OPENRGB_REQUESTED=%s\nOPENRGB_CHANNEL=%s\nOPENRGB_VERSION=\nUPSTREAM_TAG=\n' "$selector" "$channel"
    printf 'UPSTREAM_COMMIT=%s\nUPSTREAM_PUBLISHED_AT=%s\n' "$commit" "$date"
    printf 'UPSTREAM_SOURCE_URL=https://codeberg.org/OpenRGB/OpenRGB/commit/%s\n' "$commit"
    printf 'UPSTREAM_ARTIFACT_KIND=source\n'
}

resolve() {
    local selector="$1" resolved
    if resolved="$("${SCRIPT_DIR}/resolve-openrgb.sh" "$selector")"; then
        printf '%s\n' "$resolved"
        return
    fi
    if [[ "$selector" == alpha || "$selector" =~ ^[0-9a-fA-F]{7,40}$ ]]; then
        resolve_from_codeberg "${selector,,}"
        return
    fi
    die "could not resolve OPENRGB_VERSION=$selector"
}

# URL of the release's official trixie amd64 .deb, or nothing.
release_deb_url() {
    fetch_json "${CODEBERG_API}/releases/tags/$1" | jq -r '
        [.assets[] | select(.name | test("^openrgb_[A-Za-z0-9._]+_amd64_trixie_[0-9a-f]+\\.deb$"))]
        | .[0].browser_download_url // empty'
}

# fetch_hidapi OUT_DIR PKG...: hidapi-hotplug packages (hidraw0, libusb0, dev) as OUT_DIR/hidapi-PKG.deb
fetch_hidapi() {
    local out="$1" pkg
    shift
    for pkg in "$@"; do
        download "${HIDAPI_URL}/libhidapi-hotplug-${pkg}_${HIDAPI_VERSION}-1_trixie_amd64.deb" \
            "${out}/hidapi-${pkg}.deb" >/dev/null
    done
}

install_source_build_deps() {
    log "installing source build dependencies"
    apt-get update
    apt-get install -y --no-install-recommends build-essential debhelper devscripts fakeroot git \
        pkg-config qt6-base-dev qt6-base-dev-tools qt6-tools-dev-tools qmake6 \
        libusb-1.0-0-dev libmbedtls-dev
    local dir
    dir="$(mktemp -d)"
    fetch_hidapi "$dir" dev libusb0 hidraw0
    apt-get install -y --no-install-recommends "${dir}"/*.deb
    # Upstream's scripts call plain `qmake`; trixie only ships `qmake6`.
    command -v qmake >/dev/null || ln -s "$(command -v qmake6)" /usr/local/bin/qmake
}

# Same steps as upstream's "Linux amd64 .deb (Debian Trixie)" CI job, at an exact commit.
build_from_source() {
    local commit="$1" out="$2" src
    install_source_build_deps
    src="$(mktemp -d)/OpenRGB"
    git init --quiet "$src"
    git -C "$src" fetch --quiet --depth 1 "$CODEBERG_GIT" "$commit"
    git -C "$src" checkout --quiet FETCH_HEAD
    (
        cd "$src"
        ./scripts/build-package-files.sh debian/changelog
        DEB_BUILD_OPTIONS="parallel=$(nproc)" dpkg-buildpackage -us -uc -B
    )
    local deb
    deb="$(find "$(dirname "$src")" -maxdepth 1 -name 'openrgb_*.deb' ! -name '*dbgsym*' -print -quit)"
    [[ -n "$deb" ]] || die "dpkg-buildpackage produced no openrgb .deb"
    mv "$deb" "${out}/openrgb.deb"
}

# Official Effects plugin built for trixie for the same major.minor, if upstream published one,
# with its pinned hash appended as #sha256=… (so the container verifies the download too).
default_plugin_urls() {
    local version="$1" short url name sha
    short="$(sed -E 's/^([0-9]+\.[0-9]+).*/\1/' <<<"$version")"
    [[ "$short" =~ ^[0-9]+\.[0-9]+$ ]] || return 0
    url="$(fetch_json "${EFFECTS_API}/releases/tags/release_${short}" 2>/dev/null | jq -r '
        [.assets[] | select(.name | test("^[A-Za-z0-9._-]+_Trixie_amd64_[0-9a-f]+\\.deb$"))]
        | .[0].browser_download_url // empty' || true)"
    [[ -n "$url" ]] || return 0
    name="$(basename "$url")"
    sha="$(pinned_sha "$name")"
    if [[ -n "$sha" ]]; then
        printf '%s#sha256=%s\n' "$url" "$sha"
    elif [[ "${ALLOW_UNVERIFIED:-0}" == 1 ]]; then
        log "WARNING: default plugin ${name} is not in checksums.txt; the container installs it unverified"
        printf '%s\n' "$url"
    else
        die "default plugin ${name} is not in checksums.txt (add its sha256, or set ALLOW_UNVERIFIED=1)"
    fi
}

main() {
    local out="${1:?usage: fetch-openrgb.sh OUT_DIR}"
    local selector="${OPENRGB_VERSION:-latest}" mode="${OPENRGB_BUILD:-auto}"
    case "$mode" in auto | deb | source) ;; *) die "OPENRGB_BUILD must be auto, deb or source: $mode" ;; esac
    mkdir -p "$out"

    local resolved tag commit version channel published
    resolved="$(resolve "$selector")"
    printf '%s\n' "$resolved" >"${out}/build.env"
    tag="$(kv UPSTREAM_TAG "$resolved")"
    commit="$(kv UPSTREAM_COMMIT "$resolved")"
    version="$(kv OPENRGB_VERSION "$resolved")"
    channel="$(kv OPENRGB_CHANNEL "$resolved")"
    published="$(kv UPSTREAM_PUBLISHED_AT "$resolved")"
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "resolver returned an invalid commit: $commit"
    [[ -z "$tag" || "$tag" =~ ^release_[A-Za-z0-9._]+$ ]] || die "resolver returned an invalid tag: $tag"
    log "resolved ${selector} -> tag=${tag:-none} commit=${commit}"

    fetch_hidapi "$out" hidraw0 libusb0

    local deb_url="" deb_sha="" method
    if [[ -n "$tag" && "$mode" != source ]]; then
        deb_url="$(release_deb_url "$tag")"
    fi
    if [[ -n "$deb_url" ]]; then
        deb_sha="$(download "$deb_url" "${out}/openrgb.deb")"
        method=release-deb
    elif [[ "$mode" == deb ]]; then
        die "no official trixie .deb for ${selector} (tag ${tag:-none}); use OPENRGB_BUILD=auto"
    else
        build_from_source "$commit" "$out"
        deb_sha="$(sha256sum "${out}/openrgb.deb" | cut -d' ' -f1)"
        method=source
    fi

    local pkg_version date base
    pkg_version="$(dpkg-deb --field "${out}/openrgb.deb" Version)"
    if [[ -z "$version" ]]; then
        # Same scheme as resolve-openrgb.sh's pipeline builds: <base>.git<date>.<short sha>
        date="$(date --utc --date="${published:-now}" +%Y%m%d 2>/dev/null || date --utc +%Y%m%d)"
        # major.minor, like the release tag the resolver uses (release_1.1 -> 1.1, not 1.1.0)
        base="$(sed -E 's/^([0-9]+\.[0-9]+).*/\1/' <<<"$pkg_version")"
        version="${base}.git${date}.${commit:0:8}"
    fi

    local plugins
    plugins="$(default_plugin_urls "$version")"
    if [[ -z "$plugins" ]]; then
        log "WARNING: no default Effects plugin found for ${version}; PLUGIN_URLS stays empty by default"
        [[ "${REQUIRE_DEFAULT_PLUGIN:-0}" != 1 || "$channel" != stable ]] \
            || die "REQUIRE_DEFAULT_PLUGIN=1 and no default plugin for a stable build"
    fi
    {
        printf 'OPENRGB_RESOLVED_VERSION=%s\n' "$version"
        printf 'OPENRGB_DEB_VERSION=%s\n' "$pkg_version"
        printf 'OPENRGB_BUILD_METHOD=%s\n' "$method"
        printf 'OPENRGB_DEB_URL=%s\n' "$deb_url"
        printf 'OPENRGB_DEB_SHA256=%s\n' "$deb_sha"
        printf 'HIDAPI_VERSION=%s\n' "$HIDAPI_VERSION"
        printf 'DEFAULT_PLUGIN_URLS=%s\n' "$plugins"
    } >>"${out}/build.env"
    log "done: $(tr '\n' ' ' <"${out}/build.env")"
}

main "$@"
