# Rename `opencode2` to `opencode` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the TUI package and command as `opencode`, migrate existing `opencode2` users through a transition deb, and document that this project is not affiliated with the OpenCode team.

**Architecture:** The wrapper stays in `$PREFIX/bin/opencode` and the binary in `$PREFIX/libexec/opencode/opencode.bin`. A control-only `opencode2` deb depends on `opencode`, so `pkg upgrade` migrates users. Packaging, installer, apt repository, Rune dependency, tests, and docs move together.

**Tech Stack:** Bash, dpkg-deb, pacman package format, bats-core, GitHub Actions, APT repository metadata.

**Spec:** `docs/specs/2026-12-03-opencode-rename-design.md`

## Global Constraints

- The installed command is `opencode`. No `opencode2` command is installed.
- Wrapper: `$PREFIX/bin/opencode`; binary: `$PREFIX/libexec/opencode/opencode.bin`; license: `$PREFIX/share/doc/opencode/LICENSE`.
- Real deb: `Package: opencode`; `Conflicts: opencode1`; `Breaks: opencode2 (<< <ver>-<rev>)`; `Replaces: opencode2 (<< <ver>-<rev>), opencode1`.
- Transition deb: `Package: opencode2`; `Depends: opencode (= <ver>-<rev>)`; no payload files.
- No Debian epoch. No automatic APT pin. No `--cmd`, `--link`, `--no-link`, or `OPENCODE_CMD`.
- Installer keeps `--force`, `--apt`, `--zip`, and `--no-verify`.
- README carries the non-affiliation disclaimer and the third-party APT repository warning with the manual pin commands from the spec.
- Every commit is GPG-signed: run `sh "$HOME/.config/opencode/skills/gpg-commit/scripts/unlock-gpg.sh"`, use `git commit -S`, then verify with `git verify-commit HEAD`.

## Review Focus

- An `opencode2` daemon running during upgrade must be stopped before files change; otherwise the new TUI waits on a stale service.
- The old `opencode` symlink owned by the `opencode2` package must become the new real wrapper, with no dangling link and no `bin/opencode2` left behind.
- A hand-installed or foreign `$PREFIX/bin/opencode` must never be overwritten without `--force`.
- The transition deb must install no command or binary, only metadata.
- Another repository publishing a higher-version `opencode` must be documented with a working manual pin.

---

### Task 1: Rename packaging and installer

**Files:**
- Modify: `scripts/package.sh`
- Modify: `install.sh`
- Modify: `tests/helpers.bash`
- Modify: `tests/package.bats`
- Modify: `tests/wrapper.bats`
- Modify: `tests/install.bats`

**Interfaces:**
- Consumes: existing `CLI_BIN`, `UPSTREAM_TAG`, `VERSION_SUFFIX`.
- Produces: `out/opencode-<ver>-android-aarch64.zip`, `out/opencode_<ver>-<rev>_aarch64.deb`, `out/opencode2_<ver>-<rev>_aarch64.deb`, `out/opencode-<ver>-<rev>-aarch64.pkg.tar.xz`, `out/SHA256SUMS`.

- [ ] **Step 1: Update the packaging and wrapper tests to the new names**

In `tests/package.bats`, change the paths to:

```bash
ZIP="$OUT/opencode-9.9.9-android-aarch64.zip"
DEB="$OUT/opencode_9.9.9-1_aarch64.deb"
PKG="$OUT/opencode-9.9.9-1-aarch64.pkg.tar.xz"
TRANS="$OUT/opencode2_9.9.9-1_aarch64.deb"
```

Replace the existing deb metadata test with the new real-deb test below.
Rename the test names that still say `opencode2`.

Add these assertions:

