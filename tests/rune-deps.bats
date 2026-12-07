#!/usr/bin/env bats
# Offline coverage for scripts/patch-opencode-rune-deps.py: upstream revs move,
# the dependency names and the Rune URL do not.

load helpers

setup() {
    command -v python3 >/dev/null 2>&1 || skip "python3 not available"
    APP="$BATS_TEST_TMPDIR/app"
    mkdir -p "$APP"
}

write_manifest() {
    cat >"$APP/Cargo.toml" <<'EOF'
[workspace.dependencies]
rune = { git = "https://github.com/anomalyco/rune", rev = "0123456789abcdef", default-features = false, features = ["accessibility", "dbus", "metal-backend", "svg", "x11"] }
rune-kit = { git = "https://github.com/anomalyco/rune", rev = "0123456789abcdef" }
procwatch = { git = "https://github.com/anomalyco/rune", rev = "0123456789abcdef" }
base64 = "0.22"

[patch.crates-io]
wgpu-hal = { git = "https://github.com/anomalyco/rune", rev = "0123456789abcdef" }
winit = { git = "https://github.com/anomalyco/rune", rev = "0123456789abcdef" }
EOF
}

@test "rewrites Rune rev pins to sibling paths and adds arboard" {
    write_manifest

    run python3 "$REPO_ROOT/scripts/patch-opencode-rune-deps.py" "$APP"
    assert_success
    assert_contains "$output" "patched:"
    grep -F 'rune = { path = "../rune/crates/rune", default-features = false, features = ["accessibility", "android-desktop", "dbus", "metal-backend", "svg"] }' "$APP/Cargo.toml"
    grep -F 'rune-kit = { path = "../rune/crates/rune-kit" }' "$APP/Cargo.toml"
    grep -F 'procwatch = { path = "../rune/crates/procwatch" }' "$APP/Cargo.toml"
    grep -F 'wgpu-hal = { path = "../rune/vendor/wgpu-hal" }' "$APP/Cargo.toml"
    grep -F 'winit = { path = "../rune/vendor/winit" }' "$APP/Cargo.toml"
    grep -F 'arboard = { path = "vendor/arboard" }' "$APP/Cargo.toml"
    grep -F 'wayland-cursor = { path = "../rune/vendor/wayland-cursor" }' "$APP/Cargo.toml"
    grep -F 'smithay-client-toolkit = { path = "../rune/vendor/sctk" }' "$APP/Cargo.toml"
    ! grep -F 'github.com/anomalyco/rune' "$APP/Cargo.toml"
}

@test "a second run changes nothing" {
    write_manifest
    python3 "$REPO_ROOT/scripts/patch-opencode-rune-deps.py" "$APP" >/dev/null
    before="$(sha256sum "$APP/Cargo.toml")"

    run python3 "$REPO_ROOT/scripts/patch-opencode-rune-deps.py" "$APP"
    assert_success
    [ "$before" = "$(sha256sum "$APP/Cargo.toml")" ]
}

@test "fails on an unmapped Rune dependency" {
    cat >"$APP/Cargo.toml" <<'EOF'
[workspace.dependencies]
rune-new-crate = { git = "https://github.com/anomalyco/rune", rev = "0123456789abcdef" }

[patch.crates-io]
EOF

    run python3 "$REPO_ROOT/scripts/patch-opencode-rune-deps.py" "$APP"
    assert_failure
    assert_contains "$output" "unmapped Rune git dependency: rune-new-crate"
}

@test "fails without a [patch.crates-io] table" {
    cat >"$APP/Cargo.toml" <<'EOF'
[workspace.dependencies]
rune = { git = "https://github.com/anomalyco/rune", rev = "0123456789abcdef" }
EOF

    run python3 "$REPO_ROOT/scripts/patch-opencode-rune-deps.py" "$APP"
    assert_failure
    assert_contains "$output" "no [patch.crates-io] table"
}
