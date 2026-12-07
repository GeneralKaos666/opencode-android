#!/usr/bin/env bash
# Fetch the sources for the opencode-rune (GUI) package into $WORK and apply the
# Android patches. Layout matters: the opencode-rune manifest points at
# `../rune/...`, so both clones live side by side.
#
# The opencode-rune tag is resolved by scripts/rune-source.sh (latest upstream
# tag unless OPENCODE_RUNE_TAG/OPENCODE_RUNE_REV are set).
# Env: WORKSPACE (repo root), WORK (default $WORKSPACE/work).
set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$REPO_ROOT}"
WORK="${WORK:-$WORKSPACE/work}"

# shellcheck source=rune-source.sh
eval "$(bash "$REPO_ROOT/scripts/rune-source.sh")"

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
    if git -C "$dir" fetch -q --depth 1 origin "$rev"; then
        target=FETCH_HEAD
    else
        git -C "$dir" fetch -q --unshallow origin 2>/dev/null || git -C "$dir" fetch -q origin
        target="$rev"
    fi
    git -C "$dir" checkout -q -f --detach "$target"
    # Re-runs must start from the pinned tree, not a previous patch/staging pass.
    git -C "$dir" reset -q --hard
    git -C "$dir" clean -qfd
}

apply_patch() {
    local dir="$1" patch="$2" name
    name="$(basename "$patch")"
    if [ ! -d "$dir/.git" ]; then
        # Extracted crate (crates.io tarball): plain patch, never the enclosing checkout.
        # Fuzz absorbs moved context; the dry run keeps a generated tree unchanged on failure.
        if patch -d "$dir" -p1 -N -s --fuzz=2 --dry-run < "$patch" >/dev/null 2>&1; then
            patch -d "$dir" -p1 -N -s --fuzz=2 --no-backup-if-mismatch < "$patch"
        else
            echo "patch failed: $name" >&2
            exit 1
        fi
        echo "applied: $name"
        return
    fi
    if git -C "$dir" apply --reverse --check "$patch" >/dev/null 2>&1; then
        echo "already applied: $name"
        return
    fi
    # Exact context first: the normal path, and the only one that guarantees the
    # tree matches the patch byte for byte.
    if git -C "$dir" apply --check "$patch" >/dev/null 2>&1; then
        git -C "$dir" apply "$patch"
        echo "applied: $name"
        return
    fi
    # Upstream moved lines: let git merge the hunks against the pre-image blobs.
    if git -C "$dir" apply --3way --check "$patch" >/dev/null 2>&1; then
        git -C "$dir" apply --3way "$patch" >/dev/null
        echo "applied (3way): $name"
        return
    fi
    # Last resort: tolerate shifted context. Fuzz 3 lets a hunk discard all of its
    # leading/trailing context, which absorbs upstream bumping a line (e.g. a version
    # constant) inside those three lines. Changed lines still match exactly. A dry run
    # first, so a stale patch never leaves a half-patched checkout behind.
    if patch -d "$dir" -p1 -N -s --fuzz=3 --dry-run < "$patch" >/dev/null 2>&1; then
        patch -d "$dir" -p1 -N -s --fuzz=3 --no-backup-if-mismatch < "$patch"
        echo "applied (fuzz): $name"
        return
    fi
    echo "patch failed: $name (context changed; regenerate it against the new rev)" >&2
    exit 1
}

mkdir -p "$WORK"

echo "==> rune $RUNE_REV"
clone_at https://github.com/anomalyco/rune.git "$RUNE_REV" "$WORK/rune"
apply_patch "$WORK/rune" "$REPO_ROOT/patches/rune-android-x11.patch"

