# Manifest + ELF-gate tests for the vendored Android natives.
# vendor/manifest.txt pins the SHA-256 of every native (current and archived);
# check-elf.sh is the same gate build-daily.yml runs inline during builds.

load helpers

# No native is committed, so the ELF arrays must collapse to empty instead of
# holding unmatched glob strings on a fresh clone.
shopt -s nullglob

MANIFEST="$REPO_ROOT/vendor/manifest.txt"

# The shipped natives (globs deliberately exclude *.sha256 sidecars).
VENDORED=(
    "$REPO_ROOT"/vendor/libopentui-*android-aarch64.so
    "$REPO_ROOT"/vendor/librust_pty-*android-aarch64.so
    "$REPO_ROOT"/vendor/opencode-pty-*android-aarch64
)

require_elf_tools() {
    local c
    for c in readelf greadelf llvm-readelf; do
        command -v "$c" >/dev/null 2>&1 && return 0
    done
    skip "readelf missing — Termux: pkg install binutils; CI: apt install binutils"
}

@test "manifest entries are well-formed sha256sum lines" {
    [ -f "$MANIFEST" ]
    run awk 'NF != 2 || length($1) != 64 { print; bad=1 } END { exit bad }' "$MANIFEST"
    assert_success
}

@test "every vendored native matches its manifest entry" {
    local f base missing=0
    while IFS= read -r f; do
        base="$(basename "$f")"
        grep -qF "  $base" "$MANIFEST" || { echo "no manifest entry: $base"; missing=1; continue; }
        (cd "$REPO_ROOT/vendor" && grep -F "  $base" manifest.txt | sha256sum -c -) || missing=1
    done < <(find "$REPO_ROOT/vendor" -name '*-android-aarch64*' ! -name '*.sha256' -print)
    [ "$missing" -eq 0 ]
}

@test "vendor/ carries no checksum sidecars" {
    run bash -c "ls '$REPO_ROOT'/vendor/*.sha256 2>/dev/null"
    assert_failure
}

@test "vendored natives are bionic aarch64 ELFs — no glibc, no musl, no errno shim" {
    [ ${#VENDORED[@]} -gt 0 ] || skip "no natives present"
    require_elf_tools
    run bash "$REPO_ROOT/scripts/check-elf.sh" \
        --no-glibc --no-musl --no-errno-location --arch aarch64 "${VENDORED[@]}"
    assert_success
    assert_contains "$output" "all gates passed"
}

@test "check-elf rejects a wrong architecture" {
    [ ${#VENDORED[@]} -gt 0 ] || skip "no natives present"
    require_elf_tools
    run bash "$REPO_ROOT/scripts/check-elf.sh" --arch armv7 "${VENDORED[0]}"
    assert_failure
    assert_contains "$output" "wrong ELF machine"
}

@test "check-elf rejects non-ELF input" {
    require_elf_tools
    run bash "$REPO_ROOT/scripts/check-elf.sh" --no-glibc "$REPO_ROOT/vendor/README.md"
    assert_failure
    assert_contains "$output" "not an ELF file"
}

# ── staging destination (scripts/build-vendors.sh) ─────────────────────
# A throw-away checkout with dummy natives pinned by its own manifest, so the
# staging tests never download anything and never touch the real vendor/.

make_vendor_scratch() {
    VENDOR_ROOT="$BATS_TEST_TMPDIR/vendor-repo"
    local v
    mkdir -p "$VENDOR_ROOT/vendor" "$BATS_TEST_TMPDIR/vendor-empty"
    for v in 0.9.13 0.9.15; do
        printf 'dummy libopentui %s\n' "$v" \
            > "$VENDOR_ROOT/vendor/libopentui-${v}-android-aarch64.so"
    done
    printf 'dummy rust_pty\n' > "$VENDOR_ROOT/vendor/librust_pty-0.4.11-android-aarch64.so"
    (cd "$VENDOR_ROOT/vendor" && sha256sum ./*.so | sed 's#  \./#  #' > manifest.txt)
}

# Offline by construction: VENDORS_BASE_URL points at an empty directory, so a
# fetch miss is exit 3 (unavailable), never a network call. Extra args are
# passed to `env` (e.g. OUT_LIB=...) after the version.
stage_vendor() {
    local version="$1"
    shift
    run env REPO_ROOT="$VENDOR_ROOT" OUT="$BATS_TEST_TMPDIR/vendor-out" \
        WORK="$BATS_TEST_TMPDIR/vendor-work" VENDORS=libopentui \
        VENDORS_BASE_URL="file://$BATS_TEST_TMPDIR/vendor-empty" \
        OPENTUI_VERSION="$version" "$@" \
        bash "$REPO_ROOT/scripts/build-vendors.sh"
}

@test "build-vendors stages libopentui at out/libopentui.so by default" {
    make_vendor_scratch
    stage_vendor 0.9.15
    assert_success
    assert_contains "$output" "libopentui=vendored"
    assert_file_exists "$BATS_TEST_TMPDIR/vendor-out/libopentui.so"
}

@test "build-vendors OUT_LIB redirects the staged copy" {
    make_vendor_scratch
    stage_vendor 0.9.15 "OUT_LIB=$BATS_TEST_TMPDIR/stage/0.9.15/libopentui.so"
    assert_success
    assert_contains "$output" "libopentui=vendored"
    assert_file_exists "$BATS_TEST_TMPDIR/stage/0.9.15/libopentui.so"
    assert_file_absent "$BATS_TEST_TMPDIR/vendor-out/libopentui.so"
}

@test "build-vendors stages 0.9.13 and 0.9.15 side by side in one checkout" {
    make_vendor_scratch
    stage_vendor 0.9.13 "OUT_LIB=$BATS_TEST_TMPDIR/stage/0.9.13/libopentui.so"
    assert_success
    stage_vendor 0.9.15 "OUT_LIB=$BATS_TEST_TMPDIR/stage/0.9.15/libopentui.so"
    assert_success
    run cmp -s "$BATS_TEST_TMPDIR/stage/0.9.13/libopentui.so" \
        "$BATS_TEST_TMPDIR/stage/0.9.15/libopentui.so"
    assert_failure # distinct natives, not one file staged twice
    run cat "$BATS_TEST_TMPDIR/stage/0.9.13/libopentui.so"
    assert_contains "$output" "0.9.13"
    run cat "$BATS_TEST_TMPDIR/stage/0.9.15/libopentui.so"
    assert_contains "$output" "0.9.15"
}
