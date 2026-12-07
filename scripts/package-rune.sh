#!/usr/bin/env bash
# Package the opencode-rune GUI as a Termux deb (+ zip) for aarch64.
# Runs anywhere with dpkg-deb (Linux CI or Termux). Input: out/rune/opencode-desktop.
# Env: REPO_ROOT, WORKSPACE, WORK, OUT, RUNE_APP_VERSION, RUNE_VERSION_SUFFIX.
set -euo pipefail
umask 022

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$REPO_ROOT}"
WORK="${WORK:-$WORKSPACE/work}"
OUT="${OUT:-$WORKSPACE/out}"

# `make rune` records the resolved tag and version here; use the same ones.
if [ -f "$WORK/rune-source.env" ]; then
    # shellcheck source=/dev/null
    source "$WORK/rune-source.env"
fi

# shellcheck source=../rune.env
source "$REPO_ROOT/rune.env"
VER="${RUNE_APP_VERSION:?set RUNE_APP_VERSION or run make rune first}"
SUFFIX="${RUNE_VERSION_SUFFIX:-2}"
case "$SUFFIX" in ''|*[!0-9]*|0) echo "RUNE_VERSION_SUFFIX must be a positive integer" >&2; exit 1 ;; esac

BIN="$OUT/rune/opencode-desktop"
test -x "$BIN" || { echo "missing GUI binary: $BIN" >&2; exit 1; }

PKG=opencode-rune
PKG_VERSION="${VER}-${SUFFIX}"
# The epoch upgrades the older, un-epoch'd 0.1.0 packages. The filename has no
# colon; only the control field and the APT index carry it.
DEB_VERSION="${RUNE_EPOCH:-1}:${PKG_VERSION}"
PREFIX_DIR="$WORK/rune-flat/data/data/com.termux/files/usr"
STAGE="$WORK/rune-flat"
rm -rf "$STAGE"
mkdir -p "$PREFIX_DIR/bin" "$PREFIX_DIR/libexec/$PKG" \
    "$PREFIX_DIR/share/applications" "$PREFIX_DIR/share/doc/$PKG" \
    "$STAGE/DEBIAN"
chmod 755 "$STAGE" "$STAGE/DEBIAN"

echo "==> payload"
cp -f "$BIN" "$PREFIX_DIR/libexec/$PKG/opencode-desktop"
chmod 755 "$PREFIX_DIR/libexec/$PKG/opencode-desktop"

