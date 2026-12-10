#!/usr/bin/env bash
# Ensure the Android natives: use the local vendor/ copy when it matches
# vendor/manifest.txt, otherwise fetch the verified asset from the `vendors`
# GitHub release, otherwise build from source with scripts/build-*-ci.sh and
# stage the result into out/.
#
# Vendored binaries are never committed: a source build is uploaded to the
# release and only vendor/manifest.txt (checksums) is committed back.
#
# This is the vendor build separated from the main build: the release workflow
# invokes it for cache misses (see build-daily.yml), and
# .github/workflows/build-vendors.yml exposes it via manual workflow_dispatch
# (pick vendors, force rebuilds). `make vendors` runs the local path.
#
# Usage: build-vendors.sh [--plan] [--force] [--publish]
#                         [--vendors SEL] [--out DIR] [--work DIR]
#   --plan      print need_libopentui=/need_pty= lines (for CI) and exit;
#               takes --vendors/--force into account, fetches what is missing,
#               builds nothing
#   --force     rebuild even when the local vendor file is present (also: FORCE=1)
#   --publish   upload rebuilt natives to the vendors release and commit the
#               updated manifest (CI; default: off). --commit is an alias.
#   --vendors   all (default), libopentui, pty, or comma combos (also: VENDORS=)
# Env: REPO_ROOT, OUT, WORK, OUT_LIB ($OUT/libopentui.so), OPENTUI_VERSION
#      (0.7.0), BUN_PTY_VERSION (0.4.11), NDK_DIR (/opt/android-ndk),
#      ANDROID_API (29), VENDORS_RELEASE_TAG (vendors), GH_TOKEN (release
#      upload/download).
# OUT_LIB is the staging destination of the libopentui copy. It defaults to
# $OUT/libopentui.so, so one checkout can stage two OpenTUI versions (the CLI
# and the native build) side by side without overwriting each other.
set -euo pipefail

case "${BASH_SOURCE[0]}" in
    */*) SELF_DIR="${BASH_SOURCE[0]%/*}" ;;
    *) SELF_DIR="." ;;
esac
SCRIPT_DIR="$(cd "$SELF_DIR" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
OUT="${OUT:-$REPO_ROOT/out}"
WORK="${WORK:-$REPO_ROOT/work}"
OPENTUI_VERSION="${OPENTUI_VERSION:-0.7.0}"
BUN_PTY_VERSION="${BUN_PTY_VERSION:-0.4.11}"
NDK_DIR="${NDK_DIR:-/opt/android-ndk}"
ANDROID_API="${ANDROID_API:-29}"
VENDORS="${VENDORS:-all}"
FORCE="${FORCE:-0}"
VENDORS_RELEASE_TAG="${VENDORS_RELEASE_TAG:-vendors}"
export REPO_ROOT OUT WORK OPENTUI_VERSION BUN_PTY_VERSION
export NDK_DIR ANDROID_API VENDORS_RELEASE_TAG

PLAN=0
PUBLISH=0

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --plan) PLAN=1; shift ;;
        --force) FORCE=1; shift ;;
        --publish) PUBLISH=1; shift ;;
        --commit) PUBLISH=1; shift ;;
        --vendors) [ $# -ge 2 ] || { usage >&2; exit 2; }; VENDORS="$2"; shift 2 ;;
        --vendors=*) VENDORS="${1#--vendors=}"; shift ;;
        --out) [ $# -ge 2 ] || { usage >&2; exit 2; }; OUT="$2"; shift 2 ;;
        --out=*) OUT="${1#--out=}"; shift ;;
        --work) [ $# -ge 2 ] || { usage >&2; exit 2; }; WORK="$2"; shift 2 ;;
        --work=*) WORK="${1#--work=}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

case "$FORCE" in
    1|true|yes|TRUE|YES) FORCE=1 ;;
    *) FORCE=0 ;;
esac

# Staging destination for libopentui. Resolved after option parsing so that
# --out also moves the default, and left untouched for callers that pass OUT_LIB.
OUT_LIB="${OUT_LIB:-}"
[ -n "$OUT_LIB" ] || OUT_LIB="$OUT/libopentui.so"
export OUT_LIB

WANT_LIB=0
WANT_PTY=0
OLD_IFS="$IFS"
IFS=','
for sel in $VENDORS; do
    case "$sel" in
        all) WANT_LIB=1; WANT_PTY=1 ;;
        libopentui) WANT_LIB=1 ;;
        pty) WANT_PTY=1 ;;
        *) echo "unknown vendor: '$sel' (want all|libopentui|pty, comma-separated)" >&2; exit 2 ;;
    esac
done
IFS="$OLD_IFS"
if [ "$WANT_LIB" = 0 ] && [ "$WANT_PTY" = 0 ]; then
    echo "no vendors selected (VENDORS=$VENDORS)" >&2
    exit 2
fi

# Vendor file names (relative to REPO_ROOT) and their staged out/ names.
LIB_FILE="vendor/libopentui-${OPENTUI_VERSION}-android-aarch64.so"
RUSTPTY_SO="vendor/librust_pty-${BUN_PTY_VERSION}-android-aarch64.so"

# A local native is valid only when vendor/manifest.txt pins its bytes.
manifest_ok() {
    local base
    base="${1##*/}"
    (cd "$REPO_ROOT/vendor" && grep -F "  $base" manifest.txt | sha256sum -c -) >/dev/null 2>&1
}