```bash
@test "real deb is named opencode and replaces the old package" {
    run dpkg-deb -f "$DEB" Package
    assert_success
    assert_contains "$output" "opencode"

    run dpkg-deb -f "$DEB" Version
    assert_success
    assert_contains "$output" "9.9.9-1"

    run dpkg-deb -f "$DEB" Conflicts
    assert_success
    assert_contains "$output" "opencode1"

    run dpkg-deb -f "$DEB" Breaks
    assert_success
    assert_contains "$output" "opencode2 (<< 9.9.9-1)"

    run dpkg-deb -f "$DEB" Replaces
    assert_success
    assert_contains "$output" "opencode2 (<< 9.9.9-1)"
    assert_contains "$output" "opencode1"
}

@test "transition deb depends on opencode and installs no payload" {
    assert_file_exists "$TRANS"

    run dpkg-deb -f "$TRANS" Package
    assert_success
    assert_contains "$output" "opencode2"

    run dpkg-deb -f "$TRANS" Depends
    assert_success
    assert_contains "$output" "opencode (= 9.9.9-1)"

    run dpkg-deb -c "$TRANS"
    assert_success
    [ "$(printf '%s\n' "$output" | grep -c '^-' || true)" -eq 0 ]
}
```

In the maintainer-scripts test, change the cleanup assertion to:

```bash
assert_contains "$(cat "$ctl/postrm")" 'rm -rf "$PREFIX/libexec/opencode"'
assert_contains "$(cat "$ctl/postinst")" 'bin/opencode2'
```

The second assertion pins the migration requirement: the new package stops a
stale old daemon before verifying the new command.

Change the pacman layout assertions to:

```bash
assert_contains "$output" "opencode.install"
assert_contains "$output" "data/data/com.termux/files/usr/bin/opencode"
assert_contains "$output" "data/data/com.termux/files/usr/libexec/opencode/opencode.bin"
assert_contains "$output" "data/data/com.termux/files/usr/share/doc/opencode/LICENSE"
assert_not_contains "$output" "bin/opencode -> opencode2"
assert_not_contains "$output" "bin/opencode2"
```

Change the `.PKGINFO` assertions to:

```bash
assert_contains "$output" "pkgname = opencode"
assert_contains "$output" "pkgver = 9.9.9-1"
assert_contains "$output" "install = opencode.install"
assert_contains "$output" "conflict = opencode2"
assert_contains "$output" "replaces = opencode2"
```

In the pacman install-script test, extract `opencode.install`, then assert
`rm -rf "$PREFIX/libexec/opencode"` and `post_install`/`post_remove`. Keep the
guarded old-layout cleanup in the script.

Change the SHA256SUMS test to expect four artifacts:

```bash
assert_contains "$output" "opencode-9.9.9-android-aarch64.zip"
assert_contains "$output" "opencode_9.9.9-1_aarch64.deb"
assert_contains "$output" "opencode2_9.9.9-1_aarch64.deb"
assert_contains "$output" "opencode-9.9.9-1-aarch64.pkg.tar.xz"
[ "$(awk 'NF {n++} END {print n+0}' "$OUT/SHA256SUMS")" -eq 4 ]
```

Replace the old `VERSION_SUFFIX=2` paths in that test with:

```bash
local deb="$BATS_FILE_TMPDIR/suf2/out/opencode_9.9.9-2_aarch64.deb"
local trans="$BATS_FILE_TMPDIR/suf2/out/opencode2_9.9.9-2_aarch64.deb"
local pkg="$BATS_FILE_TMPDIR/suf2/out/opencode-9.9.9-2-aarch64.pkg.tar.xz"
assert_file_exists "$deb"
assert_file_exists "$trans"
assert_file_exists "$pkg"
```

In `tests/wrapper.bats`, replace every `opencode2` path and name with
`opencode`, and assert the new zip contents:

```bash
[ "$(printf '%s\n' "$output" | awk 'NF' | sort | tr '\n' ' ')" = \
    "LICENSE opencode opencode.bin " ]
```

The installed layout test becomes:

```bash
mkdir -p "$PREFIX_SANDBOX/bin" "$PREFIX_SANDBOX/libexec/opencode"
cp "$FLAT/opencode" "$PREFIX_SANDBOX/bin/opencode"
cp "$FLAT/opencode.bin" "$PREFIX_SANDBOX/libexec/opencode/opencode.bin"
rm "$FLAT/opencode" "$FLAT/opencode.bin"
run sh "$PREFIX_SANDBOX/bin/opencode" --version
```

The missing-binary test asserts `could not find opencode.bin`.

In `tests/helpers.bash`, update the fixture names:

```bash
FIXTURE_ZIP="opencode-v2.0.99-android-aarch64.zip"
```

and the decoy asset names in `make_release_fixture` to
`opencode-2.0.99-android-armv7.zip` and `opencode-2.0.99-armv7.zip`.

Replace `write_test_wrapper` paths with:

```bash
"$DIR/../libexec/opencode/opencode.bin"
"$PREFIX/libexec/opencode/opencode.bin"
"$DIR/opencode.bin"
```

and the header with `# opencode - wrapper for OpenCode 2 CLI on Android/Termux`.
The error line becomes `echo "opencode: error: could not find opencode.bin" >&2`.

Change `make_fake_zip` to write `opencode`, `opencode.bin`, and to omit
`opencode.bin` for `no-bin`.

Change the pkg stub in `write_pkg_stub` to install `opencode`:

```bash
case "$a" in opencode) do_install=1 ;; esac
...
mkdir -p "$PREFIX/bin" "$PREFIX/libexec/opencode" "$PREFIX/share/doc/opencode"
cp "$FIXTURE_DIR/pkgfiles/opencode" "$PREFIX/bin/opencode"
cp "$FIXTURE_DIR/pkgfiles/opencode.bin" "$PREFIX/libexec/opencode/opencode.bin"
chmod 755 "$PREFIX/bin/opencode" "$PREFIX/libexec/opencode/opencode.bin"
printf 'MIT test license\n' > "$PREFIX/share/doc/opencode/LICENSE"
```

In `make_sandbox`, write the fixture files as `pkgfiles/opencode` and
`pkgfiles/opencode.bin`.

In `tests/install.bats`, rename the tests that still say `opencode2`:
- `--zip installs the android aarch64 asset, verifies its checksum and links opencode` becomes `--zip installs the android aarch64 asset and verifies its checksum`.
- `fails when the zip has no opencode2.bin` becomes `fails when the zip has no opencode.bin`, and asserts `opencode.bin not found in archive`.
- `installs opencode2 through the package manager by default` becomes `installs opencode through the package manager by default`.

Replace the old path expectations with:

```bash
assert_executable "$PREFIX_DIR/bin/opencode"
[ ! -L "$PREFIX_DIR/bin/opencode" ]
assert_file_exists "$PREFIX_DIR/libexec/opencode/opencode.bin"
assert_file_exists "$PREFIX_DIR/share/doc/opencode/LICENSE"
assert_file_absent "$PREFIX_DIR/bin/opencode2"
```

Replace the `--cmd`, `--no-link`, and `--link` tests with one rejected-flags
test:

```bash
@test "rejects removed command-selection flags" {
    run_install --cmd opencode
    assert_failure
    assert_contains "$output" "unknown option: --cmd"

    run_install --no-link
    assert_failure
    assert_contains "$output" "unknown option: --no-link"
}
```

Replace the foreign-command tests with:

```bash
@test "refuses a foreign opencode on the zip path without --force" {
    make_good_release
    make_foreign_opencode

    run_install_zip
    assert_failure
    assert_contains "$output" "already exists and is not managed by this installer"
    assert_contains "$output" "Nothing was installed"
    assert_contains "$(cat "$PREFIX_DIR/bin/opencode")" "v1 opencode"
    assert_file_absent "$PREFIX_DIR/libexec"
}

@test "--zip --force replaces a foreign opencode" {
    make_good_release
    make_foreign_opencode

    run_install_zip --force
    assert_success
    assert_contains "$output" "WARNING: replacing existing $PREFIX_DIR/bin/opencode"
    assert_contains "$(cat "$PREFIX_DIR/bin/opencode")" "wrapper for OpenCode 2 CLI"
}
```

The default apt test asserts `pkg install opencode`, no symlink, and the new
layout. The apt `--force` test asserts a real wrapper at `bin/opencode`.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run.sh package wrapper install`

Expected: failures for missing `opencode` artifacts and paths.

- [ ] **Step 3: Rename the wrapper and package output in `scripts/package.sh`**

Change the wrapper file to `$STAGE/opencode`, its header to
`# opencode - wrapper for OpenCode 2 CLI on Android/Termux`, and its candidates
to:

