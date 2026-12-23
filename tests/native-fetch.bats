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
    unset NATIVE_TAG NATIVE_COMMIT NATIVE_VERSION NATIVE_SERVER_VERSION NATIVE_ALLOW_NPM_FALLBACK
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
    cat > "$1/Cargo.toml" <<'EOF'
[package]
name = "opentui-sys"
version = "0.9.18"
EOF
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

# The upstream API transport file the TLS patch edits, cut down to the hunk's
# context anchors.
write_api_transport_rs() {
    local dest="$1" legacy="${2:-extra}"
    mkdir -p "$(dirname "$dest")"
    if [ "$legacy" = legacy ]; then
        cat > "$dest" <<'EOF'
impl PlatformVerifier {
    fn get(&self) -> Result<&rustls_platform_verifier::Verifier, rustls::Error> {
        self.verifier
            .get_or_init(|| rustls_platform_verifier::Verifier::new(self.provider.clone()))
            .as_ref()
            .map_err(Clone::clone)
    }
}
EOF
        return
    fi
    cat > "$dest" <<'EOF'
impl PlatformVerifier {
    fn get(&self) -> Result<&rustls_platform_verifier::Verifier, rustls::Error> {
        self.verifier
            .get_or_init(|| {
                let extra = std::env::var_os("NODE_EXTRA_CA_CERTS")
                    .filter(|path| !path.is_empty())
                    .map(|path| extra_ca_certs(Path::new(&path)))
                    .unwrap_or_default();
                if extra.is_empty() {
                    return rustls_platform_verifier::Verifier::new(self.provider.clone());
                }
                rustls_platform_verifier::Verifier::new_with_extra_roots(extra, self.provider.clone()).or_else(
                    |error| {
                        log::warn!("ignoring NODE_EXTRA_CA_CERTS: {error}");
                        rustls_platform_verifier::Verifier::new(self.provider.clone())
                    },
                )
            })
            .as_ref()
            .map_err(Clone::clone)
    }
}
EOF
}

# The opentui files the patch edits, cut down to the lines its context anchors
# on. Enough to prove the hunks land, without vendoring the whole crate in tests.
write_opentui_src() {
    mkdir -p "$1/src/term" "$1/src/pty"
    cat > "$1/Cargo.toml" <<'EOF'
[package]
name = "opentui"
version = "0.9.18"
[dependencies]
opentui-sys = "0.9.18"
EOF
    cat > "$1/src/term/unix.rs" <<'EOF'
//! The Unix backend.
use super::{CapturePipe, Ready, Signal};
#[cfg(target_os = "linux")]
use libc::__errno_location as errno_location;
#[cfg(target_os = "macos")]
use libc::__error as errno_location;
use std::io;

pub fn stop_process() -> io::Result<()> {
    let mut tstp: libc::sigset_t = unsafe { std::mem::zeroed() };
    unsafe { libc::sigemptyset(&mut tstp) };
    unsafe { libc::sigaddset(&mut tstp, libc::SIGTSTP) };
    unsafe { libc::pthread_sigmask(libc::SIG_BLOCK, &tstp, std::ptr::null_mut()) };
    #[cfg(target_os = "linux")]
    let _ = unsafe { libc::raise(libc::SIGTSTP) };
    let sent = check(unsafe { libc::kill(0, libc::SIGTSTP) });
    unsafe { libc::pthread_sigmask(libc::SIG_UNBLOCK, &tstp, std::ptr::null_mut()) };
    sent.map(drop)
}
EOF
    cat > "$1/src/pty/unix.rs" <<'EOF'
use super::*;

pub(super) fn spawn() {
    unsafe {
        command.pre_exec(|| {
            check(libc::setsid())?;
            // Descriptors other threads opened without close-on-exec stay out of the program. Older Linux
            // kernels lack close_range; nothing else depends on it.
            #[cfg(target_os = "linux")]
            libc::syscall(libc::SYS_close_range, 3u32, u32::MAX, libc::CLOSE_RANGE_CLOEXEC);
            // macOS has no close_range: mark each descriptor the process may have.
            #[cfg(not(target_os = "linux"))]
            for fd in 3..libc::getdtablesize() {
                libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
            }
            Ok(())
        });
    }
}

/// The device path of the terminal a pseudo-terminal master controls, as a C string.
fn slave_path(master: RawFd) -> io::Result<[libc::c_char; 128]> {
    let mut name = [0 as libc::c_char; 128];
    #[cfg(target_os = "linux")]
    match unsafe { libc::ptsname_r(master, name.as_mut_ptr(), name.len()) } {
        0 => {}
        error => return Err(io::Error::from_raw_os_error(error)),
    }
    // What macOS's ptsname_r does, which the libc crate lacks. The ioctl writes at most 128 bytes.
    #[cfg(target_os = "macos")]
    check(unsafe { libc::ioctl(master, libc::TIOCPTYGNAME as _, name.as_mut_ptr()) })?;
    Ok(name)
}
EOF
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
opentui = { version = "=0.9.18", features = ["static", "tokio", "tree-sitter"] }

# Expected third-party crates, declared once so steps rarely edit manifests. A crate takes one with
# `name.workspace = true` and adds features with `features = [...]`.
base64 = "0.23"
EOF
}

