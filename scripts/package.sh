#!/usr/bin/env bash
# Package the android build: zip + Termux deb + pacman archive + SHA256SUMS.
# (The Termux paths inside are install *targets*, not the build host.)
# Runs on Linux x86_64 CI and anywhere with zip/dpkg-deb/xz (incl. Termux);
# `make package UPSTREAM_TAG=...` is the local entry point.
# Env: REPO_ROOT, UPSTREAM_TAG (e.g. v2.0.24), VERSION_SUFFIX (e.g. 2).
# Inputs: $WORKSPACE/dist/cli/cli-linux-arm64-android/bin/opencode (from build).
# The renderer is embedded in the binary (bionic lib swapped into the npm musl
# slot pre-build), so packages carry no sidecar .so.
set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$REPO_ROOT}"
WORK="${WORK:-$REPO_ROOT/work}"
OUT="${OUT:-$REPO_ROOT/out}"
UPSTREAM_TAG="${UPSTREAM_TAG:?set UPSTREAM_TAG, e.g. v2.0.24}"
VER="${UPSTREAM_TAG#v}"
# Debian/pacman revision: rebuilding the same upstream tag with new patches
# bumps this (2.0.24-1 -> 2.0.24-2) so apt/pacman see a newer version.
# CI passes the build-daily `version_suffix` input here; without it the
# rebuilt .deb would carry the same version and `pkg upgrade` would (rightly)
# offer nothing.
VERSION_SUFFIX="${VERSION_SUFFIX:-1}"
case "$VERSION_SUFFIX" in ''|*[!0-9]*|0) echo "VERSION_SUFFIX must be a positive integer" >&2; exit 1 ;; esac
# The transition package must sort above the old real opencode2 package even
# when both are built from the same upstream tag and revision.
TRANS_SUFFIX=$((VERSION_SUFFIX + 1))

CLI_BIN="$WORKSPACE/dist/cli/cli-linux-arm64-android/bin/opencode"
test -x "$CLI_BIN" || { echo "missing CLI binary: $CLI_BIN" >&2; exit 1; }
mkdir -p "$OUT"

STAGE="$WORK/flat"
mkdir -p "$OUT" "$STAGE"

echo "==> wrapper"
cat > "$STAGE/opencode" <<'WEOF'
#!/data/data/com.termux/files/usr/bin/sh
# opencode - wrapper for OpenCode 2 CLI on Android/Termux
set -eu
SELF="$(readlink -f "$0" 2>/dev/null || echo "$0")"
DIR="$(CDPATH= cd -- "$(dirname "$SELF")" && pwd)"
export PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
# watcher.node (parcel android-arm64) needs Termux libc++_shared.so; the
# official Bun android base has no RUNPATH to $PREFIX/lib.
export LD_LIBRARY_PATH="${PREFIX}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
# Stale var from pre-watcher builds (v2 ignored it anyway); never force-disable.
unset OPENCODE_EXPERIMENTAL_DISABLE_FILEWATCHER || true
# fff (native file finder) segfaults the server on some project content;
# keep it off and use the ripgrep fallback (same UX, less RAM).
export OPENCODE_DISABLE_FFF=1
for candidate in \
    "$DIR/../libexec/opencode/opencode.bin" \
    "$PREFIX/libexec/opencode/opencode.bin" \
    "$DIR/opencode.bin"
do
    if [ -x "$candidate" ]; then
        exec "$candidate" "$@"
    fi
done
echo "opencode: error: could not find opencode.bin" >&2
exit 127
WEOF
chmod 755 "$STAGE/opencode"
cp -f "$CLI_BIN" "$STAGE/opencode.bin"
chmod 755 "$STAGE/opencode.bin"
# NOTE: packages carry no sidecar libs. The renderer is embedded in the
# binary (bionic lib swapped into the npm musl slot pre-build).

echo "==> license"
cp -f "$REPO_ROOT/LICENSE" "$STAGE/"

echo "==> zip"
ZIP="$OUT/opencode-${VER}-android-aarch64.zip"
(cd "$STAGE" && zip -9 "$ZIP" opencode opencode.bin LICENSE >/dev/null)
ls -lh "$ZIP"

echo "==> deb + pacman (Termux layouts)"
PKGROOT="$WORK/pkg"
rm -rf "$PKGROOT"
mkdir -p "$PKGROOT/data/data/com.termux/files/usr/bin"
mkdir -p "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode"
cp "$STAGE/opencode" "$PKGROOT/data/data/com.termux/files/usr/bin/opencode"
cp "$STAGE/opencode.bin" "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode/opencode.bin"
chmod 755 "$PKGROOT/data/data/com.termux/files/usr/bin/opencode" "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode/opencode.bin"
# ship the license with the packages
mkdir -p "$PKGROOT/data/data/com.termux/files/usr/share/doc/opencode"
cp -f "$STAGE/LICENSE" "$PKGROOT/data/data/com.termux/files/usr/share/doc/opencode/"

