#!/usr/bin/env bash
# Cross-build upstream's Rust TUI (`opencode-native`, `packages/cli-rs`) for
# aarch64 Android/bionic on a Linux x86_64 host (CI).
#
# The build needs three things besides Rust:
#   * the fetched tree from scripts/fetch-native.sh, which pins the cli-rs dev
#     commit or tag, applies the dynamic-link patch and rewrites opentui-sys'
#     lock entry;
#   * OpenTUI's shared library for Android at the tree's pin, staged from the
#     `vendors` release by scripts/build-vendors.sh (OUT_LIB keeps it away from
#     the CLI's own copy);
#   * OpenTUI's `opentui.h`, which opentui-sys requires next to that library and
#     checks against the FNV-1a 64 hash in the fetched tree's
#     `script/opentui-native.ts` release table.
#
# The header is architecture-independent, so it comes from the release's
# `linux-arm64` zip. The zip's sha256 is read from the same release table
# (upstream calls that table the control: the zips carry no attestation), and
# the extracted header's hash is verified against it before opentui-sys sees
# the directory.
#
# Build order: fetch the tree first, because it names the OpenTUI pin and the
# expected header hash; stage the library and header; generate the third-party
# notices for the target; then `cargo build --locked --profile dist`. The
# notices step runs `cargo metadata`/`cargo tree` on the same patched lock, so
# it fails before the compile if the lock is not what the fetched tree pinned.
#
# The result links libopentui.so dynamically. The crate's rpath link arg does
# not propagate to the final binary, so packaging must put the library on
# LD_LIBRARY_PATH (scripts/package-native.sh); this script only proves DT_NEEDED
# and the absence of glibc symbol versions.
#
# Env: WORKSPACE (repo root), WORK (default $WORKSPACE/work),
#      OUT (default $WORKSPACE/out), PROFILE (dist), NATIVE_TAG, NATIVE_COMMIT,
#      NATIVE_VERSION_SUFFIX, NATIVE_SKIP_FETCH=1 (reuse $WORK/native-src),
#      NATIVE_DRY_RUN=1 (print the resolved commands, run nothing),
#      ANDROID_NDK_HOME / ANDROID_NDK_LATEST_HOME / ANDROID_HOME,
#      NDK_PREBUILT (linux-x86_64 or linux-arm64; host default when unset).
set -euo pipefail

case "${BASH_SOURCE[0]}" in
    */*) SELF_DIR="${BASH_SOURCE[0]%/*}" ;;
    *) SELF_DIR="." ;;
esac
REPO_ROOT="${REPO_ROOT:-$(cd "$SELF_DIR/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$REPO_ROOT}"
WORK="${WORK:-$WORKSPACE/work}"
OUT="${OUT:-$WORKSPACE/out}"
PROFILE="${PROFILE:-dist}"
TARGET="aarch64-linux-android"
API="${ANDROID_API:-29}"
NATIVE_TAG="${NATIVE_TAG:-}"
NATIVE_COMMIT="${NATIVE_COMMIT:-}"
NATIVE_VERSION_SUFFIX="${NATIVE_VERSION_SUFFIX:-}"
NATIVE_SKIP_FETCH="${NATIVE_SKIP_FETCH:-0}"
DRY_RUN="${NATIVE_DRY_RUN:-0}"
DEFAULT_OPENTUI_VERSION="0.9.18"

export REPO_ROOT WORKSPACE WORK OUT NATIVE_TAG NATIVE_COMMIT NATIVE_VERSION_SUFFIX
export PROFILE NATIVE_SKIP_FETCH DRY_RUN

CLI="$WORK/native-src/packages/cli-rs"
SOURCE_ENV="$WORK/native-source.env"

die() {
    echo "build-native: $*" >&2
    exit 1
}

# The dry run prints the command instead of running it, so it exercises the real
# control flow without a toolchain. Nothing below may depend on its output.
run() {
    if [ "$DRY_RUN" = 1 ]; then
        printf '  %s\n' "$*"
        return 0
    fi
    "$@"
}

run_in() {
    local dir="$1" shown="$2"
    shift 2
    if [ "$DRY_RUN" = 1 ]; then
        printf '  (cd %s && %s)\n' "$dir" "$shown"
        return 0
    fi
    ( cd "$dir" && "$@" )
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

require_command() {
    command_exists "$1" || die "missing required tool: $1 ($2)"
}

# Same discovery order as the old scripts/build-rune.sh: an explicit NDK home,
# the CI-provided latest home, then the newest SDK-managed NDK.
discover_ndk() {
    local ndk="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}" sdk
    if [ -z "$ndk" ]; then
        sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
        if [ -n "$sdk" ] && [ -d "$sdk/ndk" ]; then
            ndk="$(find "$sdk/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1)"
        fi
    fi
    printf '%s' "$ndk"
}

# The `opentui` crates.io pin (`version = "=X.Y.Z"`) in the fetched tree.
fetched_opentui_version() {
    local cargo="$CLI/Cargo.toml" version
    [ -f "$cargo" ] || die "no fetched tree at $CLI (run scripts/fetch-native.sh first)"
    version="$(sed -n 's/^opentui = { version = "=\([^"]*\)".*/\1/p' "$cargo")"
    version="${version%%$'\n'*}"
    [ -n "$version" ] || die "no opentui = { version = \"=X.Y.Z\" } pin in $cargo"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$ ]] ||
        die "invalid opentui version in $cargo: $version"
    printf '%s\n' "$version"
}

