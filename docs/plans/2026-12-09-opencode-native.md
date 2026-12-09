# opencode-native Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move the Rune GUI build to its own repository with history, and add a working Termux `opencode-native` package built from upstream `packages/cli-rs`.

**Architecture:** Three phases. (1) Rebase the Rune patch so the GUI leaves in a building state. (2) Filter rune paths into a new repo with their history, then delete them here. (3) Add `native-source.sh` / `fetch-native.sh` / `build-native.sh` / `package-native.sh`, a CI workflow, tests, and docs for the Rust client.

**Tech Stack:** Bash, bats, GitHub Actions, Rust (`aarch64-linux-android`), Android NDK r28b, Zig 0.17.1, OpenTUI 0.9.15, dpkg-deb/zip/pacman.

**Spec:** `docs/specs/2026-12-09-opencode-native-design.md`

## Global Constraints

- Every commit is GPG-signed (`git commit -S`); verify with `git verify-commit HEAD`.
- Target is `aarch64-linux-android` only; no other ABI.
- Do not echo secrets or tokens; the APT key is `APT_GPG_PRIVATE_KEY`.
- Reuse the existing GPG key for the new repository's APT repo.
- `opencode` remains the Bun server/CLI package; `opencode-native` is a separate package.
- CLI keeps OpenTUI 0.9.13; `opencode-native` links OpenTUI 0.9.15.
- No `cargo fmt`/`clippy` gate for upstream code; only our scripts and patches are tested.
- Shell scripts pass `bash -n` and `shellcheck -S warning -x`.

## Review Focus

- Patch application on a clean upstream tree (a patch that only applies to a dirty worktree is useless).
- Shell assignment output of `native-source.sh` must be safe to `eval` (quoted with `%q`).
- Wrapper must find the server even when `opencode` is installed in a non-default `PREFIX`.
- Package must not silently omit the `bun` dependency that the `ts` feature needs.
- Archive extraction must not strip the `libopentui.so` soname the binary links.

---

### Task 1: Rebase the Rune patch onto 879c629

**Files:**
- Modify: `patches/rune-android-x11.patch`
- Test: `tests/rune-patch.bats`

**Interfaces:**
- Produces: `patches/rune-android-x11.patch` applies cleanly with `git apply --check` to `anomalyco/rune` at `879c62974410be362adb25257fe7ce8c446e4912`.

- [ ] **Step 1: Add the failing network test**

In `tests/rune-patch.bats`, append (skipped unless `RUNE_PATCH_NET=1`):