# The Debian revision comes from $VERSION_SUFFIX: packaging-only fixes bump
# it (2.0.24-1 -> 2.0.24-2) so dpkg/apt see a newer version instead of
# "same version, nothing to do".
DEB="$OUT/opencode_${VER}-${VERSION_SUFFIX}_aarch64.deb"
DEBDIR="$WORK/deb"
rm -rf "$DEBDIR"
mkdir -p "$DEBDIR/DEBIAN"
# dpkg requires the control dir 0755-0775; with a umask-077 shell (typical
# on-device) mkdir would make it 0700 and dpkg-deb would reject the package.
chmod 755 "$DEBDIR/DEBIAN"
# hardlink, not copy: the 166M binary already exists twice at this point.
# Hard links are denied on-device (Android blocks link() in app data), so
# fall back to a real copy when packaging locally on Termux instead of CI.
# A failed cp -al leaves a partial tree behind, which the fallback would then
# nest as data/data — clean it before retrying.
if ! cp -al "$PKGROOT/data" "$DEBDIR/data" 2>/dev/null; then
    rm -rf "$DEBDIR/data"
    cp -a "$PKGROOT/data" "$DEBDIR/data"
fi
INSTALLED_SIZE=$(du -sk "$DEBDIR/data" | cut -f1)
cat > "$DEBDIR/DEBIAN/control" <<DEOF
Package: opencode
Version: ${VER}-${VERSION_SUFFIX}
Architecture: aarch64
Maintainer: GeneralKaos666 <xkiller1177@gmail.com>
Installed-Size: ${INSTALLED_SIZE}
Depends: ripgrep, libc++
Conflicts: opencode1
Breaks: opencode2 (<< ${VER}-${TRANS_SUFFIX})
Replaces: opencode2 (<< ${VER}-${TRANS_SUFFIX}), opencode1
Section: utils
Priority: optional
Homepage: https://github.com/GeneralKaos666/opencode-android
Vcs-Git: https://github.com/GeneralKaos666/opencode-android.git
Vcs-Browser: https://github.com/GeneralKaos666/opencode-android
Description: OpenCode AI coding assistant for Android/Termux
 Pure Android/aarch64 build of upstream OpenCode, maintained by
 GeneralKaos666. Installs the opencode command and its runtime under
 libexec/opencode.
DEOF

# ── maintainer scripts ──────────────────────────────────────────────────
# Stop stale background daemons around install/upgrade/removal: a leftover
# `serve` process from the previous binary makes the new TUI time out waiting
# for the old service (the failure mode opencode-termux fixed with its
# `stale-serve-kill` hook). Best effort — every call is guarded.

cat > "$DEBDIR/DEBIAN/postinst" <<'SEOF'
#!/data/data/com.termux/files/usr/bin/sh
# Stop stale daemons from the previous version, clean the old layout, then
# sanity-check the CLI.
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

stop_stale_service() {
    if [ -x "$PREFIX/bin/opencode" ]; then
        "$PREFIX/bin/opencode" service stop >/dev/null 2>&1 || true
    fi
    if [ -x "$PREFIX/bin/opencode2" ]; then
        "$PREFIX/bin/opencode2" service stop >/dev/null 2>&1 || true
    fi
    if command -v pkill >/dev/null 2>&1; then
        pkill -f "libexec/opencode" >/dev/null 2>&1 || true
    fi
    return 0
}

cleanup_old_layout() {
    old="$PREFIX/bin/opencode2"
    if [ -f "$old" ] &&
        grep -q "wrapper for OpenCode 2 CLI" "$old" 2>/dev/null; then
        rm -f "$old" || true
    fi
    if [ -e "$PREFIX/libexec/opencode2/opencode2.bin" ]; then
        rm -rf "$PREFIX/libexec/opencode2" || true
    fi
}

case "$1" in
    configure)
        stop_stale_service
        cleanup_old_layout
        if ! "$PREFIX/bin/opencode" --version >/dev/null 2>&1; then
            echo "opencode: warning: 'opencode --version' failed after install" >&2
        fi
        ;;
esac
exit 0
SEOF

cat > "$DEBDIR/DEBIAN/prerm" <<'SEOF'
#!/data/data/com.termux/files/usr/bin/sh
# Stop the running daemon before the binary disappears (remove/upgrade).
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

case "$1" in
    remove|upgrade|deconfigure)
        if [ -x "$PREFIX/bin/opencode" ]; then
            "$PREFIX/bin/opencode" service stop >/dev/null 2>&1 || true
        fi
        if [ -x "$PREFIX/bin/opencode2" ]; then
            "$PREFIX/bin/opencode2" service stop >/dev/null 2>&1 || true
        fi
        if command -v pkill >/dev/null 2>&1; then
            pkill -f "libexec/opencode" >/dev/null 2>&1 || true
        fi
        ;;
esac
exit 0
SEOF

cat > "$DEBDIR/DEBIAN/postrm" <<'SEOF'
#!/data/data/com.termux/files/usr/bin/sh
# On purge, remove what dpkg does not track (leftovers from older installs).
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