# Upstream ships the Linux icon set; the desktop entry resolves `Icon=opencode-rune` through the
# hicolor theme, which is what Plasma, XFCE and GNOME read.
ICON_SRC="${ICON_SRC:-$WORK/opencode-rune/apps/desktop/assets/icon/linux}"
if [ -d "$ICON_SRC" ]; then
    for png in "$ICON_SRC"/*.png; do
        [ -f "$png" ] || continue
        SIZE="$(basename "$png" .png)"
        case "$SIZE" in ''|*[!0-9]*) continue ;; esac
        mkdir -p "$PREFIX_DIR/share/icons/hicolor/${SIZE}x${SIZE}/apps"
        cp -f "$png" "$PREFIX_DIR/share/icons/hicolor/${SIZE}x${SIZE}/apps/$PKG.png"
        chmod 644 "$PREFIX_DIR/share/icons/hicolor/${SIZE}x${SIZE}/apps/$PKG.png"
    done
else
    echo "warning: no icon set at $ICON_SRC; launchers will show a generic icon" >&2
fi

# Bionic allows 128 pthread TLS keys; the app registers 131 thread_locals. The preload turns keys
# into virtual slots backed by one real key (scripts/tlskeys.c).
SHIM_CC=""
if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
    NDK_BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
    SHIM_CC="$(find "$NDK_BIN" -maxdepth 1 -name 'aarch64-linux-android*-clang' -type f 2>/dev/null | sort -V | tail -n 1 || true)"
fi
[ -n "$SHIM_CC" ] || SHIM_CC="${CC:-cc}"
"$SHIM_CC" -shared -fPIC -O2 -Wl,-soname,libtlskeys.so \
    -o "$PREFIX_DIR/libexec/$PKG/libtlskeys.so" "$REPO_ROOT/scripts/tlskeys.c" -ldl
chmod 755 "$PREFIX_DIR/libexec/$PKG/libtlskeys.so"

install -m 755 "$REPO_ROOT/scripts/rune-wrapper.sh" "$PREFIX_DIR/bin/$PKG"

cat > "$PREFIX_DIR/share/applications/$PKG.desktop" <<DEOF
[Desktop Entry]
Type=Application
Name=OpenCode (Rune)
Comment=OpenCode desktop client
Exec=opencode-rune
Icon=opencode-rune
Terminal=false
Categories=Development;
DEOF

cp -f "$REPO_ROOT/LICENSE" "$PREFIX_DIR/share/doc/$PKG/copyright"
cat > "$PREFIX_DIR/share/doc/$PKG/README" <<'REOF'
opencode-rune is the OpenCode (Rune) desktop GUI built for Termux (aarch64, bionic).

It is an add-on, not a standalone app: it ships no server. The package depends on `opencode`, so
apt installs the TUI with the GUI. If no service is running, the GUI starts
`opencode serve --service` itself. The wrapper connects to that service through the registration in
$XDG_STATE_HOME/opencode/service-android-termux.json.

It runs inside a Wayland session (for example Plasma on Termux) or as an X11 client of
termux-x11. The wrapper selects the session at launch: Wayland when the compositor socket
is reachable, otherwise X11 on display :0.

Runtime: on Wayland the Vulkan loader picks the device driver (Adreno) and falls back to
lavapipe; on X11 the wrapper pins lavapipe (mesa-vulkan-icd-swrast). Browser panes report
unsupported on Android (no CEF build); the terminal pane needs a local OpenCode server.
REOF

cat > "$STAGE/DEBIAN/control" <<CEOF
Package: $PKG
Version: $DEB_VERSION
Architecture: aarch64
Maintainer: GeneralKaos666 <xkiller1177@gmail.com>
Section: x11
Priority: optional
Homepage: https://github.com/GeneralKaos666/opencode-android
Vcs-Git: https://github.com/GeneralKaos666/opencode-android.git
Vcs-Browser: https://github.com/GeneralKaos666/opencode-android
Depends: opencode, libc++, libx11, libxcb, libwayland, libxkbcommon, libxcursor, libxrandr, libxi, libxinerama, vulkan-loader, mesa-vulkan-icd-swrast | mesa-vulkan-icd-freedreno, fontconfig
Description: OpenCode (Rune) desktop GUI for Termux
 Native aarch64/bionic build of the OpenCode (Rune) desktop client. It runs in a
 Wayland session (Plasma) or as an X11 client of termux-x11, without proot or
 glibc. Depends on opencode; start its service with opencode serve --service
 before launching the GUI.
CEOF

cat > "$STAGE/DEBIAN/postinst" <<'PEOF'
#!/data/data/com.termux/files/usr/bin/sh
# Refresh the application and icon caches so the launcher entry and its icon appear without a
# re-login. Both tools are optional; a missing one is not an install failure.
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$PREFIX/share/applications" >/dev/null 2>&1 || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -f -t "$PREFIX/share/icons/hicolor" >/dev/null 2>&1 || true
fi
exit 0
PEOF
chmod 755 "$STAGE/DEBIAN/postinst"

echo "==> deb"
mkdir -p "$OUT"
DEB="$OUT/${PKG}_${PKG_VERSION}_aarch64.deb"
dpkg-deb --root-owner-group -Zxz --build "$STAGE" "$DEB" >/dev/null

echo "==> zip"
ZIP_STAGE="$WORK/rune-zip"
rm -rf "$ZIP_STAGE"
mkdir -p "$ZIP_STAGE"
cp -f "$BIN" "$ZIP_STAGE/opencode-desktop"
cp -f "$PREFIX_DIR/bin/$PKG" "$ZIP_STAGE/$PKG"
chmod 755 "$ZIP_STAGE/$PKG" "$ZIP_STAGE/opencode-desktop"
ZIP="$OUT/${PKG}-${PKG_VERSION}-aarch64.zip"
(cd "$ZIP_STAGE" && zip -q -r "$ZIP" .)

(cd "$OUT" && sha256sum "$(basename "$DEB")" "$(basename "$ZIP")" > "${PKG}-${PKG_VERSION}-SHA256SUMS")
echo "packaged: $DEB"
