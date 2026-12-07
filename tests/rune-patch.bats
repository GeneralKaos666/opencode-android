#!/usr/bin/env bats
# Static contract for patches/rune-android-x11.patch: one marker feature that
# enables both display backends, and no leftover X11-only naming.

load helpers

PATCH="$REPO_ROOT/patches/rune-android-x11.patch"

@test "marker feature enables X11 and Wayland and is renamed" {
    grep -F 'android-desktop = ["dep:arboard", "winit/x11", "winit/wayland"]' "$PATCH"
    ! grep -F 'android-x11' "$PATCH"
}

@test "winit keeps its Unix platform with either backend on Android" {
    grep -F 'android_platform: { all(target_os = "android", not(feature = "x11"), not(feature = "wayland")) }' "$PATCH"
    # The Wayland platform must keep Android in free_unix.
    ! grep -F 'not(target_os = "android"), not(redox)' "$PATCH"
}

@test "winit's Wayland dependencies no longer exclude Android" {
    grep -F "+[target.'cfg(all(unix, not(any(target_os = \"redox\", target_family = \"wasm\", target_os = \"ios\", target_os = \"macos\"))))'.dependencies.wayland-client]" "$PATCH"
    grep -F "+[target.'cfg(all(unix, not(any(target_os = \"redox\", target_family = \"wasm\", target_os = \"ios\", target_os = \"macos\"))))'.dependencies.sctk]" "$PATCH"
}

@test "wgpu-hal requests the X11 WSI extensions and keeps Wayland" {
    grep -F 'khr::xlib_surface::NAME' "$PATCH"
    [ -f "$REPO_ROOT/work/rune/vendor/wgpu-hal/src/vulkan/instance.rs" ] || skip "no patched work/rune tree"
    grep -F 'khr::wayland_surface::NAME' "$REPO_ROOT/work/rune/vendor/wgpu-hal/src/vulkan/instance.rs"
}

@test "patch applies to the pinned upstream tree when one is present" {
    [ -d "$REPO_ROOT/work/rune/.git" ] || skip "no work/rune checkout; fetch-rune.sh verifies this in CI"
    TMP="$BATS_TEST_TMPDIR/tree"
    mkdir -p "$TMP"
    git -C "$REPO_ROOT/work/rune" archive HEAD | tar -x -C "$TMP"
    ( cd "$TMP" && git init -q && git apply --check "$PATCH" )
}