```bash
@test "the patch applies to the pinned Rune rev" {
    [ "${RUNE_PATCH_NET:-0}" = 1 ] || skip "set RUNE_PATCH_NET=1"
    tmp="$(mktemp -d)"
    git init -q "$tmp"
    git -C "$tmp" remote add origin https://github.com/anomalyco/rune.git
    git -C "$tmp" fetch -q --depth 50 origin 879c62974410be362adb25257fe7ce8c446e4912
    git -C "$tmp" checkout -q -f --detach FETCH_HEAD
    run git -C "$tmp" apply --check "$REPO_ROOT/patches/rune-android-x11.patch"
    assert_success
}
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `RUNE_PATCH_NET=1 bash tests/run.sh rune-patch -f 'pinned Rune rev'`
Expected: FAIL, `patch failed: crates/rune/src/clipboard.rs:125`.

- [ ] **Step 3: Resolve the rebase in a scratch clone**

```bash
mkdir -p work && cd work
git init -q rune-check && cd rune-check
git remote add origin https://github.com/anomalyco/rune.git
git fetch -q --depth 300 origin 879c62974410be362adb25257fe7ce8c446e4912
git checkout -q -f --detach FETCH_HEAD
git apply --3way ../../patches/rune-android-x11.patch || true
```

Resolve conflicts exactly as the spec's "Rune patch rebase" section states:

- `clipboard.rs`: gate `mod android` with `all(target_os = "android", not(feature = "android-desktop"))`; the four `encoded_rgba` cfgs moved to `clipboard/write.rs` and gain `feature = "android-desktop"`.
- `render/pipelines/cache.rs`: keep `any(target_os = "android", target_os = "linux")`, Android side gains `not(feature = "android-desktop")`; same for the `not(...)` counterparts.
- `platform/embed.rs`: take upstream (drop the `attach_surface` cfg).
- `window/event_loop.rs`: upstream's non-`const fn for_windows`, cfg `any(not(target_os = "android"), feature = "android-desktop")`.
- `window/spec/erased.rs`: keep `wants_mobile_prewarm`; gate `into_android_page` (impl and trait) with `any(all(target_os = "android", not(feature = "android-desktop")), test)`.

- [ ] **Step 4: Regenerate the patch**

```bash
git add -A
git diff --cached > ../../patches/rune-android-x11.patch
```

- [ ] **Step 5: Verify on a clean tree and through the fetch script**

Run: `RUNE_PATCH_NET=1 bash tests/run.sh rune-patch`
Expected: PASS, including `applied: rune-android-x11.patch` in the fetch test.

- [ ] **Step 6: Commit**

```bash
git add patches/rune-android-x11.patch tests/rune-patch.bats
git commit -S -m "fix(rune): rebase the Android patch onto Rune 879c629"
```

---

### Task 2: Create the rune repo from filtered history

**Files:**
- Create: `../opencode-rune-android/{Makefile,README.md,.github/workflows/apt-repo.yml,apt/README.md}`
- Move (filtered): rune paths listed in the spec

**Interfaces:**
- Produces: `git@github.com:GeneralKaos666/opencode-rune-android.git` on `master` with rune scripts, patches, docs, tests, and `build-rune.yml`.

- [ ] **Step 1: Create the repository**

```bash
gh repo create GeneralKaos666/opencode-rune-android --public --description "OpenCode (Rune) GUI for Termux"
```

- [ ] **Step 2: Filter this repo's history to rune paths**

```bash
git clone --no-local . ../opencode-rune-android
cd ../opencode-rune-android
git filter-repo --force \
  --path rune.env \
  --path scripts/build-rune.sh --path scripts/fetch-rune.sh \
  --path scripts/package-rune.sh --path scripts/patch-opencode-rune-deps.py \
  --path scripts/rune-source.sh --path scripts/rune-wrapper.sh \
  --path patches/rune-android-x11.patch \
  --path patches/opencode-rune-android.patch \
  --path patches/arboard-android-x11.patch \
  --path patches/sctk-android.patch \
  --path docs/rune.md \
  --path tests/rune-deps.bats --path tests/rune-patch.bats \
  --path tests/rune-source.bats --path tests/rune-wrapper.bats \
  --path tests/helpers.bash --path tests/run.sh \
  --path .github/workflows/build-rune.yml \
  --path LICENSE
git remote add origin git@github.com:GeneralKaos666/opencode-rune-android.git
```

- [ ] **Step 3: Add the standalone Makefile**

Targets: `test`, `lint`, `rune`, `package-rune`, `apt-repo`, `clean`. Copy the rune targets and variable block from this repo's `Makefile`; drop every CLI target.

- [ ] **Step 4: Add the rune README**

Move the rune sections of this repo's README (`Rune GUI (Termux:X11)` onward) into the new README, change the APT root to `https://generalkaos666.github.io/opencode-rune-android`, and state that `opencode` is installed from the other repository.

- [ ] **Step 5: Add the rune APT workflow**

Copy this repo's `.github/workflows/apt-repo.yml`; keep `APT_GPG_PRIVATE_KEY`, `gh-pages`, the orphan-commit force push, and the prune rule. Change the package list to `opencode-rune` only and the `install.sh` install hint in comments to this repo's name.

- [ ] **Step 6: Copy the APT key file**

```bash
mkdir -p apt
cp ../opencode-android/apt/opencode-android.gpg apt/
cp ../opencode-android/apt/README.md apt/
```

- [ ] **Step 7: Set the signing secret**