# 0 fetched, 3 unavailable (caller builds), 4 mismatch (hard stop).
fetch_native() {
    bash "$SCRIPT_DIR/fetch-vendors.sh" "${1##*/}" --dir "$REPO_ROOT/vendor"
}

# Replace one file's manifest line, keeping the file sorted by name.
upsert_manifest() {
    local sha="$1" base="$2" tmp
    tmp="$(mktemp)"
    grep -vF "  $base" "$REPO_ROOT/vendor/manifest.txt" > "$tmp" || true
    printf '%s  %s\n' "$sha" "$base" >> "$tmp"
    sort -k2 "$tmp" > "$REPO_ROOT/vendor/manifest.txt"
    rm -f "$tmp"
}

# --plan: report whether a source build would be needed (CI gates the heavy
# toolchain installs on this). Prints ONLY name=value lines to stdout.
if [ "$PLAN" = 1 ]; then
    NEED_LIB=false
    NEED_PTY=false
    if [ "$WANT_LIB" = 1 ]; then
        if [ "$FORCE" = 1 ]; then
            NEED_LIB=true
        elif [ -f "$REPO_ROOT/$LIB_FILE" ] && manifest_ok "$REPO_ROOT/$LIB_FILE"; then
            NEED_LIB=false
        else
            rc=0
            fetch_native "$LIB_FILE" || rc=$?
            case "$rc" in
                0) NEED_LIB=false ;;
                3|5) NEED_LIB=true ;;
                *) echo "vendor manifest mismatch: ${LIB_FILE##*/}" >&2; exit "$rc" ;;
            esac
        fi
    fi
    if [ "$WANT_PTY" = 1 ]; then
        if [ "$FORCE" = 1 ]; then
            NEED_PTY=true
        elif [ -f "$REPO_ROOT/$RUSTPTY_SO" ] && manifest_ok "$REPO_ROOT/$RUSTPTY_SO"; then
            NEED_PTY=false
        else
            rc=0
            fetch_native "$RUSTPTY_SO" || rc=$?
            case "$rc" in
                0) NEED_PTY=false ;;
                3|5) NEED_PTY=true ;;
                *) echo "vendor manifest mismatch: ${RUSTPTY_SO##*/}" >&2; exit "$rc" ;;
            esac
        fi
    fi
    echo "need_libopentui=$NEED_LIB"
    echo "need_pty=$NEED_PTY"
    exit 0
fi

