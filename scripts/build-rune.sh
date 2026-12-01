#!/usr/bin/env bash
# Build the opencode-rune desktop binary for aarch64-linux-android (Termux, X11 via termux-x11).
# Needs: Rust with the aarch64-linux-android target, Android NDK, Zig 0.17.x (Ghostty VT build).
# Env: WORKSPACE, WORK, ANDROID_NDK_HOME (or ANDROID_HOME/ANDROID_SDK_ROOT), ZIG (optional).
set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$REPO_ROOT}"
WORK="${WORK:-$WORKSPACE/work}"
OUT="${OUT:-$WORKSPACE/out}"
TARGET="${TARGET:-aarch64-linux-android}"
PROFILE="${PROFILE:-release-quick}"

NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}"
if [ -z "$NDK" ]; then
    SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
    if [ -n "$SDK" ] && [ -d "$SDK/ndk" ]; then
        NDK="$(find "$SDK/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1)"
    fi
fi
if [ -z "$NDK" ] || [ ! -d "$NDK" ]; then
    echo "Android NDK not found: set ANDROID_NDK_HOME (Ghostty VT needs it)" >&2
    exit 1
fi
export ANDROID_NDK_HOME="$NDK"

if ! command -v rustc >/dev/null 2>&1; then
    echo "rustc not found" >&2
    exit 1
fi
if ! rustc --print target-list | grep -qx "$TARGET"; then
    echo "unsupported Rust target: $TARGET" >&2
    exit 1
fi

bash "$REPO_ROOT/scripts/fetch-rune.sh"

APP="$WORK/opencode-rune"
echo "==> cargo build ($TARGET, $PROFILE)"
(
    cd "$APP"
    CARGO_INCREMENTAL=0 \
    CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$WORK/target/rune}" \
    CARGO_PROFILE_RELEASE_QUICK_STRIP="${CARGO_PROFILE_RELEASE_QUICK_STRIP:-symbols}" \
        cargo build --target "$TARGET" -p opencode-desktop --profile "$PROFILE"
)

BIN="${CARGO_TARGET_DIR:-$WORK/target/rune}/$TARGET/$PROFILE/opencode-desktop"
test -x "$BIN" || { echo "missing built binary: $BIN" >&2; exit 1; }

mkdir -p "$OUT/rune"
cp -f "$BIN" "$OUT/rune/opencode-desktop"
chmod 755 "$OUT/rune/opencode-desktop"
echo "built: $OUT/rune/opencode-desktop ($(du -h "$OUT/rune/opencode-desktop" | cut -f1))"
