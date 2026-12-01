#!/usr/bin/env bats
# Offline tests for scripts/fetch-vendors.sh: every case serves assets from a
# file:// base URL, so no GitHub access is needed.

load helpers

setup() {
    BASE="$BATS_TEST_TMPDIR/base"
    DEST="$BATS_TEST_TMPDIR/vendor"
    mkdir -p "$BASE" "$DEST"
    printf 'native-bytes\n' > "$BASE/libopentui-9.9.9-android-aarch64.so"
    SHA="$(sha256sum "$BASE/libopentui-9.9.9-android-aarch64.so" | awk '{print $1}')"
    printf '%s  libopentui-9.9.9-android-aarch64.so\n' "$SHA" > "$BATS_TEST_TMPDIR/manifest.txt"
    unset GH_TOKEN
}

fetch() {
    run env VENDORS_BASE_URL="file://$BASE" \
        bash "$REPO_ROOT/scripts/fetch-vendors.sh" "$1" \
        --dir "$DEST" --manifest "$BATS_TEST_TMPDIR/manifest.txt"
}

@test "fetch copies an asset that matches the manifest" {
    fetch libopentui-9.9.9-android-aarch64.so
    assert_success
    [ -f "$DEST/libopentui-9.9.9-android-aarch64.so" ]
}

@test "fetch leaves no file and exits 4 when the checksum differs" {
    printf 'corrupt\n' > "$BASE/libopentui-9.9.9-android-aarch64.so"
    fetch libopentui-9.9.9-android-aarch64.so
    assert_status 4
    [ ! -e "$DEST/libopentui-9.9.9-android-aarch64.so" ]
}

@test "fetch exits 3 when the asset is unavailable" {
    rm -f "$BASE/libopentui-9.9.9-android-aarch64.so"
    fetch libopentui-9.9.9-android-aarch64.so
    assert_status 3
}

@test "fetch exits 5 when the manifest has no entry for the file" {
    fetch librust_pty-9.9.9-android-aarch64.so
    assert_status 5
}

@test "fetch is a no-op when the destination already matches" {
    cp "$BASE/libopentui-9.9.9-android-aarch64.so" "$DEST/libopentui-9.9.9-android-aarch64.so"
    fetch libopentui-9.9.9-android-aarch64.so
    assert_success
}

@test "fetch refuses to overwrite a corrupt local file" {
    printf 'corrupt\n' > "$DEST/libopentui-9.9.9-android-aarch64.so"
    fetch libopentui-9.9.9-android-aarch64.so
    assert_status 4
    [ "$(cat "$DEST/libopentui-9.9.9-android-aarch64.so")" = "corrupt" ]
}