```bash
gpg --export-secret-keys --armor 476FC230ECBBFDF0 | base64 -w0 > /tmp/apt-key.b64
gh secret set APT_GPG_PRIVATE_KEY --repo GeneralKaos666/opencode-rune-android < /tmp/apt-key.b64
rm -f /tmp/apt-key.b64
```

- [ ] **Step 8: Verify offline**

Run: `bash tests/run.sh` in the new repo.
Expected: syntax checks pass and the four rune suites pass.

- [ ] **Step 9: Push and watch the first build**

```bash
git add -A
git commit -S -m "chore: standalone opencode-rune repository"
git push -u origin master
gh workflow run build-rune.yml --repo GeneralKaos666/opencode-rune-android
```

Expected: the patch line `applied: rune-android-x11.patch` is present. No working release is required — the new repository is archival, so a later failure in that workflow is recorded, not chased.

---

### Task 3: Remove rune from this repository

**Files:**
- Delete: `rune.env`, rune scripts, rune patches, `docs/rune.md`, rune tests, `.github/workflows/build-rune.yml`
- Modify: `Makefile`, `README.md`, `.github/workflows/build-daily.yml`, `.github/workflows/apt-repo.yml`, `tests/run.sh`

**Interfaces:**
- Consumes: Task 2's pushed repo.
- Produces: this repo has no `rune` references outside `docs/specs/`, `docs/plans/`, and `.superpowers/`.

- [ ] **Step 1: Add the failing reference test**

In `tests/run.sh`, delete the rune suite names. Then add to `tests/install.bats` (or a new `tests/repo.bats`):

```bash
@test "no rune packaging files remain" {
    run bash -c "ls '$REPO_ROOT'/scripts/*rune* '$REPO_ROOT'/patches/*rune* 2>/dev/null"
    assert_failure
}
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run.sh repo`
Expected: FAIL, rune files still listed.

- [ ] **Step 3: Delete the files**

```bash
git rm -r rune.env \
  scripts/build-rune.sh scripts/fetch-rune.sh scripts/package-rune.sh \
  scripts/patch-opencode-rune-deps.py scripts/rune-source.sh scripts/rune-wrapper.sh \
  patches/rune-android-x11.patch patches/opencode-rune-android.patch \
  patches/arboard-android-x11.patch patches/sctk-android.patch \
  docs/rune.md tests/rune-deps.bats tests/rune-patch.bats \
  tests/rune-source.bats tests/rune-wrapper.bats \
  .github/workflows/build-rune.yml
```

- [ ] **Step 4: Clean the Makefile, README, workflows, and tests**

- `Makefile`: delete `RUNE_VERSION_SUFFIX`, the `rune`/`package-rune` targets, and their `help` lines.
- `README.md`: replace the Rune section with a two-line link to the new repository.
- `build-daily.yml`: remove all `rune_*` outputs, inputs, and jobs; delete the `rune` choice from `target`.
- `apt-repo.yml`: package list becomes `opencode opencode-native`.
- `tests/run.sh`: remove the rune suite registrations.

- [ ] **Step 5: Verify**

Run: `bash tests/run.sh && shellcheck -S warning -x install.sh scripts/*.sh tests/*.sh && actionlint`
Expected: PASS; `grep -rn rune --exclude-dir=.git --exclude-dir=work --exclude-dir=out --exclude-dir=.superpowers .` only finds specs/plans.

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -S -m "refactor: move the Rune GUI to its own repository"
```

---

### Task 4: `scripts/native-source.sh`

**Files:**
- Create: `scripts/native-source.sh`
- Test: `tests/native-source.bats`
- Modify: `tests/run.sh`

**Interfaces:**
- Produces on stdout, safe for `eval`:
  `NATIVE_TAG='cli-rs-v0.1.0-preview.4'`, `NATIVE_VERSION='0.1.0-preview.4'`, `NATIVE_SERVER_VERSION='2.5.0'`.
- Env overrides: `NATIVE_TAG`, `NATIVE_VERSION`, `NATIVE_SERVER_VERSION`.
- Exit 1 when a tag is malformed or the server version cannot be parsed.

- [ ] **Step 1: Write the failing tests**

```bash
@test "a pinned cli-rs tag prints its version and server" {
    run env NATIVE_TAG=cli-rs-v0.1.0-preview.4 \
        NATIVE_SERVER_VERSION=2.5.0 \
        bash "$REPO_ROOT/scripts/native-source.sh"
    assert_success
    assert_contains "$output" "NATIVE_TAG=cli-rs-v0.1.0-preview.4"
    assert_contains "$output" "NATIVE_VERSION=0.1.0-preview.4"
    assert_contains "$output" "NATIVE_SERVER_VERSION=2.5.0"
}

