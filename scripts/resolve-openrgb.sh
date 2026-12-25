#!/usr/bin/env bash
# Resolve an OPENRGB_VERSION selector to one exact upstream OpenRGB build.
#
# Selectors:
#   latest            newest stable release (release_* tag, not release_candidate_*) on Codeberg
#   beta              newest release of any kind (stable or release candidate) on Codeberg,
#                     by version; equals "latest" while no newer candidate exists
#   alpha             newest master commit whose GitLab CI pipeline built the amd64 AppImage
#   release_1.1, release_candidate_1.0rc2, 1.1, 1.0rc2
#                     that exact Codeberg release (a bare version tries release_ first)
#   <commit hash>     7-40 hex characters: the Codeberg release built from that commit if
#                     one exists, otherwise the GitLab CI amd64 AppImage built from it
#
# Prints KEY=VALUE lines (suitable for $GITHUB_ENV or `source`) describing the build.

set -Eeuo pipefail

readonly CODEBERG_API="https://codeberg.org/api/v1/repos/OpenRGB/OpenRGB"
readonly CODEBERG_WEB="https://codeberg.org/OpenRGB/OpenRGB"
readonly GITLAB_API="https://gitlab.com/api/v4/projects/CalcProgrammer1%2FOpenRGB"
readonly GITLAB_WEB="https://gitlab.com/CalcProgrammer1/OpenRGB"
readonly GITLAB_APPIMAGE_JOB="Linux amd64 AppImage"

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    printf '\nUsage: resolve-openrgb.sh SELECTOR\n'
}

fetch() {
    local headers=()
    # GitLab allows few unauthenticated API calls per IP; a token (read_api) lifts that.
    if [[ "$1" == "$GITLAB_API"* && -n "${GITLAB_TOKEN:-}" ]]; then
        headers=(--header "PRIVATE-TOKEN: ${GITLAB_TOKEN}")
    fi
    # --retry-max-time keeps a 429 Retry-After of an hour from stalling the build. curl then
    # exits 0 despite --fail when it gives up on a 429, so the status code is checked here.
    local response status
    response="$(curl --globoff --fail --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 10 --max-time 120 --retry 3 --retry-max-time 60 --silent \
        --show-error --write-out '\n%{http_code}' "${headers[@]}" "$1")" || return 1
    status="${response##*$'\n'}"
    if [ "$status" != 200 ]; then
        printf 'error: HTTP %s from %s\n' "$status" "$1" >&2
        return 1
    fi
    printf '%s\n' "${response%$'\n'*}"
}

# Releases newest version first (not by publish date: a later 1.0.x point release must not
# outrank 1.1), keeping only those with exactly one official trixie amd64 .deb, which is what the
# container installs.
releases_with_deb() {
    fetch "${CODEBERG_API}/releases?limit=50" | jq -c '
        def vkey: (.tag_name | sub("^release_(candidate_)?"; "")) as $v
            | [($v | [scan("[0-9]+")] | map(tonumber) | .[0:2]),
               (if (.tag_name | startswith("release_candidate_")) then 0 else 1 end),
               ($v | [scan("[0-9]+")] | map(tonumber) | .[2:])];
        [.[]
         | select(.draft == false)
         | select(.tag_name | test("^release_[A-Za-z0-9._]+$"))
         | .debs = [.assets[] | select(.name | test("^openrgb_[A-Za-z0-9._]+_amd64_trixie_[0-9a-f]+\\.deb$"))]
         | select(.debs | length == 1)]
        | sort_by(vkey) | reverse'
}

tag_commit() {
    fetch "${CODEBERG_API}/tags/$1" | jq -r '.commit.sha'
}

emit_release() {
    local release="$1" requested="$2"
    local tag version channel commit name url
    tag="$(jq -r '.tag_name' <<<"$release")"
    case "$tag" in
        release_candidate_*) version="${tag#release_candidate_}" channel=candidate ;;
        release_*) version="${tag#release_}" channel=stable ;;
        *) die "unsupported release tag: $tag" ;;
    esac
    commit="$(tag_commit "$tag")"
    name="$(jq -r '.debs[0].name' <<<"$release")"
    url="$(jq -r '.debs[0].browser_download_url' <<<"$release")"
    [[ "$name" =~ ^openrgb_[A-Za-z0-9._]+_amd64_trixie_[0-9a-f]+\.deb$ ]] || die "unexpected upstream .deb name: $name"
    [[ "$url" == "https://codeberg.org/OpenRGB/OpenRGB/releases/download/${tag}/${name}" ]] \
        || die "unexpected upstream .deb URL: $url"
    emit "$requested" "$channel" "$tag" "$commit" "$version" \
        "$(jq -r '.published_at' <<<"$release")" "$name" "$url" deb \
        "${CODEBERG_WEB}/releases/tag/${tag}" "openrgb-package-${tag}"
}

