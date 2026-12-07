#!/usr/bin/env bats
# Env matrix for the shipped opencode-rune wrapper: display selection, lavapipe
# pinning and XAUTHORITY handling. The wrapper is run with the host's sh.

load helpers

setup() {
    SANDBOX="$BATS_TEST_TMPDIR/prefix"
    mkdir -p "$SANDBOX/libexec/opencode-rune" \
        "$SANDBOX/share/vulkan/icd.d" "$SANDBOX/tmp/.X11-unix"
    printf '{}\n' >"$SANDBOX/share/vulkan/icd.d/lvp_icd.aarch64.json"
    cat >"$SANDBOX/libexec/opencode-rune/opencode-desktop" <<'EOF'
#!/bin/sh
printf 'DISPLAY=%s\n' "${DISPLAY-}"
printf 'VK_ICD_FILENAMES=%s\n' "${VK_ICD_FILENAMES-}"
printf 'XAUTHORITY=%s\n' "${XAUTHORITY-}"
printf 'WAYLAND_DISPLAY=%s\n' "${WAYLAND_DISPLAY-}"
printf 'XDG_RUNTIME_DIR=%s\n' "${XDG_RUNTIME_DIR-}"
printf 'LD_PRELOAD=%s\n' "${LD_PRELOAD-}"
EOF
    chmod 755 "$SANDBOX/libexec/opencode-rune/opencode-desktop"
    # Real Unix sockets: the wrapper only accepts -S, so a touch'd file must not count.
    mk_socket() {
        python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$1"
    }
    # A fake live compositor: comm kwin_wayland, parent comm plasma_session, optional
    # CHAMELEON_INIT for the cross-session check. Usage: start_fake_session SOCKET [INIT]
    cat >"$BATS_TEST_TMPDIR/fake_session.py" <<'PY'
import ctypes, os, subprocess, sys
env = dict(os.environ)
env.pop("CHAMELEON_INIT", None)
if len(sys.argv) > 2 and sys.argv[2]:
    env["CHAMELEON_INIT"] = sys.argv[2]
ctypes.CDLL(None).prctl(15, b"plasma_session", 0, 0, 0)  # PR_SET_NAME
child = subprocess.Popen(
    [sys.executable, "-c",
     "import ctypes,time;"
     "ctypes.CDLL(None).prctl(15,b'kwin_wayland',0,0,0);"
     "time.sleep(60)",
     "--socket", sys.argv[1], "--xwayland-display", ":7"],
    env=env)
with open(sys.argv[3], "w") as f:
    f.write(str(child.pid))
child.wait()
PY
    start_fake_session() {
        python3 "$BATS_TEST_TMPDIR/fake_session.py" "$1" "${2-}" "$BATS_TEST_TMPDIR/kwin.pid" &
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            [ -s "$BATS_TEST_TMPDIR/kwin.pid" ] && break
            sleep 0.3
        done
    }
    stop_fake_session() {
        kill "$(cat "$BATS_TEST_TMPDIR/kwin.pid" 2>/dev/null)" 2>/dev/null || true
        rm -f "$BATS_TEST_TMPDIR/kwin.pid"
    }
    WRAPPER="$REPO_ROOT/scripts/rune-wrapper.sh"
}

@test "Wayland session pins lavapipe and leaves DISPLAY alone" {
    mk_socket "$SANDBOX/tmp/wayland-1"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u VK_DRIVER_FILES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY=wayland-1 XDG_RUNTIME_DIR="$SANDBOX/tmp" \
        RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY="
    assert_not_contains "$output" "DISPLAY=:0"
    assert_contains "$output" "VK_ICD_FILENAMES=$SANDBOX/share/vulkan/icd.d/lvp_icd.aarch64.json"
}

@test "an explicit VK_ICD_FILENAMES is kept on Wayland" {
    mk_socket "$SANDBOX/tmp/wayland-1"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY=wayland-1 XDG_RUNTIME_DIR="$SANDBOX/tmp" \
        RUNE_WAYLAND_DIRS="$SANDBOX/tmp" VK_ICD_FILENAMES=/tmp/freedreno.json sh "$WRAPPER"
    assert_success
    assert_contains "$output" "VK_ICD_FILENAMES="
    assert_not_contains "$output" "VK_ICD_FILENAMES=$SANDBOX/share/vulkan"
}

@test "finds the compositor socket outside XDG_RUNTIME_DIR" {
    # Termux KWin publishes in $PREFIX/tmp while the shell points XDG_RUNTIME_DIR at $HOME/.tmp.
    mkdir -p "$SANDBOX/home/.tmp"
    mk_socket "$SANDBOX/tmp/wayland-1"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY=wayland-1 XDG_RUNTIME_DIR="$SANDBOX/home/.tmp" \
        RUNE_WAYLAND_DIRS="$SANDBOX/home/.tmp $SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "WAYLAND_DISPLAY=wayland-1"
    assert_contains "$output" "XDG_RUNTIME_DIR=$SANDBOX/tmp"
    assert_not_contains "$output" "DISPLAY=:0"
}

@test "derives the session from an absolute WAYLAND_DISPLAY" {
    mkdir -p "$SANDBOX/run"
    mk_socket "$SANDBOX/run/wayland-7"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY="$SANDBOX/run/wayland-7" XDG_RUNTIME_DIR="$SANDBOX/tmp" \
        RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "WAYLAND_DISPLAY=$SANDBOX/run/wayland-7"
    assert_contains "$output" "XDG_RUNTIME_DIR=$SANDBOX/run"
}

