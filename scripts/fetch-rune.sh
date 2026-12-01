#!/usr/bin/env bash
# Fetch the two pinned sources for the opencode-rune (GUI) package into $WORK and apply the
# Android patches. Layout matters: the opencode-rune manifest points at `../rune/...`, so both
# clones live side by side.
# Env: WORKSPACE (repo root), WORK (default $WORKSPACE/work).
set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$REPO_ROOT}"
WORK="${WORK:-$WORKSPACE/work}"

# shellcheck source=../rune.env
source "$REPO_ROOT/rune.env"

clone_at() {
    local url="$1" rev="$2" dir="$3"
    if [ ! -d "$dir/.git" ]; then
        mkdir -p "$dir"
        git -C "$dir" init -q
        git -C "$dir" remote add origin "$url"
    fi
    # A bare sha is not advertised by GitHub's upload-pack; fall back to the branch tips.
    if ! git -C "$dir" fetch -q --depth 1 origin "$rev"; then
        git -C "$dir" fetch -q --unshallow origin 2>/dev/null || git -C "$dir" fetch -q origin
    fi
    git -C "$dir" checkout -q --detach "$rev"
    # Re-runs must start from the pinned tree, not a previous patch/staging pass.
    git -C "$dir" reset -q --hard
    git -C "$dir" clean -qfd
}

apply_patch() {
    local dir="$1" patch="$2"
    if [ ! -d "$dir/.git" ]; then
        # Extracted crate (crates.io tarball): plain patch, never the enclosing checkout.
        (cd "$dir" && patch -p1 -s -N < "$patch")
        echo "applied: $(basename "$patch")"
        return
    fi
    if git -C "$dir" apply --reverse --check "$patch" >/dev/null 2>&1; then
        echo "already applied: $(basename "$patch")"
        return
    fi
    git -C "$dir" apply --check "$patch"
    git -C "$dir" apply "$patch"
    echo "applied: $(basename "$patch")"
}

mkdir -p "$WORK"

echo "==> rune $RUNE_REV"
clone_at https://github.com/anomalyco/rune.git "$RUNE_REV" "$WORK/rune"
apply_patch "$WORK/rune" "$REPO_ROOT/patches/rune-android-x11.patch"

echo "==> opencode-rune $OPENCODE_RUNE_REV"
clone_at https://github.com/anomalyco/opencode-rune.git "$OPENCODE_RUNE_REV" "$WORK/opencode-rune"
apply_patch "$WORK/opencode-rune" "$REPO_ROOT/patches/opencode-rune-android.patch"

# arboard has no Android platform; fetch the pinned crate, apply the X11 patch, stage it as the
# `[patch.crates-io]` path dependency (`vendor/arboard`).
CRATE="$WORK/arboard-${ARBOARD_VERSION}.crate"
if [ ! -f "$CRATE" ]; then
    curl -fsSL -o "$CRATE" "https://static.crates.io/crates/arboard/arboard-${ARBOARD_VERSION}.crate"
fi
echo "${ARBOARD_SHA256}  ${CRATE}" | sha256sum -c - >/dev/null
rm -rf "$WORK/arboard-src"
mkdir -p "$WORK/arboard-src"
tar -xzf "$CRATE" -C "$WORK/arboard-src"
apply_patch "$WORK/arboard-src/arboard-${ARBOARD_VERSION}" "$REPO_ROOT/patches/arboard-android-x11.patch"
rm -rf "$WORK/opencode-rune/vendor/arboard"
mkdir -p "$WORK/opencode-rune/vendor"
cp -R "$WORK/arboard-src/arboard-${ARBOARD_VERSION}" "$WORK/opencode-rune/vendor/arboard"
echo "staged: vendor/arboard (patched ${ARBOARD_VERSION})"
