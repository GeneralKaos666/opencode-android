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

REPO_ROOT="$(cd "${BASH_SOURCE[0]%/*}/.." && pwd)"
TAG="${VENDORS_RELEASE_TAG:-vendors}"
MANIFEST="$REPO_ROOT/vendor/manifest.txt"
REPO="${GH_REPO:-${GITHUB_REPOSITORY:-}}"
DRY_RUN=0

usage() {
    sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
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
    if [ -z "$src" ]; then
        if [ "$DRY_RUN" = 1 ]; then
            # Pinned in the manifest but neither local nor in history: the
            # release is the only copy, so nothing to upload from here.
            echo "present $name"
            continue
        fi
        echo "missing bytes for $name (only a manifest entry)" >&2
        exit 1
    fi
    sha="$(sha256sum "$src" | awk '{print $1}')"
    prev="${MANIFEST_SHA[$name]:-}"
    MANIFEST_SHA[$name]="$sha"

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
        echo "present $name"
        continue
    fi
    printf '%s  %s\n' "$sha" "$name" > "$TMP/$name.sha256"
    gh release upload "$TAG" "$src" "$TMP/$name.sha256" --repo "$REPO" --clobber
    echo "uploaded $name"
    UPLOADED=$((UPLOADED + 1))
done

if [ "$DRY_RUN" = 1 ]; then
    echo "dry run: ${#NAMES[@]} natives, $WOULD_UPLOAD would be uploaded"
    exit 0
fi

{
    for name in "${!MANIFEST_SHA[@]}"; do
        printf '%s  %s\n' "${MANIFEST_SHA[$name]}" "$name"
    done
} | sort -k2 > "$MANIFEST"
echo "manifest: ${#MANIFEST_SHA[@]} natives (uploaded $UPLOADED)"
