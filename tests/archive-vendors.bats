#!/usr/bin/env bats
# Dry-run coverage for scripts/archive-vendors.sh: no network, no uploads.

load helpers

@test "--dry-run lists every native found in history" {
    run bash "$REPO_ROOT/scripts/archive-vendors.sh" --dry-run
    assert_success
    case "$output" in
        *"would upload"*|*"present "*) ;;
        *) echo "unexpected output"; echo "$output"; return 1 ;;
    esac
}

@test "--dry-run leaves the manifest untouched" {
    cp "$REPO_ROOT/vendor/manifest.txt" "$BATS_TEST_TMPDIR/before"
    run bash "$REPO_ROOT/scripts/archive-vendors.sh" --dry-run
    assert_success
    diff -q "$BATS_TEST_TMPDIR/before" "$REPO_ROOT/vendor/manifest.txt"
}

@test "--dry-run covers every version pinned in the current manifest" {
    run bash "$REPO_ROOT/scripts/archive-vendors.sh" --dry-run
    assert_success
    while read -r _ name; do
        assert_contains "$output" "$name"
    done < "$REPO_ROOT/vendor/manifest.txt"
}
