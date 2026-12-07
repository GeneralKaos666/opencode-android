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

# Termux compositors publish their sockets in $PREFIX/tmp, while shells commonly carry an
# XDG_RUNTIME_DIR from somewhere else ($HOME/.tmp), so both are searched instead of trusting the
# variable alone.
WAYLAND_DIRS="${RUNE_WAYLAND_DIRS:-${XDG_RUNTIME_DIR:-} $PREFIX/tmp /tmp}"

# The kwin_wayland owning $1, if any.
kwin_for_socket() {
    pgrep -f -- "--socket ${1##*/}( |\$)" 2>/dev/null | head -1
}

# True when $1 is a compositor this process can use. A chameleon session is live while its
# chameleon-init runs, and a compositor of another chameleon session is never usable: sockets are
# shared, but the device layer below each program belongs to its own chameleon-kernel. Outside
# chameleon, finished sessions leave their kwin_wayland_wrapper behind, so only a compositor still
# parented by plasma_session (or startplasma-wayland) counts.
session_usable() {
    _pid="$(kwin_for_socket "$1")"
    [ -n "$_pid" ] || return 1
    _peer="$(tr '\0' '\n' < "/proc/$_pid/environ" 2>/dev/null |
        sed -n 's/^CHAMELEON_INIT=//p')"
    if [ -n "${CHAMELEON_INIT:-}" ] || [ -n "$_peer" ]; then
        [ -n "$_peer" ] || return 1
        [ -z "${CHAMELEON_INIT:-}" ] || [ "$_peer" = "$CHAMELEON_INIT" ] || return 1
        kill -0 "$_peer" 2>/dev/null || return 1
        return 0
    fi
    _hops=0
    while [ -n "$_pid" ] && [ "$_pid" != 0 ] && [ "$_pid" != 1 ] && [ "$_hops" -lt 12 ]; do
        case "$(cat "/proc/$_pid/comm" 2>/dev/null)" in
        plasma_session* | startplasma-wayland*) return 0 ;;
        esac
        _pid="$(awk '{print $4}' "/proc/$_pid/stat" 2>/dev/null || true)"
        _hops=$((_hops + 1))
    done
    return 1
}

# The X display served by the compositor owning $1, if it names one.
kwin_xwayland_display() {
    _pid="$(kwin_for_socket "$1")"
    [ -n "$_pid" ] || return 1
    _xd="$(tr '\0' '\n' < "/proc/$_pid/cmdline" 2>/dev/null |
        awk '$0 == "--xwayland-display" { getline; print; exit }')"
    [ -n "$_xd" ] || return 1
    printf '%s\n' "$_xd"
}

# Exports WAYLAND_DISPLAY and XDG_RUNTIME_DIR so that "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" is a
# Unix socket. An explicit name is checked in every directory first; without one, the live
# session wins, then the newest socket.
select_wayland() {
    _wl="${WAYLAND_DISPLAY:-}"
    if [ -n "$_wl" ]; then
        case "$_wl" in
        /*)
            if [ -S "$_wl" ]; then
                WAYLAND_DISPLAY="$_wl"
                XDG_RUNTIME_DIR="${_wl%/*}"
                export WAYLAND_DISPLAY XDG_RUNTIME_DIR
                return 0
            fi
            ;;
        *)
            for _dir in $WAYLAND_DIRS; do
                [ -n "$_dir" ] || continue
                if [ -S "$_dir/$_wl" ]; then
                    WAYLAND_DISPLAY="$_wl"
                    XDG_RUNTIME_DIR="$_dir"
                    export WAYLAND_DISPLAY XDG_RUNTIME_DIR
                    return 0
                fi
            done
            ;;
        esac
        unset WAYLAND_DISPLAY
    fi
    _best=""
    _best_age=""
    for _dir in $WAYLAND_DIRS; do
        [ -n "$_dir" ] || continue
        for _sock in "$_dir"/wayland-*; do
            [ -S "$_sock" ] || continue
            if session_usable "$_sock"; then
                WAYLAND_DISPLAY="${_sock##*/}"
                XDG_RUNTIME_DIR="${_sock%/*}"
                export WAYLAND_DISPLAY XDG_RUNTIME_DIR
                return 0
            fi
            # A socket whose compositor is identifiable but dead, or belongs to another chameleon
            # session, never shows a window, so it is not a fallback.
            [ -n "$(kwin_for_socket "$_sock")" ] && continue
            _age="$(stat -c %Y "$_sock" 2>/dev/null || echo 0)"
            if [ -z "$_best" ] || [ "$_age" -gt "$_best_age" ]; then
                _best="$_sock"
                _best_age="$_age"
            fi
        done
    done
    [ -n "$_best" ] || return 1
    WAYLAND_DISPLAY="${_best##*/}"
    XDG_RUNTIME_DIR="${_best%/*}"
    export WAYLAND_DISPLAY XDG_RUNTIME_DIR
}

# Display selection: Wayland when a session socket is reachable, otherwise X11.
if select_wayland; then
    # SwiftShader's ICD (chromium) segfaults on this device, and Termux KWin advertises no
    # linux-dmabuf, so the Adreno driver cannot present through Wayland. Lavapipe presents
    # through wl_shm. VK_ICD_FILENAMES or VK_DRIVER_FILES picks another driver instead.
    if [ -z "${VK_ICD_FILENAMES:-}" ] && [ -f "$PREFIX/share/vulkan/icd.d/lvp_icd.aarch64.json" ]; then
        export VK_ICD_FILENAMES="$PREFIX/share/vulkan/icd.d/lvp_icd.aarch64.json"
        # VK_DRIVER_FILES outranks VK_ICD_FILENAMES in the loader; packages that ship a private
        # Mesa (mfac-mesa) export it, and that driver cannot present here.
        unset VK_DRIVER_FILES
    fi
else
    unset WAYLAND_DISPLAY
    # A chameleon session's X server is its own kwin's Xwayland, so without a usable compositor
    # there is nothing to connect to; another session's Xwayland is not this session's screen.
    if [ -n "${CHAMELEON_INIT:-}" ] && [ -z "${DISPLAY:-}" ]; then
        echo "opencode-rune: no compositor in this chameleon session; start it from the desktop, or run: chameleon kwin_wayland opencode-rune" >&2
        exit 1
    fi
    if [ -z "${DISPLAY:-}" ]; then
        # No compositor to ask, so take the X server of the last live session, then any socket.
        for _sock in $WAYLAND_DIRS/wayland-*; do
            [ -S "$_sock" ] || continue
            if session_usable "$_sock"; then
                DISPLAY="$(kwin_xwayland_display "$_sock" || true)"
                [ -n "$DISPLAY" ] && break
            fi
        done
    fi
    if [ -z "${DISPLAY:-}" ]; then
        for x in "$PREFIX/tmp/.X11-unix/X"* "/tmp/.X11-unix/X"*; do
            [ -e "$x" ] || continue
            DISPLAY=":${x##*X}"
            break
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
        # VK_DRIVER_FILES outranks VK_ICD_FILENAMES in the loader; packages that ship a private
        # Mesa (mfac-mesa) export it, and that driver cannot present here.
        unset VK_DRIVER_FILES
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