@test "a non cli-rs tag fails" {
    run env NATIVE_TAG=v2.5.0 bash "$REPO_ROOT/scripts/native-source.sh"
    assert_failure
    assert_contains "$output" "expected cli-rs-v<version>"
}
```

- [ ] **Step 2: Run and confirm failure**

Run: `bash tests/run.sh native-source`
Expected: FAIL, script does not exist.

- [ ] **Step 3: Implement the script**

Use `git ls-remote --tags --refs https://github.com/anomalyco/opencode.git 'refs/tags/cli-rs-v*'`, `sort -V`, tail. Version = tag without `cli-rs-v`. When `NATIVE_SERVER_VERSION` is unset, read the tag's release body:

```bash
body="$(gh api "repos/anomalyco/opencode/releases/tags/$TAG" --jq .body)"
NATIVE_SERVER_VERSION="$(printf '%s\n' "$body" | sed -n 's/.*opencode \([0-9][0-9.]*\).*/\1/p' | head -n 1)"
```

Reject non-numeric server versions. Print with `printf '%q\n'` like `rune-source.sh`.

- [ ] **Step 4: Verify**

Run: `bash tests/run.sh native-source && shellcheck -S warning -x scripts/native-source.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add scripts/native-source.sh tests/native-source.bats tests/run.sh
git commit -S -m "feat(native): resolve the cli-rs tag and bundled server version"
```

---

### Task 5: Build and vendor OpenTUI 0.9.15 alongside 0.9.13

**Files:**
- Modify: `scripts/build-vendors.sh`, `scripts/build-libopentui-ci.sh`
- Test: `tests/vendor.bats`

**Interfaces:**
- Produces: `out/opentui-0.9.13/libopentui.so` and `out/opentui-0.9.15/libopentui.so`; `out/libopentui.so` remains the CLI's copy.
- `build-vendors.sh` accepts `OUT_LIB` (default `$OUT/libopentui.so`).

- [ ] **Step 1: Write the failing test**

```bash
@test "build-vendors honours OUT_LIB for a second OpenTUI version" {
    run env VENDORS=libopentui OPENTUI_VERSION=0.9.15 \
        OUT_LIB="$BATS_TMPDIR/libopentui-0.9.15.so" FORCE=0 \
        bash "$REPO_ROOT/scripts/build-vendors.sh" --plan
    assert_success
    assert_contains "$output" "need_libopentui="
}
```

- [ ] **Step 2: Run and confirm failure**

Run: `bash tests/run.sh vendor -f OUT_LIB`
Expected: FAIL, no such variable or wrong output path.

- [ ] **Step 3: Implement `OUT_LIB`**

In `scripts/build-vendors.sh`, replace every `"$OUT/libopentui.so"` copy destination with `${OUT_LIB:-$OUT/libopentui.so}` and export it into `build-libopentui-ci.sh`. In `build-libopentui-ci.sh`, honour `OUT_LIB` for the final copy.

- [ ] **Step 4: Verify both versions build**

Run:
```bash
OPENTUI_VERSION=0.9.13 OUT_LIB=out/opentui-0.9.13/libopentui.so bash scripts/build-vendors.sh
OPENTUI_VERSION=0.9.15 OUT_LIB=out/opentui-0.9.15/libopentui.so bash scripts/build-vendors.sh
```
Expected: two distinct files; `bash scripts/check-elf.sh --no-glibc --arch aarch64` passes on both.

