# Tests for scripts/build-vendors.sh: plan output, cache-hit staging,
# vendor selection, usage errors, and the missing-toolchain failure mode.
# Each test runs against a scratch REPO_ROOT with dummy natives, so the suite
# never downloads a real native and works on a fresh clone.

load helpers

SCRIPTS="$REPO_ROOT/scripts"

setup() {
    SCRATCH="$BATS_FILE_TMPDIR/scratch-$BATS_TEST_NUMBER"
    rm -rf "$SCRATCH"
    ROOT="$SCRATCH/repo"
    mkdir -p "$ROOT/vendor" "$SCRATCH/empty"
    printf 'fake-lib\n' > "$ROOT/vendor/libopentui-0.5.16-android-aarch64.so"
    printf 'fake-pty\n' > "$ROOT/vendor/librust_pty-0.4.9-android-aarch64.so"
    (cd "$ROOT/vendor" && sha256sum ./*.so | sed 's#  \./#  #' > manifest.txt)
    export ROOT SCRATCH
}

# Offline by construction: VENDORS_BASE_URL points at an empty directory, so a
# fetch miss is exit 3 (unavailable), never a network call.
run_vendors() {
    run env REPO_ROOT="$ROOT" OUT="$SCRATCH/out" WORK="$SCRATCH/work" \
        VENDORS_BASE_URL="file://$SCRATCH/empty" \
        OPENTUI_VERSION=0.5.16 BUN_PTY_VERSION=0.4.9 \
        bash "$SCRIPTS/build-vendors.sh" "$@"
}

@test "--plan reports no builds needed when the cache is warm" {
    run_vendors --plan
    assert_success
    assert_contains "$output" "need_libopentui=false"
    assert_contains "$output" "need_pty=false"
}

@test "--plan with --force reports every selected vendor as needed" {
    run_vendors --plan --force
    assert_success
    assert_contains "$output" "need_libopentui=true"
    assert_contains "$output" "need_pty=true"
}

@test "--plan honours --vendors selection" {
    run_vendors --plan --vendors pty
    assert_success
    assert_contains "$output" "need_libopentui=false"
}

@test "--plan treats a version missing from the manifest as needing a build" {
    run env REPO_ROOT="$ROOT" OUT="$SCRATCH/out" WORK="$SCRATCH/work" \
        VENDORS_BASE_URL="file://$SCRATCH/empty" \
        OPENTUI_VERSION=9.9.9 BUN_PTY_VERSION=0.4.9 \
        bash "$SCRIPTS/build-vendors.sh" --plan
    assert_success
    assert_contains "$output" "need_libopentui=true"
}

@test "--plan fails when a local native does not match the manifest" {
    printf 'tampered\n' > "$ROOT/vendor/libopentui-0.5.16-android-aarch64.so"
    run_vendors --plan
    assert_status 4
}

@test "cache-hit run stages both natives into out/ and touches nothing else" {
    run_vendors
    assert_success
    assert_contains "$output" "libopentui=vendored"
    assert_contains "$output" "pty=vendored"
    assert_file_exists "$SCRATCH/out/libopentui.so"
    assert_file_exists "$SCRATCH/out/librust_pty_arm64.so"
    # The pty daemon comes from upstream's npm platform package, not vendor/.
    assert_file_absent "$SCRATCH/out/opencode-pty"
}

@test "--vendors libopentui stages only the renderer" {
    run_vendors --vendors libopentui
    assert_success
    assert_contains "$output" "libopentui=vendored"
    assert_contains "$output" "pty=skipped"
    assert_file_exists "$SCRATCH/out/libopentui.so"
    assert_file_absent "$SCRATCH/out/opencode-pty"
    assert_file_absent "$SCRATCH/out/librust_pty_arm64.so"
}

@test "unknown vendor names fail with usage" {
    run bash "$SCRIPTS/build-vendors.sh" --vendors bogus
    assert_failure
    assert_contains "$output" "unknown vendor"
}

@test "unknown options fail with usage" {
    run bash "$SCRIPTS/build-vendors.sh" --frobnicate
    assert_failure
    assert_contains "$output" "unknown option"
}

@test "--help prints usage and exits 0" {
    run bash "$SCRIPTS/build-vendors.sh" --help
    assert_success
    assert_contains "$output" "--vendors"
    assert_contains "$output" "--force"
    assert_contains "$output" "--publish"
    assert_not_contains "$output" "set -euo pipefail"
}

@test "runs when invoked without a path from inside scripts/" {
    run bash -c "cd '$SCRIPTS' && bash build-vendors.sh --help"
    assert_success
    assert_contains "$output" "--publish"
}

@test "--force without a toolchain fails before doing anything" {
    # A bin dir with mkdir only: zig/cargo stay hidden on every host, so the
    # pre-check fails deterministically instead of depending on installed tools.
    local bindir="$SCRATCH/nobin"
    mkdir -p "$bindir"
    ln -sf "$(command -v mkdir)" "$bindir/mkdir"
    run env PATH="$bindir" REPO_ROOT="$ROOT" \
        OUT="$SCRATCH/out" WORK="$SCRATCH/work" \
        OPENTUI_VERSION=0.5.16 BUN_PTY_VERSION=0.4.9 \
        "$BASH" "$SCRIPTS/build-vendors.sh" \
        --force --vendors libopentui
    assert_failure
    assert_contains "$output" "zig missing"
}