# The fetched packages/cli-rs pins its toolchain in rust-toolchain.toml; cargo
# and rustc run inside that directory therefore obey that channel, not the
# rustup default. Resolve it the same way cargo will.
resolve_tree_toolchain() {
    local output name
    output="$(cd "$CLI" && rustup show active-toolchain)" ||
        die "cannot resolve the toolchain for $CLI (rustup show active-toolchain failed)"
    name="${output%% *}"
    [ -n "$name" ] || die "rustup show active-toolchain printed no toolchain for $CLI"
    printf '%s\n' "$name"
}

# The header FNV-1a 64 and the linux-arm64 zip sha256 for the pin, from the
# release table upstream keeps as the control for the unattested zips.
release_row() {
    local script="$CLI/script/opentui-native.ts" version="$1" header sha
    [ -f "$script" ] || die "no release table at $script (is this the cli-rs workspace?)"
    read -r header sha < <(awk -v tag="\"v${version}\":" '
        index($0, tag) { block = 1; next }
        block && /header:/ && match($0, /"0x[0-9a-f]+"/) { header = substr($0, RSTART + 1, RLENGTH - 2) }
        block && /"linux-arm64":/ && match($0, /"[0-9a-f]+"/) { sha = substr($0, RSTART + 1, RLENGTH - 2) }
        block && /^  },/ { exit }
        END { print header, sha }
    ' "$script")
    [[ "$header" =~ ^0x[0-9a-f]{16}$ ]] ||
        die "no usable header hash for v$version in $script"
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] ||
        die "no usable linux-arm64 sha256 for v$version in $script"
    printf '%s\n%s\n' "$header" "$sha"
}

fnv1a64() {
    python3 - "$1" <<'PY'
import sys

value = 0xCBF29CE484222325
with open(sys.argv[1], "rb") as handle:
    for byte in handle.read():
        value = ((value ^ byte) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
print(f"0x{value:016x}")
PY
}

sha256_ok() {
    printf '%s  %s\n' "$1" "$2" | sha256sum -c - >/dev/null 2>&1
}

# Prebuilt selection, deterministic: an explicit NDK_PREBUILT wins, then the
# directory matching the host architecture, then a lone directory. r28b ships
# both linux-arm64 and linux-x86_64, so "exactly one" alone cannot work on a
# device that has the full NDK.
ndk_bin_dir() {
    local ndk="$1" host name candidates="" count=0 dir
    if [ -n "${NDK_PREBUILT:-}" ]; then
        dir="$ndk/toolchains/llvm/prebuilt/$NDK_PREBUILT/bin"
        [ -d "$dir" ] || die "NDK_PREBUILT=$NDK_PREBUILT: no such directory: $dir"
        printf '%s\n' "$dir"
        return 0
    fi
    case "$(uname -m)" in
        x86_64 | amd64) host="linux-x86_64" ;;
        aarch64 | arm64) host="linux-arm64" ;;
        *) host="" ;;
    esac
    if [ -n "$host" ] && [ -d "$ndk/toolchains/llvm/prebuilt/$host/bin" ]; then
        printf '%s\n' "$ndk/toolchains/llvm/prebuilt/$host/bin"
        return 0
    fi
    for dir in "$ndk"/toolchains/llvm/prebuilt/*/bin; do
        [ -d "$dir" ] || continue
        count=$((count + 1))
        name="${dir%/bin}"
        candidates="${candidates:+$candidates, }${name##*/}"
    done
    if [ "$count" -eq 1 ]; then
        printf '%s\n' "$dir"
        return 0
    fi
    die "cannot select an NDK prebuilt toolchain under $ndk/toolchains/llvm/prebuilt (found: ${candidates:-none}); set NDK_PREBUILT to one of: ${candidates:-<none>}"
}