write_cargo_lock() {
    local file="$1" sys_sha="$2" opentui_sha="$3" mode="${4:-normal}"
    cat > "$file" <<EOF
version = 4

[[package]]
name = "opentui"
version = "0.9.18"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "$opentui_sha"
dependencies = [
 "opentui-sys",
]

[[package]]
name = "opentui-sys"
version = "0.9.18"
source = "registry+https://github.com/rust-lang/crates.io-index"
EOF
    if [ "$mode" != no-checksum ]; then
        printf 'checksum = "%s"\n' "$sys_sha" >> "$file"
    fi
    cat >> "$file" <<'EOF'

[[package]]
name = "oxc_allocator"
version = "1.0.0"
EOF
}

# A local stand-in for anomalyco/opencode at a cli-rs tag, plus the crate tree
# curl serves. $1 = fixture root, $2 = "drift" to drop the file the patch edits,
# $3 = "no-checksum" to omit the opentui-sys checksum from the lock,
# $4 = "legacy" for an older tree without new_with_extra_roots.
make_upstream() {
    local base="$1" drift="${2:-no}" lock_mode="${3:-normal}" tls_mode="${4:-extra}"
    local tree="$1/tree" pkg="$1/built/opentui-sys-0.9.18" opkg="$1/built/opentui-0.9.18"
    local crate="$1/crates/opentui-sys/opentui-sys-0.9.18.crate" sha
    local ocrate="$1/crates/opentui/opentui-0.9.18.crate" osha

    mkdir -p "$pkg" "$opkg" "$(dirname "$crate")" "$(dirname "$ocrate")"
    write_sys_build_rs "$pkg"
    write_opentui_src "$opkg"
    # A future crate that moved its target table has nothing for the patch to
    # anchor on; the fetch must stop, not guess.
    if [ "$drift" = drift ]; then
        rm -f "$pkg/build.rs"
    fi
    tar -czf "$crate" -C "$base/built" opentui-sys-0.9.18
    sha="$(sha256sum "$crate" | awk '{print $1}')"
    tar -czf "$ocrate" -C "$base/built" opentui-0.9.18
    osha="$(sha256sum "$ocrate" | awk '{print $1}')"

    mkdir -p "$tree/packages/cli-rs"
    write_cargo_toml "$tree/packages/cli-rs/Cargo.toml"
    write_cargo_lock "$tree/packages/cli-rs/Cargo.lock" "$sha" "$osha" "$lock_mode"
    write_api_transport_rs "$tree/packages/cli-rs/crates/api/src/transport.rs" "$tls_mode"

    git -C "$tree" init -q
    git -C "$tree" add -A
    # Keep the fixture independent of the host's signing configuration.
    git -C "$tree" -c user.name=test -c user.email=test@example.com \
        -c commit.gpgsign=false commit -qm fixture
    git -C "$tree" -c tag.gpgSign=false tag "$NET_TAG"
    # A later dev commit, after the tag, so commit mode must fetch the exact
    # commit rather than the tag or the branch tip by coincidence.
    printf 'dev commit\n' > "$tree/packages/cli-rs/DEV"
    git -C "$tree" add packages/cli-rs/DEV
    git -C "$tree" -c user.name=test -c user.email=test@example.com \
        -c commit.gpgsign=false commit -qm dev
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

# Run fetch-native pinned to the fixture's dev commit. The explicit version
# skips the online base-tag lookup while still exercising native-source.sh.
run_fetch_commit() {
    local sha="$1"
    run env NATIVE_COMMIT="$sha" \
        NATIVE_VERSION="0.1.0-preview.4.dev.${sha:0:10}" \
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
    assert_contains "$output" "==> stage opentui-sys 0.9.18"
    assert_contains "$output" "applied: opentui-dynamic-link.patch"
    assert_contains "$output" "applied: cli-rs-android-tls.patch"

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
    grep -qF 'opentui = { path = "vendor/opentui" }' "$cli/Cargo.toml"
    grep -qF 'opentui-sys = { path = "vendor/opentui-sys" }' "$cli/Cargo.toml"
    # The row must be the Android one: Android-specific advice values, not the
    # glibc artifact Android cannot load.
    grep -qF '("aarch64-linux-android", "aarch64-linux-android", "libopentui.so", "android-arm64"),' \
        "$cli/vendor/opentui-sys/build.rs"
    # The opentui crate is staged and its Android libc spellings are patched in.
    grep -qF 'use libc::__errno as errno_location;' "$cli/vendor/opentui/src/term/unix.rs"
    grep -qF 'libc::syscall(libc::SYS_close_range, 3u32, u32::MAX, 1u32 << 2);' \
        "$cli/vendor/opentui/src/pty/unix.rs"
    grep -qF 'all(not(target_os = "linux"), not(target_os = "android"))' \
        "$cli/vendor/opentui/src/pty/unix.rs"
    grep -B1 'for fd in 3..libc::getdtablesize()' "$cli/vendor/opentui/src/pty/unix.rs" |
        grep -q 'all(not(target_os = "linux"), not(target_os = "android"))'
    grep -qF 'libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit)' \
        "$cli/vendor/opentui/src/pty/unix.rs"

    # Both path overrides lose their registry source, so --locked accepts them;
    # the other records stay as Cargo wrote them.
    [ "$(sed -n '/^name = "oxc_allocator"$/,$p' "$cli/Cargo.lock")" = \
        "$(printf 'name = "oxc_allocator"\nversion = "1.0.0"')" ]
    for crate in opentui opentui-sys; do
        ! sed -n "/^name = \"$crate\"$/,/^\$/p" "$cli/Cargo.lock" | grep -qE '^(source|checksum) = '
    done
}

@test "the patched tree gates NODE_EXTRA_CA_CERTS on Android" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success

    local transport="$WORK/native-src/packages/cli-rs/crates/api/src/transport.rs"
    grep -B2 -F 'rustls_platform_verifier::Verifier::new_with_extra_roots(extra, self.provider.clone())' \
        "$transport" | grep -qF '#[cfg(not(target_os = "android"))]'
    grep -qF 'ignoring NODE_EXTRA_CA_CERTS on Android' "$transport"
}