emit() {
    local requested="$1" channel="$2" tag="$3" commit="$4" version="$5" published="$6"
    local name="$7" url="$8" kind="$9" source_url="${10}" package_tag="${11}"
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "could not resolve the upstream commit: $commit"
    [[ "$version" =~ ^[0-9][A-Za-z0-9._]*$ ]] || die "unsupported OpenRGB version: $version"
    [[ -z "$tag" || "$tag" =~ ^release_[A-Za-z0-9._]+$ ]] || die "unsupported release tag: $tag"
    [[ "$published" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.+Z-]+$ ]] || die "unexpected date: $published"
    [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || die "unexpected artifact name: $name"
    [[ "$url" =~ ^https://[A-Za-z0-9./%_-]+$ ]] || die "unexpected artifact URL: $url"
    local prerelease=true
    [ "$channel" != stable ] || prerelease=false
    printf 'OPENRGB_REQUESTED=%s\n' "$requested"
    printf 'OPENRGB_CHANNEL=%s\n' "$channel"
    printf 'OPENRGB_VERSION=%s\n' "$version"
    printf 'UPSTREAM_TAG=%s\n' "$tag"
    printf 'UPSTREAM_COMMIT=%s\n' "$commit"
    printf 'UPSTREAM_PUBLISHED_AT=%s\n' "$published"
    printf 'UPSTREAM_SOURCE_URL=%s\n' "$source_url"
    printf 'UPSTREAM_ARTIFACT_NAME=%s\n' "$name"
    printf 'UPSTREAM_ARTIFACT_URL=%s\n' "$url"
    printf 'UPSTREAM_ARTIFACT_KIND=%s\n' "$kind"
    printf 'PACKAGE_RELEASE_TAG=%s\n' "$package_tag"
    printf 'PACKAGE_PRERELEASE=%s\n' "$prerelease"
}

# A GitLab CI pipeline build: version = newest release version + .git<date>.<short sha>.
emit_pipeline() {
    local requested="$1" commit="$2" job="$3" committed="$4"
    local base date short
    base="$(releases_with_deb | jq -r '.[0].tag_name | sub("^release_(candidate_)?"; "")')"
    date="$(date --utc --date="$committed" +%Y%m%d)"
    short="${commit:0:8}"
    emit "$requested" pipeline "" "$commit" "${base}.git${date}.${short}" "$committed" \
        "gitlab-job-${job}-artifacts.zip" "${GITLAB_API}/jobs/${job}/artifacts" zip \
        "${GITLAB_WEB}/-/commit/${commit}" "openrgb-package-git-${short}"
}

# Newest successful amd64 AppImage job among pipelines matching the query string.
# Prints "<job id> <commit> <commit date>"; returns 3 when none has an unexpired artifact
# (any other failure has already printed its error).
pipeline_job() {
    local query="$1" pipelines pipeline jobs job
    pipelines="$(fetch "${GITLAB_API}/pipelines?status=success&per_page=5&${query}")" \
        || die "GitLab pipeline query failed (set GITLAB_TOKEN if rate limited)"
    for pipeline in $(jq -r '.[].id' <<<"$pipelines"); do
        jobs="$(fetch "${GITLAB_API}/pipelines/${pipeline}/jobs?per_page=100&scope[]=success")" \
            || die "GitLab job query failed (set GITLAB_TOKEN if rate limited)"
        job="$(jq -r --arg name "$GITLAB_APPIMAGE_JOB" \
            '[.[] | select(.name == $name) | select(any(.artifacts[]?; .file_type == "archive"))
              | select(.artifacts_expire_at == null or (.artifacts_expire_at | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) > now)]
             | .[0] | if . == null then empty else "\(.id) \(.commit.id) \(.commit.committed_date)" end' <<<"$jobs")"
        if [ -n "$job" ]; then
            printf '%s\n' "$job"
            return 0
        fi
    done
    return 3
}

resolve_alpha() {
    local found job commit committed
    found="$(pipeline_job "ref=master")" || {
        [ "$?" -eq 3 ] || exit 1
        die "no master pipeline with an amd64 AppImage artifact was found"
    }
    read -r job commit committed <<<"$found"
    emit_pipeline alpha "$commit" "$job" "$committed"
}

resolve_commit() {
    local requested="$1" commit release found job committed
    commit="$(fetch "${CODEBERG_API}/git/commits/${requested}" | jq -r '.sha')" || true
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "unknown upstream commit: $requested"
    release="$(releases_with_deb | jq -c --arg short "${commit:0:7}" \
        '[.[] | select(.debs[0].name | endswith("_" + $short + ".deb"))] | .[0]')"
    if [ "$release" != null ]; then
        emit_release "$release" "$requested"
        return
    fi
    found="$(pipeline_job "sha=${commit}")" || {
        [ "$?" -eq 3 ] || exit 1
        die "commit ${commit} has no release and no unexpired GitLab amd64 AppImage artifact"
    }
    read -r job _ committed <<<"$found"
    emit_pipeline "$requested" "$commit" "$job" "$committed"
}

resolve_tag() {
    local requested="$1" releases release candidate
    releases="$(releases_with_deb)"
    for candidate in "$requested" "release_${requested}" "release_candidate_${requested}"; do
        release="$(jq -c --arg tag "$candidate" '[.[] | select(.tag_name == $tag)] | .[0]' <<<"$releases")"
        if [ "$release" != null ]; then
            emit_release "$release" "$requested"
            return
        fi
    done
    die "no Codeberg release with a trixie amd64 .deb matches: $requested"
}

main() {
    [ "$#" -eq 1 ] || { usage >&2; exit 2; }
    local selector="$1"
    case "$selector" in
        -h|--help) usage; return ;;
        ""|latest)
            local release
            release="$(releases_with_deb | jq -c '[.[] | select(.tag_name | startswith("release_candidate_") | not)] | .[0]')"
            [ "$release" != null ] || die "no stable release was found"
            emit_release "$release" latest
            ;;
        beta)
            emit_release "$(releases_with_deb | jq -c '.[0]')" beta
            ;;
        alpha) resolve_alpha ;;
        *)
            [[ "$selector" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid selector: $selector"
            if [[ "$selector" =~ ^[0-9a-fA-F]{7,40}$ ]]; then
                resolve_commit "${selector,,}"
            else
                resolve_tag "$selector"
            fi
            ;;
    esac
}

main "$@"
