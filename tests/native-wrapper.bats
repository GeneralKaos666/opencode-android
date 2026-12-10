# Artifact-shape tests for the shipped opencode-native wrapper: server and
# library discovery under a custom PREFIX, the flat zip layout, the env vars
# the client reads, and the failure modes. The wrapper's shebang is Termux-only
# by design, so tests invoke it as `sh <wrapper>` — everything after the
# shebang is what runs on-device.
#
# Every run clears OPENCODE_TS_BIN and LD_LIBRARY_PATH with `env -u`: only the
# wrapper's own exports may reach the .bin stand-in, so deleting an `export`
# line from the wrapper fails this suite.

load helpers

have_native_package_deps() {
    command -v zip >/dev/null 2>&1 &&
        command -v dpkg-deb >/dev/null 2>&1 &&
        command -v xz >/dev/null 2>&1 &&
        command -v unzip >/dev/null 2>&1
}

NATIVE_VERSION=0.1.0-preview.4
NATIVE_SERVER_VERSION=2.5.0
DEPS_HINT="Termux: pkg install zip xz-utils dpkg unzip; CI: apt install zip xz-utils dpkg unzip"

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

# An executable server, as the `opencode` package installs it.
write_server_stub() {
    mkdir -p "$(dirname "$1")"
    printf '%s\nexit 0\n' "$HOST_SH" > "$1"
    chmod 755 "$1"
}

setup_file() {
    have_native_package_deps || return 0
    build_native_artifacts "$BATS_FILE_TMPDIR" || exit 1
    touch "$BATS_FILE_TMPDIR/built"
}

setup() {
    have_native_package_deps || skip "package test deps missing — $DEPS_HINT"
    [ -f "$BATS_FILE_TMPDIR/built" ] || {
        echo "artifacts were not built (package-native.sh failed in setup_file)"
        return 1
    }
}

OUT="$BATS_FILE_TMPDIR/out"
WRAPPER="$OUT/opencode-native-wrapper"
ZIP="$OUT/opencode-native-${NATIVE_VERSION}-android-aarch64.zip"
SH_BIN="${HOST_SH#\#!}"

@test "shipped wrapper is valid POSIX sh" {
    run sh -n "$WRAPPER"
    assert_success
}

@test "the wrapper finds the server under a custom PREFIX" {
    local prefix="$BATS_FILE_TMPDIR/prefix"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"
    write_server_stub "$prefix/libexec/opencode/opencode.bin"

    run env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PREFIX="$prefix" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "TSBIN=$prefix/libexec/opencode/opencode.bin"
}

@test "the wrapper prepends \$PREFIX/lib and its libexec dir to LD_LIBRARY_PATH" {
    local prefix="$BATS_FILE_TMPDIR/prefix-lib"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"
    write_server_stub "$prefix/libexec/opencode/opencode.bin"

    # $PREFIX/lib carries libc++_shared.so for the server's natives (watchman
    # watcher, librust_pty); the libexec dir carries libopentui.so. Both are
    # required, and the libexec dir must come first: an older opencode install
    # leaves a $PREFIX/lib/libopentui.so that lacks the symbols this build needs.
    run env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PREFIX="$prefix" \
        sh "$WRAPPER" alpha beta
    assert_success
    assert_contains "$output" "LIB=$prefix/libexec/opencode-native:$prefix/lib"
    assert_contains "$output" "ARGS=alpha beta"
}

@test "the wrapper appends an existing LD_LIBRARY_PATH after both of its dirs" {
    local prefix="$BATS_FILE_TMPDIR/prefix-lib-keep"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"
    write_server_stub "$prefix/libexec/opencode/opencode.bin"

    # env -u clears the inherited value; the child shell exports the caller's
    # value only inside the wrapper invocation, so the prepend still proves the
    # wrapper exported LD_LIBRARY_PATH itself.
    run env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PREFIX="$prefix" "$SH_BIN" -c \
        'LD_LIBRARY_PATH=/keep/after; export LD_LIBRARY_PATH; exec sh "$1"' _ "$WRAPPER"
    assert_success
    assert_contains "$output" "LIB=$prefix/libexec/opencode-native:$prefix/lib:/keep/after"
}