```sh
"$DIR/../libexec/opencode/opencode.bin"
"$PREFIX/libexec/opencode/opencode.bin"
"$DIR/opencode.bin"
```

Change the error line to `opencode: error: could not find opencode.bin`.

Build the zip as `opencode-${VER}-android-aarch64.zip` with
`opencode opencode.bin LICENSE`.

Use these Termux paths:

```bash
mkdir -p "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode"
cp "$STAGE/opencode" "$PKGROOT/data/data/com.termux/files/usr/bin/opencode"
cp "$STAGE/opencode.bin" "$PKGROOT/data/data/com.termux/files/usr/libexec/opencode/opencode.bin"
mkdir -p "$PKGROOT/data/data/com.termux/files/usr/share/doc/opencode"
cp -f "$STAGE/LICENSE" "$PKGROOT/data/data/com.termux/files/usr/share/doc/opencode/"
```

Delete the `ln -sf opencode2 .../bin/opencode` line.

- [ ] **Step 4: Write the real deb control file**

Use:

```bash
cat > "$DEBDIR/DEBIAN/control" <<DEOF
Package: opencode
Version: ${VER}-${VERSION_SUFFIX}
Architecture: aarch64
Maintainer: opencode-android <noreply@example.com>
Installed-Size: ${INSTALLED_SIZE}
Depends: ripgrep, libc++
Conflicts: opencode1
Breaks: opencode2 (<< ${VER}-${VERSION_SUFFIX})
Replaces: opencode2 (<< ${VER}-${VERSION_SUFFIX}), opencode1
Section: utils
Priority: optional
Homepage: https://github.com/anomalyco/opencode
Description: OpenCode AI coding assistant for Android/Termux
 Pure Android/aarch64 build of upstream OpenCode. Installs the opencode
 command and its runtime under libexec/opencode.
DEOF
```

- [ ] **Step 5: Update the deb maintainer scripts**

In `postinst`, `prerm`, and `postrm`:

- Stop `$PREFIX/bin/opencode` first, then `$PREFIX/bin/opencode2` if it still
  exists.
- Verify `$PREFIX/bin/opencode --version`.
- Use `$PREFIX/libexec/opencode` for the new package's own cleanup paths.
- Keep a guarded removal of the old layout: remove `$PREFIX/libexec/opencode2`
  only when it contains `opencode2.bin`.
- Ensure both `postinst` and `postrm` remove a leftover
  `$PREFIX/bin/opencode2` only when it is a regular file that matches the old
  wrapper marker:

```sh
if [ -f "$PREFIX/bin/opencode2" ] &&
   grep -q "wrapper for OpenCode 2 CLI" "$PREFIX/bin/opencode2" 2>/dev/null; then
    rm -f "$PREFIX/bin/opencode2" || true
fi
```

  Do the same in the pacman `post_install` and `post_remove` hooks.

Do not add a `bin/opencode` symlink cleanup branch.

- [ ] **Step 6: Build the transition deb**

After the real deb is built, create a control-only package:

```bash
TRANSDEB="$OUT/opencode2_${VER}-${VERSION_SUFFIX}_aarch64.deb"
TRANSDIR="$WORK/transition"
rm -rf "$TRANSDIR"
mkdir -p "$TRANSDIR/DEBIAN"
chmod 755 "$TRANSDIR/DEBIAN"
cat > "$TRANSDIR/DEBIAN/control" <<TEOF
Package: opencode2
Version: ${VER}-${VERSION_SUFFIX}
Architecture: aarch64
Maintainer: opencode-android <noreply@example.com>
Installed-Size: 0
Depends: opencode (= ${VER}-${VERSION_SUFFIX})
Section: utils
Priority: optional
Homepage: https://github.com/anomalyco/opencode
Description: Transitional package for opencode
 Compatibility package that depends on opencode. It installs no command.
TEOF
dpkg-deb -b "$TRANSDIR" "$TRANSDEB" >/dev/null
```

- [ ] **Step 7: Rename the pacman package and metadata**

Use `opencode-${VER}-${VERSION_SUFFIX}-aarch64.pkg.tar.xz`, `pkgname =
opencode`, `install = opencode.install`, and add:

