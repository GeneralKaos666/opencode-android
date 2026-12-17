# Tests for scripts/build-vendors.sh: plan output, cache-hit staging,
# vendor selection, usage errors, and the missing-toolchain failure mode.
# Each test runs against a scratch REPO_ROOT with dummy natives, so the suite
# never downloads a real native and works on a fresh clone.

load helpers

SCRIPTS="$REPO_ROOT/scripts"

setup() {
    SCRATCH="$BATS_FILE_TMPDIR/scratch-$BATS_TEST_NUMBER"
    rm -rf "$SCRATCH"
    ROOT="$SCRATCH/repo"
    mkdir -p "$ROOT/vendor" "$SCRATCH/empty"
    printf 'fake-lib\n' > "$ROOT/vendor/libopentui-0.5.16-android-aarch64.so"
    printf 'fake-pty\n' > "$ROOT/vendor/librust_pty-0.4.9-android-aarch64.so"
    (cd "$ROOT/vendor" && sha256sum ./*.so | sed 's#  \./#  #' > manifest.txt)
    export ROOT SCRATCH
}

# Offline by construction: VENDORS_BASE_URL points at an empty directory, so a
# fetch miss is exit 3 (unavailable), never a network call.
run_vendors() {
    run env REPO_ROOT="$ROOT" OUT="$SCRATCH/out" WORK="$SCRATCH/work" \
        VENDORS_BASE_URL="file://$SCRATCH/empty" \
        OPENTUI_VERSION=0.5.16 BUN_PTY_VERSION=0.4.9 \
        bash "$SCRIPTS/build-vendors.sh" "$@"
}

@test "--plan reports no builds needed when the cache is warm" {
    run_vendors --plan
    assert_success
    assert_contains "$output" "need_libopentui=false"
    assert_contains "$output" "need_pty=false"
}

@test "--plan with --force reports every selected vendor as needed" {
    run_vendors --plan --force
    assert_success
    assert_contains "$output" "need_libopentui=true"
    assert_contains "$output" "need_pty=true"
}

@test "--plan honours --vendors selection" {
    run_vendors --plan --vendors pty
    assert_success
    assert_contains "$output" "need_libopentui=false"
}

@test "--plan treats a version missing from the manifest as needing a build" {
    run env REPO_ROOT="$ROOT" OUT="$SCRATCH/out" WORK="$SCRATCH/work" \
        VENDORS_BASE_URL="file://$SCRATCH/empty" \
        OPENTUI_VERSION=9.9.9 BUN_PTY_VERSION=0.4.9 \
        bash "$SCRIPTS/build-vendors.sh" --plan
    assert_success
    assert_contains "$output" "need_libopentui=true"
}

@test "--plan fails when a local native does not match the manifest" {
    printf 'tampered\n' > "$ROOT/vendor/libopentui-0.5.16-android-aarch64.so"
    run_vendors --plan
    assert_status 4
}

@test "cache-hit run stages both natives into out/ and touches nothing else" {
    run_vendors
    assert_success
    assert_contains "$output" "libopentui=vendored"
    assert_contains "$output" "pty=vendored"
    assert_file_exists "$SCRATCH/out/libopentui.so"
    assert_file_exists "$SCRATCH/out/librust_pty_arm64.so"
    # The pty daemon comes from upstream's npm platform package, not vendor/.
    assert_file_absent "$SCRATCH/out/opencode-pty"
}

@test "--vendors libopentui stages only the renderer" {
    run_vendors --vendors libopentui
    assert_success
    assert_contains "$output" "libopentui=vendored"
    assert_contains "$output" "pty=skipped"
    assert_file_exists "$SCRATCH/out/libopentui.so"
    assert_file_absent "$SCRATCH/out/opencode-pty"
    assert_file_absent "$SCRATCH/out/librust_pty_arm64.so"
}

@test "unknown vendor names fail with usage" {
    run bash "$SCRIPTS/build-vendors.sh" --vendors bogus
    assert_failure
    assert_contains "$output" "unknown vendor"
}

@test "unknown options fail with usage" {
    run bash "$SCRIPTS/build-vendors.sh" --frobnicate
    assert_failure
    assert_contains "$output" "unknown option"
}

@test "--help prints usage and exits 0" {
    run bash "$SCRIPTS/build-vendors.sh" --help
    assert_success
    assert_contains "$output" "--vendors"
    assert_contains "$output" "--force"
    assert_contains "$output" "--publish"
    assert_not_contains "$output" "set -euo pipefail"
}

@test "runs when invoked without a path from inside scripts/" {
    run bash -c "cd '$SCRIPTS' && bash build-vendors.sh --help"
    assert_success
    assert_contains "$output" "--publish"
}

@test "--force without a toolchain fails before doing anything" {
    # A bin dir with mkdir only: zig/cargo stay hidden on every host, so the
    # pre-check fails deterministically instead of depending on installed tools.
    local bindir="$SCRATCH/nobin"
    mkdir -p "$bindir"
    ln -sf "$(command -v mkdir)" "$bindir/mkdir"
    run env PATH="$bindir" REPO_ROOT="$ROOT" \
        OUT="$SCRATCH/out" WORK="$SCRATCH/work" \
        OPENTUI_VERSION=0.5.16 BUN_PTY_VERSION=0.4.9 \
        "$BASH" "$SCRIPTS/build-vendors.sh" \
        --force --vendors libopentui
    assert_failure
    assert_contains "$output" "zig missing"
}

@test "--publish uploads natives and commits only manifest via signed GraphQL mutation" {
    local root="$SCRATCH/publish-repo"
    local bin="$SCRATCH/publish-bin"
    local ghlog="$SCRATCH/gh.log"
    local payload="$SCRATCH/graphql.json"
    mkdir -p "$root/scripts" "$root/vendor" "$root/out" \
        "$root/ndk/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/include" \
        "$bin"
    cp "$SCRIPTS/build-vendors.sh" "$root/scripts/build-vendors.sh"
    cat > "$root/scripts/build-libopentui-ci.sh" <<'EOF'
#!/usr/bin/env bash
printf 'built-lib\n' > "$OUT/libopentui.so"
EOF
    cat > "$root/scripts/check-elf.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    cat > "$root/scripts/fetch-vendors.sh" <<'EOF'
#!/usr/bin/env bash
exit 3
EOF
    printf '#!/bin/sh\nexit 0\n' > "$bin/zig"
    chmod 755 "$bin/zig" "$root/scripts/build-libopentui-ci.sh" \
        "$root/scripts/check-elf.sh" "$root/scripts/fetch-vendors.sh"

    git init -q -b master "$root"
    git -C "$root" config user.name test
    git -C "$root" config user.email test@example.com
    : > "$root/vendor/manifest.txt"
    git -C "$root" add vendor/manifest.txt
    git -C "$root" commit -qm init
    local base
    base="$(git -C "$root" rev-parse HEAD)"

    cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
if [ "${1:-}" = "release" ] && [ "${2:-}" = "upload" ]; then exit 0; fi
if [ "${1:-}" = "api" ] && [ "${2:-}" = "graphql" ]; then
    cat > "$GH_PAYLOAD"
    printf '%s\n' '{"data":{"createCommitOnBranch":{"commit":{"oid":"1111111111111111111111111111111111111111","url":"https://github.com/example/commit"}}}}'
    exit 0
fi
printf 'unexpected gh: %s\n' "$*" >&2
exit 1
EOF
    chmod 755 "$bin/gh"

    run env PATH="$bin:$PATH" GH_TOKEN=dummy GH_LOG="$ghlog" \
        GH_PAYLOAD="$payload" GITHUB_REPOSITORY=example/repo \
        REPO_ROOT="$root" OUT="$root/out" WORK="$SCRATCH/publish-work" \
        NDK_DIR="$root/ndk" OPENTUI_VERSION=9.9.9 BUN_PTY_VERSION=0.4.9 \
        VENDORS=libopentui VENDORS_BASE_URL="file://$SCRATCH/empty" \
        "$BASH" "$root/scripts/build-vendors.sh" --publish
    assert_success
    assert_contains "$output" "libopentui=built"
    assert_contains "$output" "committed vendor/manifest.txt as 1111111111111111111111111111111111111111"

    # The signed commit lives on GitHub only; no local commit or push happens.
    run git -C "$root" rev-parse HEAD
    assert_contains "$output" "$base"
    run grep -F "libopentui-9.9.9-android-aarch64.so" "$root/vendor/manifest.txt"
    assert_success
    run grep -F "api graphql --input -" "$ghlog"
    assert_success
    run grep -F "release upload vendors" "$ghlog"
    assert_success

    run jq -e --arg repo example/repo --arg branch master --arg oid "$base" \
        --rawfile manifest "$root/vendor/manifest.txt" '
        .variables.input.branch.repositoryNameWithOwner == $repo and
        .variables.input.branch.branchName == $branch and
        .variables.input.expectedHeadOid == $oid and
        .variables.input.fileChanges.additions[0].path == "vendor/manifest.txt" and
        .variables.input.fileChanges.additions[0].contents == ($manifest | @base64) and
        (.query | contains("createCommitOnBranch")) and
        .variables.input.message.headline ==
            "vendor libopentui 9.9.9 android-aarch64 (CI-built)"
    ' "$payload"
    assert_success
}
