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
printf 'LD_PRELOAD=%s\n' "${LD_PRELOAD-}"
EOF
    chmod 755 "$SANDBOX/libexec/opencode-rune/opencode-desktop"
    WRAPPER="$REPO_ROOT/scripts/rune-wrapper.sh"
}

@test "Wayland session leaves DISPLAY and lavapipe alone" {
    touch "$SANDBOX/tmp/wayland-1"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY=wayland-1 XDG_RUNTIME_DIR="$SANDBOX/tmp" \
        sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY="
    assert_not_contains "$output" "DISPLAY=:0"
    assert_contains "$output" "VK_ICD_FILENAMES="
    assert_not_contains "$output" "VK_ICD_FILENAMES=$SANDBOX/share/vulkan"
}

@test "X11 session defaults to :0 and pins lavapipe" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:0"
    assert_contains "$output" "VK_ICD_FILENAMES=$SANDBOX/share/vulkan/icd.d/lvp_icd.aarch64.json"
}

@test "explicit DISPLAY is respected" {
    run env -u WAYLAND_DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        DISPLAY=:3 PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:3"
}

@test "stale WAYLAND_DISPLAY falls back to X11" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY=wayland-9 XDG_RUNTIME_DIR="$SANDBOX/tmp" \
        sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:0"
}

@test "discovers an X server on a display other than :0" {
    touch "$SANDBOX/tmp/.X11-unix/X1"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:1"
}

@test "neither display reachable fails with a clear message" {
    set -- /tmp/.X11-unix/X*
    [ ! -e "$1" ] || skip "host has a real /tmp X server; the wrapper finds it"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u XAUTHORITY \
        PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_failure
    assert_contains "$output" "no display found"
    assert_contains "$output" "WAYLAND_DISPLAY"
    assert_contains "$output" "DISPLAY"
}

@test "keeps a pre-set XAUTHORITY" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u DISPLAY XAUTHORITY=/tmp/cookie PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "XAUTHORITY=/tmp/cookie"
}

@test "sets LD_PRELOAD only when the TLS shim exists" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u XAUTHORITY PREFIX="$SANDBOX" sh "$WRAPPER"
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
    run env -u WAYLAND_DISPLAY -u XAUTHORITY PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "LD_PRELOAD=$SANDBOX/libexec/opencode-rune/libtlskeys.so"
}

@test "wrapper must be POSIX-sh clean" {
    run sh -n "$REPO_ROOT/scripts/rune-wrapper.sh"
    assert_success
}
