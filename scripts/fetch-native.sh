#!/usr/bin/env bash
# Fetch upstream's Rust TUI (`packages/cli-rs`) at the resolved `cli-rs` tag
# into $WORK/native-src and make it link OpenTUI's shared library.
#
# The tag and the bundled server version come from the environment, from a
# previous run's $WORK/native-source.env, or from scripts/native-source.sh
# (which runs `git ls-remote` and reads the release body). The resolved values
# are written back to that file only after the tree is ready, so a failed run
# never pins its tag for the next one.
#
# The checkout is a shallow clone at the tag, reset and cleaned, so every run
# starts from the pinned tree. patches/opentui-dynamic-link.patch then:
#   * turns off opentui's default `static` feature, so opentui-sys links
#     libopentui.so (via OPENTUI_LIB_DIR) and exports DEP_OPENTUI_LIB_DIR
#     instead of copying libopentui.a;
#   * adds the aarch64-linux-android row that opentui-sys 0.9.15's build script
#     lacks, and points `[patch.crates-io]` at that vendored copy.
# The script then drops the registry source and checksum from opentui-sys'
# Cargo.lock entry, because a path override carries neither and
# `cargo build --locked` rejects a lock that still names the registry.
#
# The feature switch is global, not per target: the fetched tree now needs a
# shared OpenTUI library for every target, not just Android. CI only builds
# aarch64-linux-android.
#
# The patch edits the crate, so the script stages it first: the crate version
# and its sha256 come from the checkout's Cargo.lock, never from a hardcoded
# pin; both are validated before they reach a path or a URL. A stale patch is
# fatal and names itself. `git apply --3way` cannot succeed here, because the
# crate-internal pre-image (vendor/opentui-sys/build.rs) has no blob in the
# checkout's object database; the `patch --fuzz=3` path is the expected
# escalation when upstream moves the table.
#
# Env: WORKSPACE (repo root), WORK (default $WORKSPACE/work),
#      NATIVE_TAG, NATIVE_SERVER_VERSION (see scripts/native-source.sh),
#      NATIVE_UPSTREAM_URL, NATIVE_CRATE_BASE_URL.
#
# --verify-only checks an existing $WORK/native-src without fetching, cloning or
# patching: exit 0 only when the tree carries the dynamic-link patch (feature
# switch, path override, Android TARGETS row) and the rewritten lock. The build
# script uses it to reject a stale tree before cargo sees an unrelated error.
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
    awk '/^name = "opentui-sys"$/ { sys = 1 } sys { print } sys && /^$/ { exit }' "$1"
}

targets_block() {
    awk '/^const TARGETS:/ { sys = 1 } sys { print } sys && /^\];/ { exit }' "$1"
}

verify_tree() {
    local cli="$SRC/packages/cli-rs" build lock targets lock_entry
    build="$cli/vendor/opentui-sys/build.rs"
    lock="$cli/Cargo.lock"
    [ -f "$cli/Cargo.toml" ] || die "missing $cli/Cargo.toml (no fetched tree?)"
    [ -d "$cli/vendor/opentui-sys" ] || die "missing $cli/vendor/opentui-sys (staged crate)"
    [ -f "$build" ] || die "missing $build (staged crate)"
    [ -f "$lock" ] || die "missing $lock"
    grep -q 'default-features = false, features = \["tokio", "tree-sitter"\]' "$cli/Cargo.toml" ||
        die "Cargo.toml still enables opentui's static feature"
    grep -qF 'opentui-sys = { path = "vendor/opentui-sys" }' "$cli/Cargo.toml" ||
        die "Cargo.toml has no opentui-sys path override"
    targets="$(targets_block "$build")"
    grep -qF '("aarch64-linux-android", "aarch64-linux-android", "libopentui.so", "android-arm64"),' \
        <<< "$targets" ||
        die "vendored opentui-sys TARGETS has no aarch64-linux-android row"
    lock_entry="$(lock_block "$lock")"
    [ -n "$lock_entry" ] || die "Cargo.lock has no opentui-sys entry"
    if grep -qE '^(source|checksum) = ' <<< "$lock_entry"; then
        die "opentui-sys lock entry still names the registry"
    fi
}

if [ "$VERIFY_ONLY" = 1 ]; then
    verify_tree
    echo "==> native tree verified: $SRC"
    exit 0
fi

mkdir -p "$WORK"

# Environment first, then a previous run's pin for whatever the environment did
# not set: sourcing must not overwrite an explicit NATIVE_TAG/NATIVE_SERVER_VERSION.
tag_env="${NATIVE_TAG-}"
server_env="${NATIVE_SERVER_VERSION-}"
if [ -f "$ENV_FILE" ]; then
    # shellcheck disable=SC1090  # path is built from $WORK, not a fixed file
    . "$ENV_FILE"
fi
[ -z "$tag_env" ] || NATIVE_TAG="$tag_env"
[ -z "$server_env" ] || NATIVE_SERVER_VERSION="$server_env"
# native-source.sh runs as a child, so the resolved pin must reach it.
export NATIVE_TAG NATIVE_SERVER_VERSION