@test "the wrapper keeps a caller-provided OPENCODE_TS_BIN" {
    local prefix="$BATS_FILE_TMPDIR/prefix-keep"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"
    write_server_stub "$prefix/libexec/opencode/opencode.bin"

    run env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PREFIX="$prefix" "$SH_BIN" -c \
        'OPENCODE_TS_BIN=/custom/server.bin; export OPENCODE_TS_BIN; exec sh "$1"' _ "$WRAPPER"
    assert_success
    assert_contains "$output" "TSBIN=/custom/server.bin"
}

@test "the wrapper disables fff" {
    local prefix="$BATS_FILE_TMPDIR/prefix-fff"
    rm -rf "$prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"
    write_server_stub "$prefix/libexec/opencode/opencode.bin"

    run env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PREFIX="$prefix" sh "$WRAPPER"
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

    run env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PATH="$shim:$PATH" \
        PREFIX="$prefix" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "TSBIN=$shim/opencode"
}

@test "the wrapper exits 127 when neither the server nor opencode on PATH exists" {
    local prefix="$BATS_FILE_TMPDIR/no-server-anywhere" shim="$BATS_FILE_TMPDIR/nopath"
    rm -rf "$prefix" "$shim"
    mkdir -p "$prefix/libexec/opencode-native" "$shim"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"
    # the wrapper itself needs readlink/dirname; nothing else may be reachable,
    # so `command -v opencode` cannot find a real on-device install
    local tool
    for tool in readlink dirname; do
        ln -s "$(command -v "$tool")" "$shim/$tool"
    done

    run -127 env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PATH="$shim" \
        PREFIX="$prefix" "$SH_BIN" "$WRAPPER"
    assert_status 127
    assert_contains "$output" "opencode-native: error: could not find opencode.bin"
}

@test "installed libexec layout wins over a flat .bin next to the wrapper" {
    local prefix="$BATS_FILE_TMPDIR/order-prefix"
    rm -rf "$prefix"
    mkdir -p "$prefix/bin" "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    cp "$WRAPPER" "$prefix/bin/opencode-native"
    write_server_stub "$prefix/libexec/opencode/opencode.bin"
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"
    # decoy: a flat .bin beside the installed wrapper must lose
    printf '%s\necho FLAT-WON\n' "$HOST_SH" > "$prefix/bin/opencode-native.bin"
    chmod 755 "$prefix/bin/opencode-native.bin"

    run env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PREFIX="$prefix" \
        sh "$prefix/bin/opencode-native"
    assert_success
    assert_not_contains "$output" "FLAT-WON"
    assert_contains "$output" "LIB=$prefix/libexec/opencode-native:$prefix/lib"
}

@test "the flat zip wrapper uses the .bin and library next to it" {
    local flat="$BATS_FILE_TMPDIR/flat" prefix="$BATS_FILE_TMPDIR/flat-prefix"
    rm -rf "$flat" "$prefix"
    mkdir -p "$flat" "$prefix/libexec/opencode-native"
    unzip -q "$ZIP" -d "$flat"
    write_reporting_bin "$flat/opencode-native.bin"
    # decoy: the flat layout must win over a $PREFIX copy
    write_reporting_bin "$prefix/libexec/opencode-native/opencode-native.bin"

    run env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PREFIX="$prefix" \
        sh "$flat/opencode-native" --version
    assert_success
    assert_contains "$output" "LIB=$flat:$prefix/lib"
    assert_contains "$output" "ARGS=--version"
}

@test "wrapper exits 127 with a clear error when no .bin exists" {
    local prefix="$BATS_FILE_TMPDIR/empty-prefix"
    rm -rf "$prefix"
    mkdir -p "$prefix"

    run -127 env -u OPENCODE_TS_BIN -u LD_LIBRARY_PATH PREFIX="$prefix" \
        sh "$WRAPPER" --version
    assert_status 127
    assert_contains "$output" "could not find opencode-native.bin"
}
