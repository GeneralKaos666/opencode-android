#!/usr/bin/env bash
# Resolve the upstream native client tag (cli-rs) and the opencode server
# version that client bundles.
#
# The native client lives in upstream `packages/cli-rs` and is released as
# `cli-rs-v<version>` tags. It ships its own `opencode` server, announced in
# the release body as a "Bundled server:" line, for example:
#
#   - **Bundled server:** updated from `opencode 2.4.6` to **`opencode 2.5.0`**.
#
# The bundled server is the version after the last "to" on that line (the
# destination of the update), so a downgrade is read correctly too. The body is
# never scanned for the highest version anywhere: only that line counts.
#
# This prints shell assignments for the caller to eval:
#
#   NATIVE_TAG             upstream anomalyco/opencode tag (cli-rs-v<version>)
#   NATIVE_VERSION         package version (the tag without `cli-rs-v`)
#   NATIVE_SERVER_VERSION  bundled opencode server version
#
# Caller contract: the exit status is lost inside a command substitution, so
# never write `eval "$(scripts/native-source.sh)"`. Capture first:
#
#   src="$(scripts/native-source.sh)" || exit 1
#   eval "$src"
#
# Env overrides: NATIVE_TAG, NATIVE_VERSION, NATIVE_SERVER_VERSION. Also
# NATIVE_ALLOW_NPM_FALLBACK=1 opts in to the newest stable @opencode/cli npm
# dist-tag when the release body cannot be parsed. A tag that is not
# `cli-rs-v<version>` and a server version that is not `x.y.z` are errors.
set -euo pipefail

UPSTREAM_URL="https://github.com/anomalyco/opencode.git"
UPSTREAM_REPO="anomalyco/opencode"
TAG_PREFIX="cli-rs-v"
NPM_DIST_TAGS_URL="https://registry.npmjs.org/-/package/@opencode%2fcli/dist-tags"

TAG_RE="^${TAG_PREFIX}[0-9]+\\.[0-9]+\\.[0-9]+([-+][A-Za-z0-9.+_-]+)?\$"
VERSION_RE="^[0-9]+\\.[0-9]+\\.[0-9]+([-+][A-Za-z0-9.+_-]+)?\$"
SERVER_RE="^[0-9]+\\.[0-9]+\\.[0-9]+\$"

die() {
    echo "$*" >&2
    exit 1
}

# Bundled server version from the release body. Only the first line carrying
# the canonical "Bundled server:" label (case-insensitive) is considered; the
# version is the one after the last "to" on that line, which is the version
# the client now bundles (correct on an upgrade and on a downgrade). Returns 1
# when the line is missing, names no version, names several distinct versions
# after that anchor, or has anything but three numeric components.
bundled_server_version() {
    local body="$1" line="" candidate lower suffix rest text versions count
    while IFS= read -r candidate; do
        lower="${candidate,,}"
        if [[ "$lower" == *"bundled server:"* ]]; then
            line="$candidate"
            break
        fi
    done <<< "$body"
    [ -n "$line" ] || return 1

    lower="${line,,}"
    suffix="${lower#*bundled server:}"
    rest="${line:$((${#lower} - ${#suffix}))}"
    lower="${rest,,}"
    if [[ "$lower" == *[[:space:]]to[[:space:]]* ]]; then
        text="${lower##*[[:space:]]to[[:space:]]}"
    else
        text="$lower"
    fi

    versions="$(printf '%s\n' "$text" \
        | grep -Eo 'opencode[[:space:]]+[A-Za-z0-9][A-Za-z0-9.+_-]*' \
        | awk '{print $2}' \
        | sort -u)" || versions=""
    [ -n "$versions" ] || return 1
    count="$(printf '%s\n' "$versions" | wc -l)"
    [ "$count" -eq 1 ] || return 1
    [[ "$versions" =~ $SERVER_RE ]] || return 1
    printf '%s\n' "$versions"
}

# Newest stable @opencode/cli version from the npm dist-tags document.
npm_server_version() {
    command -v curl >/dev/null 2>&1 || return 1
    local json versions
    json="$(curl -fsS "$NPM_DIST_TAGS_URL")" || return 1
    versions="$(printf '%s\n' "$json" \
        | grep -Eo ':[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+"' \
        | sed 's/^:[[:space:]]*"//; s/"$//' \
        | sort -Vu)" || return 1
    [ -n "$versions" ] || return 1
    printf '%s\n' "$versions" | tail -n 1
}

TAG="${NATIVE_TAG:-}"
if [ -z "$TAG" ]; then
    command -v git >/dev/null 2>&1 || die "missing required tool: git"
    TAG_LIST="$(git ls-remote --tags --refs "$UPSTREAM_URL" "refs/tags/${TAG_PREFIX}*")" ||
        die "git ls-remote failed for $UPSTREAM_URL"
    TAG="$(printf '%s\n' "$TAG_LIST" \
        | awk '{print $2}' \
        | sed 's#^refs/tags/##' \
        | grep -E "^${TAG_PREFIX}[0-9]" \
        | sort -V \
        | tail -n 1)" || true
    [ -n "$TAG" ] || die "no ${TAG_PREFIX}* tags found at $UPSTREAM_URL"
fi

[[ "$TAG" =~ $TAG_RE ]] ||
    die "unsupported native tag: $TAG (expected ${TAG_PREFIX}<version>)"

VERSION="${NATIVE_VERSION:-${TAG#"$TAG_PREFIX"}}"
[[ "$VERSION" =~ $VERSION_RE ]] ||
    die "unsupported native version: $VERSION (expected <major>.<minor>.<patch>)"

SERVER="${NATIVE_SERVER_VERSION:-}"
if [ -z "$SERVER" ]; then
    BODY=""
    if command -v gh >/dev/null 2>&1; then
        BODY="$(gh api "repos/${UPSTREAM_REPO}/releases/tags/${TAG}" --jq .body)" || BODY=""
    fi
    SERVER="$(bundled_server_version "$BODY")" || SERVER=""
    if [ -z "$SERVER" ]; then
        if [ "${NATIVE_ALLOW_NPM_FALLBACK:-0}" = 1 ]; then
            echo "::warning::cannot parse the bundled server from ${TAG}'s release body; using the newest stable @opencode/cli npm dist-tag" >&2
            SERVER="$(npm_server_version)" ||
                die "cannot determine the bundled server version for $TAG"
        else
            die "cannot parse the bundled server from ${TAG}'s release body (set NATIVE_SERVER_VERSION or NATIVE_ALLOW_NPM_FALLBACK=1)"
        fi
    fi
fi

[[ "$SERVER" =~ $SERVER_RE ]] ||
    die "unsupported server version: $SERVER (expected <major>.<minor>.<patch>)"

printf 'NATIVE_TAG=%q\n' "$TAG"
printf 'NATIVE_VERSION=%q\n' "$VERSION"
printf 'NATIVE_SERVER_VERSION=%q\n' "$SERVER"
