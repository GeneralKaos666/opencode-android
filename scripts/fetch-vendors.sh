#!/usr/bin/env bash
# Fetch one vendored Android native from the `vendors` GitHub release and
# verify it against vendor/manifest.txt.
#
#   bash scripts/fetch-vendors.sh FILE [--dir DIR] [--manifest FILE]
#       [--base-url URL]
#
# Exit codes:
#   0  file present and matching the manifest, or downloaded and verified
#   2  usage error
#   3  asset unavailable (missing release asset, offline, gh/curl failure)
#   4  checksum mismatch (the bytes on disk or in the release are wrong)
#   5  no manifest entry for FILE
#
# Env:
#   VENDORS_RELEASE_TAG  release tag holding the assets (default: vendors)
#   VENDORS_BASE_URL     download base URL; disables the gh path when set
#   GH_TOKEN             when set, download through `gh release download`
#
# A mismatch (exit 4) is never retried from source: the caller must stop.
# An unavailable asset (exit 3) is the signal to build from source instead.
set -euo pipefail

case "${BASH_SOURCE[0]}" in
    */*) SELF_DIR="${BASH_SOURCE[0]%/*}" ;;
    *) SELF_DIR="." ;;
esac
REPO_ROOT="${REPO_ROOT:-$(cd "$SELF_DIR/.." && pwd)}"
DIR="$REPO_ROOT/vendor"
MANIFEST="$REPO_ROOT/vendor/manifest.txt"
BASE_URL="${VENDORS_BASE_URL:-}"
TAG="${VENDORS_RELEASE_TAG:-vendors}"

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

die() {
    local code="$1"
    shift
    echo "fetch-vendors: $*" >&2
    exit "$code"
}

FILE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dir) [ $# -ge 2 ] || die 2 "--dir needs a directory"; DIR="$2"; shift 2 ;;
        --dir=*) DIR="${1#--dir=}"; shift ;;
        --manifest) [ $# -ge 2 ] || die 2 "--manifest needs a file"; MANIFEST="$2"; shift 2 ;;
        --manifest=*) MANIFEST="${1#--manifest=}"; shift ;;
        --base-url) [ $# -ge 2 ] || die 2 "--base-url needs a URL"; BASE_URL="$2"; shift 2 ;;
        --base-url=*) BASE_URL="${1#--base-url=}"; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) die 2 "unknown option: $1" ;;
        *)
            [ -z "$FILE" ] || die 2 "only one file may be fetched at a time"
            FILE="$1"
            shift
            ;;
    esac
done
[ -n "$FILE" ] || { usage >&2; exit 2; }

BASE="${FILE##*/}"
[ -f "$MANIFEST" ] || die 5 "no manifest at $MANIFEST"
SHA="$(awk -v f="$BASE" '$2 == f { print $1; exit }' "$MANIFEST")"
[ -n "$SHA" ] || die 5 "no manifest entry for $BASE"

verify() {
    printf '%s  %s\n' "$SHA" "$1" | sha256sum -c - >/dev/null 2>&1
}

if [ -f "$DIR/$BASE" ]; then
    if verify "$DIR/$BASE"; then
        exit 0
    fi
    die 4 "$DIR/$BASE does not match $MANIFEST (delete it to re-fetch)"
fi

mkdir -p "$DIR"
PART="$DIR/.$BASE.part"
rm -f "$PART"

repo_slug() {
    local slug="${GITHUB_REPOSITORY:-}" url
    if [ -n "$slug" ]; then
        printf '%s\n' "$slug"
        return 0
    fi
    url="$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null || true)"
    case "$url" in
        *github.com[:/]*)
            url="${url#*github.com[:/]}"
            printf '%s\n' "${url%.git}"
            ;;
        *) return 1 ;;
    esac
}

# Prefer gh when a token is available and no explicit base URL was given;
# otherwise use plain curl so offline/CI-less hosts get a clean exit 3.
if [ -z "$BASE_URL" ] && [ -n "${GH_TOKEN:-}" ] && SLUG="$(repo_slug)"; then
    GH_TMP="$(mktemp -d)"
    if ! gh release download "$TAG" --repo "$SLUG" --pattern "$BASE" \
        --dir "$GH_TMP" --clobber >/dev/null 2>&1; then
        rm -rf "$GH_TMP" "$PART"
        die 3 "asset unavailable on release $TAG: $BASE"
    fi
    mv -f "$GH_TMP/$BASE" "$PART" 2>/dev/null || {
        rm -rf "$GH_TMP" "$PART"
        die 3 "download of $BASE produced no file"
    }
    rm -rf "$GH_TMP"
else
    if [ -z "$BASE_URL" ]; then
        SLUG="$(repo_slug)" || die 3 "cannot resolve the GitHub repository (set VENDORS_BASE_URL or GH_TOKEN)"
        BASE_URL="https://github.com/$SLUG/releases/download/$TAG"
    fi
    # Bounded timeouts: a stalled peer must surface as exit 3, not a hang.
    if ! curl -fsSL --connect-timeout 10 --max-time 300 \
        --retry 2 --retry-delay 2 \
        "$BASE_URL/$BASE" -o "$PART"; then
        rm -f "$PART"
        die 3 "asset unavailable at $BASE_URL/$BASE"
    fi
fi

if ! verify "$PART"; then
    rm -f "$PART"
    die 4 "downloaded $BASE does not match $MANIFEST"
fi
mv -f "$PART" "$DIR/$BASE"
exit 0
