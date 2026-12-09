#!/usr/bin/env bats
# Static contract for patches/rune-android-x11.patch: one marker feature that
# enables both display backends, and no leftover X11-only naming.

load helpers

PATCH="$REPO_ROOT/patches/rune-android-x11.patch"

@test "marker feature enables X11 and Wayland and is renamed" {
    grep -F 'android-desktop = [' "$PATCH"
    grep -F '"dep:arboard"' "$PATCH"
    grep -F '"winit/x11"' "$PATCH"
    grep -F '"winit/wayland"' "$PATCH"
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

@test "the patch applies to the pinned Rune rev" {
    [ "${RUNE_PATCH_NET:-0}" = 1 ] || skip "set RUNE_PATCH_NET=1"
    tmp="$BATS_TEST_TMPDIR/rune"
    git init -q "$tmp"
    git -C "$tmp" remote add origin https://github.com/anomalyco/rune.git
    git -C "$tmp" fetch -q --depth 50 origin 879c62974410be362adb25257fe7ce8c446e4912
    git -C "$tmp" checkout -q -f --detach FETCH_HEAD
    run git -C "$tmp" apply --check "$REPO_ROOT/patches/rune-android-x11.patch"
    assert_success
}
