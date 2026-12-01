#!/usr/bin/env bats
# Offline coverage for scripts/rune-source.sh: every lookup is overridden, so
# the suite never touches git or curl.

load helpers

SHA=c69e299b8c345238833508016237b56e342b79f1
RUNE_SHA=c52eab5944f33fda2f959c0be4237c4e6202b565

@test "an upstream dev tag derives its package version" {
    run env OPENCODE_RUNE_TAG=v0.0.0-dev-520 \
        OPENCODE_RUNE_REV="$SHA" RUNE_REV="$RUNE_SHA" \
        bash "$REPO_ROOT/scripts/rune-source.sh"
    assert_success
    assert_contains "$output" "OPENCODE_RUNE_TAG=v0.0.0-dev-520"
    assert_contains "$output" "OPENCODE_RUNE_REV=$SHA"
    assert_contains "$output" "RUNE_REV=$RUNE_SHA"
    assert_contains "$output" "RUNE_APP_VERSION=0.0.0-dev-520"
}

@test "a stable upstream tag uses its own version" {
    run env OPENCODE_RUNE_TAG=v0.2.0 \
        OPENCODE_RUNE_REV="$SHA" RUNE_REV="$RUNE_SHA" \
        bash "$REPO_ROOT/scripts/rune-source.sh"
    assert_success
    assert_contains "$output" "RUNE_APP_VERSION=0.2.0"
}

@test "RUNE_APP_VERSION pins the final version" {
    run env OPENCODE_RUNE_TAG=v0.0.0-dev-520 \
        OPENCODE_RUNE_REV="$SHA" RUNE_REV="$RUNE_SHA" \
        RUNE_APP_VERSION=9.9.9-dev.1 \
        bash "$REPO_ROOT/scripts/rune-source.sh"
    assert_success
    assert_contains "$output" "RUNE_APP_VERSION=9.9.9-dev.1"
}

@test "a commit without its tag fails before any lookup" {
    run env OPENCODE_RUNE_REV="$SHA" \
        bash "$REPO_ROOT/scripts/rune-source.sh"
    assert_failure
    assert_contains "$output" "OPENCODE_RUNE_TAG is required"
}