mkdir -p "$OUT"
# No `dirname`: the --force test runs this with a PATH that holds mkdir only.
case "$OUT_LIB" in
    */*) mkdir -p "${OUT_LIB%/*}" ;;
esac

# Toolchain pre-checks: fail fast with a clear message instead of cloning
# repos for minutes before the build script discovers a missing tool.
require_lib_toolchain() {
    command -v zig >/dev/null 2>&1 || {
        echo "zig missing (needed to build libopentui ${OPENTUI_VERSION} from source)" >&2
        exit 1
    }
    test -d "$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/include" || {
        echo "no NDK sysroot at $NDK_DIR (needed to build libopentui ${OPENTUI_VERSION} from source)" >&2
        exit 1
    }
}

require_pty_toolchain() {
    command -v cargo >/dev/null 2>&1 || {
        echo "cargo missing (needed to build librust_pty ${BUN_PTY_VERSION} from source)" >&2
        exit 1
    }
    test -x "$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android${ANDROID_API}-clang" || {
        echo "no NDK clang at $NDK_DIR (needed to build librust_pty from source)" >&2
        exit 1
    }
}

BUILT_LIB=0
BUILT_PTY=0

ensure_lib() {
    local base rc=0
    base="${LIB_FILE##*/}"
    if [ "$FORCE" != 1 ]; then
        if [ -f "$REPO_ROOT/$LIB_FILE" ] && manifest_ok "$REPO_ROOT/$LIB_FILE"; then
            cp -v "$REPO_ROOT/$LIB_FILE" "$OUT_LIB"
            echo "libopentui ${OPENTUI_VERSION}: vendored"
            return 0
        fi
        fetch_native "$LIB_FILE" || rc=$?
        case "$rc" in
            0)
                cp -v "$REPO_ROOT/$LIB_FILE" "$OUT_LIB"
                echo "libopentui ${OPENTUI_VERSION}: fetched from the vendors release"
                return 0
                ;;
            3|5) : ;;
            *)
                echo "vendor manifest mismatch: $base" >&2
                exit "$rc"
                ;;
        esac
    fi
    require_lib_toolchain
    echo "libopentui ${OPENTUI_VERSION}: not vendored, building from source"
    bash "$SCRIPT_DIR/build-libopentui-ci.sh"
    bash "$SCRIPT_DIR/check-elf.sh" --no-glibc --no-musl --no-errno-location --arch aarch64 "$OUT/libopentui.so"
    cp -v "$OUT/libopentui.so" "$REPO_ROOT/$LIB_FILE"
    # build-libopentui-ci.sh always writes $OUT/libopentui.so; move it to the
    # requested destination so a driven run leaves no stray CLI copy behind.
    built_path="$(cd "$OUT" && pwd)/libopentui.so"
    staged_dir="${OUT_LIB%/*}"
    [ "$staged_dir" != "$OUT_LIB" ] || staged_dir="."
    staged_path="$(cd "$staged_dir" && pwd)/${OUT_LIB##*/}"
    if [ "$staged_path" != "$built_path" ]; then
        mv -v "$built_path" "$OUT_LIB"
    fi
    sha="$(sha256sum "$REPO_ROOT/$LIB_FILE" | awk '{print $1}')"
    printf '%s  %s\n' "$sha" "$base" > "$OUT/$base.sha256"
    upsert_manifest "$sha" "$base"
    BUILT_LIB=1
}

