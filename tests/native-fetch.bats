#!/usr/bin/env bats
# Offline coverage for scripts/fetch-native.sh: the upstream repository is a
# local bare clone and the opentui-sys crate is served from a file:// tree, so
# the resolve -> clone -> stage -> apply order runs without network access.
# The last test clones the real tag and runs only with NATIVE_FETCH_NET=1.

load helpers

NET_TAG="cli-rs-v0.1.0-preview.4"

setup() {
    STUBS="$BATS_TEST_TMPDIR/stubs"
    FIXTURES="$BATS_TEST_TMPDIR/fixtures"
    CALLS="$BATS_TEST_TMPDIR/calls.log"
    WORK="$BATS_TEST_TMPDIR/work"
    mkdir -p "$STUBS" "$FIXTURES"
    : > "$CALLS"
    write_tracing_git
    write_tracing_curl
    unset NATIVE_TAG NATIVE_SERVER_VERSION NATIVE_ALLOW_NPM_FALLBACK
}

# Real git/curl, with every call recorded so the test can check the order.
write_tracing_git() {
    cat > "$STUBS/git" <<EOF
#!$(command -v sh)
printf 'git %s\n' "\$*" >> "\$CALLS"
exec "$(command -v git)" "\$@"
EOF
    chmod 755 "$STUBS/git"
}

write_tracing_curl() {
    cat > "$STUBS/curl" <<EOF
#!$(command -v sh)
printf 'curl %s\n' "\$*" >> "\$CALLS"
exec "$(command -v curl)" "\$@"
EOF
    chmod 755 "$STUBS/curl"
}

# The crate's build script, cut down to the TARGETS table the patch edits.
write_sys_build_rs() {
    mkdir -p "$1"
    {
        printf 'use std::env;\n\n'
        printf 'const TARGETS: &[(&str, &str, &str, &str)] = &[\n'
        printf '    ("x86_64-unknown-linux-gnu", "x86_64-linux", "libopentui.so", "linux-x64"),\n'
        printf '    ("aarch64-unknown-linux-gnu", "aarch64-linux", "libopentui.so", "linux-arm64"),\n'
        printf '    ("x86_64-unknown-linux-musl", "x86_64-linux-musl", "libopentui.so", "linux-x64-musl"),\n'
        printf '    ("aarch64-unknown-linux-musl", "aarch64-linux-musl", "libopentui.so", "linux-arm64-musl"),\n'
        printf '    ("aarch64-apple-darwin", "aarch64-macos", "libopentui.dylib", "darwin-arm64"),\n'
        printf '    ("x86_64-apple-darwin", "x86_64-macos", "libopentui.dylib", "darwin-x64"),\n'
        printf '    ("x86_64-pc-windows-msvc", "x86_64-windows", "opentui.dll", "windows-x64"),\n'
        printf '    ("x86_64-pc-windows-gnu", "x86_64-windows", "opentui.dll", "windows-x64"),\n'
        printf '    ("aarch64-pc-windows-msvc", "aarch64-windows", "opentui.dll", "windows-arm64"),\n'
        printf '    ("aarch64-pc-windows-gnullvm", "aarch64-windows", "opentui.dll", "windows-arm64"),\n'
        printf '];\n\n'
        printf '// Must match fnv1a64 in packages/core/scripts/native-abi-rust.ts.\n'
        printf 'fn main() {}\n'
    } > "$1/build.rs"
}

write_cargo_toml() {
    cat > "$1" <<'EOF'
[workspace]
members = ["crates/*"]
resolver = "3"

[workspace.package]
version = "0.1.0"
edition = "2024"

[workspace.lints.rust]
unsafe_code = "deny"

[workspace.lints.clippy]
todo = "warn"

# Every `unsafe` block states the invariant that makes it sound in a `// SAFETY:` comment.
undocumented_unsafe_blocks = "deny"

[workspace.dependencies]
opencode-acp = { path = "crates/acp" }
opencode-api = { path = "crates/api" }

# OpenTUI's Rust crates (`packages/rust` of anomalyco/opentui), pinned exactly to a release on crates.io. The crate
# has no native library: script/opentui-native.ts installs the release's, checked against its table; see README.md.
opentui = { version = "=0.9.15", features = ["static", "tokio", "tree-sitter"] }

# Expected third-party crates, declared once so steps rarely edit manifests. A crate takes one with
# `name.workspace = true` and adds features with `features = [...]`.
base64 = "0.23"
EOF
}

