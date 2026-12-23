#!/usr/bin/env bash
# Fetch upstream's Rust TUI (`packages/cli-rs`) at the resolved dev commit or
# release tag into $WORK/native-src and make it link OpenTUI's shared library.
#
# The commit/tag and server version come from the environment, from a previous
# run's $WORK/native-source.env, or from scripts/native-source.sh (which runs
# `git ls-remote`, the GitHub API and reads a release body). The resolved
# values are written back to that file only after the tree is ready, so a
# failed run never pins a bad source for the next one.
#
# The checkout is shallow at the exact commit or tag, reset and cleaned, so
# every run starts from the pinned tree. patches/opentui-dynamic-link.patch
# then:
#   * turns off opentui's default `static` feature, so opentui-sys links
#     libopentui.so (via OPENTUI_LIB_DIR) and exports DEP_OPENTUI_LIB_DIR
#     instead of copying libopentui.a;
#   * adds the aarch64-linux-android row that opentui-sys's build script lacks;
#   * teaches opentui its Android libc spellings (`__errno`, the close_range
#     syscall, `ptsname_r`) where it assumed Linux;
#   * points `[patch.crates-io]` at both vendored copies.
# patches/cli-rs-android-tls.patch then gates the desktop-only
# `Verifier::new_with_extra_roots` path for Android, where
# rustls-platform-verifier 0.7 exposes only `Verifier::new`.
# The script then drops the registry source and checksum from the Cargo.lock
# entries for both crates, because a path override carries neither and
# `cargo build --locked` rejects a lock that still names the registry.
#
# The feature switch is global, not per target: the fetched tree now needs a
# shared OpenTUI library for every target, not just Android. CI only builds
# aarch64-linux-android.
#
# The patch edits the crates, so the script stages them first: each crate's
# version and sha256 come from the checkout's Cargo.lock, never from a
# hardcoded pin; both are validated before they reach a path or a URL. A stale
# patch is fatal and names itself. `git apply --3way` cannot succeed for the
# crate-internal pre-images (vendor/opentui*/...), which have no blob in the
# checkout's object database; the `patch --fuzz=3` path is the expected
# escalation when upstream moves the files.
#
# Env: WORKSPACE (repo root), WORK (default $WORKSPACE/work),
#      NATIVE_TAG, NATIVE_COMMIT, NATIVE_VERSION, NATIVE_SERVER_VERSION (see
#      scripts/native-source.sh), NATIVE_UPSTREAM_URL, NATIVE_CRATE_BASE_URL.
#
# --verify-only checks an existing $WORK/native-src without fetching, cloning or
# patching: exit 0 only when the tree carries the dynamic-link patch (feature
# switch, path overrides, Android TARGETS row and opentui libc hunks), the
# Android TLS gate when the tree calls new_with_extra_roots, and the rewritten
# lock. The build script uses it to reject a stale tree before cargo sees an
# unrelated error.
set -euo pipefail

