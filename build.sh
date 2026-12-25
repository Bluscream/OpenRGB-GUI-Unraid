#!/usr/bin/env bash
# Resolve OPENRGB_VERSION once, then build the image pinned to that exact commit with labels.
#
#   ./build.sh [SELECTOR] [-t IMAGE:TAG] [extra docker build args...]
#
# SELECTOR (or $OPENRGB_VERSION): latest (default) | beta | alpha | tag | commit hash.
# Needs bash, curl, jq and docker (buildx). GITLAB_TOKEN, if set, is passed as a build secret.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

selector="${OPENRGB_VERSION:-latest}"
if [[ $# -gt 0 && "$1" != -* ]]; then
    selector="$1"
    shift
fi
image="openrgb-gui-unraid"
if [[ "${1:-}" == -t ]]; then
    image="${2:?-t needs IMAGE[:TAG]}"
    shift 2
fi

resolved="$(scripts/resolve-openrgb.sh "$selector")" || resolved=""
commit="$(sed -n 's/^UPSTREAM_COMMIT=//p' <<<"$resolved")"
version="$(sed -n 's/^OPENRGB_VERSION=//p' <<<"$resolved")"
tag="$(sed -n 's/^UPSTREAM_TAG=//p' <<<"$resolved")"
if [[ -z "$commit" ]]; then
    # The resolver failed (e.g. GitLab rate limit for alpha); let the image build resolve it.
    printf 'warning: host-side resolve of %s failed; labels will be incomplete\n' "$selector" >&2
    pin="$selector"
else
    # A tag pins exactly; a CI build is pinned by its commit.
    pin="${tag:-$commit}"
fi
[[ "$image" == *:* ]] || image="${image}:${version:-$selector}"

secret=()
if [[ -n "${GITLAB_TOKEN:-}" ]]; then
    secret=(--secret "id=gitlab_token,env=GITLAB_TOKEN")
fi

printf 'building %s: %s -> %s (commit %s)\n' "$image" "$selector" "$pin" "${commit:-?}" >&2
# BUILD_CONTEXT: the checkout as the Docker daemon sees it, when the docker CLI forwards to
# another host (default: this directory).
context="${BUILD_CONTEXT:-.}"
docker build -f "${context}/Dockerfile.gui" -t "$image" \
    --build-arg OPENRGB_VERSION="$pin" \
    --build-arg OPENRGB_COMMIT="${commit:-unknown}" \
    --build-arg OPENRGB_RESOLVED_VERSION="${version:-$selector}" \
    --build-arg OPENRGB_TAG="$tag" \
    "${secret[@]}" "$@" "$context"
