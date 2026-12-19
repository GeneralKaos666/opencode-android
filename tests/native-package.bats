# Artifact-shape tests for scripts/package-native.sh: output names, deb/pacman
# metadata, the Termux payload layout and the wrapper. Builds the real
# artifacts once per file from stub inputs (no NDK, no upstream checkout, no
# device).

load helpers

have_native_package_deps() {
    command -v zip >/dev/null 2>&1 &&
        command -v dpkg-deb >/dev/null 2>&1 &&
        command -v xz >/dev/null 2>&1 &&
        command -v unzip >/dev/null 2>&1
}

NATIVE_VERSION=0.1.0-preview.4
NATIVE_SERVER_VERSION=2.5.0
# What the deb control field must carry: the first `-` of NATIVE_VERSION
# replaced by `~` so dpkg sorts the preview below the later stable release.
DEB_VERSION=0.1.0~preview.4-1
DEPS_HINT="Termux: pkg install zip xz-utils dpkg unzip; CI: apt install zip xz-utils dpkg unzip"

# Stand-in for the cross-built client: just enough to prove it is executable.
write_native_stub() {
    mkdir -p "$(dirname "$1")"
    cat > "$1" <<EOF
$HOST_SH
printf 'opencode-native %s\n' "\${1:-9.9.9-test}"
EOF
    chmod 755 "$1"
}

# The inputs scripts/build-native.sh leaves in $OUT.
write_native_inputs() {
    local base="$1"
    write_native_stub "$base/out/native/opencode-native"
    mkdir -p "$base/out/opentui-0.9.18" "$base/out/native/notices"
    printf '#!/bin/sh\nexit 0\n' > "$base/out/opentui-0.9.18/libopentui.so"
    chmod 755 "$base/out/opentui-0.9.18/libopentui.so"
    printf 'test third-party notice\n' > "$base/out/native/notices/NOTICE.txt"
}