case "$1" in
    purge)
        rm -rf "$PREFIX/libexec/opencode" 2>/dev/null || true
        old="$PREFIX/bin/opencode2"
        if [ -f "$old" ] &&
            grep -q "wrapper for OpenCode 2 CLI" "$old" 2>/dev/null; then
            rm -f "$old" || true
        fi
        if [ -e "$PREFIX/libexec/opencode2/opencode2.bin" ]; then
            rm -rf "$PREFIX/libexec/opencode2" || true
        fi
        ;;
esac
exit 0
SEOF

chmod 755 "$DEBDIR/DEBIAN/postinst" "$DEBDIR/DEBIAN/prerm" "$DEBDIR/DEBIAN/postrm"

dpkg-deb -b "$DEBDIR" "$DEB" >/dev/null
ls -lh "$DEB"

# Transition alias: keeps the old package name so `pkg upgrade` migrates users
# to `opencode` through a normal dependency. It installs no files.
TRANSDEB="$OUT/opencode2_${VER}-${TRANS_SUFFIX}_aarch64.deb"
TRANSDIR="$WORK/transition"
rm -rf "$TRANSDIR"
mkdir -p "$TRANSDIR/DEBIAN"
chmod 755 "$TRANSDIR/DEBIAN"
cat > "$TRANSDIR/DEBIAN/control" <<TEOF
Package: opencode2
Version: ${VER}-${TRANS_SUFFIX}
Architecture: aarch64
Maintainer: GeneralKaos666 <xkiller1177@gmail.com>
Installed-Size: 0
Depends: opencode (= ${VER}-${VERSION_SUFFIX})
Section: utils
Priority: optional
Homepage: https://github.com/GeneralKaos666/opencode-android
Vcs-Git: https://github.com/GeneralKaos666/opencode-android.git
Vcs-Browser: https://github.com/GeneralKaos666/opencode-android
Description: Transitional package for opencode
 Compatibility package that depends on opencode. It installs no command.
TEOF
dpkg-deb -b "$TRANSDIR" "$TRANSDEB" >/dev/null
ls -lh "$TRANSDEB"

PACMAN="$OUT/opencode-${VER}-${VERSION_SUFFIX}-aarch64.pkg.tar.xz"
cat > "$PKGROOT/.PKGINFO" <<PEOF
pkgname = opencode
pkgver = ${VER}-${VERSION_SUFFIX}
pkgdesc = OpenCode AI coding assistant for Android/Termux (maintained build)
url = https://github.com/GeneralKaos666/opencode-android
builddate = $(date +%s)
packager = GeneralKaos666 <xkiller1177@gmail.com>
arch = aarch64
license = MIT
install = opencode.install
conflict = opencode1
conflict = opencode2
replaces = opencode1
replaces = opencode2
depend = ripgrep
depend = libc++
PEOF

# pacman equivalent of the deb maintainer scripts: stop stale daemons around
# install/upgrade/removal, clean untracked leftovers on removal.
cat > "$PKGROOT/opencode.install" <<'SEOF'
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

stop_stale_service() {
    if [ -x "$PREFIX/bin/opencode" ]; then
        "$PREFIX/bin/opencode" service stop >/dev/null 2>&1 || true
    fi
    if [ -x "$PREFIX/bin/opencode2" ]; then
        "$PREFIX/bin/opencode2" service stop >/dev/null 2>&1 || true
    fi
    if command -v pkill >/dev/null 2>&1; then
        pkill -f "libexec/opencode" >/dev/null 2>&1 || true
    fi
    return 0
}

cleanup_old_layout() {
    old="$PREFIX/bin/opencode2"
    if [ -f "$old" ] &&
        grep -q "wrapper for OpenCode 2 CLI" "$old" 2>/dev/null; then
        rm -f "$old" || true
    fi
    if [ -e "$PREFIX/libexec/opencode2/opencode2.bin" ]; then
        rm -rf "$PREFIX/libexec/opencode2" || true
    fi
}

post_install() {
    stop_stale_service
    cleanup_old_layout
    if ! "$PREFIX/bin/opencode" --version >/dev/null 2>&1; then
        echo "opencode: warning: 'opencode --version' failed after install" >&2
    fi
}

pre_upgrade() {
    stop_stale_service
}

post_upgrade() {
    stop_stale_service
    cleanup_old_layout
}

pre_remove() {
    stop_stale_service
}

post_remove() {
    rm -rf "$PREFIX/libexec/opencode" 2>/dev/null || true
    cleanup_old_layout
    return 0
}
SEOF

(cd "$PKGROOT" && tar cf - .PKGINFO opencode.install data | xz -9 > "$PACMAN")
ls -lh "$PACMAN"

echo "==> checksums"
(cd "$OUT" && sha256sum \
    opencode-*.zip \
    opencode_*.deb \
    opencode2_*.deb \
    opencode-*.pkg.tar.xz > SHA256SUMS)
cat "$OUT/SHA256SUMS"
