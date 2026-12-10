#!/usr/bin/env bats
# Offline coverage for scripts/native-source.sh: every upstream lookup is
# either overridden, served by a fake `git`/`gh`/`curl` on PATH, or left to
# fail on purpose, so the suite never touches the network.

load helpers

setup() {
    STUBS="$BATS_TEST_TMPDIR/stubs"
    FIXTURES="$BATS_TEST_TMPDIR/fixtures"
    mkdir -p "$STUBS" "$FIXTURES"
    # Defaults fail loudly: a test that forgets an override cannot reach
    # GitHub, it dies on the stub instead.
    write_stub gh 'echo "gh-stub: unexpected call: $*" >&2; exit 1'
    write_stub curl 'echo "curl-stub: unexpected call: $*" >&2; exit 22'
    write_stub git 'echo "git-stub: unexpected call: $*" >&2; exit 1'
    unset NATIVE_TAG NATIVE_VERSION NATIVE_SERVER_VERSION NATIVE_ALLOW_NPM_FALLBACK
}

write_stub() {
    printf '#!%s\n%s\n' "$(command -v sh)" "$2" > "$STUBS/$1"
    chmod 755 "$STUBS/$1"
}

# Fake `gh` serving a release body from $FIXTURES/body.txt.
write_gh_body_stub() {
    cat > "$STUBS/gh" <<EOF
#!$(command -v sh)
case "\$*" in
    *releases/tags/*) cat "$FIXTURES/body.txt" ;;
    *) echo "gh-stub: unexpected call: \$*" >&2; exit 1 ;;
esac
EOF
    chmod 755 "$STUBS/gh"
}

# Fake curl serving the @opencode/cli dist-tags document.
write_curl_dist_tags_stub() {
    cat > "$STUBS/curl" <<EOF
#!$(command -v sh)
case "\$*" in
    *dist-tags*) cat "$FIXTURES/dist-tags.json" ;;
    *) echo "curl-stub: unexpected call: \$*" >&2; exit 22 ;;
esac
EOF
    chmod 755 "$STUBS/curl"
}

# Fake `git ls-remote` listing $FIXTURES/tags.txt.
write_git_tags_stub() {
    cat > "$STUBS/git" <<EOF
#!$(command -v sh)
case "\$*" in
    *ls-remote*) cat "$FIXTURES/tags.txt" ;;
    *) echo "git-stub: unexpected call: \$*" >&2; exit 1 ;;
esac
EOF
    chmod 755 "$STUBS/git"
}

# Fake `git` that fails, like an unreachable upstream.
write_failing_git_stub() {
    write_stub git 'echo "fatal: unable to access upstream" >&2; exit 128'
}

native_source() {
    run env PATH="$STUBS:$PATH" "$@" bash "$REPO_ROOT/scripts/native-source.sh"
}

@test "a pinned cli-rs tag prints its version and server" {
    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4 \
        NATIVE_SERVER_VERSION=2.5.0
    assert_success
    assert_contains "$output" "NATIVE_TAG=cli-rs-v0.1.0-preview.4"
    assert_contains "$output" "NATIVE_VERSION=0.1.0-preview.4"
    assert_contains "$output" "NATIVE_SERVER_VERSION=2.5.0"
    # The output must be eval-safe; capture first so the exit status survives.
    eval "$output"
    [ "$NATIVE_VERSION" = "0.1.0-preview.4" ]
    [ "$NATIVE_SERVER_VERSION" = "2.5.0" ]
}

@test "the version is derived from the tag when not overridden" {
    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4 \
        NATIVE_SERVER_VERSION=2.5.0
    assert_success
    assert_contains "$output" "NATIVE_VERSION=0.1.0-preview.4"
}

@test "NATIVE_VERSION pins the package version" {
    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4 \
        NATIVE_VERSION=9.9.9-preview.99 \
        NATIVE_SERVER_VERSION=2.5.0
    assert_success
    assert_contains "$output" "NATIVE_VERSION=9.9.9-preview.99"
}

@test "a malformed NATIVE_VERSION fails" {
    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4 \
        NATIVE_VERSION=0.1.0.2 \
        NATIVE_SERVER_VERSION=2.5.0
    assert_failure
    assert_contains "$output" "unsupported native version: 0.1.0.2"
}

@test "the highest cli-rs tag is resolved from upstream" {
    write_git_tags_stub
    write_gh_body_stub
    printf '%s\t%s\n' \
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa refs/tags/cli-rs-v0.1.0-preview.2 \
        bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb refs/tags/cli-rs-v0.1.0-preview.4 \
        cccccccccccccccccccccccccccccccccccccccc refs/tags/v9.9.9 \
        > "$FIXTURES/tags.txt"
    printf -- '- **Bundled server:** `opencode 2.5.0`.\n' > "$FIXTURES/body.txt"

    native_source
    assert_success
    assert_contains "$output" "NATIVE_TAG=cli-rs-v0.1.0-preview.4"
    assert_contains "$output" "NATIVE_VERSION=0.1.0-preview.4"
    assert_contains "$output" "NATIVE_SERVER_VERSION=2.5.0"
}

@test "a failed git lookup is distinguished from an empty tag list" {
    write_failing_git_stub
    native_source
    assert_failure
    assert_contains "$output" "git ls-remote failed"
}

@test "the bundled server is parsed from the release body" {
    write_gh_body_stub
    cat > "$FIXTURES/body.txt" <<'EOF'
## What's new since 0.1.0-preview.3

- **Bundled server:** updated from `opencode 2.4.6` to **`opencode 2.5.0`**.

## Install

- A later paragraph mentions `opencode 9.9.9` and must be ignored.
EOF

    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4
    assert_success
    assert_contains "$output" "NATIVE_SERVER_VERSION=2.5.0"
    assert_not_contains "$output" "NATIVE_SERVER_VERSION=2.4.6"
    assert_not_contains "$output" "NATIVE_SERVER_VERSION=9.9.9"
}

@test "a downgrade reads the destination version, not the highest mention" {
    write_gh_body_stub
    printf -- '- **Bundled server:** updated from `opencode 2.5.0` to **`opencode 2.4.9`**.\n' \
        > "$FIXTURES/body.txt"

    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4
    assert_success
    assert_contains "$output" "NATIVE_SERVER_VERSION=2.4.9"
}

@test "the bundled server label is matched case-insensitively" {
    write_gh_body_stub
    printf '## bundled SERVER: **`opencode 2.5.0`**\n\nlater `opencode 9.9.9`\n' \
        > "$FIXTURES/body.txt"

    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4
    assert_success
    assert_contains "$output" "NATIVE_SERVER_VERSION=2.5.0"
    assert_not_contains "$output" "NATIVE_SERVER_VERSION=9.9.9"
}

@test "a four-component server version is rejected, not truncated" {
    write_gh_body_stub
    printf -- '- **Bundled server:** `opencode 2.5.0.1`.\n' > "$FIXTURES/body.txt"

    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4
    assert_failure
    assert_contains "$output" "cannot parse the bundled server from cli-rs-v0.1.0-preview.4's release body"
}

@test "several distinct versions after the anchor fail" {
    write_gh_body_stub
    printf -- '- **Bundled server:** updated to `opencode 2.5.0` from `opencode 2.4.6`.\n' \
        > "$FIXTURES/body.txt"

    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4
    assert_failure
    assert_contains "$output" "cannot parse the bundled server"
}

@test "an unparseable body fails instead of falling back by default" {
    write_gh_body_stub
    printf 'no bundled server line here\n' > "$FIXTURES/body.txt"

    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4
    assert_failure
    assert_contains "$output" "cannot parse the bundled server from cli-rs-v0.1.0-preview.4's release body"
    assert_contains "$output" "NATIVE_ALLOW_NPM_FALLBACK=1"
}

@test "the npm dist-tag fallback is opt-in and warns" {
    write_curl_dist_tags_stub
    printf '{"reserved":"0.0.0-reserved","beta":"0.0.0-beta-19507","latest":"2.5.0","dev":"0.0.0-dev-1424"}\n' \
        > "$FIXTURES/dist-tags.json"

    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4 \
        NATIVE_ALLOW_NPM_FALLBACK=1
    assert_success
    assert_contains "$output" "NATIVE_SERVER_VERSION=2.5.0"
    assert_contains "$output" "::warning::"
    assert_contains "$output" "npm dist-tag"
}

@test "a non cli-rs tag fails" {
    native_source NATIVE_TAG=v2.5.0
    assert_failure
    assert_contains "$output" "expected cli-rs-v<version>"
}

@test "a malformed server version fails" {
    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4 \
        NATIVE_SERVER_VERSION=2.5
    assert_failure
    assert_contains "$output" "expected <major>.<minor>.<patch>"

    native_source NATIVE_TAG=cli-rs-v0.1.0-preview.4 \
        NATIVE_SERVER_VERSION=2.5.0.1
    assert_failure
}