write_cargo_lock() {
    local file="$1" sha="$2" mode="${3:-normal}"
    cat > "$file" <<EOF
version = 4

[[package]]
name = "opentui"
version = "0.9.15"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "15258ff77c72ca4744321b7b1279147bbd96b0799fd69f108053c7a22ead3662"
dependencies = [
 "opentui-sys",
]

[[package]]
name = "opentui-sys"
version = "0.9.15"
source = "registry+https://github.com/rust-lang/crates.io-index"
EOF
    if [ "$mode" != no-checksum ]; then
        printf 'checksum = "%s"\n' "$sha" >> "$file"
    fi
    cat >> "$file" <<'EOF'

[[package]]
name = "oxc_allocator"
version = "1.0.0"
EOF
}

# A local stand-in for anomalyco/opencode at a cli-rs tag, plus the crate tree
# curl serves. $1 = fixture root, $2 = "drift" to drop the file the patch edits,
# $3 = "no-checksum" to omit the opentui-sys checksum from the lock.
make_upstream() {
    local base="$1" drift="${2:-no}" lock_mode="${3:-normal}"
    local tree="$1/tree" pkg="$1/built/opentui-sys-0.9.15"
    local crate="$1/crates/opentui-sys/opentui-sys-0.9.15.crate" sha

    mkdir -p "$pkg" "$(dirname "$crate")"
    write_sys_build_rs "$pkg"
    # A future crate that moved its target table has nothing for the patch to
    # anchor on; the fetch must stop, not guess.
    if [ "$drift" = drift ]; then
        rm -f "$pkg/build.rs"
    fi
    tar -czf "$crate" -C "$base/built" opentui-sys-0.9.15
    sha="$(sha256sum "$crate" | awk '{print $1}')"

    mkdir -p "$tree/packages/cli-rs"
    write_cargo_toml "$tree/packages/cli-rs/Cargo.toml"
    write_cargo_lock "$tree/packages/cli-rs/Cargo.lock" "$sha" "$lock_mode"

    git -C "$tree" init -q
    git -C "$tree" add -A
    # Keep the fixture independent of the host's signing configuration.
    git -C "$tree" -c user.name=test -c user.email=test@example.com \
        -c commit.gpgsign=false commit -qm fixture
    git -C "$tree" -c tag.gpgSign=false tag "$NET_TAG"
    git clone -q --bare "$tree" "$base/upstream.git"
}

# $1 = tag to pin, or "" to leave NATIVE_TAG unset (env-file / resolve path).
run_fetch() {
    local tag="${1-cli-rs-v0.1.0-preview.4}" args=()
    [ -z "$tag" ] || args+=(NATIVE_TAG="$tag")
    run env "${args[@]}" \
        PATH="$STUBS:$PATH" CALLS="$CALLS" \
        NATIVE_SERVER_VERSION=2.5.0 \
        NATIVE_UPSTREAM_URL="file://$FIXTURES/upstream.git" \
        NATIVE_CRATE_BASE_URL="file://$FIXTURES" \
        WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh"
}

@test "fetch-native resolves, clones, stages and patches in that order" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    assert_contains "$output" "==> resolve the cli-rs tag"
    assert_contains "$output" "==> clone cli-rs-v0.1.0-preview.4"
    assert_contains "$output" "==> stage opentui-sys 0.9.15"
    assert_contains "$output" "applied: opentui-dynamic-link.patch"

    # The log proves ordering: clone, then the crate download, then apply. Only
    # the real `git apply` counts, not the `--reverse --check`/`--3way --check`
    # probes.
    awk '
        / clone / { if (!clone) clone = NR }
        /^curl / { if (!curl) curl = NR }
        / apply / && $0 !~ /--check/ { if (!apply) apply = NR }
        END { exit !(clone && curl && apply && clone < curl && curl < apply) }
    ' "$CALLS"
}

@test "the patched tree links the shared library" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success

    local cli="$WORK/native-src/packages/cli-rs"
    # static is opentui's default, so turning it off needs both switches.
    grep -q 'default-features = false, features = \["tokio", "tree-sitter"\]' "$cli/Cargo.toml"
    ! grep -q '"static", "tokio"' "$cli/Cargo.toml"
    grep -qF 'opentui-sys = { path = "vendor/opentui-sys" }' "$cli/Cargo.toml"
    # The row must be the Android one: Android-specific advice values, not the
    # glibc artifact Android cannot load.
    grep -qF '("aarch64-linux-android", "aarch64-linux-android", "libopentui.so", "android-arm64"),' \
        "$cli/vendor/opentui-sys/build.rs"

    # Only opentui-sys loses its registry source: the other records stay as
    # Cargo wrote them.
    sed -n '/^name = "opentui"$/,/^$/p' "$cli/Cargo.lock" | grep -q '^source = '
    sed -n '/^name = "opentui"$/,/^$/p' "$cli/Cargo.lock" | grep -q '^checksum = '
    [ "$(sed -n '/^name = "oxc_allocator"$/,$p' "$cli/Cargo.lock")" = \
        "$(printf 'name = "oxc_allocator"\nversion = "1.0.0"')" ]
    # A path override carries neither field, so --locked accepts it.
    ! sed -n '/^name = "opentui-sys"$/,/^$/p' "$cli/Cargo.lock" | grep -qE '^(source|checksum) = '
}

