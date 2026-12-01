#!/usr/bin/env bash
# Archive every vendored Android native found in Git history to the `vendors`
# GitHub release, and regenerate vendor/manifest.txt from what was archived.
#
#   bash scripts/archive-vendors.sh [--dry-run] [--repo OWNER/NAME]
#
# --dry-run prints "would upload <name>" / "present <name>" lines and changes
# nothing (no uploads, no manifest write).
#
# Run this before rewriting history: once vendor/*.so leaves the commits, the
# release is the only copy of those natives.
set -euo pipefail

case "${BASH_SOURCE[0]}" in
    */*) SELF_DIR="${BASH_SOURCE[0]%/*}" ;;
    *) SELF_DIR="." ;;
esac
REPO_ROOT="${REPO_ROOT:-$(cd "$SELF_DIR/.." && pwd)}"
TAG="${VENDORS_RELEASE_TAG:-vendors}"
MANIFEST="$REPO_ROOT/vendor/manifest.txt"
REPO="${GH_REPO:-${GITHUB_REPOSITORY:-}}"
DRY_RUN=0

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --repo) [ $# -ge 2 ] || { usage >&2; exit 2; }; REPO="$2"; shift 2 ;;
        --repo=*) REPO="${1#--repo=}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [ -z "$REPO" ]; then
    REPO="$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null || true)"
    case "$REPO" in
        *github.com[:/]*) REPO="${REPO#*github.com[:/]}"; REPO="${REPO%.git}" ;;
        *) REPO="" ;;
    esac
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# name -> blob id (first hit wins: rev-list is newest-first).
declare -A BLOB=()
while read -r oid path; do
    case "$path" in
        *-android-aarch64*) ;;
        *) continue ;;
    esac
    case "$path" in
        *.sha256) continue ;;
    esac
    name="${path##*/}"
    [ -n "${BLOB[$name]:-}" ] || BLOB[$name]="$oid"
done < <(git -C "$REPO_ROOT" rev-list --objects --all -- vendor/)

# Manifest entries for names that never appear in local history (e.g. fetched
# from the release on another machine) still belong in the rewritten manifest.
declare -A MANIFEST_SHA=()
if [ -f "$MANIFEST" ]; then
    while read -r sha name; do
        [ -n "$sha" ] && [ -n "${name:-}" ] || continue
        MANIFEST_SHA[$name]="$sha"
    done < "$MANIFEST"
fi

if [ "${#BLOB[@]}" -eq 0 ] && [ "${#MANIFEST_SHA[@]}" -eq 0 ]; then
    echo "archive-vendors: no natives found in history or manifest" >&2
    exit 1
fi

have_asset() {
    local name="$1"
    if [ -z "$ASSETS" ]; then
        return 1
    fi
    grep -qxF "$name" <<< "$ASSETS"
}

if [ "$DRY_RUN" = 0 ]; then
    [ -n "$REPO" ] || { echo "archive-vendors: cannot resolve the GitHub repository (pass --repo)" >&2; exit 2; }
    if ! gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
        echo "creating release $TAG"
        gh release create "$TAG" --repo "$REPO" --target "$(git -C "$REPO_ROOT" rev-parse master)" \
            --title "Vendored Android natives" \
            --notes "Prebuilt Android aarch64 natives for opencode-android (libopentui, librust_pty, legacy opencode-pty daemons)."
    fi
    ASSETS="$(gh release view "$TAG" --repo "$REPO" --json assets --jq '.assets[].name')"
else
    ASSETS=""
fi

# Deterministic iteration over both sources.
mapfile -t NAMES < <(
    {
        if [ "${#BLOB[@]}" -gt 0 ]; then printf '%s\n' "${!BLOB[@]}"; fi
        if [ "${#MANIFEST_SHA[@]}" -gt 0 ]; then printf '%s\n' "${!MANIFEST_SHA[@]}"; fi
    } | sort -u
)

# Published sidecar hash for an existing asset (empty when unavailable).
published_sha() {
    local name="$1" side="$TMP/sides"
    mkdir -p "$side"
    rm -f "$side/$name.sha256"
    if gh release download "$TAG" --repo "$REPO" --pattern "$name.sha256" \
        --dir "$side" --clobber >/dev/null 2>&1; then
        awk 'NR == 1 { print $1 }' "$side/$name.sha256"
    fi
}

UPLOADED=0
WOULD_UPLOAD=0
for name in "${NAMES[@]}"; do
    src=""
    if [ -f "$REPO_ROOT/vendor/$name" ]; then
        src="$REPO_ROOT/vendor/$name"
    elif [ -n "${BLOB[$name]:-}" ]; then
        src="$TMP/$name"
        git -C "$REPO_ROOT" cat-file blob "${BLOB[$name]}" > "$src"
    fi
    prev="${MANIFEST_SHA[$name]:-}"

    if [ -z "$src" ]; then
        if [ "$DRY_RUN" = 1 ] || have_asset "$name"; then
            # Pinned in the manifest but neither local nor in history: the
            # release is the only copy, so there is nothing to upload.
            echo "present $name"
            continue
        fi
        echo "missing bytes for $name (no local copy, history, or release asset)" >&2
        exit 1
    fi

    sha="$(sha256sum "$src" | awk '{print $1}')"

    if [ "$DRY_RUN" = 1 ]; then
        if [ "$prev" = "$sha" ]; then
            echo "present $name"
        else
            echo "would upload $name"
            WOULD_UPLOAD=$((WOULD_UPLOAD + 1))
        fi
        continue
    fi

    if have_asset "$name"; then
        pub="$(published_sha "$name")"
        if [ -n "$pub" ] && [ "$pub" != "$sha" ]; then
            echo "release asset $name holds different bytes ($pub != $sha); refusing to rewrite the manifest" >&2
            exit 1
        fi
        MANIFEST_SHA[$name]="${pub:-$sha}"
        echo "present $name"
        continue
    fi

    printf '%s  %s\n' "$sha" "$name" > "$TMP/$name.sha256"
    gh release upload "$TAG" "$src" "$TMP/$name.sha256" --repo "$REPO" --clobber
    MANIFEST_SHA[$name]="$sha"
    echo "uploaded $name"
    UPLOADED=$((UPLOADED + 1))
done

if [ "$DRY_RUN" = 1 ]; then
    echo "dry run: ${#NAMES[@]} natives, $WOULD_UPLOAD would be uploaded"
    exit 0
fi

TMP_MANIFEST="$TMP/manifest.txt"
{
    for name in "${!MANIFEST_SHA[@]}"; do
        printf '%s  %s\n' "${MANIFEST_SHA[$name]}" "$name"
    done
} | sort -k2 > "$TMP_MANIFEST"
mv "$TMP_MANIFEST" "$MANIFEST"
echo "manifest: ${#MANIFEST_SHA[@]} natives (uploaded $UPLOADED)"
