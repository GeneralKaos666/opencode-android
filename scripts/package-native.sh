#!/usr/bin/env bash
# Package the opencode-native client: zip + Termux deb + pacman archive +
# SHA256SUMS. (The Termux paths inside are install *targets*, not the build
# host.)
# Runs on Linux x86_64 CI and anywhere with zip/dpkg-deb/xz/xz-utils (incl.
# Termux); `make package-native NATIVE_VERSION=... NATIVE_SERVER_VERSION=...`
# is the local entry point.
# Env: NATIVE_VERSION (e.g. 0.1.0-preview.6.dev.268ed10d90), NATIVE_SERVER_VERSION
#      (e.g. 2.6.4, the opencode dependency floor), VERSION_SUFFIX (e.g. 1),
#      OPENTUI_VERSION (default 0.9.18).
# Inputs: $OUT/native/opencode-native and $OUT/opentui-<version>/libopentui.so
#         (from scripts/build-native.sh), plus $OUT/native/notices/.
# The binary links libopentui.so dynamically, so the wrapper must put the
# library on LD_LIBRARY_PATH; the crate's rpath link arg does not propagate.
set -euo pipefail
# Every created path (deb payload dirs, docs) must be 0755/0644 regardless of
# the caller's umask; a device shell with umask 077 otherwise ships drwx------
# directories and -rw------- doc files inside the package.
umask 022

