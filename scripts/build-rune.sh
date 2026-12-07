#!/usr/bin/env bash
# Build the opencode-rune desktop binary for aarch64-linux-android (Termux, Wayland or X11).
# Runs in CI; on-device release builds of the final crate are not supported (see docs/rune.md).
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
if ! rustc --print target-list | grep -x "$TARGET" >/dev/null; then
    echo "unsupported Rust target: $TARGET" >&2
    exit 1
fi

bash "$REPO_ROOT/scripts/fetch-rune.sh"

APP="$WORK/opencode-rune"

# The app pins its toolchain (rust-toolchain.toml); install the target for that channel, not for
# whichever toolchain happens to be the rustup default.
if command -v rustup >/dev/null 2>&1; then
    CHANNEL="$(sed -n 's/^channel = "\(.*\)"/\1/p' "$APP/rust-toolchain.toml" 2>/dev/null || true)"
    if [ -n "$CHANNEL" ]; then
        rustup target add --toolchain "$CHANNEL" "$TARGET"
    fi
fi

# Off Termux (CI), point the C toolchain at the NDK; Termux builds use its own clang.
if [ -z "${PREFIX:-}" ] && [ -z "${CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER:-}" ]; then
    NDK_BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
    CC_PATH="$(find "$NDK_BIN" -maxdepth 1 -name "${TARGET}*-clang" -type f 2>/dev/null | sort -V | tail -n 1)"
    if [ -z "$CC_PATH" ]; then
        echo "NDK clang for $TARGET not found under $NDK_BIN" >&2
        exit 1
    fi
    CXX_PATH="$(find "$NDK_BIN" -maxdepth 1 -name "${TARGET}*-clang++" -type f 2>/dev/null | sort -V | tail -n 1)"
    if [ -z "$CXX_PATH" ]; then
        echo "NDK clang++ for $TARGET not found under $NDK_BIN" >&2
        exit 1
    fi
    export "CC_${TARGET//-/_}=$CC_PATH"
    export "CXX_${TARGET//-/_}=$CXX_PATH"
    export "AR_${TARGET//-/_}=$NDK_BIN/llvm-ar"
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_PATH"
    # Some build scripts (mlua-sys) look the compiler up by its bare prefixed name.
    export PATH="$NDK_BIN:$PATH"
    # Termux's libc++/X11/Vulkan live in $PREFIX/lib; NDK clang adds no rpath for them.
    export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-Wl,-rpath,/data/data/com.termux/files/usr/lib"
fi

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

# A binary with winit's NativeActivity backend panics at startup outside an Android app:
# "An `AndroidApp` as passed to android_main() is required to create an `EventLoop` on Android".
# That happens when `winit/x11` is off; the Rune `android-desktop` feature must enable it.
if grep -a -q 'as passed to android_main()' "$BIN"; then
    echo "built binary has winit's NativeActivity backend, not a desktop backend (check rune's android-desktop feature)" >&2
    exit 1
fi

# Both display backends must be in the one binary: winit picks one at runtime.
if ! grep -a -q 'libX11\.so' "$BIN"; then
    echo "built binary lacks winit's X11 backend (check rune's android-desktop feature)" >&2
    exit 1
fi
if ! grep -a -q 'libwayland-client\.so' "$BIN"; then
    echo "built binary lacks winit's Wayland backend (check rune's android-desktop feature)" >&2
    exit 1
fi
if ! grep -a -q 'libwayland-cursor\.so' "$BIN"; then
    echo "built binary lacks wayland-cursor, so winit's Wayland backend is incomplete" >&2
    exit 1
fi

mkdir -p "$OUT/rune"
cp -f "$BIN" "$OUT/rune/opencode-desktop"
chmod 755 "$OUT/rune/opencode-desktop"
echo "built: $OUT/rune/opencode-desktop ($(du -h "$OUT/rune/opencode-desktop" | cut -f1))"