NDK="$(discover_ndk)"
# A trailing slash in ANDROID_NDK_HOME would show up as `//toolchains` in every
# path and in the dry-run output.
NDK="${NDK%/}"
if [ -n "$NDK" ]; then
    NDK_BIN="$(ndk_bin_dir "$NDK")"
else
    NDK_BIN=""
fi
CC=""
if [ -n "$NDK_BIN" ]; then
    CC="$NDK_BIN/${TARGET}${API}-clang"
    export CC_aarch64_linux_android="$CC"
    export CXX_aarch64_linux_android="${CC}++"
    export AR_aarch64_linux_android="$NDK_BIN/llvm-ar"
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC"
fi

# The pin comes from the tree, so a dry run without a checkout falls back to the
# documented pin for display only.
if [ -f "$CLI/Cargo.toml" ]; then
    OPENTUI_VERSION="$(fetched_opentui_version)"
else
    OPENTUI_VERSION="${OPENTUI_VERSION:-$DEFAULT_OPENTUI_VERSION}"
fi
OPENTUI_DIR="$OUT/opentui-$OPENTUI_VERSION"
OPENTUI_LIB="$OPENTUI_DIR/libopentui.so"
HEADER="$OPENTUI_DIR/opentui.h"
ZIP="$WORK/opentui-native-v${OPENTUI_VERSION}-linux-arm64.zip"
ZIP_URL="https://github.com/anomalyco/opentui/releases/download/v${OPENTUI_VERSION}/opentui-native-v${OPENTUI_VERSION}-linux-arm64.zip"
export OPENTUI_LIB_DIR="$OPENTUI_DIR"

if [ "$DRY_RUN" = 1 ]; then
    echo "==> dry run: no toolchain command is executed"
    echo "    target:  $TARGET (API $API, profile $PROFILE)"
    echo "    tree:    $CLI"
    echo "    opentui: $OPENTUI_VERSION -> $OPENTUI_DIR"
    if [ -z "$NDK" ]; then
        echo "    ndk:     unset (set ANDROID_NDK_HOME; commands below show the placeholder)"
        NDK='$ANDROID_NDK_HOME'
        NDK_BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
        CC="$NDK_BIN/${TARGET}${API}-clang"
        export CC_aarch64_linux_android="$CC"
        export CXX_aarch64_linux_android="${CC}++"
        export AR_aarch64_linux_android="$NDK_BIN/llvm-ar"
        export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC"
    else
        echo "    ndk:     $NDK"
    fi
    if [ -f "$CLI/rust-toolchain.toml" ]; then
        # Display only: parse the file, so a dry run never invokes rustup (which
        # may auto-install the toolchain) and needs no network.
        TOOLCHAIN="$(sed -n 's/^channel = "\(.*\)"/\1/p' "$CLI/rust-toolchain.toml")"
        [ -n "$TOOLCHAIN" ] || TOOLCHAIN=TREE_TOOLCHAIN
        echo "    toolchain: $TOOLCHAIN (from $CLI/rust-toolchain.toml)"
    else
        TOOLCHAIN=TREE_TOOLCHAIN
        echo "    toolchain: $TOOLCHAIN (resolved from the fetched tree's rust-toolchain.toml)"
    fi
    printf '  export CC_aarch64_linux_android=%q\n' "$CC"
    printf '  export CXX_aarch64_linux_android=%q\n' "${CC}++"
    printf '  export AR_aarch64_linux_android=%q\n' "$NDK_BIN/llvm-ar"
    printf '  export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=%q\n' "$CC"
    printf '  export OPENTUI_LIB_DIR=%q\n' "$OPENTUI_DIR"
    printf '  (cd %q && rustup toolchain install)  # reads rust-toolchain.toml (resolved: %s)\n' \
        "$CLI" "$TOOLCHAIN"
    printf '  rustup show active-toolchain  # in %q\n' "$CLI"
    printf '  rustup target add --toolchain %s %s\n' "$TOOLCHAIN" "$TARGET"
    echo "==> resolved commands"