case "${BASH_SOURCE[0]}" in
    */*) SELF_DIR="${BASH_SOURCE[0]%/*}" ;;
    *) SELF_DIR="." ;;
esac
REPO_ROOT="${REPO_ROOT:-$(cd "$SELF_DIR/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$REPO_ROOT}"
WORK="${WORK:-$WORKSPACE/work}"
OUT="${OUT:-$WORKSPACE/out}"
NATIVE_VERSION="${NATIVE_VERSION:?set NATIVE_VERSION, e.g. 0.1.0-preview.4}"
NATIVE_SERVER_VERSION="${NATIVE_SERVER_VERSION:?set NATIVE_SERVER_VERSION, e.g. 2.5.0}"
OPENTUI_VERSION="${OPENTUI_VERSION:-0.9.18}"
# Debian/pacman revision: rebuilding the same client version with new patches
# bumps this (0.1.0-preview.4-1 -> 0.1.0-preview.4-2) so apt/pacman see a newer
# version instead of "same version, nothing to do".
VERSION_SUFFIX="${VERSION_SUFFIX:-}"
case "$VERSION_SUFFIX" in ''|*[!0-9]*|0)
    echo "VERSION_SUFFIX must be a positive integer" >&2
    exit 1
    ;;
esac

NATIVE_BIN="$OUT/native/opencode-native"
OPENTUI_LIB="$OUT/opentui-$OPENTUI_VERSION/libopentui.so"
NOTICES="$OUT/native/notices"
test -x "$NATIVE_BIN" || { echo "missing native binary: $NATIVE_BIN (run scripts/build-native.sh first)" >&2; exit 1; }
test -f "$OPENTUI_LIB" || { echo "missing OpenTUI library: $OPENTUI_LIB" >&2; exit 1; }

mkdir -p "$OUT"

STAGE="$WORK/native-flat"
rm -rf "$STAGE"
mkdir -p "$STAGE"

echo "==> wrapper"
# The wrapper lives at $PREFIX/bin/opencode-native in the packages and at the
# zip root in the flat archive. Keep both layouts working: the .bin and the
# library sit next to the wrapper in the zip, and under libexec/ once installed.
cat > "$OUT/opencode-native-wrapper" <<'WEOF'
#!/data/data/com.termux/files/usr/bin/sh
# opencode-native - wrapper for the OpenCode Rust TUI on Android/Termux
set -eu
SELF="$(readlink -f "$0" 2>/dev/null || echo "$0")"
DIR="$(CDPATH= cd -- "$(dirname "$SELF")" && pwd)"
export PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
# Resolve the real binary like scripts/package.sh does: installed layout first
# ($PREFIX/bin/opencode-native -> ../libexec), then the flat zip layout, then an
# unusual wrapper location under $PREFIX.
BIN=""
LIB_DIR=""
for candidate in \
    "$DIR/../libexec/opencode-native/opencode-native.bin" \
    "$DIR/opencode-native.bin" \
    "$PREFIX/libexec/opencode-native/opencode-native.bin"
do
    if [ -x "$candidate" ]; then
        BIN="$candidate"
        LIB_DIR="$(CDPATH= cd -- "$(dirname "$candidate")" && pwd)"
        break
    fi
done
if [ -z "$BIN" ]; then
    echo "opencode-native: error: could not find opencode-native.bin" >&2
    exit 127
fi
# Two libraries need to be on LD_LIBRARY_PATH: libopentui.so sits next to the
# resolved binary (the crate's rpath does not propagate), and the Rust server's
# natives (@parcel/watcher-android-arm64, librust_pty's libc++_shared.so,
# dlopened by bun:ffi) need $PREFIX/lib, exactly like scripts/package.sh. Order:
# the binary's directory first, then $PREFIX/lib, then any caller value. The
# private dir must win: an older opencode install left a $PREFIX/lib/libopentui.so
# without the symbols this build needs, and the linker takes the first match.
LD_LIBRARY_PATH="$LIB_DIR:$PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LD_LIBRARY_PATH
# The server ships as opencode.bin inside the `opencode` package. When that
# package is absent, fall back to an `opencode` already on PATH (e.g. an
# upstream install); fail like the package.sh wrapper when neither exists.
if [ -z "${OPENCODE_TS_BIN:-}" ]; then
    if [ -x "$PREFIX/libexec/opencode/opencode.bin" ]; then
        OPENCODE_TS_BIN="$PREFIX/libexec/opencode/opencode.bin"
    elif command -v opencode >/dev/null 2>&1; then
        OPENCODE_TS_BIN="$(command -v opencode)"
    else
        echo "opencode-native: error: could not find opencode.bin" >&2
        exit 127
    fi
fi
export OPENCODE_TS_BIN
# fff (native file finder) segfaults the server on some project content; keep
# it off and use the ripgrep fallback (same UX, less RAM).
export OPENCODE_DISABLE_FFF=1

exec "$BIN" "$@"
WEOF
chmod 755 "$OUT/opencode-native-wrapper"
cp -f "$OUT/opencode-native-wrapper" "$STAGE/opencode-native"
cp -f "$NATIVE_BIN" "$STAGE/opencode-native.bin"
cp -f "$OPENTUI_LIB" "$STAGE/libopentui.so"
chmod 755 "$STAGE/opencode-native" "$STAGE/opencode-native.bin" "$STAGE/libopentui.so"

echo "==> license"
cp -f "$REPO_ROOT/LICENSE" "$STAGE/LICENSE"

echo "==> zip"
ZIP="$OUT/opencode-native-${NATIVE_VERSION}-android-aarch64.zip"
rm -f "$ZIP"
(cd "$STAGE" && zip -9 "$ZIP" opencode-native opencode-native.bin libopentui.so LICENSE >/dev/null)
ls -lh "$ZIP"

echo "==> deb + pacman (Termux layouts)"
PKGROOT="$WORK/native-pkg"
rm -rf "$PKGROOT"
DOC="$PKGROOT/data/data/com.termux/files/usr/share/doc/opencode-native"
mkdir -p "$PKGROOT/data/data/com.termux/files/usr/bin"
mkdir -p "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode-native"
cp -f "$STAGE/opencode-native" "$PKGROOT/data/data/com.termux/files/usr/bin/opencode-native"
cp -f "$STAGE/opencode-native.bin" "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode-native/opencode-native.bin"
cp -f "$STAGE/libopentui.so" "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode-native/libopentui.so"
chmod 755 "$PKGROOT/data/data/com.termux/files/usr/bin/opencode-native" \
    "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode-native/opencode-native.bin" \
    "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode-native/libopentui.so"
# ship the license and the third-party notices with the packages
mkdir -p "$DOC"
cp -f "$STAGE/LICENSE" "$DOC/"
if [ -d "$NOTICES" ]; then
    cp -a "$NOTICES" "$DOC/notices"
fi
# Normalise doc modes even when the notice tree came from a umask-077 build.
find "$DOC" -type d -exec chmod 755 {} +
find "$DOC" -type f -exec chmod 644 {} +

DEB="$OUT/opencode-native_${NATIVE_VERSION}-${VERSION_SUFFIX}_aarch64.deb"
# dpkg compares a `-` suffix as a packaging revision, so 0.1.0-preview.4-1 would
# sort *above* a later stable 0.1.0-1 and `pkg upgrade` would never take it.
# A `~` sorts before the empty string: 0.1.0~preview.4-1 < 0.1.0-1. Only the
# control field changes; the deb file name and the release tag keep `-`.
DEB_VERSION="${NATIVE_VERSION/-/\~}-${VERSION_SUFFIX}"
DEBDIR="$WORK/native-deb"
rm -rf "$DEBDIR"
mkdir -p "$DEBDIR/DEBIAN"
# dpkg requires the control dir 0755-0775; umask 022 above makes this 0755,
# and the explicit chmod keeps the package valid under an inherited umask.
chmod 755 "$DEBDIR/DEBIAN"
# Hard links are denied on-device (Android blocks link() in app data), so fall
# back to a real copy when packaging locally on Termux instead of CI. A failed
# cp -al leaves a partial tree behind; clean it before retrying.
if ! cp -al "$PKGROOT/data" "$DEBDIR/data" 2>/dev/null; then
    rm -rf "$DEBDIR/data"
    cp -a "$PKGROOT/data" "$DEBDIR/data"
fi
INSTALLED_SIZE=$(du -sk "$DEBDIR/data" | cut -f1)
cat > "$DEBDIR/DEBIAN/control" <<DEOF
Package: opencode-native
Version: ${DEB_VERSION}
Architecture: aarch64
Maintainer: GeneralKaos666 <xkiller1177@gmail.com>
Installed-Size: ${INSTALLED_SIZE}
Depends: opencode (>= ${NATIVE_SERVER_VERSION}), bun
Section: utils
Priority: optional
Homepage: https://github.com/GeneralKaos666/opencode-android
Vcs-Git: https://github.com/GeneralKaos666/opencode-android.git
Vcs-Browser: https://github.com/GeneralKaos666/opencode-android
Description: OpenCode Rust TUI client for Android/Termux
 The opencode-native terminal client from upstream packages/cli-rs,
 built for Android/aarch64. It talks to the opencode server and links
 the OpenTUI library shipped under libexec/opencode-native.
DEOF

dpkg-deb -b "$DEBDIR" "$DEB" >/dev/null
ls -lh "$DEB"

PACMAN="$OUT/opencode-native-${NATIVE_VERSION}-${VERSION_SUFFIX}-aarch64.pkg.tar.xz"
rm -f "$PACMAN"
cat > "$PKGROOT/.PKGINFO" <<PEOF
pkgname = opencode-native
pkgver = ${NATIVE_VERSION}-${VERSION_SUFFIX}
pkgdesc = OpenCode Rust TUI client for Android/Termux
url = https://github.com/GeneralKaos666/opencode-android
builddate = $(date +%s)
packager = GeneralKaos666 <xkiller1177@gmail.com>
arch = aarch64
license = MIT
depend = opencode>=${NATIVE_SERVER_VERSION}
depend = bun
PEOF

(cd "$PKGROOT" && tar cf - .PKGINFO data | xz -9 > "$PACMAN")
ls -lh "$PACMAN"

echo "==> checksums"
(cd "$OUT" && sha256sum \
    opencode-native-*.zip \
    opencode-native_*.deb \
    opencode-native-*.pkg.tar.xz > SHA256SUMS)
cat "$OUT/SHA256SUMS"