# Build the real artifacts once per bats file. $1 = scratch dir (use
# $BATS_FILE_TMPDIR); output lands in "$1/out". $2 = revision (default 1);
# $3 = umask to set before calling the script (empty keeps the caller's);
# $4/$5 = NATIVE_VERSION / NATIVE_SERVER_VERSION (default the suite values).
build_native_artifacts() {
    local base="$1" suffix="${2:-1}" mask="${3:-}"
    local version="${4:-$NATIVE_VERSION}" server="${5:-$NATIVE_SERVER_VERSION}"
    local rc=0
    write_native_inputs "$base"
    (
        [ -z "$mask" ] || umask "$mask"
        env WORK="$base/work" OUT="$base/out" \
            NATIVE_VERSION="$version" \
            NATIVE_SERVER_VERSION="$server" \
            VERSION_SUFFIX="$suffix" \
            bash "$REPO_ROOT/scripts/package-native.sh"
    ) > "$base/package-native.log" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "package-native.sh failed:" >&2
        cat "$base/package-native.log" >&2
        return 1
    fi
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
ZIP="$OUT/opencode-native-${NATIVE_VERSION}-android-aarch64.zip"
DEB="$OUT/opencode-native_${NATIVE_VERSION}-1_aarch64.deb"
PKG="$OUT/opencode-native-${NATIVE_VERSION}-1-aarch64.pkg.tar.xz"

@test "package-native.sh produces zip, deb, pacman and SHA256SUMS with the expected names" {
    assert_file_exists "$ZIP"
    assert_file_exists "$DEB"
    assert_file_exists "$PKG"
    assert_file_exists "$OUT/SHA256SUMS"
    assert_file_exists "$OUT/opencode-native-wrapper"
    assert_executable "$OUT/opencode-native-wrapper"
}

@test "deb is named opencode-native and depends on the server and bun" {
    run dpkg-deb -f "$DEB" Package
    assert_success
    [ "$output" = "opencode-native" ]

    run dpkg-deb -f "$DEB" Version
    assert_success
    # The control field uses `~` where the client version has its first `-`, so
    # a preview sorts below the stable release it precedes.
    [ "$output" = "${DEB_VERSION}" ]

    run dpkg-deb -f "$DEB" Architecture
    assert_success
    assert_contains "$output" "aarch64"

    run dpkg-deb -f "$DEB" Depends
    assert_success
    [ "$output" = "opencode (>= ${NATIVE_SERVER_VERSION}), bun" ]

    run dpkg-deb -f "$DEB" Installed-Size
    assert_success
    [[ "$output" =~ ^[0-9]+$ ]]
}

@test "deb Version sorts below the stable release and above the previous preview" {
    run dpkg-deb -f "$DEB" Version
    assert_success
    [ "$output" = "$DEB_VERSION" ]

    # A preview must never outrank the stable release that follows it, or
    # `pkg upgrade` refuses to leave the preview track. `~` sorts before the
    # empty string, so 0.1.0~preview.4-1 < 0.1.0-1.
    run dpkg --compare-versions "$DEB_VERSION" lt "0.1.0-1"
    assert_success
    run dpkg --compare-versions "$DEB_VERSION" gt "0.1.0~preview.3-9"
    assert_success
    # A newer revision of the same preview still wins.
    run dpkg --compare-versions "$DEB_VERSION" gt "0.1.0~preview.4-0"
    assert_success
}

@test "deb payload has the wrapper, binary, library and doc files" {
    local root="$BATS_FILE_TMPDIR/deb-root"
    rm -rf "$root"
    run dpkg-deb -x "$DEB" "$root"
    assert_success

    local usr="$root/data/data/com.termux/files/usr"
    assert_file_exists "$usr/bin/opencode-native"
    assert_file_exists "$usr/libexec/opencode-native/opencode-native.bin"
    assert_file_exists "$usr/libexec/opencode-native/libopentui.so"
    assert_file_exists "$usr/share/doc/opencode-native/LICENSE"
    assert_file_exists "$usr/share/doc/opencode-native/notices/NOTICE.txt"
    assert_executable "$usr/bin/opencode-native"
    assert_executable "$usr/libexec/opencode-native/opencode-native.bin"
}

@test "deb directory and doc modes are 0755/0644 even under umask 077" {
    build_native_artifacts "$BATS_FILE_TMPDIR/modes" 1 077
    local deb="$BATS_FILE_TMPDIR/modes/out/opencode-native_${NATIVE_VERSION}-1_aarch64.deb"
    assert_file_exists "$deb"

    run dpkg-deb -c "$deb"
    assert_success

    local usr="./data/data/com.termux/files/usr"
    local path mode
    for path in "$usr/bin/" "$usr/libexec/opencode-native/" \
        "$usr/share/doc/opencode-native/" "$usr/share/doc/opencode-native/notices/"; do
        mode="$(printf '%s\n' "$output" | awk -v p="$path" '$NF == p { print $1 }')"
        [ "$mode" = "drwxr-xr-x" ] || {
            echo "expected 0755 for $path, got: $mode"
            return 1
        }
    done
    for path in "$usr/share/doc/opencode-native/LICENSE" \
        "$usr/share/doc/opencode-native/notices/NOTICE.txt"; do
        mode="$(printf '%s\n' "$output" | awk -v p="$path" '$NF == p { print $1 }')"
        [ "$mode" = "-rw-r--r--" ] || {
            echo "expected 0644 for $path, got: $mode"
            return 1
        }
    done
}

@test "shipped wrapper is valid POSIX sh and points at the server and library" {
    local wrapper="$BATS_FILE_TMPDIR/out/opencode-native-wrapper"
    run sh -n "$wrapper"
    assert_success

    local body
    body="$(cat "$wrapper")"
    assert_contains "$body" "LD_LIBRARY_PATH"
    assert_contains "$body" "libexec/opencode-native"
    assert_contains "$body" "OPENCODE_TS_BIN"
    assert_contains "$body" "OPENCODE_DISABLE_FFF=1"
    assert_contains "$body" '$DIR/../libexec/opencode-native/opencode-native.bin'
    assert_contains "$body" '$DIR/opencode-native.bin'
    assert_not_contains "$body" "LD_PRELOAD"
}

@test "versions flow through artifact names and package metadata" {
    build_native_artifacts "$BATS_FILE_TMPDIR/versions" 1 "" 9.9.9 9.8.7
    local out="$BATS_FILE_TMPDIR/versions/out"
    local deb="$out/opencode-native_9.9.9-1_aarch64.deb"
    local pkg="$out/opencode-native-9.9.9-1-aarch64.pkg.tar.xz"

    assert_file_exists "$out/opencode-native-9.9.9-android-aarch64.zip"
    assert_file_exists "$deb"
    assert_file_exists "$pkg"

    run dpkg-deb -f "$deb" Version
    assert_success
    [ "$output" = "9.9.9-1" ]

    run dpkg-deb -f "$deb" Depends
    assert_success
    [ "$output" = "opencode (>= 9.8.7), bun" ]

    run tar -xOf "$pkg" .PKGINFO
    assert_success
    assert_contains "$output" "pkgver = 9.9.9-1"
    assert_contains "$output" "depend = opencode>=9.8.7"
}

@test "dev snapshot version sorts above preview.6 revisions and below stable" {
    local dev="0.1.0-preview.6.dev.268ed10d90"
    build_native_artifacts "$BATS_FILE_TMPDIR/dev" 1 "" "$dev" 2.6.4
    local deb="$BATS_FILE_TMPDIR/dev/out/opencode-native_${dev}-1_aarch64.deb"
    local pkg="$BATS_FILE_TMPDIR/dev/out/opencode-native-${dev}-1-aarch64.pkg.tar.xz"
    assert_file_exists "$deb"
    assert_file_exists "$pkg"

    run dpkg-deb -f "$deb" Version
    assert_success
    [ "$output" = "0.1.0~preview.6.dev.268ed10d90-1" ]
    run dpkg --compare-versions "$output" gt "0.1.0~preview.6-2"
    assert_success
    run dpkg --compare-versions "$output" lt "0.1.0-1"
    assert_success

    run tar -xOf "$pkg" .PKGINFO
    assert_success
    assert_contains "$output" "pkgver = ${dev}-1"
    assert_contains "$output" "depend = opencode>=2.6.4"
}

@test "VERSION_SUFFIX=2 produces -2 revisions in deb and pacman names" {
    build_native_artifacts "$BATS_FILE_TMPDIR/suf2" 2
    local deb="$BATS_FILE_TMPDIR/suf2/out/opencode-native_${NATIVE_VERSION}-2_aarch64.deb"
    local pkg="$BATS_FILE_TMPDIR/suf2/out/opencode-native-${NATIVE_VERSION}-2-aarch64.pkg.tar.xz"
    assert_file_exists "$deb"
    assert_file_exists "$pkg"

    run dpkg-deb -f "$deb" Version
    assert_success
    [ "$output" = "${DEB_VERSION%-1}-2" ]

    run tar -xOf "$pkg" .PKGINFO
    assert_success
    assert_contains "$output" "pkgver = ${NATIVE_VERSION}-2"
}

@test "package-native.sh rejects 0, empty and non-numeric VERSION_SUFFIX" {
    local suffix
    for suffix in 0 "" abc 1.5 -1; do
        run env NATIVE_VERSION="$NATIVE_VERSION" \
            NATIVE_SERVER_VERSION="$NATIVE_SERVER_VERSION" \
            VERSION_SUFFIX="$suffix" \
            bash "$REPO_ROOT/scripts/package-native.sh"
        assert_failure
        assert_contains "$output" "VERSION_SUFFIX must be a positive integer"
    done
}

@test "package-native.sh requires NATIVE_VERSION and NATIVE_SERVER_VERSION" {
    run env -u NATIVE_VERSION NATIVE_SERVER_VERSION="$NATIVE_SERVER_VERSION" \
        VERSION_SUFFIX=1 bash "$REPO_ROOT/scripts/package-native.sh"
    assert_failure
    assert_contains "$output" "NATIVE_VERSION"

    run env -u NATIVE_SERVER_VERSION NATIVE_VERSION="$NATIVE_VERSION" \
        VERSION_SUFFIX=1 bash "$REPO_ROOT/scripts/package-native.sh"
    assert_failure
    assert_contains "$output" "NATIVE_SERVER_VERSION"
}

@test "package-native.sh fails clearly when the native inputs are missing" {
    local base="$BATS_FILE_TMPDIR/missing"
    mkdir -p "$base/out"
    run env WORK="$base/work" OUT="$base/out" \
        NATIVE_VERSION="$NATIVE_VERSION" \
        NATIVE_SERVER_VERSION="$NATIVE_SERVER_VERSION" \
        VERSION_SUFFIX=1 bash "$REPO_ROOT/scripts/package-native.sh"
    assert_failure
    assert_contains "$output" "missing native binary"
}

@test "pacman archive ships .PKGINFO and the Termux layout" {
    run tar -tf "$PKG"
    assert_success
    assert_contains "$output" ".PKGINFO"
    assert_contains "$output" "data/data/com.termux/files/usr/bin/opencode-native"
    assert_contains "$output" "data/data/com.termux/files/usr/libexec/opencode-native/opencode-native.bin"
    assert_contains "$output" "data/data/com.termux/files/usr/libexec/opencode-native/libopentui.so"
    assert_contains "$output" "data/data/com.termux/files/usr/share/doc/opencode-native/LICENSE"
}

@test "pacman .PKGINFO declares the version and the dependencies" {
    run tar -xOf "$PKG" .PKGINFO
    assert_success
    assert_contains "$output" "pkgname = opencode-native"
    assert_contains "$output" "pkgver = ${NATIVE_VERSION}-1"
    assert_contains "$output" "depend = opencode>=${NATIVE_SERVER_VERSION}"
    assert_contains "$output" "depend = bun"
}

@test "zip contains the flat wrapper layout" {
    run unzip -Z1 "$ZIP"
    assert_success
    [ "$(printf '%s\n' "$output" | awk 'NF' | sort | tr '\n' ' ')" = \
        "LICENSE libopentui.so opencode-native opencode-native.bin " ]
}

@test "SHA256SUMS lists exactly the three artifacts and verifies" {
    run awk 'NF >= 2 {print $2}' "$OUT/SHA256SUMS"
    assert_success
    assert_contains "$output" "opencode-native-${NATIVE_VERSION}-android-aarch64.zip"
    assert_contains "$output" "opencode-native_${NATIVE_VERSION}-1_aarch64.deb"
    assert_contains "$output" "opencode-native-${NATIVE_VERSION}-1-aarch64.pkg.tar.xz"
    [ "$(awk 'NF {n++} END {print n+0}' "$OUT/SHA256SUMS")" -eq 3 ]

    run bash -c "cd '$OUT' && sha256sum -c SHA256SUMS"
    assert_success
    assert_contains "$output" "opencode-native_${NATIVE_VERSION}-1_aarch64.deb: OK"
}