```
conflict = opencode1
conflict = opencode2
replaces = opencode1
replaces = opencode2
```

Rename the install script to `opencode.install`, update its service paths and
cleanup paths, and archive it as `opencode.install`.

- [ ] **Step 8: Update SHA256SUMS**

Hash exactly four files:

```bash
(cd "$OUT" && sha256sum \
    opencode-*.zip \
    opencode_*.deb \
    opencode2_*.deb \
    opencode-*.pkg.tar.xz > SHA256SUMS)
```

- [ ] **Step 9: Simplify `install.sh`**

Remove `CMD`, `LINK`, `OPENCODE_CMD`, `--cmd`, `--link`, `--no-link`, the
method-selection branches that depended on them, and the wrapper `sed`
rewrite.

Set:

```bash
TARGET="$PREFIX/bin/opencode"
```

The apt path runs:

```bash
pkg install -y opencode
"$PREFIX/bin/opencode" --version
```

The zip path checks for `opencode` and `opencode.bin`, then installs:

```bash
mkdir -p "$PREFIX/libexec/opencode"
cp -f opencode "$PREFIX/bin/opencode"
cp -f opencode.bin "$PREFIX/libexec/opencode/opencode.bin"
chmod 755 "$PREFIX/bin/opencode" "$PREFIX/libexec/opencode/opencode.bin"
```

Delete the link step. Report `pkg uninstall opencode` and the new paths.
`stop_ours` still loops over `opencode opencode2`.

- [ ] **Step 10: Run the focused suites**

Run: `bash tests/run.sh package wrapper install`

Expected: all pass.

- [ ] **Step 11: Commit**

```bash
sh "$HOME/.config/opencode/skills/gpg-commit/scripts/unlock-gpg.sh"
git add scripts/package.sh install.sh tests/helpers.bash tests/package.bats tests/wrapper.bats tests/install.bats
git commit -S -m "feat(packaging): install the TUI as opencode"
git verify-commit HEAD
```

---

### Task 2: Update the APT repository, worker, and CI

**Files:**
- Modify: `scripts/apt-repo.sh`
- Modify: `apt-worker/worker.js`
- Modify: `apt-worker/README.md`
- Modify: `apt/README.md`
- Modify: `tests/apt-repo.bats`
- Modify: `.github/workflows/apt-repo.yml`
- Modify: `.github/workflows/build-daily.yml`
- Modify: `.github/workflows/build-cli.yml`

**Interfaces:**
- Consumes: artifact names from Task 1.
- Produces: repository indexes for `opencode`, `opencode2`, and `opencode-rune`; worker redirects for both deb prefixes.

- [ ] **Step 1: Rename the apt-repo test fixtures and expected paths**

In `tests/apt-repo.bats`, make the fake deb package `opencode`, and change
every path to:

```bash
SCRATCH/opencode_9.9.9-1_aarch64.deb
SCRATCH/repo/pool/main/opencode/opencode_9.9.9-1_aarch64.deb
Filename: pool/main/opencode/opencode_9.9.9-1_aarch64.deb
```

Keep the signature test unchanged except for the deb name.

- [ ] **Step 2: Run the apt-repo suite**

Run: `bash tests/run.sh apt-repo`

Expected: pass. This suite is package-name agnostic after the fixture rename.

- [ ] **Step 3: Update repository comments and examples**

In `scripts/apt-repo.sh`, replace `pool/main/opencode2/*.deb` examples with
`pool/main/opencode/*.deb`. Change no matching logic.

- [ ] **Step 4: Accept both worker deb prefixes**

In `apt-worker/worker.js`, replace the single head check with a loop over:

```js
const heads = ["opencode_", "opencode2_"];
```

Keep the rest of the filename parsing identical. Update the comment to show
`pool/main/opencode/opencode_<ver>-<rev>_aarch64.deb` mapping to
`v<ver>-android`, and note that `opencode2_` remains served for cached indexes.

- [ ] **Step 5: Update the CI package list**

In `.github/workflows/apt-repo.yml`, change the loop to:

```bash
for pkg in opencode opencode2 opencode-rune; do
```

Update the surrounding comments so `opencode2` is described as the transition
alias.