fi

if [ "$DRY_RUN" != 1 ]; then
    [ -n "$NDK" ] && [ -d "$NDK" ] ||
        die "Android NDK not found: set ANDROID_NDK_HOME (or ANDROID_NDK_LATEST_HOME / ANDROID_HOME)"

    require_command rustc "install Rust"
    require_command cargo "install Rust"
    require_command rustup "install rustup; the fetched tree pins its toolchain"
    require_command bun "install Bun"
    RUST_TARGETS="$(rustc --print target-list)" || die "cannot list Rust targets"
    grep -qx "$TARGET" <<< "$RUST_TARGETS" ||
        die "this Rust does not know $TARGET (install a rustc with that target in its list)"
    require_command unzip "install unzip"
    require_command sha256sum "install coreutils"
    require_command python3 "install python3"

    [ -x "$CC" ] || die "no NDK clang at $CC (need NDK r28b or newer for API $API)"
    [ -x "${CC}++" ] || die "no NDK clang++ at ${CC}++"
    [ -x "$NDK_BIN/llvm-ar" ] || die "no NDK llvm-ar at $NDK_BIN/llvm-ar"

    READELF_BIN="${READELF:-}"
    if [ -z "$READELF_BIN" ]; then
        for candidate in readelf greadelf llvm-readelf; do
            if command_exists "$candidate"; then
                READELF_BIN="$candidate"
                break
            fi
        done
    fi
    [ -n "$READELF_BIN" ] || die "no readelf found (install binutils or set READELF)"
fi
[[ "$PROFILE" =~ ^[A-Za-z0-9_-]+$ ]] || die "invalid PROFILE: $PROFILE"

if [ "$DRY_RUN" != 1 ]; then
    mkdir -p "$WORK" "$OUT"
    OUT="$(cd "$OUT" && pwd)"
    WORK="$(cd "$WORK" && pwd)"
    OPENTUI_DIR="$OUT/opentui-$OPENTUI_VERSION"
    OPENTUI_LIB="$OPENTUI_DIR/libopentui.so"
    HEADER="$OPENTUI_DIR/opentui.h"
    ZIP="$WORK/opentui-native-v${OPENTUI_VERSION}-linux-arm64.zip"
    export OPENTUI_LIB_DIR="$OPENTUI_DIR"
fi

if [ "$NATIVE_SKIP_FETCH" = 1 ]; then
    echo "==> reuse native tree: $CLI"
    # A tree from an older revision can still have a Cargo.toml; let the fetch
    # script name the missing patch/lock piece instead of letting cargo fail
    # later inside opentui-sys.
    run bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
else
    echo "==> fetch native tree"
    run bash "$REPO_ROOT/scripts/fetch-native.sh"
fi

if [ "$DRY_RUN" != 1 ]; then
    # Install first: `rustup toolchain install` with no channel reads
    # rust-toolchain.toml (channel and components). On newer rustup, running
    # `show active-toolchain` before the toolchain exists can fail instead of
    # resolving it, which made an "install if missing" branch unreachable.
    echo "==> rust toolchain (from $CLI/rust-toolchain.toml)"
    run_in "$CLI" "rustup toolchain install" rustup toolchain install
    TOOLCHAIN="$(resolve_tree_toolchain)"
    echo "    $TOOLCHAIN"
    # The Android std is per toolchain: adding it to the default channel leaves
    # the pinned one without std (the CI failure this fixes).
    run rustup target add --toolchain "$TOOLCHAIN" "$TARGET"
    LIBDIR="$(cd "$CLI" && rustc --print target-libdir --target "$TARGET")" ||
        die "toolchain $TOOLCHAIN cannot resolve target-libdir for $TARGET"
    [ -d "$LIBDIR" ] ||
        die "toolchain $TOOLCHAIN has no $TARGET std at $LIBDIR (rustup target add --toolchain $TOOLCHAIN $TARGET)"
