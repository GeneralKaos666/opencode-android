# Artifact-shape tests for the shipped opencode-native wrapper: server and
# library discovery under a custom PREFIX, the flat zip layout, the env vars
# the client reads, and the failure mode. The wrapper's shebang is Termux-only
# by design, so tests invoke it as `sh <wrapper>` — everything after the
# shebang is what runs on-device.

load helpers

have_native_package_deps() {
    command -v zip >/dev/null 2>&1 &&
        command -v dpkg-deb >/dev/null 2>&1 &&
        command -v xz >/dev/null 2>&1 &&
        command -v unzip >/dev/null 2>&1
}

NATIVE_VERSION=0.1.0-preview.4
NATIVE_SERVER_VERSION=2.5.0

write_native_stub() {
    mkdir -p "$(dirname "$1")"
    cat > "$1" <<EOF
$HOST_SH
printf 'opencode-native %s\n' "\${1:-9.9.9-test}"
EOF
    chmod 755 "$1"
}

write_native_inputs() {
    local base="$1"
    write_native_stub "$base/out/native/opencode-native"
    mkdir -p "$base/out/opentui-0.9.15" "$base/out/native/notices"
    printf '#!/bin/sh\nexit 0\n' > "$base/out/opentui-0.9.15/libopentui.so"
    chmod 755 "$base/out/opentui-0.9.15/libopentui.so"
    printf 'test third-party notice\n' > "$base/out/native/notices/NOTICE.txt"
}

build_native_artifacts() {
    local base="$1"
    write_native_inputs "$base"
    if ! env WORK="$base/work" OUT="$base/out" \
            NATIVE_VERSION="$NATIVE_VERSION" \
            NATIVE_SERVER_VERSION="$NATIVE_SERVER_VERSION" \
            VERSION_SUFFIX=1 \
            bash "$REPO_ROOT/scripts/package-native.sh" \
            > "$base/package-native.log" 2>&1; then
        echo "package-native.sh failed:" >&2
        cat "$base/package-native.log" >&2
        return 1
    fi
}

# The .bin stand-in reports exactly what the wrapper exported.
write_reporting_bin() {
    mkdir -p "$(dirname "$1")"
    cat > "$1" <<EOF
$HOST_SH
printf 'TSBIN=%s\nLIB=%s\nFFF=%s\nARGS=%s\n' \\
    "\$OPENCODE_TS_BIN" "\$LD_LIBRARY_PATH" "\$OPENCODE_DISABLE_FFF" "\$*"
EOF
    chmod 755 "$1"
}

setup_file() {
    have_native_package_deps || return 0
    build_native_artifacts "$BATS_FILE_TMPDIR" || exit 1
    touch "$BATS_FILE_TMPDIR/built"
}

setup() {
    have_native_package_deps || skip "package test deps missing — Termux: pkg install zip xz-utils; CI: apt install zip xz-utils"
    [ -f "$BATS_FILE_TMPDIR/built" ] || {
        echo "artifacts were not built (package-native.sh failed in setup_file)"
        return 1
    }
}

OUT="$BATS_FILE_TMPDIR/out"
WRAPPER="$OUT/opencode-native-wrapper"
ZIP="$OUT/opencode-native-${NATIVE_VERSION}-android-aarch64.zip"

@test "shipped wrapper is valid POSIX sh" {
    run sh -n "$WRAPPER"
    assert_success
}

@test "the wrapper finds the server under a custom PREFIX" {
    local prefix="$BATS_FILE_TMPDIR/prefix"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"

    run env PREFIX="$prefix" OPENCODE_TS_BIN= sh "$WRAPPER"
    assert_success
    assert_contains "$output" "TSBIN=$prefix/libexec/opencode/opencode.bin"
}

@test "the wrapper prepends its libexec dir to LD_LIBRARY_PATH" {
    local prefix="$BATS_FILE_TMPDIR/prefix-lib"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"

    run env PREFIX="$prefix" OPENCODE_TS_BIN= LD_LIBRARY_PATH=/keep/after \
        sh "$WRAPPER" alpha beta
    assert_success
    assert_contains "$output" "LIB=$prefix/libexec/opencode-native:/keep/after"
    assert_contains "$output" "ARGS=alpha beta"
}

@test "the wrapper keeps a caller-provided OPENCODE_TS_BIN" {
    local prefix="$BATS_FILE_TMPDIR/prefix-keep"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"

    run env PREFIX="$prefix" OPENCODE_TS_BIN=/custom/server.bin sh "$WRAPPER"
    assert_success
    assert_contains "$output" "TSBIN=/custom/server.bin"
}

@test "the wrapper disables fff" {
    local prefix="$BATS_FILE_TMPDIR/prefix-fff"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"

    run env PREFIX="$prefix" OPENCODE_TS_BIN= sh "$WRAPPER"
    assert_success
    assert_contains "$output" "FFF=1"
}

@test "without the opencode package the wrapper falls back to opencode on PATH" {
    local prefix="$BATS_FILE_TMPDIR/no-server" shim="$BATS_FILE_TMPDIR/shim"
    rm -rf "$prefix" "$shim"
    mkdir -p "$prefix/libexec/opencode-native" "$shim"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"
    printf '#!/bin/sh\necho shim-opencode\n' > "$shim/opencode"
    chmod 755 "$shim/opencode"

    run env PATH="$shim:$PATH" PREFIX="$prefix" OPENCODE_TS_BIN= sh "$WRAPPER"
    assert_success
    assert_contains "$output" "TSBIN=$shim/opencode"
}

@test "the flat zip wrapper uses the .bin and library next to it" {
    local flat="$BATS_FILE_TMPDIR/flat" prefix="$BATS_FILE_TMPDIR/flat-prefix"
    rm -rf "$flat" "$prefix"
    mkdir -p "$flat" "$prefix"
    unzip -q "$ZIP" -d "$flat"
    write_reporting_bin "$flat/opencode-native.bin"

    run env PREFIX="$prefix" OPENCODE_TS_BIN= LD_LIBRARY_PATH= \
        sh "$flat/opencode-native" --version
    assert_success
    assert_contains "$output" "LIB=$flat"
    assert_contains "$output" "ARGS=--version"
}

@test "wrapper exits 127 with a clear error when no .bin exists" {
    local prefix="$BATS_FILE_TMPDIR/empty-prefix"
    rm -rf "$prefix"
    mkdir -p "$prefix"

    run -127 env PREFIX="$prefix" OPENCODE_TS_BIN= sh "$WRAPPER" --version
    assert_status 127
    assert_contains "$output" "could not find opencode-native.bin"
}
