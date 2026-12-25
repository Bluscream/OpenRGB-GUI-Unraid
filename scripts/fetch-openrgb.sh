#!/usr/bin/env bash
# Produce an installable OpenRGB .deb for Debian 13 (trixie) amd64 from an OPENRGB_VERSION selector.
#
#   fetch-openrgb.sh OUT_DIR
#
# Environment:
#   OPENRGB_VERSION  latest | beta | alpha | release tag / bare version | commit hash (default latest)
#   OPENRGB_BUILD    auto (default): the release's official trixie .deb, else build from source
#                    deb: official .deb only (fail if the release has none)
#                    source: always build the .deb from the resolved commit
#   GITLAB_TOKEN     optional read_api token for GitLab lookups (alpha / commit selectors)
#
# Writes OUT_DIR/openrgb.deb and OUT_DIR/build.env (KEY=VALUE, see resolve-openrgb.sh, plus
# OPENRGB_BUILD_METHOD, OPENRGB_DEB_URL and DEFAULT_PLUGIN_URLS).
#
# Version resolution is resolve-openrgb.sh (shared with Bluscream/unraid-openrgb). Its GitLab CI
# artifacts are AppImages; the container wants a trixie .deb (system Qt 6.8, which out-of-tree
# plugins link against), so a CI build is rebuilt from source at the same commit instead.

set -Eeuo pipefail

readonly CODEBERG_API="https://codeberg.org/api/v1/repos/OpenRGB/OpenRGB"
readonly CODEBERG_GIT="https://codeberg.org/OpenRGB/OpenRGB.git"
readonly EFFECTS_API="https://codeberg.org/api/v1/repos/OpenRGB/OpenRGBEffectsPlugin"
readonly HIDAPI_VERSION="${HIDAPI_VERSION:-0.15.0}"
readonly HIDAPI_URL="https://codeberg.org/OpenRGB/hidapi-hotplug/releases/download/hidapi-hotplug-${HIDAPI_VERSION}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

log() { printf '[fetch-openrgb] %s\n' "$*" >&2; }
die() {
    printf '[fetch-openrgb] error: %s\n' "$*" >&2
    exit 1
}

fetch_json() {
    curl --globoff --fail --location --retry 3 --retry-max-time 60 --silent --show-error "$1"
}

download() {
    log "downloading $1"
    curl --fail --location --retry 3 --retry-max-time 120 --silent --show-error -o "$2" "$1"
}

# Codeberg-only fallback when the GitLab lookups behind alpha / commit selectors fail
# (anonymous GitLab API calls are rate limited per IP). Prints resolver-style KEY=VALUE lines.
resolve_from_codeberg() {
    local selector="$1" commit channel
    if [[ "$selector" == alpha ]]; then
        commit="$(fetch_json "${CODEBERG_API}/branches/master" | jq -r '.commit.id')"
        channel=alpha
    else
        commit="$(fetch_json "${CODEBERG_API}/git/commits/${selector}" | jq -r '.sha')"
        channel=commit
    fi
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "could not resolve $selector on Codeberg"
    log "GitLab lookup failed; using Codeberg ${selector} -> ${commit} (built from source)"
    printf 'OPENRGB_REQUESTED=%s\nOPENRGB_CHANNEL=%s\nOPENRGB_VERSION=\nUPSTREAM_TAG=\n' "$selector" "$channel"
    printf 'UPSTREAM_COMMIT=%s\nUPSTREAM_SOURCE_URL=https://codeberg.org/OpenRGB/OpenRGB/commit/%s\n' "$commit" "$commit"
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
        [.assets[] | select(.name | test("^openrgb_.*_amd64_trixie_.*\\.deb$"))] | .[0].browser_download_url // empty'
}

install_source_build_deps() {
    log "installing source build dependencies"
    apt-get update
    apt-get install -y --no-install-recommends build-essential debhelper devscripts fakeroot git \
        pkg-config qt6-base-dev qt6-base-dev-tools qt6-tools-dev-tools qmake6 \
        libusb-1.0-0-dev libmbedtls-dev
    local dir
    dir="$(mktemp -d)"
    download "${HIDAPI_URL}/libhidapi-hotplug-dev_${HIDAPI_VERSION}-1_trixie_amd64.deb" "${dir}/dev.deb"
    download "${HIDAPI_URL}/libhidapi-hotplug-libusb0_${HIDAPI_VERSION}-1_trixie_amd64.deb" "${dir}/libusb0.deb"
    download "${HIDAPI_URL}/libhidapi-hotplug-hidraw0_${HIDAPI_VERSION}-1_trixie_amd64.deb" "${dir}/hidraw0.deb"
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

# Official Effects plugin built for trixie for the same major.minor, if upstream published one.
default_plugin_urls() {
    local version="$1" short
    short="$(sed -E 's/^([0-9]+\.[0-9]+).*/\1/' <<<"$version")"
    [[ "$short" =~ ^[0-9]+\.[0-9]+$ ]] || return 0
    fetch_json "${EFFECTS_API}/releases/tags/release_${short}" 2>/dev/null | jq -r '
        [.assets[] | select(.name | test("_Trixie_amd64_.*\\.deb$"))] | .[0].browser_download_url // empty' || true
}

main() {
    local out="${1:?usage: fetch-openrgb.sh OUT_DIR}"
    local selector="${OPENRGB_VERSION:-latest}" mode="${OPENRGB_BUILD:-auto}"
    case "$mode" in auto | deb | source) ;; *) die "OPENRGB_BUILD must be auto, deb or source: $mode" ;; esac
    mkdir -p "$out"

    local resolved
    resolved="$(resolve "$selector")"
    printf '%s\n' "$resolved" >"${out}/build.env"
    local UPSTREAM_TAG="" UPSTREAM_COMMIT="" OPENRGB_VERSION=""
    eval "$(grep -E '^(UPSTREAM_TAG|UPSTREAM_COMMIT|OPENRGB_VERSION)=[A-Za-z0-9._:/-]*$' <<<"$resolved")"
    log "resolved ${selector} -> tag=${UPSTREAM_TAG:-none} commit=${UPSTREAM_COMMIT}"

    local deb_url="" method
    if [[ -n "$UPSTREAM_TAG" && "$mode" != source ]]; then
        deb_url="$(release_deb_url "$UPSTREAM_TAG")"
    fi
    if [[ -n "$deb_url" ]]; then
        download "$deb_url" "${out}/openrgb.deb"
        method=release-deb
    elif [[ "$mode" == deb ]]; then
        die "no official trixie .deb for ${selector} (tag ${UPSTREAM_TAG:-none}); use OPENRGB_BUILD=auto"
    else
        build_from_source "$UPSTREAM_COMMIT" "$out"
        method=source
    fi

    local pkg_version
    pkg_version="$(dpkg-deb --field "${out}/openrgb.deb" Version)"
    [[ -n "$OPENRGB_VERSION" ]] || OPENRGB_VERSION="${pkg_version%%-*}.git.${UPSTREAM_COMMIT:0:8}"
    {
        printf 'OPENRGB_RESOLVED_VERSION=%s\n' "$OPENRGB_VERSION"
        printf 'OPENRGB_DEB_VERSION=%s\n' "$pkg_version"
        printf 'OPENRGB_BUILD_METHOD=%s\n' "$method"
        printf 'OPENRGB_DEB_URL=%s\n' "$deb_url"
        printf 'DEFAULT_PLUGIN_URLS=%s\n' "$(default_plugin_urls "$OPENRGB_VERSION")"
    } >>"${out}/build.env"
    log "done: $(tr '\n' ' ' <"${out}/build.env")"
}

main "$@"