@test "fetch-native skips the TLS patch on a tree without new_with_extra_roots" {
    make_upstream "$FIXTURES" no normal legacy
    run_fetch
    assert_success
    assert_contains "$output" "not needed: cli-rs-android-tls.patch"
    ! grep -q 'new_with_extra_roots' "$WORK/native-src/packages/cli-rs/crates/api/src/transport.rs"

    run env WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_success
    assert_contains "$output" "native tree verified"
}

@test "a re-run converges on the same patched tree" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    first="$(sha256sum "$WORK/native-src/packages/cli-rs/vendor/opentui-sys/build.rs")"
    first_term="$(sha256sum "$WORK/native-src/packages/cli-rs/vendor/opentui/src/term/unix.rs")"
    first_transport="$(sha256sum "$WORK/native-src/packages/cli-rs/crates/api/src/transport.rs")"

    run_fetch
    assert_success
    assert_contains "$output" "applied: opentui-dynamic-link.patch"
    assert_contains "$output" "applied: cli-rs-android-tls.patch"
    second="$(sha256sum "$WORK/native-src/packages/cli-rs/vendor/opentui-sys/build.rs")"
    second_term="$(sha256sum "$WORK/native-src/packages/cli-rs/vendor/opentui/src/term/unix.rs")"
    second_transport="$(sha256sum "$WORK/native-src/packages/cli-rs/crates/api/src/transport.rs")"
    [ "$first" = "$second" ]
    [ "$first_term" = "$second_term" ]
    [ "$first_transport" = "$second_transport" ]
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

@test "fetch-native --verify-only rejects a commented-out path override" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    local cli="$WORK/native-src/packages/cli-rs"
    sed -i 's|^opentui = { path = "vendor/opentui" }$|# opentui = { path = "vendor/opentui" }|' \
        "$cli/Cargo.toml"

    run env WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_failure
    assert_contains "$output" 'no uncommented opentui = { path = "vendor/opentui" }'
}