@test "uses the newest compositor socket when WAYLAND_DISPLAY is unset" {
    # High numbers keep the names clear of sessions running on the test host.
    mk_socket "$SANDBOX/tmp/wayland-91"
    touch -d '2020-01-01 00:00:00' "$SANDBOX/tmp/wayland-91"
    mk_socket "$SANDBOX/tmp/wayland-92"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "WAYLAND_DISPLAY=wayland-92"
}

@test "prefers a live session over a newer stale socket" {
    # A finished Plasma session leaves its kwin_wayland behind; only a compositor still under
    # plasma_session is the one the user is looking at.
    mk_socket "$SANDBOX/tmp/wayland-93"
    mk_socket "$SANDBOX/tmp/wayland-94"
    touch -d '2020-01-01 00:00:00' "$SANDBOX/tmp/wayland-93"
    start_fake_session wayland-93
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY -u CHAMELEON_INIT \
        PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    stop_fake_session
    assert_success
    assert_contains "$output" "WAYLAND_DISPLAY=wayland-93"
}

@test "ignores another chameleon session's compositor" {
    # Sockets are shared, but the device layer below a program belongs to its own kernel; attaching
    # to the other session's compositor aborts before a window can appear.
    mk_socket "$SANDBOX/tmp/wayland-95"
    start_fake_session wayland-95 999999
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        CHAMELEON_INIT="$$" PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" \
        sh "$WRAPPER"
    stop_fake_session
    assert_failure
    assert_contains "$output" "no compositor in this chameleon session"
    assert_contains "$output" "chameleon kwin_wayland opencode-rune"
}

@test "ignores a compositor whose chameleon session has ended" {
    # A killed session leaves kwin_wayland running on its socket, but its chameleon-init is gone.
    mk_socket "$SANDBOX/tmp/wayland-97"
    start_fake_session wayland-97 999999
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY -u CHAMELEON_INIT \
        PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    stop_fake_session
    assert_failure
    assert_contains "$output" "no display found"
}

@test "uses a compositor of its own chameleon session" {
    mk_socket "$SANDBOX/tmp/wayland-96"
    start_fake_session wayland-96 "$$"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        CHAMELEON_INIT="$$" PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" \
        sh "$WRAPPER"
    stop_fake_session
    assert_success
    assert_contains "$output" "WAYLAND_DISPLAY=wayland-96"
}

@test "X11 session defaults to :0 and pins lavapipe" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u VK_DRIVER_FILES -u XAUTHORITY \
        PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:0"
    assert_contains "$output" "VK_ICD_FILENAMES=$SANDBOX/share/vulkan/icd.d/lvp_icd.aarch64.json"
}

@test "explicit DISPLAY is respected" {
    run env -u WAYLAND_DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        DISPLAY=:3 PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:3"
}

@test "stale WAYLAND_DISPLAY falls back to X11" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY=wayland-9 XDG_RUNTIME_DIR="$SANDBOX/tmp" \
        RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:0"
}

@test "discovers an X server on a display other than :0" {
    touch "$SANDBOX/tmp/.X11-unix/X1"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:1"
}

@test "neither display reachable fails with a clear message" {
    set -- /tmp/.X11-unix/X*
    [ ! -e "$1" ] || skip "host has a real /tmp X server; the wrapper finds it"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u XAUTHORITY \
        PREFIX="$SANDBOX" RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_failure
    assert_contains "$output" "no display found"
    assert_contains "$output" "WAYLAND_DISPLAY"
    assert_contains "$output" "DISPLAY"
}

@test "keeps a pre-set XAUTHORITY" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u DISPLAY XAUTHORITY=/tmp/cookie PREFIX="$SANDBOX" \
        RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "XAUTHORITY=/tmp/cookie"
}

@test "sets LD_PRELOAD only when the TLS shim exists" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u XAUTHORITY -u VK_DRIVER_FILES PREFIX="$SANDBOX" \
        RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "LD_PRELOAD="
    assert_not_contains "$output" "LD_PRELOAD=$SANDBOX/libexec"

    # A real ELF shared object so the dynamic loader accepts the preload.
    local lib=""
    for candidate in /system/lib64/libdl.so /system/lib64/libm.so \
        /lib/x86_64-linux-gnu/libdl.so.2 /lib/x86_64-linux-gnu/libm.so.6 \
        /usr/lib/libdl.so /usr/lib/libm.so; do
        [ -f "$candidate" ] && { lib="$candidate"; break; }
    done
    [ -n "$lib" ] || skip "no shared library available for the preload test"
    cp "$lib" "$SANDBOX/libexec/opencode-rune/libtlskeys.so"
    run env -u WAYLAND_DISPLAY -u XAUTHORITY -u VK_DRIVER_FILES PREFIX="$SANDBOX" \
        RUNE_WAYLAND_DIRS="$SANDBOX/tmp" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "LD_PRELOAD=$SANDBOX/libexec/opencode-rune/libtlskeys.so"
}

@test "wrapper must be POSIX-sh clean" {
    run sh -n "$REPO_ROOT/scripts/rune-wrapper.sh"
    assert_success
}