- [ ] **Step 5: Commit**

```bash
git add scripts/build-vendors.sh scripts/build-libopentui-ci.sh tests/vendor.bats
git commit -S -m "feat(vendors): build OpenTUI per consumer version"
```

---

### Task 6: `scripts/fetch-native.sh` and the dynamic-link patch

**Files:**
- Create: `scripts/fetch-native.sh`, `patches/opentui-dynamic-link.patch`
- Test: `tests/native-fetch.bats`

**Interfaces:**
- Produces: `work/native-src` checkout at `NATIVE_TAG` with the link patch applied.
- `fetch-native.sh` reads `NATIVE_TAG` and `NATIVE_SERVER_VERSION` from the environment or `work/native-source.env`.

- [ ] **Step 1: Write the failing test**

```bash
@test "fetch-native applies the dynamic link patch" {
    run env NATIVE_TAG=cli-rs-v0.1.0-preview.4 WORK="$BATS_TMPDIR/w" \
        WORKSPACE="$BATS_TMPDIR/w" bash "$REPO_ROOT/scripts/fetch-native.sh"
    assert_success
    assert_contains "$output" "applied: opentui-dynamic-link.patch"
}
```

Mark it `skip` unless `NATIVE_FETCH_NET=1`.

- [ ] **Step 2: Run it and confirm failure**

Run: `NATIVE_FETCH_NET=1 bash tests/run.sh native-fetch`
Expected: FAIL, script missing.

- [ ] **Step 3: Inspect the crate and write the patch**

Look at `packages/cli-rs/.cargo/config.toml`, `script/opentui-native.ts`, and the `opentui-sys` build script at the tag. Patch only what forces `libopentui.a`: set the link to `opentui` and let `OPENTUI_LIB_DIR` supply `-L`. Keep the header hash check untouched.

- [ ] **Step 4: Implement `fetch-native.sh`**

Mirror `fetch-rune.sh`: shallow clone, reset hard, clean, then
`git apply --check`, `git apply`, `--3way` fallback, then `patch -p1 --fuzz=3`; fatal with `patch failed: <name> (context changed; regenerate it against the new tag)`.

- [ ] **Step 5: Verify**

Run: `NATIVE_FETCH_NET=1 bash tests/run.sh native-fetch && shellcheck -S warning -x scripts/fetch-native.sh`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add scripts/fetch-native.sh patches/opentui-dynamic-link.patch tests/native-fetch.bats
git commit -S -m "feat(native): fetch cli-rs and link the Android OpenTUI library"
```

---

### Task 7: `scripts/build-native.sh` and the CI spike

**Files:**
- Create: `scripts/build-native.sh`, `.github/workflows/spike-native.yml` (temporary)

**Interfaces:**
- Consumes: `work/native-src` (Task 6), `out/opentui-0.9.15/libopentui.so` (Task 5).
- Produces: `out/native/opencode-native`, `out/native/notices/`.

- [ ] **Step 1: Write the script**

```bash
TARGET=aarch64-linux-android
API=29
NDK="${ANDROID_NDK_HOME:?}"
CC="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android$API-clang"
export CC_aarch64_linux_android="$CC" CXX_aarch64_linux_android="${CC}++" \
       AR_aarch64_linux_android="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-ar" \
       CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC" \
       OPENTUI_LIB_DIR="$OUT/opentui-0.9.15"