@test "fetch-native --verify-only rejects a path override outside [patch.crates-io]" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    local cli="$WORK/native-src/packages/cli-rs"
    sed -i '/^opentui = { path = "vendor\/opentui" }$/d' "$cli/Cargo.toml"
    printf 'opentui = { path = "vendor/opentui" }\n' >> "$cli/Cargo.toml"

    run env WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_failure
    assert_contains "$output" 'no uncommented opentui = { path = "vendor/opentui" }'
}

@test "fetch-native --verify-only names a stale vendored crate version" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    local cli="$WORK/native-src/packages/cli-rs"
    sed -i 's/^version = "0.9.18"$/version = "0.9.14"/' "$cli/vendor/opentui/Cargo.toml"

    run env WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_failure
    assert_contains "$output" "vendor/opentui is version 0.9.14 but Cargo.lock pins 0.9.18"
}

@test "fetch-native --verify-only rejects a reverted raise gate" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    local cli="$WORK/native-src/packages/cli-rs"
    sed -i 's/^    #\[cfg(any(target_os = "linux", target_os = "android"))\]$/    #[cfg(target_os = "linux")]/' \
        "$cli/vendor/opentui/src/term/unix.rs"

    run env WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_failure
    assert_contains "$output" "gates raise(SIGTSTP) to Linux only"
}

@test "fetch-native --verify-only rejects a reverted Android TLS gate" {
    make_upstream "$FIXTURES"
    run_fetch
    assert_success
    local transport="$WORK/native-src/packages/cli-rs/crates/api/src/transport.rs"
    sed -i '/^                #\[cfg(not(target_os = "android"))\]$/d' "$transport"

    run env WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh" --verify-only
    assert_failure
    assert_contains "$output" "calls new_with_extra_roots without a non-Android gate"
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
    printf 'not the published crate\n' > "$FIXTURES/crates/opentui-sys/opentui-sys-0.9.18.crate"

    run_fetch
    assert_failure
    assert_contains "$output" "does not match the checksum"
    assert_not_contains "$output" "applied: opentui-dynamic-link.patch"
}

@test "an opentui checksum mismatch stops before patching" {
    make_upstream "$FIXTURES"
    printf 'not the published crate\n' > "$FIXTURES/crates/opentui/opentui-0.9.18.crate"

    run_fetch
    assert_failure
    assert_contains "$output" "opentui 0.9.18 does not match the checksum"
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
    [ ! -e "$WORK/native-src/packages/cli-rs/vendor/opentui" ]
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

@test "fetch-native checks out a pinned dev commit exactly" {
    make_upstream "$FIXTURES"
    local sha tag_sha
    sha="$(git -C "$FIXTURES/upstream.git" rev-parse HEAD)"
    tag_sha="$(git -C "$FIXTURES/upstream.git" rev-parse "refs/tags/$NET_TAG")"
    [ "$sha" != "$tag_sha" ]

    run_fetch_commit "$sha"
    assert_success
    assert_contains "$output" "==> resolve the cli-rs commit"
    assert_contains "$output" "==> clone $sha"
    assert_contains "$output" "applied: opentui-dynamic-link.patch"
    [ "$(git -C "$WORK/native-src" rev-parse HEAD)" = "$sha" ]
    assert_file_exists "$WORK/native-src/packages/cli-rs/DEV"
    grep -q "NATIVE_COMMIT=$sha" "$WORK/native-source.env"
    grep -q "NATIVE_TAG=''" "$WORK/native-source.env"
}

@test "a previous run's env file pins the dev commit without resolving upstream" {
    make_upstream "$FIXTURES"
    local sha
    sha="$(git -C "$FIXTURES/upstream.git" rev-parse HEAD)"
    run_fetch_commit "$sha"
    assert_success
    : > "$CALLS"

    run env PATH="$STUBS:$PATH" CALLS="$CALLS" \
        NATIVE_SERVER_VERSION=2.5.0 \
        NATIVE_UPSTREAM_URL="file://$FIXTURES/upstream.git" \
        NATIVE_CRATE_BASE_URL="file://$FIXTURES" \
        WORK="$WORK" WORKSPACE="$WORK" \
        bash "$REPO_ROOT/scripts/fetch-native.sh"
    assert_success
    assert_contains "$output" "==> clone $sha"
    assert_contains "$output" "applied: opentui-dynamic-link.patch"
    ! grep -q 'ls-remote' "$CALLS"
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