- [ ] **Step 6: Update workflow comments and release notes**

In `build-daily.yml` and `build-cli.yml`, replace `opencode2` with `opencode`.
In the release body, replace the install line with:

```
Installs as `opencode`.
```

- [ ] **Step 7: Update the APT documentation**

In `apt/README.md` and `apt-worker/README.md`, replace pool paths, package
names, and verification commands with `opencode`. The worker README keeps one
line stating that old `opencode2_` deb paths still resolve.

- [ ] **Step 8: Verify**

Run:

```bash
bash tests/run.sh apt-repo
bash -n scripts/apt-repo.sh
node --check apt-worker/worker.js
```

Expected: suite passes; both syntax checks exit 0.

- [ ] **Step 9: Commit**

```bash
sh "$HOME/.config/opencode/skills/gpg-commit/scripts/unlock-gpg.sh"
git add scripts/apt-repo.sh apt-worker/worker.js apt-worker/README.md apt/README.md tests/apt-repo.bats .github/workflows/apt-repo.yml .github/workflows/build-daily.yml .github/workflows/build-cli.yml
git commit -S -m "refactor(apt): publish opencode and keep the old pool prefix"
git verify-commit HEAD
```

---

### Task 3: Update the Rune dependency and smoke test

**Files:**
- Modify: `scripts/package-rune.sh`
- Modify: `tests/smoke-device.sh`
- Modify: `docs/rune.md`

**Interfaces:**
- Consumes: package name `opencode` from Task 1.
- Produces: `opencode-rune` depends on `opencode`; smoke test defaults to `opencode`.

- [ ] **Step 1: Change the Rune dependency**

In `scripts/package-rune.sh`, change the control line to:

```
Depends: opencode, libc++, libx11, libxcb, libxkbcommon, libxcursor, libxrandr, libxi, libxinerama, vulkan-loader, mesa-vulkan-icd-swrast | mesa-vulkan-icd-freedreno, fontconfig
```

Replace `depends on opencode2` with `depends on opencode` in the description
and the shipped README text.

- [ ] **Step 2: Change the smoke test default**

In `tests/smoke-device.sh`, set `CMD=opencode` and document
`--cmd command to probe (default: opencode)`.

- [ ] **Step 3: Update the Rune guide**

In `docs/rune.md`, replace every `opencode2` reference with `opencode` and
every `pkg install opencode2` with `pkg install opencode`.

- [ ] **Step 4: Verify**

Run:

```bash
bash -n scripts/package-rune.sh
bash -n tests/smoke-device.sh
grep -R "opencode2" scripts/package-rune.sh tests/smoke-device.sh docs/rune.md
```

Expected: both syntax checks pass; grep finds no matches.

- [ ] **Step 5: Commit**

```bash
sh "$HOME/.config/opencode/skills/gpg-commit/scripts/unlock-gpg.sh"
git add scripts/package-rune.sh tests/smoke-device.sh docs/rune.md
git commit -S -m "feat(rune): depend on the opencode package"
git verify-commit HEAD
```

---

### Task 4: Rewrite the README

**Files:**
- Modify: `README.md`
- Modify: `docs/REPORT.md`
- Modify: `docs/comparison-vs-opencode-termux.md`

**Interfaces:**
- Consumes: final names and behavior from Tasks 1-3.
- Produces: user-facing install, update, uninstall, migration, disclaimer, and third-party APT warning.

- [ ] **Step 1: Add the non-affiliation disclaimer near the top**

After the introductory paragraph and before Quick start, add:

```markdown
## Not affiliated with the OpenCode team

This repository is an independent, community packaging project. It is not
built, maintained, endorsed, or supported by the OpenCode team, and it is not
affiliated with them in any way. The name "OpenCode" is used only to describe
the upstream software this project packages.
```

- [ ] **Step 2: Add the third-party APT repository warning**

In the Install section, after the repository setup instructions, add:

```markdown
### Third-party APT repositories

Some other Termux repositories provide a package named `opencode`. If one of
them is enabled, APT may prefer its version, because APT chooses the highest
version across sources. Check the candidates with:

```sh
apt-cache policy opencode
```

To make this repository win regardless of the other version, pin it:

```sh
mkdir -p "$PREFIX/etc/apt/preferences.d"
cat > "$PREFIX/etc/apt/preferences.d/opencode-android.pref" <<'EOF'
Package: opencode opencode2 opencode-rune
Pin: release o=opencode-android
Pin-Priority: 1001
EOF
pkg update
apt-cache policy opencode
```

The candidate's source line must now show
`https://generalkaos666.github.io/opencode-android`. If another build is
already installed at a higher version, remove it first; `pkg upgrade` does not
downgrade a package.

Remove the pin to let another repository win again:

```sh
rm -f "$PREFIX/etc/apt/preferences.d/opencode-android.pref"
pkg update
```
```

- [ ] **Step 3: Replace the command and package names throughout**

Change every user-facing `opencode2` to `opencode`, including:

- Quick start install/update commands.
- `pkg install opencode2` to `pkg install opencode`.
- `pkg uninstall opencode2` to `pkg uninstall opencode`.
- Zip paths: `bin/opencode` and `libexec/opencode/opencode.bin`.
- Release asset names: `opencode-<ver>-android-aarch64.zip`,
  `opencode_<ver>-<rev>_aarch64.deb`, and
  `opencode-<ver>-<rev>-aarch64.pkg.tar.xz`.
- Rune text: the GUI depends on `opencode`.
- Troubleshooting: `opencode --version` and install `opencode`.

Rewrite the Installer options table to list only `--force`, `--apt`, `--zip`,
and `--no-verify`. Delete the `--cmd`, `--link`, and `--no-link` rows and the
`OPENCODE_CMD` paragraph.

Rewrite Migrating from v1 so it says the `opencode` package conflicts with
`opencode1`, and that `opencode2` migrates through the transition package.

- [ ] **Step 4: Document the transition**

Add a short paragraph to Update or Migrating:

```markdown
Existing `opencode2` installs migrate automatically. The repository serves an
`opencode2` transition package that depends on `opencode`, so `pkg upgrade`
replaces the old command with `opencode`. The transition package installs no
files of its own.
```

- [ ] **Step 5: Update the live reports and comparison**

In `docs/REPORT.md` and `docs/comparison-vs-opencode-termux.md`, replace
current-state references with `opencode`. Leave historical quotations of
guysoft's install and dated measurements as they are when the old name is part
of the quoted evidence.

- [ ] **Step 6: Verify the documentation**

Run:

```bash
grep -n "opencode2" README.md docs/rune.md docs/REPORT.md docs/comparison-vs-opencode-termux.md
grep -n "Not affiliated with the OpenCode team\|Pin-Priority: 1001" README.md
```

Expected: remaining `opencode2` matches are only the transition package and
historical evidence; the disclaimer and pin block are present.

- [ ] **Step 7: Commit**

```bash
sh "$HOME/.config/opencode/skills/gpg-commit/scripts/unlock-gpg.sh"
git add README.md docs/REPORT.md docs/comparison-vs-opencode-termux.md
git commit -S -m "docs: document opencode, migration, and non-affiliation"
git verify-commit HEAD
```

---

### Task 5: Full verification

**Files:**
- No source changes expected.

**Interfaces:**
- Consumes: all previous tasks.
- Produces: a green test and lint run before handoff.

- [ ] **Step 1: Run the full test suite**

Run: `make test`

Expected: all suites pass.

- [ ] **Step 2: Run lint**

Run: `make lint`

Expected: shellcheck and actionlint pass. If actionlint is not installed, the
Makefile prints that it skipped it; install it or report the skip.

- [ ] **Step 3: Check for stale names**

Run:

```bash
grep -rIl "opencode2" --exclude-dir=.git --exclude-dir=work --exclude-dir=out --exclude-dir=dist --exclude-dir=vendor .
```

Expected: only the transition package, worker compatibility, migration text,
and dated historical documents under `docs/specs/` and `docs/plans/` remain.

- [ ] **Step 4: Commit any verification fixes**

If a check required a fix:

```bash
sh "$HOME/.config/opencode/skills/gpg-commit/scripts/unlock-gpg.sh"
git add <changed files>
git commit -S -m "fix: finish the opencode rename"
git verify-commit HEAD
```