@test "a re-run converges on the same patched tree" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    first="$(sha256sum "$WORK/native-src/packages/cli-rs/vendor/opentui-sys/build.rs")"

    run_fetch
    assert_success
    assert_contains "$output" "applied: opentui-dynamic-link.patch"
    second="$(sha256sum "$WORK/native-src/packages/cli-rs/vendor/opentui-sys/build.rs")"
    [ "$first" = "$second" ]
}

@test "fetch-native --verify-only accepts the patched tree without git or curl" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    : > "$CALLS"

    run env PATH="$STUBS:$PATH" CALLS="$CALLS" WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_success
    assert_contains "$output" "native tree verified"
    [ ! -s "$CALLS" ]
}

@test "fetch-native --verify-only names a tree that still enables the static feature" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    local cli="$WORK/native-src/packages/cli-rs"
    sed -i 's/default-features = false, features = \["tokio", "tree-sitter"\]/features = ["static", "tokio", "tree-sitter"]/' \
        "$cli/Cargo.toml"

    run env WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_failure
    assert_contains "$output" "still enables opentui's static feature"
}

@test "fetch-native --verify-only rejects a tree that was never fetched" {
    run env WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_failure
    assert_contains "$output" "missing"
}

@test "a previous run's env file pins the tag without resolving upstream" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    : > "$CALLS"

    run_fetch ""
    assert_success
    assert_contains "$output" "==> clone cli-rs-v0.1.0-preview.4"
    assert_contains "$output" "applied: opentui-dynamic-link.patch"
    [ -f "$WORK/native-source.env" ]
    ! grep -q 'ls-remote' "$CALLS"
}

@test "a crate checksum mismatch stops before patching" {
    make_upstream "$FIXTURES"
    printf 'not the published crate\n' > "$FIXTURES/crates/opentui-sys/opentui-sys-0.9.15.crate"

    run_fetch
    assert_failure
    assert_contains "$output" "does not match the checksum"
    assert_not_contains "$output" "applied: opentui-dynamic-link.patch"
}

@test "a stale patch is fatal and names itself" {
    make_upstream "$FIXTURES" drift

    run_fetch
    assert_failure
    assert_contains "$output" "patch failed: opentui-dynamic-link.patch (context changed; regenerate it against the new tag)"
    assert_not_contains "$output" "applied: opentui-dynamic-link.patch"
}

@test "a failed patch restores the checkout and keeps no env file" {
    make_upstream "$FIXTURES" drift

    run_fetch
    assert_failure
    assert_not_contains "$output" "applied: opentui-dynamic-link.patch"
    # No half-transformed tree: tracked files reset, the staged crate removed,
    # and the pin not written for a run that failed.
    [ -z "$(git -C "$WORK/native-src" status --porcelain)" ]
    [ ! -e "$WORK/native-src/packages/cli-rs/vendor/opentui-sys" ]
    grep -q '^checksum = ' "$WORK/native-src/packages/cli-rs/Cargo.lock"
    [ ! -e "$WORK/native-source.env" ]
}

@test "a lock without the opentui-sys checksum fails closed" {
    make_upstream "$FIXTURES" no no-checksum

    run_fetch
    assert_failure
    assert_contains "$output" "no opentui-sys checksum in"
    assert_not_contains "$output" "applied: opentui-dynamic-link.patch"
    [ ! -e "$WORK/native-source.env" ]
}

@test "fetch-native applies the dynamic link patch at the real tag" {
    if [ "${NATIVE_FETCH_NET:-0}" != 1 ]; then
        skip "set NATIVE_FETCH_NET=1 to clone $NET_TAG from upstream"
    fi
    WORK="$BATS_TEST_TMPDIR/net"
    run env NATIVE_TAG="$NET_TAG" NATIVE_SERVER_VERSION=2.5.0 \
        WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh"
    assert_success
    assert_contains "$output" "applied: opentui-dynamic-link.patch"
    grep -q 'default-features = false' "$WORK/native-src/packages/cli-rs/Cargo.toml"
    grep -qF '("aarch64-linux-android", "aarch64-linux-android", "libopentui.so", "android-arm64"),' \
        "$WORK/native-src/packages/cli-rs/vendor/opentui-sys/build.rs"
}