```

Then: `rustup target add "$TARGET"`, `bun run script/notices.ts "$TARGET" target/notices`, `cargo build --locked --profile dist --bin opencode-native`, copy the binary and notices.

- [ ] **Step 2: Add the ELF gate**

```bash
readelf -d out/native/opencode-native | grep -q 'NEEDED.*libopentui\.so'
! readelf -d out/native/opencode-native | grep -E 'GLIBC_'
```

- [ ] **Step 3: Add the spike workflow**

A `workflow_dispatch` workflow on `ubuntu-24.04` that sets up Rust, NDK r28b, Zig 0.17.1, Bun, checks out sparse `scripts`/`patches`/`vendor`, then runs Tasks 5–7 scripts and uploads `out/native` as an artifact.

- [ ] **Step 4: Run the spike**

```bash
gh workflow run spike-native.yml
gh run watch --workflow spike-native.yml
```

Expected: `out/native/opencode-native` exists, ELF gate passes. If linking fails, stop and implement the static-archive fallback from the spec's risk table before continuing.

- [ ] **Step 5: Commit**

```bash
git add scripts/build-native.sh .github/workflows/spike-native.yml
git commit -S -m "feat(native): cross-build opencode-native for Android"
```

---

### Task 8: `scripts/package-native.sh`

**Files:**
- Create: `scripts/package-native.sh`
- Test: `tests/native-package.bats`, `tests/native-wrapper.bats`
- Modify: `tests/run.sh`, `Makefile`

**Interfaces:**
- Consumes: `out/native/opencode-native`, `out/opentui-0.9.15/libopentui.so`.
- Produces: `out/opencode-native_<version>-<suffix>_aarch64.deb`, `.zip`, `.pkg.tar.xz`, `SHA256SUMS`.
- Env: `NATIVE_VERSION`, `NATIVE_SERVER_VERSION`, `VERSION_SUFFIX`.

- [ ] **Step 1: Write the failing tests**

```bash
@test "the deb depends on opencode and bun" {
    run bash "$REPO_ROOT/scripts/package-native.sh"
    assert_success
    run dpkg-deb -f "$OUT/opencode-native_0.1.0-preview.4-1_aarch64.deb" Depends
    assert_contains "$output" "opencode (>= 2.5.0)"
    assert_contains "$output" "bun"
}
```

Use fixtures: `out/native/opencode-native` and `out/opentui-0.9.15/libopentui.so` stubs `chmod 755`.

Add `tests/native-wrapper.bats`:

```bash
@test "the wrapper finds the server under a custom PREFIX" {
    prefix="$BATS_TMPDIR/prefix"
    mkdir -p "$prefix/libexec/opencode" "$prefix/libexec/opencode-native"
    printf '#!/bin/sh\nprintf "%s\\n" "$OPENCODE_TS_BIN"\n' \
        > "$prefix/libexec/opencode-native/opencode-native.bin"
    chmod 755 "$prefix/libexec/opencode-native/opencode-native.bin"
    run env PREFIX="$prefix" OPENCODE_TS_BIN= \
        sh "$OUT/opencode-native-wrapper"
    assert_success
    assert_contains "$output" "$prefix/libexec/opencode/opencode.bin"
}

