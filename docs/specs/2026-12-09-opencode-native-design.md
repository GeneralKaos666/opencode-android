# Replace opencode-rune with opencode-native, move the GUI to its own repo

Date: 2026-12-09
Status: proposed

## Intent

Stop shipping the OpenCode (Rune) GUI from `opencode-android`. The GUI build
breaks every Rune dev tag because `patches/rune-android-x11.patch` tracks
upstream code that moves. Move the GUI and its build to its own repository,
and add OpenCode's Rust client (`opencode-native`, upstream `packages/cli-rs`)
to this repository as a Termux package.

`opencode-native` is a terminal client, not a GUI. It is a TUI that talks to
the same TypeScript `opencode` server over HTTP. Users who want the GUI keep
installing `opencode-rune` from the new repository; users of this repository
get a Rust TUI client instead.

The rune repository is archival: it receives the GUI and its build history so
this repository stops carrying it. Shipping a working `opencode-rune` release
is explicitly out of scope — no promise that the moved build produces an
installable package, and no obligation to finish the GUI's clipboard
notifications or feature gating.

Success criteria:

- `pkg install opencode-native` installs a working TUI client on Termux
  aarch64, with `opencode` and `bun` pulled in as dependencies.
- The rune build, scripts, patches, docs, and tests live only in the new
  repository, with their git history.
- This repository's CI is green and no longer mentions `opencode-rune`.
- `opencode-android` builds and publishes `opencode-native`; the rune
  repository builds only as far as its history allows, with no release
  guarantee.

## Decisions

| Topic | Decision |
| --- | --- |
| Rune split | Create `GeneralKaos666/opencode-rune-android`, move rune paths with `git filter-repo` so history is kept. |
| Rune APT | The new repository publishes its own APT repository on its own `gh-pages`. |
| Rune signing | Reuse this repository's existing GPG key and secret. |
| Native package | Separate `opencode-native` package; `opencode` stays the Bun server/CLI. Takes the `opencode-rune` slot in this repository's APT repo. |
| OpenTUI link | Link the `libopentui.so` this repository already builds for Android; do not build a static archive for bionic. |
| Build approach | NDK clang toolchain and this repository's script patterns. No Docker, no Zig cross layer for bionic. |
| TS plugins | Depend on Termux `bun`; leave the `ts` feature on. |
| Rune patch fix | Rebase `rune-android-x11.patch` onto Rune `879c629` first, commit here, then let the filtered history carry it into the new repository. |

## Order of work

1. Finish the `rune-android-x11.patch` rebase for Rune `879c629` and commit it.
2. Create the new rune repository from filtered history.
3. Remove rune from this repository.
4. Add the `opencode-native` build, package, CI, tests, and docs here.

Steps 1 and 2 must come before step 3. Step 4 can proceed in parallel with
step 2.

## 1. Rune patch rebase (before the split)

Upstream Rune moved `ClipboardWrite` into `crates/rune/src/clipboard/write.rs`
and generalized the Android Vulkan pipeline cache to Linux. The current patch
fails with `patch failed: rune-android-x11.patch (context changed; regenerate
it against the new rev)`.

Required edits, already prototyped locally against `879c629`:

- `crates/rune/src/clipboard.rs`: gate `mod android` with
  `all(target_os = "android", not(feature = "android-desktop"))`.
- `crates/rune/src/clipboard/write.rs`: add `feature = "android-desktop"` to
  the four `cfg(any(target_os = "windows", x11))` attributes.
- `crates/rune/src/render/pipelines/cache.rs`: keep upstream's
  `any(target_os = "android", target_os = "linux")` gates, but make the
  Android side `all(target_os = "android", not(feature = "android-desktop"))`.
- `crates/rune/src/platform/embed.rs`: follow upstream and drop the
  `attach_surface` cfg, since upstream compiles it for desktop embed too.
- `crates/rune/src/window/event_loop.rs`: keep upstream's non-`const`
  `fn for_windows`, gate with
  `any(not(target_os = "android"), feature = "android-desktop")`.
- `crates/rune/src/window/spec/erased.rs`: keep upstream's new
  `wants_mobile_prewarm` methods; gate `into_android_page` (and the matching
  trait method) with
  `any(all(target_os = "android", not(feature = "android-desktop")), test)`.

Validation: fresh shallow clone of `anomalyco/rune` at `879c629`, then
`git apply --check patches/rune-android-x11.patch` must pass, and
`scripts/fetch-rune.sh` must report `applied: rune-android-x11.patch`. The
patch is carried so the new repository's history is self-consistent; it is
not a promise that the GUI builds or ships. Known gaps accepted on the move:
no clipboard change notifications on either Termux session (reads and writes
work), no `cfg(x11)` data-control path on Android, and the app↔Rune rev pair
is pinned rather than verified against upstream's pairing.

## 2. New repository

