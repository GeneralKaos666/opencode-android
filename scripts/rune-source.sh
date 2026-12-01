#!/usr/bin/env bash
# Resolve the opencode-rune source tag and the matching rune framework rev.
#
# The GUI follows upstream tags. This prints shell assignments for the caller
# to source:
#
#   OPENCODE_RUNE_TAG  upstream anomalyco/opencode-rune tag
#   OPENCODE_RUNE_REV  commit that tag points at
#   RUNE_REV           anomalyco/rune rev declared by that commit
#   RUNE_APP_VERSION   package version (the tag without its leading `v`)
#
# Env overrides: OPENCODE_RUNE_TAG, OPENCODE_RUNE_REV, RUNE_REV,
# RUNE_APP_VERSION. A tag without a rev resolves the tag's commit; a rev
# without a tag is an error. RUNE_REV may be omitted, in which case it is read
# from the app's Cargo.toml.
set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
APP_URL="https://github.com/anomalyco/opencode-rune.git"
EXPLICIT_APP_VERSION="${RUNE_APP_VERSION:-}"

# shellcheck source=../rune.env
source "$REPO_ROOT/rune.env"

TAG="${OPENCODE_RUNE_TAG:-}"
REV="${OPENCODE_RUNE_REV:-}"
if [ -z "$TAG" ] && [ -n "$REV" ]; then
    echo "OPENCODE_RUNE_TAG is required when OPENCODE_RUNE_REV is set" >&2
    exit 1
fi

if [ -z "$TAG" ]; then
    TAG="$(git ls-remote --tags --refs "$APP_URL" 'refs/tags/v*' \
        | awk '{print $2}' \
        | sed 's#^refs/tags/##' \
        | grep -E '^v[0-9]' \
        | sort -V \
        | tail -n 1)" || true
    [ -n "$TAG" ] || { echo "no opencode-rune v* tags found at $APP_URL" >&2; exit 1; }
fi

case "$TAG" in
    v[0-9]*) ;;
    *) echo "unsupported opencode-rune tag: $TAG (expected v<version>)" >&2; exit 1 ;;
esac
case "$TAG" in
    *[!A-Za-z0-9._-]*) echo "unsupported characters in opencode-rune tag: $TAG" >&2; exit 1 ;;
esac

if [ -z "$REV" ]; then
    # Annotated tags point at a tag object; prefer the peeled commit.
    REV="$(git ls-remote --tags "$APP_URL" "refs/tags/${TAG}^{}" | awk 'NR == 1 {print $1}')"
    [ -n "$REV" ] || REV="$(git ls-remote --tags "$APP_URL" "refs/tags/${TAG}" | awk 'NR == 1 {print $1}')"
    [ -n "$REV" ] || { echo "tag $TAG does not exist at $APP_URL" >&2; exit 1; }
fi

if [ -z "${RUNE_REV:-}" ]; then
    CARGO_URL="https://raw.githubusercontent.com/anomalyco/opencode-rune/${REV}/Cargo.toml"
    CARGO="$(curl -fsSL "$CARGO_URL")" || {
        echo "cannot read $CARGO_URL" >&2
        exit 1
    }
    REVS="$(printf '%s\n' "$CARGO" \
        | sed -n 's#.*git = "https://github.com/anomalyco/rune".*rev = "\([0-9a-f]\{40\}\)".*#\1#p' \
        | sort -u)"
    COUNT="$(printf '%s\n' "$REVS" | sed '/^$/d' | wc -l)"
    if [ "$COUNT" -ne 1 ]; then
        echo "expected one anomalyco/rune rev in $TAG's Cargo.toml, found $COUNT" >&2
        exit 1
    fi
    RUNE_REV="$REVS"
fi

TAG_VERSION="${TAG#v}"
APP_VERSION="${EXPLICIT_APP_VERSION:-$TAG_VERSION}"

printf 'OPENCODE_RUNE_TAG=%q\n' "$TAG"
printf 'OPENCODE_RUNE_REV=%q\n' "$REV"
printf 'RUNE_REV=%q\n' "$RUNE_REV"
printf 'RUNE_APP_VERSION=%q\n' "$APP_VERSION"