@test "the packaged .so keeps its soname" {
    run readelf -d "$OUT/opentui-0.9.15/libopentui.so"
    assert_contains "$output" "SONAME"
}
```

`package-native.sh` writes the wrapper to `$OUT/opencode-native-wrapper` first, then installs it into the package, so tests can run it directly.

- [ ] **Step 2: Run and confirm failure**

Run: `bash tests/run.sh native-package`
Expected: FAIL, script missing.

- [ ] **Step 3: Implement the wrapper and payload**

Wrapper `/usr/bin/opencode-native`:

```sh
#!/data/data/com.termux/files/usr/bin/sh
set -eu
SELF="$(readlink -f "$0" 2>/dev/null || echo "$0")"
DIR="$(CDPATH= cd -- "$(dirname "$SELF")" && pwd)"
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
LD_LIBRARY_PATH="$DIR/../libexec/opencode-native${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LD_LIBRARY_PATH
OPENCODE_TS_BIN="${OPENCODE_TS_BIN:-$PREFIX/libexec/opencode/opencode.bin}"
export OPENCODE_TS_BIN
export OPENCODE_DISABLE_FFF=1
exec "$PREFIX/libexec/opencode-native/opencode-native.bin" "$@"
```

Payload paths exactly as the spec's packaging section. Build the deb control with `Depends: opencode (>= ${NATIVE_SERVER_VERSION}), bun`.

- [ ] **Step 4: Verify**

Run: `bash tests/run.sh native-package && shellcheck -S warning -x scripts/package-native.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add scripts/package-native.sh tests/native-package.bats tests/native-wrapper.bats tests/run.sh Makefile
git commit -S -m "feat(native): package opencode-native for Termux"
```

---

### Task 9: CI integration

**Files:**
- Create: `.github/workflows/build-native.yml`
- Modify: `.github/workflows/build-daily.yml`, `.github/workflows/apt-repo.yml`
- Delete: `.github/workflows/spike-native.yml`

**Interfaces:**
- Consumes: scripts from Tasks 4–8.
- Produces: release tag `native-v<native-version>-android-r<rev>` with deb/zip/pacman/SHA256SUMS; apt-repo dispatch.

- [ ] **Step 1: Create `build-native.yml`**

Reusable workflow (`workflow_call`) with inputs `native_tag`, `server_version`, `version_suffix`, `force`. Jobs: checkout sparse; install Rust/NDK/Zig/Bun; run Tasks 5–8 scripts; ELF gate; create release; dispatch `apt-repo.yml`.

- [ ] **Step 2: Update `build-daily.yml`**

- Replace rune resolve logic with `native-source.sh` outputs.
- `target` options: `all`, `cli`, `native`.
- Add `native` to the release-state check (tag `native-v$VERSION-android-r$SUFFIX`).
- Call `build-native.yml`; remove every rune job.

- [ ] **Step 3: Update `apt-repo.yml`**

Package list `opencode opencode-native`; keep the prune rule.

- [ ] **Step 4: Verify workflows**

Run: `actionlint`
Expected: PASS.

- [ ] **Step 5: Run the full pipeline manually**

```bash
gh workflow run build-daily.yml -f target=native -f version_suffix=1
gh run watch
```

Expected: release created, APT dispatch succeeded, `pkg install opencode-native` installs on a device/Termux.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/build-native.yml .github/workflows/build-daily.yml \
        .github/workflows/apt-repo.yml
git rm .github/workflows/spike-native.yml
git commit -S -m "ci: build and publish opencode-native daily"
```

---

### Task 10: Docs and on-device verification

**Files:**
- Create: `docs/native.md`
- Modify: `README.md`, `tests/README.md`

**Interfaces:**
- Produces: documented install/use/limitations for `opencode-native` and a link to the rune repo.

- [ ] **Step 1: Write `docs/native.md`**

Cover: upstream origin (`packages/cli-rs`), pinned tag resolution, bundled server version, OpenTUI 0.9.15 dynamic link, `bun` dependency for TS plugins, build commands, `VERSION_SUFFIX`, and the on-device smoke checklist.

- [ ] **Step 2: Update the README**

Replace the Rune section with `opencode-native` install (`pkg install opencode-native`), a one-paragraph description, the `bun` note, and the link to `opencode-rune-android`.

- [ ] **Step 3: Run the checklist on device**

```bash
pkg install opencode-native
cd ~/some-project
opencode-native
```

Confirm: TUI renders, connects to `opencode`, a prompt completes, `/plugin` host starts with `bun`, `ldd $(command -v opencode-native)` has no "not found".

- [ ] **Step 4: Record the result**

Append the device, Android/Termux version, and observed behavior to `docs/native.md`. If a check fails, open an issue and do not claim the task complete.

- [ ] **Step 5: Commit**

```bash
git add README.md docs/native.md tests/README.md
git commit -S -m "docs(native): document the Rust client package"
```

---

## Verification

- `bash tests/run.sh` — all suites pass.
- `shellcheck -S warning -x install.sh scripts/*.sh tests/*.sh` — clean.
- `actionlint` — clean.
- `gh run list --limit 3` — no failing rune workflow in this repo.
- New repo: `gh run list --repo GeneralKaos666/opencode-rune-android --limit 3` — successful build.
- `pkg install opencode-native` on a device — TUI starts (manual, documented).

## Rollback

- `opencode-native` failures do not affect `opencode`; delete the package and the workflow to revert.
- Rune is independent; restoring it here would mean reverting Task 3's commit.