echo "==> resolve the cli-rs tag"
# The status is lost inside a command substitution, so capture before eval.
src="$(bash "$REPO_ROOT/scripts/native-source.sh")" || exit 1
eval "$src"

echo "==> clone $NATIVE_TAG"
if [ -d "$SRC/.git" ]; then
    git -C "$SRC" fetch -q --depth 1 origin "refs/tags/$NATIVE_TAG"
    git -C "$SRC" checkout -q -f --detach FETCH_HEAD
else
    mkdir -p "$SRC"
    git -c advice.detachedHead=false clone -q --depth 1 --branch "$NATIVE_TAG" \
        "$UPSTREAM_URL" "$SRC"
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

# opentui-sys' version and checksum as the checkout pins them. Paragraph mode
# splits Cargo.lock on blank lines, so each record is one package block.
sys_record() {
    awk '
        BEGIN { RS = "" }
        {
            name = ""; version = ""; checksum = ""
            n = split($0, line, "\n")
            for (i = 1; i <= n; i++) {
                if (line[i] == "name = \"opentui-sys\"") name = "opentui-sys"
                else if (line[i] ~ /^version = "/) version = line[i]
                else if (line[i] ~ /^checksum = "/) checksum = line[i]
            }
            if (name != "") { print version; print checksum; exit }
        }
    ' "$1"
}

stage_opentui_sys() {
    local lock="$SRC/packages/cli-rs/Cargo.lock" record ver sha crate part dir
    [ -f "$lock" ] || die "no Cargo.lock at $lock (is $NATIVE_TAG a cli-rs tag?)"
    record="$(sys_record "$lock")"
    ver="$(printf '%s\n' "$record" | sed -n '1s/^version = "\(.*\)"$/\1/p')"
    sha="$(printf '%s\n' "$record" | sed -n '2s/^checksum = "\(.*\)"$/\1/p')"
    [ -n "$ver" ] || die "no opentui-sys version in $lock"
    # A missing checksum means the lock was already patched or edited; the reset
    # above should make that impossible.
    [ -n "$sha" ] || die "no opentui-sys checksum in $lock (dirty Cargo.lock?)"
    # The tag is upstream data: never let it shape a path, a URL or `mv -f`.
    [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$ ]] ||
        die "invalid opentui-sys version in $lock: $ver"
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] ||
        die "invalid opentui-sys checksum in $lock: $sha"

    crate="$WORK/opentui-sys-${ver}.crate"
    if [ ! -f "$crate" ] || ! printf '%s  %s\n' "$sha" "$crate" | sha256sum -c - >/dev/null 2>&1; then
        echo "==> stage opentui-sys $ver"
        part="$crate.part"
        rm -f "$part"
        # Bounded timeouts: a stalled peer must fail, not hang the fetch.
        if ! curl -fsSL --connect-timeout 10 --max-time 300 --retry 2 --retry-delay 2 \
            "$CRATE_BASE_URL/crates/opentui-sys/opentui-sys-${ver}.crate" -o "$part"; then
            rm -f "$part"
            die "cannot download opentui-sys $ver from $CRATE_BASE_URL"
        fi
        if ! printf '%s  %s\n' "$sha" "$part" | sha256sum -c - >/dev/null 2>&1; then
            rm -f "$part"
            die "opentui-sys $ver does not match the checksum in $lock"
        fi
        mv -f "$part" "$crate"
    fi

    # The patch edits this crate's build script, so it must be present and
    # untracked (the checkout's own tree is untouched by the vendored copy).
    dir="$SRC/packages/cli-rs/vendor/opentui-sys"
    rm -rf "$dir"
    mkdir -p "$dir"
    tar -xzf "$crate" -C "$dir" --strip-components=1
}

stage_opentui_sys

# Cargo records a path override without a registry source or checksum. Without
# this the lock still names the registry and `cargo build --locked` refuses to
# build the patched workspace. It runs after the patch, so a failed patch never
# leaves the lock stripped.
drop_lock_source() {
    local lock="$1" tmp="$1.tmp"
    awk '
        /^\[\[package\]\]$/ { sys = 0; print; next }
        /^name = "opentui-sys"$/ { sys = 1; print; next }
        sys && /^source = / { next }
        sys && /^checksum = / { next }
        { if (sys && $0 == "") sys = 0; print }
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

drop_lock_source "$SRC/packages/cli-rs/Cargo.lock"

# The effect checks are shared with --verify-only (defined above): the Android
# row must sit inside the TARGETS array, the manifest must carry the path
# override, and the lock entry must look like Cargo's own output for a path
# dependency.
verify_tree

# Written only once the tree is good: a failed run must not pin a bad tag for
# the next one.
{
    printf 'NATIVE_TAG=%q\n' "$NATIVE_TAG"
    printf 'NATIVE_VERSION=%q\n' "$NATIVE_VERSION"
    printf 'NATIVE_SERVER_VERSION=%q\n' "$NATIVE_SERVER_VERSION"
} > "$ENV_FILE"

echo "==> native tree ready: $SRC"