fi

# The fetch script may have resolved a different tag than the caller named; the
# version comes from the tree, never from a stale environment value.
if [ -f "$CLI/Cargo.toml" ]; then
    OPENTUI_VERSION="$(fetched_opentui_version)"
    RELEASE_ROW="$(release_row "$OPENTUI_VERSION")"
    HEADER_HASH="${RELEASE_ROW%%$'\n'*}"
    ZIP_SHA="${RELEASE_ROW#*$'\n'}"
elif [ "$DRY_RUN" != 1 ]; then
    die "no fetched tree at $CLI"
fi
OPENTUI_DIR="$OUT/opentui-$OPENTUI_VERSION"
OPENTUI_LIB="$OPENTUI_DIR/libopentui.so"
HEADER="$OPENTUI_DIR/opentui.h"
ZIP="$WORK/opentui-native-v${OPENTUI_VERSION}-linux-arm64.zip"
ZIP_URL="https://github.com/anomalyco/opentui/releases/download/v${OPENTUI_VERSION}/opentui-native-v${OPENTUI_VERSION}-linux-arm64.zip"
export OPENTUI_LIB_DIR="$OPENTUI_DIR"

echo "==> stage libopentui $OPENTUI_VERSION"
run env REPO_ROOT="$REPO_ROOT" OUT="$OUT" WORK="$WORK" NDK_DIR="$NDK" \
    ANDROID_API="$API" OPENTUI_VERSION="$OPENTUI_VERSION" OUT_LIB="$OPENTUI_LIB" \
    bash "$REPO_ROOT/scripts/build-vendors.sh" --vendors libopentui
if [ "$DRY_RUN" != 1 ] && [ ! -f "$OPENTUI_LIB" ]; then
    die "build-vendors.sh did not stage $OPENTUI_LIB"
fi

echo "==> stage opentui.h $OPENTUI_VERSION"
if [ "$DRY_RUN" = 1 ]; then
    printf '  curl -fsSL --connect-timeout 10 --max-time 300 --retry 2 --retry-delay 2 %q -o %q\n' \
        "$ZIP_URL" "$ZIP"
    printf '  unzip -p %q opentui.h > %q\n' "$ZIP" "$HEADER.tmp"
    if [ -n "${HEADER_HASH:-}" ]; then
        printf '  # FNV-1a 64(opentui.h) must equal %s (from script/opentui-native.ts)\n' "$HEADER_HASH"
    else
        echo "  # FNV-1a 64(opentui.h) must equal the fetched tree's release-table hash"
    fi
    printf '  mv -f %q %q\n' "$HEADER.tmp" "$HEADER"
else
    mkdir -p "$OPENTUI_DIR"
    if [ ! -f "$ZIP" ] || ! sha256_ok "$ZIP_SHA" "$ZIP"; then
        rm -f "$ZIP" "$ZIP.part"
        curl -fsSL --connect-timeout 10 --max-time 300 --retry 2 --retry-delay 2 \
            "$ZIP_URL" -o "$ZIP.part" || {
            rm -f "$ZIP.part"
            die "cannot download $ZIP_URL"
        }
        sha256_ok "$ZIP_SHA" "$ZIP.part" || {
            rm -f "$ZIP.part"
            die "$ZIP_URL does not match the sha256 in script/opentui-native.ts ($ZIP_SHA)"
        }
        mv -f "$ZIP.part" "$ZIP"
    fi
    rm -f "$HEADER.tmp"
    unzip -p "$ZIP" opentui.h > "$HEADER.tmp" ||
        die "no opentui.h in $ZIP"
    HEADER_GOT="$(fnv1a64 "$HEADER.tmp")"
    [ "$HEADER_GOT" = "$HEADER_HASH" ] ||
        die "$ZIP's opentui.h hashes to $HEADER_GOT, not $HEADER_HASH"
    mv -f "$HEADER.tmp" "$HEADER"
    [ -f "$OPENTUI_LIB" ] && [ -f "$HEADER" ] ||
        die "OPENTUI_LIB_DIR must hold libopentui.so and opentui.h: $OPENTUI_DIR"