`GeneralKaos666/opencode-rune-android`, public, `master`.

Extract with `git filter-repo` from a clone of this repository, keeping only:

- `rune.env`
- `scripts/build-rune.sh`, `scripts/fetch-rune.sh`, `scripts/package-rune.sh`,
  `scripts/patch-opencode-rune-deps.py`, `scripts/rune-source.sh`,
  `scripts/rune-wrapper.sh`
- `patches/rune-android-x11.patch`,
  `patches/opencode-rune-android.patch`,
  `patches/arboard-android-x11.patch`, `patches/sctk-android.patch`
- `docs/rune.md`
- `tests/rune-deps.bats`, `tests/rune-patch.bats`, `tests/rune-source.bats`,
  `tests/rune-wrapper.bats`, plus the parts of `tests/run.sh` and
  `tests/helpers.bash` they use
- `.github/workflows/build-rune.yml`, adapted to a standalone repository
- `LICENSE`

Added in the new repository:

- `Makefile` targets `rune`, `package-rune`, `apt-repo`, `test`, `lint`.
- `README.md` for the GUI: install, Wayland/X11, server dependency, APT setup.
- `.github/workflows/apt-repo.yml` adapted from this repository, publishing
  `gh-pages` under the new repository and signing with the existing GPG key
  secret.
- Install docs that keep the current `pkg install opencode-rune` flow, with
  `opencode` still coming from this repository.

The new repository does not depend on this repository's CI. Its release
workflow publishes the deb and dispatches its own apt-repo workflow.

No release is required from the move: the new repository is archival, so its
workflow is kept as-is and is not a gate for this plan. Nobody has to chase a
failing rune build there.

## 3. Remove rune from this repository

- Delete the moved scripts, patches, docs, tests, `rune.env`, and
  `.github/workflows/build-rune.yml`.
- `build-daily.yml`: remove rune resolve outputs, inputs, jobs, and dispatch.
- `apt-repo.yml`: package list becomes `opencode opencode-native`.
- `Makefile`: remove `rune` and `package-rune` targets and `RUNE_VERSION_SUFFIX`.
- `README.md`: replace the Rune section with a short link to the new repository.
- `tests/run.sh`: drop rune suites.

History of CLI commits is untouched. Rune patch commits appear in the new
repository through the filtered history.

## 4. opencode-native build

New scripts:

- `scripts/native-source.sh`: resolve the latest `cli-rs-v*` tag from
  `anomalyco/opencode` (or `NATIVE_TAG`), then parse the bundled server
  version from the release body line `Bundled server: ... opencode <version>`.
  Emits `NATIVE_TAG`, `NATIVE_VERSION`, `NATIVE_SERVER_VERSION` as shell
  assignments on stdout, matching `scripts/rune-source.sh`.
- `scripts/fetch-native.sh`: shallow clone `anomalyco/opencode` at
  `NATIVE_TAG` into `work/native-src` (sparse: `packages/cli-rs`, `script/`,
  `.github/actions/setup-bun` not needed). Apply
  `patches/opentui-dynamic-link.patch`.
- `scripts/build-native.sh`: build for `aarch64-linux-android`.

`patches/opentui-dynamic-link.patch`: change `opentui-sys` so the `static`
feature links `libopentui.so` (from `OPENTUI_LIB_DIR`) instead of
`libopentui.a`, and keeps the header check. The exact file depends on the
crate layout at the pinned version; the patch is regenerated against each
`opentui` pin, like the rune patch.

Build steps in `scripts/build-native.sh`:

1. Require Rust, the Android NDK, and Zig (Zig only for the OpenTUI C build).
2. `rustup target add aarch64-linux-android`.
3. Build OpenTUI for both consumers. The CLI at `v2.5.0` pins
   `@opentui/core` 0.9.13; cli-rs pins `opentui` 0.9.15. Keep both:
   `scripts/build-libopentui-ci.sh` writes to a versioned output
   (`out/opentui-0.9.13/libopentui.so`, `out/opentui-0.9.15/libopentui.so`),
   vendor both under `vendor/`, and extend `vendor/manifest.txt` to hold one
   row per version-consumer pair. Regenerate
   `patches/opentui-android-skip-static-lib.patch` and
   `patches/v2-android.patch` for 0.9.15 if the code moved. The CLI package
   keeps 0.9.13; `opencode-native` links 0.9.15.
4. Set `CC_aarch64-linux-android`, `CXX_aarch64-linux-android`,
   `AR_aarch64-linux-android`, and
   `CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER` to the NDK clang wrappers for
   API 29.
5. `bun run script/notices.ts aarch64-linux-android target/notices`.
6. `cargo build --locked --profile dist --bin opencode-native` from
   `packages/cli-rs`, with `OPENTUI_LIB_DIR=out`.