ensure_pty() {
    local base rc=0
    base="${RUSTPTY_SO##*/}"
    if [ "$FORCE" != 1 ]; then
        if [ -f "$REPO_ROOT/$RUSTPTY_SO" ] && manifest_ok "$REPO_ROOT/$RUSTPTY_SO"; then
            cp -v "$REPO_ROOT/$RUSTPTY_SO" "$OUT/librust_pty_arm64.so"
            echo "rust_pty ${BUN_PTY_VERSION}: vendored"
            return 0
        fi
        fetch_native "$RUSTPTY_SO" || rc=$?
        case "$rc" in
            0)
                cp -v "$REPO_ROOT/$RUSTPTY_SO" "$OUT/librust_pty_arm64.so"
                echo "rust_pty ${BUN_PTY_VERSION}: fetched from the vendors release"
                return 0
                ;;
            3|5) : ;;
            *)
                echo "vendor manifest mismatch: $base" >&2
                exit "$rc"
                ;;
        esac
    fi
    require_pty_toolchain
    echo "rust_pty ${BUN_PTY_VERSION}: not vendored, building from source"
    bash "$SCRIPT_DIR/build-rust-pty-android-ci.sh"
    bash "$SCRIPT_DIR/check-elf.sh" --no-glibc --no-musl --no-errno-location --arch aarch64 "$OUT/librust_pty_arm64.so"
    cp -v "$OUT/librust_pty_arm64.so" "$REPO_ROOT/$RUSTPTY_SO"
    sha="$(sha256sum "$REPO_ROOT/$RUSTPTY_SO" | awk '{print $1}')"
    printf '%s  %s\n' "$sha" "$base" > "$OUT/$base.sha256"
    upsert_manifest "$sha" "$base"
    BUILT_PTY=1
}

if [ "$WANT_LIB" = 1 ]; then ensure_lib; fi
if [ "$WANT_PTY" = 1 ]; then ensure_pty; fi

if [ "$PUBLISH" = 1 ] && { [ "$BUILT_LIB" = 1 ] || [ "$BUILT_PTY" = 1 ]; }; then
    [ -n "${GH_TOKEN:-}" ] || {
        echo "publish requested but GH_TOKEN is not set" >&2
        exit 1
    }
    git -C "$REPO_ROOT" config user.name "opencode-android-bot"
    git -C "$REPO_ROOT" config user.email "opencode-android-bot@users.noreply.github.com"
    COMMITTED=0
    if [ "$BUILT_LIB" = 1 ]; then
        git -C "$REPO_ROOT" add vendor/manifest.txt
        if git -C "$REPO_ROOT" commit -m "vendor libopentui ${OPENTUI_VERSION} android-aarch64 (CI-built)"; then
            COMMITTED=1
        else
            echo "nothing to commit for libopentui ${OPENTUI_VERSION}"
        fi
    fi
    if [ "$BUILT_PTY" = 1 ]; then
        git -C "$REPO_ROOT" add vendor/manifest.txt
        if git -C "$REPO_ROOT" commit -m "vendor rust_pty ${BUN_PTY_VERSION} android-aarch64 (CI-built)"; then
            COMMITTED=1
        else
            echo "nothing to commit for rust_pty ${BUN_PTY_VERSION}"
        fi
    fi
    # Upload only after the manifest pins are committed: a failed upload
    # leaves the pushed pins untouched, and the next run refetches or rebuilds.
    if [ "$BUILT_LIB" = 1 ]; then
        gh release upload "$VENDORS_RELEASE_TAG" \
            "$REPO_ROOT/$LIB_FILE" "$OUT/${LIB_FILE##*/}.sha256" --clobber
    fi
    if [ "$BUILT_PTY" = 1 ]; then
        gh release upload "$VENDORS_RELEASE_TAG" \
            "$REPO_ROOT/$RUSTPTY_SO" "$OUT/${RUSTPTY_SO##*/}.sha256" --clobber
    fi
    if [ "$COMMITTED" = 1 ]; then
        git -C "$REPO_ROOT" push
    fi
fi

if [ "$WANT_LIB" = 1 ]; then
    if [ "$BUILT_LIB" = 1 ]; then LIB_MODE=built; else LIB_MODE=vendored; fi
else
    LIB_MODE=skipped
fi
if [ "$WANT_PTY" = 1 ]; then
    if [ "$BUILT_PTY" = 1 ]; then PTY_MODE=built; else PTY_MODE=vendored; fi
else
    PTY_MODE=skipped
fi
echo "libopentui=$LIB_MODE"
echo "pty=$PTY_MODE"