fi

CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$CLI/target}"
export CARGO_TARGET_DIR

echo "==> notices ($TARGET)"
run_in "$CLI" "bun run script/notices.ts $TARGET target/notices" \
    bun run script/notices.ts "$TARGET" target/notices

echo "==> cargo build ($TARGET, $PROFILE)"
run_in "$CLI" "cargo build --locked --profile $PROFILE --target $TARGET --bin opencode-native" \
    cargo build --locked --profile "$PROFILE" --target "$TARGET" --bin opencode-native

BIN="$CARGO_TARGET_DIR/$TARGET/$PROFILE/opencode-native"

if [ "$DRY_RUN" = 1 ]; then
    printf '  mkdir -p %q\n' "$OUT/native"
    printf '  install -m 755 %q %q\n' "$BIN" "$OUT/native/opencode-native"
    printf '  rm -rf %q\n' "$OUT/native/notices"
    printf '  cp -a %q %q\n' "$CLI/target/notices" "$OUT/native/notices"
    printf '  bash %q --arch aarch64 --no-glibc --no-musl %q\n' \
        "$REPO_ROOT/scripts/check-elf.sh" "$OUT/native/opencode-native"
    printf '  readelf -d %q | grep -q %q\n' "$OUT/native/opencode-native" 'NEEDED.*libopentui\.so'
    printf '  readelf --version-info %q | grep -vq GLIBC_\n' "$OUT/native/opencode-native"
    exit 0
fi

[ -f "$BIN" ] || die "cargo build produced no binary at $BIN"
mkdir -p "$OUT/native"
install -m 755 "$BIN" "$OUT/native/opencode-native"
rm -rf "$OUT/native/notices"
cp -a "$CLI/target/notices" "$OUT/native/notices"

# The dynamic link is the point of the spike: a static or missing OpenTUI is a
# failed build. GLIBC_ lives in the version-need section, not in DT_NEEDED, so
# check both views.
echo "==> ELF gate"
bash "$REPO_ROOT/scripts/check-elf.sh" --arch aarch64 --no-glibc --no-musl \
    "$OUT/native/opencode-native"
DYNAMIC="$("$READELF_BIN" -d "$OUT/native/opencode-native")" ||
    die "readelf -d failed on $OUT/native/opencode-native"
printf '%s\n' "$DYNAMIC"
grep -q 'NEEDED.*libopentui\.so' <<< "$DYNAMIC" ||
    die "opencode-native does not NEED libopentui.so (the OpenTUI link was static)"
VERSIONS="$("$READELF_BIN" --version-info "$OUT/native/opencode-native")" ||
    die "readelf --version-info failed on $OUT/native/opencode-native (cannot check GLIBC_ version needs)"
if grep -q 'GLIBC_' <<< "$DYNAMIC$VERSIONS"; then
    die "opencode-native references glibc symbols"
fi

# Record what the package step (Task 8) needs without resolving it again.
if [ -f "$SOURCE_ENV" ]; then
    # shellcheck disable=SC1090  # path is built from $WORK, not a fixed file
    . "$SOURCE_ENV"
fi
{
    printf 'NATIVE_TAG=%q\n' "${NATIVE_TAG:-}"
    printf 'NATIVE_COMMIT=%q\n' "${NATIVE_COMMIT:-}"
    printf 'NATIVE_VERSION=%q\n' "${NATIVE_VERSION:-}"
    printf 'NATIVE_SERVER_VERSION=%q\n' "${NATIVE_SERVER_VERSION:-}"
    printf 'NATIVE_VERSION_SUFFIX=%q\n' "$NATIVE_VERSION_SUFFIX"
    printf 'OPENTUI_VERSION=%q\n' "$OPENTUI_VERSION"
    printf 'PROFILE=%q\n' "$PROFILE"
} > "$OUT/native/build-info.env"

echo "==> built $OUT/native/opencode-native ($(wc -c < "$OUT/native/opencode-native") bytes)"
