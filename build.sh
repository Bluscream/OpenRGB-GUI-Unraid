#!/usr/bin/env bash
# Resolve OPENRGB_VERSION once, then build the image pinned to that exact tag/commit with labels,
# and optionally push it.
#
#   ./build.sh [SELECTOR] [-t IMAGE] [--push] [--repo REPO]... [extra docker build args...]
#
# SELECTOR (or $OPENRGB_VERSION): latest (default) | beta | alpha | tag | commit hash.
# -t IMAGE    local image name without tag (default openrgb-gui-unraid); tagged :<version>, plus
#             :<selector> when the selector is a channel (latest, beta, alpha).
# --push      also tag and push to each --repo (default: ghcr.io/bluscream/openrgb-gui-unraid and
#             docker.io/bluscream1/openrgb-gui-unraid). Log in first (docker login ...).
#             Pushed tags: :<version>, the immutable :<version>-<git short sha>, plus the channel
#             tag only when SELECTOR is literally latest, beta or alpha (an explicit tag never
#             moves a channel).
#
# Needs bash, curl, jq, git and docker (buildx). GITLAB_TOKEN, if set, is passed as a build secret.
# The build fails if the host-side resolve fails (a moving selector built unpinned could be served
# from a stale layer cache); set ALLOW_UNRESOLVED=1 to build unpinned with --no-cache-filter fetch.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

selector="${OPENRGB_VERSION:-latest}"
if [[ $# -gt 0 && "$1" != -* ]]; then
    selector="$1"
    shift
fi
image="openrgb-gui-unraid"
push=0
repos=()
extra=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -t)
            image="${2:?-t needs IMAGE}"
            # Strip a :tag, but not a registry port (localhost:5000/x).
            [[ "${image##*/}" == *:* ]] && image="${image%:*}"
            shift 2
            ;;
        --push) push=1; shift ;;
        --repo) repos+=("${2:?--repo needs REPO}"); shift 2 ;;
        *) extra+=("$1"); shift ;;
    esac
done
((${#repos[@]})) || repos=(ghcr.io/bluscream/openrgb-gui-unraid docker.io/bluscream1/openrgb-gui-unraid)

resolved="$(scripts/resolve-openrgb.sh "$selector")" || resolved=""
commit="$(sed -n 's/^UPSTREAM_COMMIT=//p' <<<"$resolved")"
version="$(sed -n 's/^OPENRGB_VERSION=//p' <<<"$resolved")"
tag="$(sed -n 's/^UPSTREAM_TAG=//p' <<<"$resolved")"
cache=()
if [[ -z "$commit" ]]; then
    [[ "${ALLOW_UNRESOLVED:-0}" == 1 ]] || die "host-side resolve of ${selector} failed (set ALLOW_UNRESOLVED=1 to build unpinned)"
    printf 'warning: host-side resolve of %s failed; building unpinned without the fetch cache\n' "$selector" >&2
    pin="$selector"
    cache=(--no-cache-filter fetch)
    ((push == 0)) || die "refusing to push an unresolved build"
else
    # A tag pins exactly; a CI build is pinned by its commit.
    pin="${tag:-$commit}"
fi
[[ -z "$version" || "$version" =~ ^[0-9][A-Za-z0-9._]*$ ]] || die "unexpected version: $version"

revision="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
[[ -z "$(git status --porcelain 2>/dev/null)" ]] || revision="${revision}-dirty"

# :<version> follows the newest image build of that OpenRGB version; :<version>-<rev> never
# changes (pin deployments to it); :latest/:beta/:alpha only when requested by name.
tags=("${image}:${version:-$selector}")
[[ "$revision" =~ ^[0-9a-f]{40}$ ]] && tags+=("${image}:${version:-$selector}-${revision:0:7}")
case "$selector" in latest | beta | alpha) tags+=("${image}:${selector}") ;; esac

secret=()
if [[ -n "${GITLAB_TOKEN:-}" ]]; then
    secret=(--secret "id=gitlab_token,env=GITLAB_TOKEN")
fi
created="$(date --utc +%Y-%m-%dT%H:%M:%SZ)"

printf 'building %s: %s -> %s (commit %s, revision %s)\n' "${tags[*]}" "$selector" "$pin" "${commit:-?}" "$revision" >&2
# BUILD_CONTEXT: the checkout as the Docker daemon sees it, when the docker CLI forwards to
# another host (default: this directory).
context="${BUILD_CONTEXT:-.}"
tag_args=()
for t in "${tags[@]}"; do tag_args+=(-t "$t"); done
docker build -f "${context}/Dockerfile.gui" "${tag_args[@]}" \
    --build-arg OPENRGB_VERSION="$pin" \
    --build-arg OPENRGB_REQUESTED="$selector" \
    --build-arg OPENRGB_COMMIT="${commit:-unknown}" \
    --build-arg OPENRGB_RESOLVED_VERSION="${version:-$selector}" \
    --build-arg OPENRGB_TAG="$tag" \
    --build-arg IMAGE_REVISION="$revision" \
    --build-arg IMAGE_CREATED="$created" \
    "${cache[@]}" "${secret[@]}" "${extra[@]}" "$context"

((push)) || exit 0
[[ "$revision" != *-dirty ]] || die "refusing to push a build from a dirty checkout"
[[ -n "$(git branch -r --contains HEAD 2>/dev/null)" ]] \
    || die "refusing to push: HEAD is not on any remote branch (push the commit first)"
# The <version>-<rev> tag is immutable: refuse to overwrite one that already exists anywhere.
for repo in "${repos[@]}"; do
    for t in "${tags[@]}"; do
        [[ "${t##*:}" =~ -[0-9a-f]{7}$ ]] || continue
        if docker buildx imagetools inspect "${repo}:${t##*:}" >/dev/null 2>&1; then
            die "${repo}:${t##*:} already exists; commit a change for a new revision tag"
        fi
    done
done
for repo in "${repos[@]}"; do
    for t in "${tags[@]}"; do
        remote="${repo}:${t##*:}"
        docker tag "$t" "$remote"
        printf 'pushing %s\n' "$remote" >&2
        docker push "$remote"
    done
done