case "${BASH_SOURCE[0]}" in
    */*) SELF_DIR="${BASH_SOURCE[0]%/*}" ;;
    *) SELF_DIR="." ;;
esac
REPO_ROOT="${REPO_ROOT:-$(cd "$SELF_DIR/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$REPO_ROOT}"
WORK="${WORK:-$WORKSPACE/work}"
SRC="$WORK/native-src"
ENV_FILE="$WORK/native-source.env"
PATCH="$REPO_ROOT/patches/opentui-dynamic-link.patch"
TLS_PATCH="$REPO_ROOT/patches/cli-rs-android-tls.patch"
UPSTREAM_URL="${NATIVE_UPSTREAM_URL:-https://github.com/anomalyco/opencode.git}"
CRATE_BASE_URL="${NATIVE_CRATE_BASE_URL:-https://static.crates.io}"

die() {
    echo "fetch-native: $*" >&2
    exit 1
}

patch_failed() {
    echo "patch failed: $(basename "$1") (context changed; regenerate it against the new tag)" >&2
    exit 1
}

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

VERIFY_ONLY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --verify-only) VERIFY_ONLY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "fetch-native: unknown option: $1" >&2; exit 2 ;;
    esac
done

# The effect checks live here so --verify-only and a completed fetch agree on
# what "patched" means. Each message names the missing piece.
lock_block() {
    awk -v name="$1" '
        $0 == "name = \"" name "\"" { found = 1 }
        found { print }
        found && /^$/ { exit }
    ' "$2"
}

targets_block() {
    awk '/^const TARGETS:/ { sys = 1 } sys { print } sys && /^\];/ { exit }' "$1"
}

# The body of [patch.crates-io], so an override outside it (or commented out)
# does not pass for the real thing.
patch_block() {
    awk '
        /^\[patch\.crates-io\]$/ { inside = 1; next }
        inside && /^\[/ { exit }
        inside { print }
    ' "$1"
}

# The line above a needle must be its cfg gate: presence alone let a reverted
# gate pass --verify-only.
cfg_near() {
    local context
    context="$(grep -B"$4" -F "$2" "$1")" || return 1
    grep -qF "$3" <<< "$context"
}

cfg_before() {
    cfg_near "$1" "$2" "$3" 1
}

verify_tree() {
    local cli="$SRC/packages/cli-rs" build lock targets entry crate version vendor_version
    local patches term pty transport
    build="$cli/vendor/opentui-sys/build.rs"
    lock="$cli/Cargo.lock"
    term="$cli/vendor/opentui/src/term/unix.rs"
    pty="$cli/vendor/opentui/src/pty/unix.rs"
    transport="$cli/crates/api/src/transport.rs"
    [ -f "$cli/Cargo.toml" ] || die "missing $cli/Cargo.toml (no fetched tree?)"
    patches="$(patch_block "$cli/Cargo.toml")"
    [ -f "$lock" ] || die "missing $lock"
    for crate in opentui opentui-sys; do
        [ -d "$cli/vendor/$crate" ] || die "missing $cli/vendor/$crate (staged crate)"
        [ -f "$cli/vendor/$crate/Cargo.toml" ] || die "missing $cli/vendor/$crate/Cargo.toml"
    done
    [ -f "$build" ] || die "missing $build (staged crate)"
    [ -f "$term" ] || die "missing vendored opentui term/unix.rs"
    [ -f "$pty" ] || die "missing vendored opentui pty/unix.rs"
    grep -q 'default-features = false, features = \["tokio", "tree-sitter"\]' "$cli/Cargo.toml" ||
        die "Cargo.toml still enables opentui's static feature"
    for crate in opentui opentui-sys; do
        grep -qxF "$crate = { path = \"vendor/$crate\" }" <<< "$patches" ||
            die "Cargo.toml [patch.crates-io] has no uncommented $crate = { path = \"vendor/$crate\" }"
    done
    targets="$(targets_block "$build")"
    grep -qF '("aarch64-linux-android", "aarch64-linux-android", "libopentui.so", "android-arm64"),' \
        <<< "$targets" ||
        die "vendored opentui-sys TARGETS has no aarch64-linux-android row"
    cfg_before "$term" 'use libc::__errno as errno_location;' '#[cfg(target_os = "android")]' ||
        die "vendored opentui term/unix.rs has no Android errno binding"
    cfg_before "$term" 'libc::raise(libc::SIGTSTP)' \
        '#[cfg(any(target_os = "linux", target_os = "android"))]' ||
        die "vendored opentui term/unix.rs still gates raise(SIGTSTP) to Linux only"
    cfg_near "$pty" 'let closed = libc::syscall(libc::SYS_close_range, 3u32, u32::MAX, 1u32 << 2)' \
        '#[cfg(target_os = "android")]' 2 ||
        die "vendored opentui pty/unix.rs has no Android close_range call"
    grep -qF 'libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit)' "$pty" ||
        die "vendored opentui pty/unix.rs has no close_range fallback limit"
    cfg_before "$pty" 'for fd in 3..libc::getdtablesize()' \
        '#[cfg(all(not(target_os = "linux"), not(target_os = "android")))]' ||
        die "vendored opentui pty/unix.rs still uses getdtablesize on Android"
    cfg_before "$pty" 'libc::ptsname_r(master, name.as_mut_ptr(), name.len())' \
        '#[cfg(any(target_os = "linux", target_os = "android"))]' ||
        die "vendored opentui pty/unix.rs still gates ptsname_r to Linux only"
    if [ -f "$transport" ] && grep -qF 'new_with_extra_roots' "$transport"; then
        cfg_near "$transport" \
            'rustls_platform_verifier::Verifier::new_with_extra_roots(extra, self.provider.clone())' \
            '#[cfg(not(target_os = "android"))]' 2 ||
            die "crates/api/src/transport.rs calls new_with_extra_roots without a non-Android gate"
        grep -qF 'ignoring NODE_EXTRA_CA_CERTS on Android' "$transport" ||
            die "crates/api/src/transport.rs has no Android NODE_EXTRA_CA_CERTS fallback"
    fi
    for crate in opentui opentui-sys; do
        entry="$(lock_block "$crate" "$lock")"
        [ -n "$entry" ] || die "Cargo.lock has no $crate entry"
        if grep -qE '^(source|checksum) = ' <<< "$entry"; then
            die "$crate lock entry still names the registry"
        fi
        version="$(sed -n 's/^version = "\(.*\)"$/\1/p' <<< "$entry")"
        version="${version%%$'\n'*}"
        vendor_version="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$cli/vendor/$crate/Cargo.toml")"
        vendor_version="${vendor_version%%$'\n'*}"
        [ "$vendor_version" = "$version" ] ||
            die "vendor/$crate is version $vendor_version but Cargo.lock pins $version"
    done
}

if [ "$VERIFY_ONLY" = 1 ]; then
    verify_tree
    echo "==> native tree verified: $SRC"
    exit 0
fi

mkdir -p "$WORK"

# Environment first, then a previous run's pin for whatever the environment did
# not set: sourcing must not overwrite an explicit source or server override.
tag_env="${NATIVE_TAG-}"
commit_env="${NATIVE_COMMIT-}"
version_env="${NATIVE_VERSION-}"
server_env="${NATIVE_SERVER_VERSION-}"
if [ -n "$tag_env" ] && [ -n "$commit_env" ]; then
    die "set only one of NATIVE_TAG or NATIVE_COMMIT"
fi
NATIVE_TAG="${NATIVE_TAG:-}"
NATIVE_COMMIT="${NATIVE_COMMIT:-}"
NATIVE_VERSION="${NATIVE_VERSION:-}"
NATIVE_SERVER_VERSION="${NATIVE_SERVER_VERSION:-}"
if [ -f "$ENV_FILE" ]; then
    # shellcheck disable=SC1090  # path is built from $WORK, not a fixed file
    . "$ENV_FILE"
fi
NATIVE_TAG="${NATIVE_TAG:-}"
NATIVE_COMMIT="${NATIVE_COMMIT:-}"
NATIVE_VERSION="${NATIVE_VERSION:-}"
NATIVE_SERVER_VERSION="${NATIVE_SERVER_VERSION:-}"
if [ -n "$tag_env" ]; then NATIVE_TAG="$tag_env"; NATIVE_COMMIT=""; fi
if [ -n "$commit_env" ]; then NATIVE_COMMIT="$commit_env"; NATIVE_TAG=""; fi
[ -z "$version_env" ] || NATIVE_VERSION="$version_env"
[ -z "$server_env" ] || NATIVE_SERVER_VERSION="$server_env"
# native-source.sh runs as a child, so the resolved pin must reach it.
export NATIVE_TAG NATIVE_COMMIT NATIVE_VERSION NATIVE_SERVER_VERSION

if [ -n "$NATIVE_TAG" ]; then
    echo "==> resolve the cli-rs tag"
else
    echo "==> resolve the cli-rs commit"
fi
# The status is lost inside a command substitution, so capture before eval.
src="$(bash "$REPO_ROOT/scripts/native-source.sh")" || exit 1
eval "$src"

if [ -n "${NATIVE_TAG:-}" ]; then
    SOURCE_LABEL="$NATIVE_TAG"
    echo "==> clone $NATIVE_TAG"
    if [ -d "$SRC/.git" ]; then
        git -C "$SRC" fetch -q --depth 1 origin "refs/tags/$NATIVE_TAG"
        git -C "$SRC" checkout -q -f --detach FETCH_HEAD
    else
        mkdir -p "$SRC"
        git -c advice.detachedHead=false clone -q --depth 1 --branch "$NATIVE_TAG" \
            "$UPSTREAM_URL" "$SRC"
    fi
else
    SOURCE_LABEL="$NATIVE_COMMIT"
    echo "==> clone $NATIVE_COMMIT"
    if [ -d "$SRC/.git" ]; then
        git -C "$SRC" fetch -q --depth 1 origin "$NATIVE_COMMIT"
        git -C "$SRC" checkout -q -f --detach FETCH_HEAD
    else
        mkdir -p "$SRC"
        git -C "$SRC" init -q
        git -C "$SRC" remote add origin "$UPSTREAM_URL"
        git -C "$SRC" fetch -q --depth 1 origin "$NATIVE_COMMIT"
        git -C "$SRC" -c advice.detachedHead=false checkout -q -f --detach FETCH_HEAD
    fi
    HEAD_COMMIT="$(git -C "$SRC" rev-parse HEAD)"
    [ "$HEAD_COMMIT" = "$NATIVE_COMMIT" ] ||
        die "checked out $HEAD_COMMIT, expected $NATIVE_COMMIT"
fi
# A re-run must start from the pinned tree, not from a previous patch pass.
git -C "$SRC" reset -q --hard
git -C "$SRC" clean -qfd

# From here on a failure must not leave a half-patched tree (or a stripped
# Cargo.lock) behind: the next run would start from it. Keep the crate cache in
# $WORK; only the checkout is restored.
cleanup_tree() {
    git -C "$SRC" reset -q --hard >/dev/null 2>&1 || true
    git -C "$SRC" clean -qfd >/dev/null 2>&1 || true
}

on_exit() {
    local status=$?
    if [ "$status" -ne 0 ]; then
        echo "fetch-native: restoring $SRC" >&2
        cleanup_tree
    fi
    return "$status"
}
trap on_exit EXIT

# A crate's version and checksum as the checkout pins them. Paragraph mode
# splits Cargo.lock on blank lines, so each record is one package block.
crate_record() {
    awk -v want="$1" '
        BEGIN { RS = "" }
        {
            name = ""; version = ""; checksum = ""
            n = split($0, line, "\n")
            for (i = 1; i <= n; i++) {
                if (line[i] == "name = \"" want "\"") name = want
                else if (line[i] ~ /^version = "/) version = line[i]
                else if (line[i] ~ /^checksum = "/) checksum = line[i]
            }
            if (name != "") { print version; print checksum; exit }
        }
    ' "$2"
}

stage_crate() {
    local name="$1" lock="$SRC/packages/cli-rs/Cargo.lock" record ver sha crate part dir
    [ -f "$lock" ] || die "no Cargo.lock at $lock (is $SOURCE_LABEL a cli-rs source?)"
    record="$(crate_record "$name" "$lock")"
    ver="$(printf '%s\n' "$record" | sed -n '1s/^version = "\(.*\)"$/\1/p')"
    sha="$(printf '%s\n' "$record" | sed -n '2s/^checksum = "\(.*\)"$/\1/p')"
    [ -n "$ver" ] || die "no $name version in $lock"
    # A missing checksum means the lock was already patched or edited; the reset
    # above should make that impossible.
    [ -n "$sha" ] || die "no $name checksum in $lock (dirty Cargo.lock?)"
    # The tag is upstream data: never let it shape a path, a URL or `mv -f`.
    [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$ ]] ||
        die "invalid $name version in $lock: $ver"
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] ||
        die "invalid $name checksum in $lock: $sha"

    crate="$WORK/$name-${ver}.crate"
    if [ ! -f "$crate" ] || ! printf '%s  %s\n' "$sha" "$crate" | sha256sum -c - >/dev/null 2>&1; then
        echo "==> stage $name $ver"
        part="$crate.part"
        rm -f "$part"
        # Bounded timeouts: a stalled peer must fail, not hang the fetch.
        if ! curl -fsSL --connect-timeout 10 --max-time 300 --retry 2 --retry-delay 2 \
            "$CRATE_BASE_URL/crates/$name/$name-${ver}.crate" -o "$part"; then
            rm -f "$part"
            die "cannot download $name $ver from $CRATE_BASE_URL"
        fi
        if ! printf '%s  %s\n' "$sha" "$part" | sha256sum -c - >/dev/null 2>&1; then
            rm -f "$part"
            die "$name $ver does not match the checksum in $lock"
        fi
        mv -f "$part" "$crate"
    fi

    # The patch edits these crates, so they must be present and untracked (the
    # checkout's own tree is untouched by the vendored copies).
    dir="$SRC/packages/cli-rs/vendor/$name"
    rm -rf "$dir"
    mkdir -p "$dir"
    tar -xzf "$crate" -C "$dir" --strip-components=1
}

stage_crate opentui
stage_crate opentui-sys

# Cargo records a path override without a registry source or checksum. Without
# this the lock still names the registry and `cargo build --locked` refuses to
# build the patched workspace. It runs after the patch, so a failed patch never
# leaves the lock stripped.
drop_lock_source() {
    local lock="$1" tmp="$1.tmp"
    awk '
        /^\[\[package\]\]$/ { drop = 0; print; next }
        /^name = "opentui"$/ || /^name = "opentui-sys"$/ { drop = 1; print; next }
        drop && /^source = / { next }
        drop && /^checksum = / { next }
        { if (drop && $0 == "") drop = 0; print }
    ' "$lock" > "$tmp"
    mv -f "$tmp" "$lock"
}

apply_patch() {
    local dir="$1" patch="$2" name
    name="$(basename "$patch")"
    if git -C "$dir" apply --reverse --check "$patch" >/dev/null 2>&1; then
        echo "already applied: $name"
        return
    fi
    # Exact context first: the normal path, and the only one that guarantees the
    # tree matches the patch byte for byte.
    if git -C "$dir" apply --check "$patch" >/dev/null 2>&1; then
        git -C "$dir" apply "$patch"
        echo "applied: $name"
        return
    fi
    # Upstream moved lines: let git merge the hunks against the pre-image blobs.
    # A crate-internal pre-image has no blob in this checkout, so this path
    # normally fails and the fuzz branch below is the expected escalation.
    if git -C "$dir" apply --3way --check "$patch" >/dev/null 2>&1; then
        git -C "$dir" apply --3way "$patch" >/dev/null
        echo "applied (3way): $name"
        return
    fi
    # Last resort: tolerate shifted context. A dry run first, so a stale patch
    # never leaves a half-patched checkout behind.
    if patch -d "$dir" -p1 -N -s --fuzz=3 --dry-run < "$patch" >/dev/null 2>&1; then
        patch -d "$dir" -p1 -N -s --fuzz=3 --no-backup-if-mismatch < "$patch"
        echo "applied (fuzz): $name"
        return
    fi
    patch_failed "$patch"
}

apply_patch "$SRC" "$PATCH"

# Older cli-rs tags predate NODE_EXTRA_CA_CERTS and do not call
# new_with_extra_roots; the TLS patch is only needed when that call exists.
TRANSPORT="$SRC/packages/cli-rs/crates/api/src/transport.rs"
if [ -f "$TRANSPORT" ] && grep -qF 'new_with_extra_roots' "$TRANSPORT"; then
    apply_patch "$SRC" "$TLS_PATCH"
else
    echo "not needed: $(basename "$TLS_PATCH") (tree has no new_with_extra_roots call)"
fi

drop_lock_source "$SRC/packages/cli-rs/Cargo.lock"

# The effect checks are shared with --verify-only (defined above): the Android
# row must sit inside the TARGETS array, the manifest must carry the path
# override, and the lock entry must look like Cargo's own output for a path
# dependency.
verify_tree

# Written only once the tree is good: a failed run must not pin a bad tag for
# the next one.
{
    printf 'NATIVE_TAG=%q\n' "${NATIVE_TAG:-}"
    printf 'NATIVE_COMMIT=%q\n' "${NATIVE_COMMIT:-}"
    printf 'NATIVE_VERSION=%q\n' "$NATIVE_VERSION"
    printf 'NATIVE_SERVER_VERSION=%q\n' "$NATIVE_SERVER_VERSION"
} > "$ENV_FILE"

echo "==> native tree ready: $SRC"