echo "==> opencode-rune $OPENCODE_RUNE_TAG ($OPENCODE_RUNE_REV)"
clone_at https://github.com/anomalyco/opencode-rune.git "$OPENCODE_RUNE_TAG" "$WORK/opencode-rune"
ACTUAL="$(git -C "$WORK/opencode-rune" rev-parse HEAD)"
if [ "$ACTUAL" != "$OPENCODE_RUNE_REV" ]; then
    echo "tag $OPENCODE_RUNE_TAG resolved to $ACTUAL, expected $OPENCODE_RUNE_REV" >&2
    exit 1
fi
apply_patch "$WORK/opencode-rune" "$REPO_ROOT/patches/opencode-rune-android.patch"
# Upstream bumps the Rune rev with every dev tag; rewrite the dependency lines
# here instead of keeping revision-specific context in the patch.
python3 "$REPO_ROOT/scripts/patch-opencode-rune-deps.py" "$WORK/opencode-rune"

{
    printf 'OPENCODE_RUNE_TAG=%q\n' "$OPENCODE_RUNE_TAG"
    printf 'OPENCODE_RUNE_REV=%q\n' "$OPENCODE_RUNE_REV"
    printf 'RUNE_REV=%q\n' "$RUNE_REV"
    printf 'RUNE_APP_VERSION=%q\n' "$RUNE_APP_VERSION"
} > "$WORK/rune-source.env"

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

# wayland-cursor pulls `rustix::shm`, which rustix compiles out on Android; the patch keeps the
# memfd path and drops the shm_open fallback. Rune's Cargo.toml maps it to this path.
WLC_CRATE="$WORK/wayland-cursor-${WAYLAND_CURSOR_VERSION}.crate"
if [ ! -f "$WLC_CRATE" ]; then
    curl -fsSL -o "$WLC_CRATE" "https://static.crates.io/crates/wayland-cursor/wayland-cursor-${WAYLAND_CURSOR_VERSION}.crate"
fi
echo "${WAYLAND_CURSOR_SHA256}  ${WLC_CRATE}" | sha256sum -c - >/dev/null
rm -rf "$WORK/wayland-cursor-src"
mkdir -p "$WORK/wayland-cursor-src"
tar -xzf "$WLC_CRATE" -C "$WORK/wayland-cursor-src"
apply_patch "$WORK/wayland-cursor-src/wayland-cursor-${WAYLAND_CURSOR_VERSION}" "$REPO_ROOT/patches/wayland-cursor-android.patch"
rm -rf "$WORK/rune/vendor/wayland-cursor"
mkdir -p "$WORK/rune/vendor"
cp -R "$WORK/wayland-cursor-src/wayland-cursor-${WAYLAND_CURSOR_VERSION}" "$WORK/rune/vendor/wayland-cursor"
echo "staged: rune/vendor/wayland-cursor (patched ${WAYLAND_CURSOR_VERSION})"

# sctk's shm pool falls back to shm_open through rustix, which Android's libc lacks; the patch
# enables the memfd path and drops the fallback. Rune's Cargo.toml maps it to this path.
SCTK_CRATE="$WORK/smithay-client-toolkit-${SCTK_VERSION}.crate"
if [ ! -f "$SCTK_CRATE" ]; then
    curl -fsSL -o "$SCTK_CRATE" "https://static.crates.io/crates/smithay-client-toolkit/smithay-client-toolkit-${SCTK_VERSION}.crate"
fi
echo "${SCTK_SHA256}  ${SCTK_CRATE}" | sha256sum -c - >/dev/null
rm -rf "$WORK/sctk-src"
mkdir -p "$WORK/sctk-src"
tar -xzf "$SCTK_CRATE" -C "$WORK/sctk-src"
apply_patch "$WORK/sctk-src/smithay-client-toolkit-${SCTK_VERSION}" "$REPO_ROOT/patches/sctk-android.patch"
rm -rf "$WORK/rune/vendor/sctk"
mkdir -p "$WORK/rune/vendor"
cp -R "$WORK/sctk-src/smithay-client-toolkit-${SCTK_VERSION}" "$WORK/rune/vendor/sctk"
echo "staged: rune/vendor/sctk (patched ${SCTK_VERSION})"