7. Copy `target/dist/opencode-native` to `out/native/opencode-native` and
   verify `readelf -d` lists `libopentui.so`.

Failure policy: if the dynamic link is rejected (for example, `opentui-sys`
hard-codes an archive path), the fallback is to build a static
`libopentui.a` for bionic. The first implementation task is a CI spike that
proves the link; the rest of the pipeline waits on it.

## 5. Packaging

`scripts/package-native.sh`, structured like `scripts/package.sh`:

- `NATIVE_VERSION` and `VERSION_SUFFIX` produce
  `opencode-native_<version>-<suffix>_aarch64.deb`.
- Wrapper `/usr/bin/opencode-native`:
  - `LD_LIBRARY_PATH` includes `libexec/opencode-native` for `libopentui.so`.
  - `OPENCODE_TS_BIN` points at `libexec/opencode/opencode.bin`, the server
    from the `opencode` package; fall back to `opencode` on `PATH`.
  - `OPENCODE_DISABLE_FFF=1`, matching the existing CLI wrapper.
- Payload:
  - `/usr/bin/opencode-native`
  - `/usr/libexec/opencode-native/opencode-native.bin`
  - `/usr/libexec/opencode-native/libopentui.so`
  - licenses under `/usr/share/doc/opencode-native/`
- `Depends: opencode (>= ${NATIVE_SERVER_VERSION}), bun`.
- Also emit the zip and pacman archive and `SHA256SUMS`, matching the
  `opencode` package.
- `Replaces:`/`Conflicts:` are not needed; the package name is new.

## 6. CI

`.github/workflows/build-native.yml` (reusable, called by `build-daily.yml`):

- Checkout with sparse `scripts`, `patches`, `vendor`.
- Install Rust target, NDK r28b, Zig 0.17.1 (same pins as rune).
- Run `build-native.sh`, `package-native.sh`, an ELF gate, and a smoke
  `--version` check that cannot run the Android binary on the runner. Use
  `readelf` for the binary checks.
- Release tag `native-v<version>-android-r<rev>`, assets deb, zip, pacman,
  `SHA256SUMS`.
- Dispatch `apt-repo.yml` when the release was published.

`.github/workflows/build-daily.yml`:

- Resolve native version and release state with `native-source.sh`.
- `target` choices: `all`, `cli`, `native`.
- Remove `opencode_rune_tag` and all rune outputs and jobs.
- Keep the four-times-daily schedule and skip-if-release-exists behavior.
- `all` resolves and builds `cli` and `native` independently; one failing
  does not cancel the other.

`.github/workflows/apt-repo.yml`:

- Package list `opencode opencode-native`.
- Keep the current prune rule: every publish carries one deb per package.

## 7. Tests and docs

bats suites:

- `tests/native-source.bats`: tag resolution, body parsing, pinned override,
  malformed release body fallback.
- `tests/native-wrapper.bats`: wrapper sets `LD_LIBRARY_PATH`,
  `OPENCODE_TS_BIN`, `OPENCODE_DISABLE_FFF`, and finds the server.
- `tests/native-package.bats`: deb control has `Depends: opencode (>= ...),
  bun`, payload paths, version suffix validation.
- Extend `tests/run.sh` with the new suites and remove rune suites.

ELF and package gates: extend `scripts/check-elf.sh` for
`libopentui.so` in `DT_NEEDED` and absence of glibc symbols.

On-device verification (manual, documented in `docs/native.md`):
`pkg install opencode-native`, run `opencode-native` in a project, confirm
the TUI connects to `opencode`, run a prompt, and open the plugin host with
`bun` installed.

README: replace the Rune section with `opencode-native` install and usage,
and add a short link to the new rune repository.

## Risks

| Risk | Mitigation |
| --- | --- |
| `opentui-sys` refuses dynamic linking | Fallback to static archive build; spike first. |
| OpenTUI 0.9.15 Android build differs from 0.9.13 | Build and vendor both versions; re-run existing patches for 0.9.15; the first CI build of the native job validates. |
| CLI and native need different OpenTUI versions | Versioned vendor rows and build outputs; each package links its own `.so`. |
| Bun 1.4.5 in Termux does not satisfy the JS host | Document, then either pin a Bun version or set `OPENCODE_PLUGIN_JS=0` in the wrapper. |
| Upstream previews change API and layout often | Pin the tag per release; bump `VERSION_SUFFIX` when rebuilding; parse server version from release body with a fallback to latest stable. |
| New repo APT collides with this repo's signing setup | Same key, separate `gh-pages`; document both fingerprints identically. |
| Rune patch regresses after the move | Validation step 1 plus the new repo's first build. |

## Out of scope

- Running `opencode-native` on x86_64 Android or other ABIs.
- Replacing the Bun `opencode` client with the Rust client.
- Automatic migration of installed `opencode-rune` packages.
- Changes to the desktop clients upstream publishes.
