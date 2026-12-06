#!/data/data/com.termux/files/usr/bin/sh
# opencode-rune - OpenCode (Rune) GUI on Termux, as a Wayland or X11 client.
set -eu
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
# Termux's C++ runtime and the X11/Vulkan libraries the binary dlopens live here; the Android
# loader does not search it without a path.
export LD_LIBRARY_PATH="$PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
# More pthread TLS keys than Bionic allows (128); see docs/rune.md.
if [ -f "$PREFIX/libexec/opencode-rune/libtlskeys.so" ]; then
    export LD_PRELOAD="$PREFIX/libexec/opencode-rune/libtlskeys.so${LD_PRELOAD:+:$LD_PRELOAD}"
fi
BIN="$PREFIX/libexec/opencode-rune/opencode-desktop"
[ -x "$BIN" ] || { echo "opencode-rune: missing $BIN" >&2; exit 127; }

# Termux's OpenCode service registers under its own channel and binds 0.0.0.0; the GUI speaks to
# 127.0.0.1 and reads the same file for its Basic-auth password. Set the channel even before the
# file exists, so a GUI launch with no service spawns one and waits on the same registration. The
# GUI resolves the registered service itself; passing --server here would disable that manager and
# leave a stale registration after a reboot unreachable.
export OPENCODE_DESKTOP_SERVER_CHANNEL="${OPENCODE_DESKTOP_SERVER_CHANNEL:-android-termux}"

# Display selection: Wayland when the session socket is reachable, otherwise X11.
wayland_socket="${XDG_RUNTIME_DIR:-$PREFIX/tmp}/${WAYLAND_DISPLAY:-}"
if [ -n "${WAYLAND_DISPLAY:-}" ] && [ -e "$wayland_socket" ]; then
    : # Wayland: no DISPLAY override, no lavapipe pin
else
    [ -n "${WAYLAND_DISPLAY:-}" ] && unset WAYLAND_DISPLAY
    if [ -z "${DISPLAY:-}" ]; then
        for x in "$PREFIX/tmp/.X11-unix/X0" "/tmp/.X11-unix/X0"; do
            if [ -S "$x" ] || [ -e "$x" ]; then
                DISPLAY=:0
                break
            fi
        done
    fi
    if [ -z "${DISPLAY:-}" ]; then
        echo "opencode-rune: no display found (set WAYLAND_DISPLAY or DISPLAY, or start termux-x11)" >&2
        exit 1
    fi
    export DISPLAY
    export WGPU_BACKEND="${WGPU_BACKEND:-vulkan}"
    if [ -z "${VK_ICD_FILENAMES:-}" ] && [ -f "$PREFIX/share/vulkan/icd.d/lvp_icd.aarch64.json" ]; then
        export VK_ICD_FILENAMES="$PREFIX/share/vulkan/icd.d/lvp_icd.aarch64.json"
    fi
    # Xwayland started by a Wayland desktop keeps its cookie in -auth; discover it when absent.
    if [ -z "${XAUTHORITY:-}" ] && command -v pgrep >/dev/null 2>&1; then
        for pid in $(pgrep -f '[X]wayland' 2>/dev/null || true); do
            auth="$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null |
                awk '$0 == "-auth" { getline; print; exit }')"
            if [ -n "$auth" ] && [ -r "$auth" ]; then
                XAUTHORITY="$auth"
                export XAUTHORITY
                break
            fi
        done
    fi
fi

exec "$BIN" "$@"
