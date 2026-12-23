# `opencode-native`

`opencode-native` is OpenCode's Rust terminal client, built for Android/aarch64
in Termux. It is the TUI from upstream `packages/cli-rs`, packaged beside the
Bun `opencode` server/CLI. It is a client, not a GUI and not a server.

## Relationship to `opencode`

This repository builds two packages from the same signed APT repository:

| Package | What it installs | Command |
| --- | --- | --- |
| `opencode` | The Bun server, CLI and TypeScript TUI. One self-contained binary with the renderer and PTY natives embedded. | `opencode` |
| `opencode-native` | The Rust TUI from upstream `packages/cli-rs`. A small binary linked against the Android OpenTUI shared library. | `opencode-native` |

`opencode-native` talks to the TypeScript `opencode` server. The wrapper finds
the server at `$PREFIX/libexec/opencode/opencode.bin` (or an `opencode` on
`PATH`) and exports it as `OPENCODE_TS_BIN`. The deb declares:

```text
Depends: opencode (>= <bundled server version>), bun
```

The two packages own different paths. Installing or removing
`opencode-native` does not replace or remove `opencode`.

## Install

**Preview:** `opencode-native` is in the signed APT repository, and every
version is on
[GitHub Releases](https://github.com/GeneralKaos666/opencode-android/releases).
Builds follow the newest upstream `dev` commit touching `packages/cli-rs` and
are published as `<latest cli-rs version>.dev.<shortsha>` (for example
`0.1.0~preview.6.dev.268ed10d90-1`). A live TUI session on a device is still
being verified; see [Verification status](#verification-status).

Set up the repository with the installer, then install the native package:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh)
pkg install opencode-native
```

If the repository is already configured:

```sh
pkg update
pkg install opencode-native
```

The package installs:

- `$PREFIX/bin/opencode-native` — the wrapper.
- `$PREFIX/libexec/opencode-native/opencode-native.bin` — the Rust TUI.
- `$PREFIX/libexec/opencode-native/libopentui.so` — the OpenTUI shared
  library (the version the fetched client pins — 0.9.18 today; see
  [The OpenTUI pin](#the-opentui-pin)).
- Licences and third-party notices under
  `$PREFIX/share/doc/opencode-native/`.

Updates arrive through `pkg upgrade`. Remove only the native client with:

```sh
pkg uninstall opencode-native
```

## Usage

```sh
cd ~/some-project
opencode-native
```

Use `opencode` for provider login and server commands; both clients use the
same server installation:

```sh
opencode auth login
opencode --version
```

The wrapper does three things before it starts the binary:

- It puts the directory holding `opencode-native.bin` first on
  `LD_LIBRARY_PATH`, then `$PREFIX/lib`. The first entry holds this package's
  `libopentui.so` and must win: an older opencode install can leave a
  `$PREFIX/lib/libopentui.so` that lacks the symbols this build needs, and the
  linker takes the first match. The second is required by the Rust server the
  wrapper launches (`@parcel/watcher-android-arm64` and `librust_pty`'s
  `libc++_shared.so`, dlopened through bun:ffi). Neither library can resolve
  without its directory, and dropping `$PREFIX/lib` costs the PTY, recursive
  watches and the first shell command.
- It resolves the server into `OPENCODE_TS_BIN`, unless the caller already
  set it.
- It sets `OPENCODE_DISABLE_FFF=1`, because the native `fff` file finder
  segfaults the server on some project trees. The ripgrep fallback is used
  instead.

TypeScript TUI plugins run on Bun, so `bun` is a declared dependency and is
installed with the package. Plain script plugins do not need Bun.

## Build from source

CI builds on Linux x86_64. The scripts select the NDK prebuilt for the host
architecture, and `NDK_PREBUILT` overrides that choice.

### Prerequisites

- Rust with `rustup`. The fetched tree pins its channel in
  `packages/cli-rs/rust-toolchain.toml`; `scripts/build-native.sh` installs
  that toolchain and adds `aarch64-linux-android` to it.
- `gh` authenticated to GitHub, or `NATIVE_SERVER_VERSION` set. The resolver
  reads the bundled server from the release body with `gh api`; without one
  of those, the fetch step fails. `NATIVE_ALLOW_NPM_FALLBACK=1` is the
  opt-in alternative when the release body cannot be parsed.
- Android NDK r28b. Discovery order: `ANDROID_NDK_HOME`, then
  `ANDROID_NDK_LATEST_HOME`, then the newest directory under
  `$ANDROID_HOME/ndk` or `$ANDROID_SDK_ROOT/ndk`. `NDK_PREBUILT` overrides
  the host prebuilt directory (`linux-x86_64` or `linux-arm64`).
  `ANDROID_API` selects the target API level (default 29).
- Bun, `git`, `curl`, `tar`, `unzip`, `sha256sum`, `python3`, and `readelf`
  (binutils).
- `zip`, `dpkg-deb` and `xz` for the packages.
- Zig 0.17.1 only when the OpenTUI library is not already in the vendor
  cache and has to be built from source.

### Commands, in order

From a clean checkout:

```sh
git clone https://github.com/GeneralKaos666/opencode-android.git
cd opencode-android

# 1. Resolve the newest dev commit touching packages/cli-rs and the newest
#    stable server tag, shallow-clone that commit, vendor opentui-sys, and
#    apply the Android patches. Writes work/native-source.env.
bash scripts/fetch-native.sh

# 2. Optional: print the resolved NDK/toolchain/cargo commands without
#    running them.
NATIVE_DRY_RUN=1 bash scripts/build-native.sh

# 3. Stage OpenTUI 0.9.18's .so and opentui.h, then build the TUI.
bash scripts/build-native.sh

# 4. Build the zip, deb and pacman package from out/native.
make package-native \
  NATIVE_VERSION=0.1.0-preview.6.dev.268ed10d90 \
  NATIVE_SERVER_VERSION=2.6.5 \
  VERSION_SUFFIX=1
```

`scripts/build-native.sh` always runs `scripts/fetch-native.sh` unless
`NATIVE_SKIP_FETCH=1`; the fetch clones, resets and cleans the pinned tree.
`work/native-source.env` only supplies the tag and server version, so
deleting it changes the pin but does not skip the fetch. With
`NATIVE_SKIP_FETCH=1`, the build checks the existing tree with
`scripts/fetch-native.sh --verify-only` before cargo runs.

The steps produce:

```text
out/native/opencode-native
out/opentui-0.9.18/libopentui.so
out/opentui-0.9.18/opentui.h
out/opencode-native-0.1.0-preview.6.dev.268ed10d90-android-aarch64.zip
out/opencode-native_0.1.0-preview.6.dev.268ed10d90-1_aarch64.deb
out/opencode-native-0.1.0-preview.6.dev.268ed10d90-1-aarch64.pkg.tar.xz
out/SHA256SUMS
```

`make test` runs the bats suites. `make lint` runs shellcheck, plus
`actionlint` when it is installed. Neither needs a device or an upstream
checkout.

### Useful variables

| Variable | Effect |
| --- | --- |
| `NATIVE_TAG` | Pin a released upstream tag, e.g. `cli-rs-v0.1.0-preview.6`. Empty = follow dev commits. |
| `NATIVE_COMMIT` | Pin a full 40-char dev commit. Empty = resolve the newest `dev` commit touching `packages/cli-rs`. Cannot be combined with `NATIVE_TAG`. |
| `NATIVE_VERSION` | Package version. Defaults to `<tag version>.dev.<shortsha>` in dev mode, or the tag without `cli-rs-v` in tag mode. |
| `NATIVE_SERVER_VERSION` | Pin the `opencode` server version the package depends on. In dev mode it wins over the newest stable `v2.*` tag; in tag mode over the release body and npm fallback. |
| `NATIVE_ALLOW_NPM_FALLBACK=1` | Opt in to the newest stable `@opencode/cli` npm dist-tag when a tag's release body cannot be parsed. Off by default. |
| `NATIVE_VERSION_SUFFIX` | Package revision recorded by `build-native.sh` in `out/native/build-info.env`. |
| `VERSION_SUFFIX` / `SUFFIX` | Deb and pacman revision used by `package-native.sh`; a positive integer. `make` defaults `SUFFIX` to 1. Keep it equal to `NATIVE_VERSION_SUFFIX` when reproducing CI. The deb control field writes the client version with `~` for its first `-` (`0.1.0~preview.6.dev.268ed10d90-1`); the file name keeps the `-`. |
| `OPENTUI_VERSION` | Package step only: the `out/opentui-<version>` directory to package. The build reads the version from the fetched tree. |
| `NATIVE_DRY_RUN=1` | Print the resolved commands and run nothing. |
| `NATIVE_SKIP_FETCH=1` | Reuse `work/native-src` after `--verify-only`. |
| `PROFILE` | Cargo profile, default `dist`. |
| `WORK` / `OUT` / `WORKSPACE` | Build directories. Defaults are `work/`, `out/` and the repo root. |
| `ANDROID_API` | Target API level, default 29. It selects the `<target><API>-clang` NDK compiler. |
| `NDK_PREBUILT` | Force an NDK prebuilt directory, e.g. `linux-x86_64`. |

`scripts/package-native.sh` does not call the resolver. Pass both
`NATIVE_VERSION` and `NATIVE_SERVER_VERSION` explicitly to the package step.

## Pinning and regeneration

### The `cli-rs` source and the server version

By default `scripts/native-source.sh` resolves the newest `anomalyco/opencode`
`dev` commit that touches `packages/cli-rs` through the GitHub API. It prints
quoted shell assignments:

- `NATIVE_TAG` — empty in dev mode; the pinned `cli-rs-v*` tag in tag mode.
- `NATIVE_COMMIT` — the full 40-character dev commit, or empty in tag mode.
- `NATIVE_VERSION` — `<newest cli-rs tag version>.dev.<10-char commit>` in dev
  mode. The newest `cli-rs-v*` tag still supplies the base version and is
  resolved with `sort -V`. In tag mode it is the tag without `cli-rs-v`.
- `NATIVE_SERVER_VERSION` — in dev mode, the newest stable `v2.*` server tag
  from upstream. In tag mode, the server bundled with that client from the
  first `Bundled server:` line in the GitHub release body; the value after the
  last `to` on that line is used, so upgrades and downgrades both read
  correctly.

`NATIVE_TAG` and `NATIVE_COMMIT` are mutually exclusive; setting both is an
error. `NATIVE_SERVER_VERSION` always wins over automatic resolution. In tag
mode, `NATIVE_ALLOW_NPM_FALLBACK=1` opts in to the newest stable
`@opencode/cli` npm dist-tag when the body cannot be parsed.

`scripts/fetch-native.sh` writes the resolved values to
`work/native-source.env` only after the tree is patched and verified. The
next run reads that file. An explicit environment variable wins over the
file, and the file wins over the resolver. This is the stale-pin trap: a new
upstream dev commit does not replace an existing pin. Delete the file or pass
`NATIVE_COMMIT`/`NATIVE_TAG`/`NATIVE_SERVER_VERSION` explicitly.

`NATIVE_VERSION_SUFFIX` is a build-time label for the package revision, not
the deb revision. `build-native.sh` records it in
`out/native/build-info.env`; `package-native.sh` takes the actual revision
from `VERSION_SUFFIX`.

The deb control field encodes the client version with `~` in place of its
first `-`, so `0.1.0-preview.6` at revision 1 becomes `Version:
0.1.0~preview.6-1`, and the dev snapshot `0.1.0-preview.6.dev.268ed10d90`
becomes `0.1.0~preview.6.dev.268ed10d90-1`. Debian orders `~` before the
empty string, so the preview and its dev snapshots sort below the stable
`0.1.0-1` that follows; `pkg upgrade` then moves from the preview track to
the stable release instead of refusing it. The deb file name and the release
tag keep the plain `-`
(`opencode-native_0.1.0-preview.6.dev.268ed10d90-1_aarch64.deb`,
`native-v0.1.0-preview.6.dev.268ed10d90-android-r1`).

### The OpenTUI pin

The OpenTUI version is read from the fetched tree, not from a hardcoded
version:

```toml
opentui = { version = "=0.9.18", default-features = false, features = ["tokio", "tree-sitter"] }
```

`build-native.sh` stages two files into `out/opentui-<version>/`:

- `libopentui.so` for Android/aarch64, from `vendor/libopentui-<version>-android-aarch64.so`
  when `vendor/manifest.txt` verifies it, otherwise from the `vendors`
  GitHub release, and from source only when neither has it. `OUT_LIB` keeps
  this 0.9.18 library away from the CLI's own OpenTUI copy.
- `opentui.h`, extracted from upstream's
  `opentui-native-v<version>-linux-arm64.zip`. The header is
  architecture-independent. Its FNV-1a 64 hash and the zip's sha256 come
  from the fetched tree's `script/opentui-native.ts` release table and are
  checked before opentui-sys sees the directory.

When a new client bumps OpenTUI, stage the new library before rebuilding:

```sh
OPENTUI_VERSION=0.9.16 \
OUT_LIB="$PWD/out/opentui-0.9.16/libopentui.so" \
  bash scripts/build-vendors.sh --vendors libopentui
```

Then run the build; it reads the version from the fetched tree. Pass the
same version to the package step (`OPENTUI_VERSION=0.9.16`), because
`package-native.sh` defaults to 0.9.18.

### The vendored OpenTUI patch

Upstream's `opentui-sys` rejects `aarch64-linux-android`: its target table
has no Android row, so the build script panics. `opentui` also assumes Linux
in several places. The fetched tree links OpenTUI statically by default, but
the Android build ships only `libopentui.so`.

`patches/opentui-dynamic-link.patch` makes these changes in
`packages/cli-rs`:

- In `Cargo.toml`, it turns off opentui's default `static` feature and adds
  `[patch.crates-io]` entries for both `vendor/opentui` and
  `vendor/opentui-sys`.
- In the vendored `vendor/opentui-sys/build.rs`, it adds the
  `("aarch64-linux-android", "aarch64-linux-android", "libopentui.so", "android-arm64")`
  row.
- In the vendored `vendor/opentui`, it adds the Android libc spellings:
  `__errno` for errno, the `close_range` syscall instead of
  `getdtablesize`, `ptsname_r` for the pty slave path, and the SIGTSTP
  path.

`scripts/fetch-native.sh` stages both crates from the exact versions and
checksums in the checkout's `Cargo.lock`, validates each before using it in
a path or URL, applies the patch, and then drops the registry `source` and
`checksum` from both lock entries. Path dependencies have neither, and
`cargo build --locked` rejects a lock that still names the registry.

### The Android TLS patch

`packages/cli-rs` honours `NODE_EXTRA_CA_CERTS` through
`rustls_platform_verifier::Verifier::new_with_extra_roots`, but the crate's
Android `Verifier` exposes only `new`. `patches/cli-rs-android-tls.patch`
keeps that call behind `#[cfg(not(target_os = "android"))]`; on Android the
client warns and uses the platform root store instead of failing to compile.
`scripts/fetch-native.sh` applies the patch only when the fetched tree calls
`new_with_extra_roots`, so older `cli-rs` tags still fetch.

When upstream moves the code, a required patch fails with:

```text
patch failed: opentui-dynamic-link.patch (context changed; regenerate it against the new tag)
```

The tree is restored automatically, so a failed run does not leave a
half-patched checkout or a bad pin. Regenerate the hunks against the new
tag, then apply the patch with `bash scripts/fetch-native.sh`. The script
only writes the pin after its internal tree checks pass. Confirm the result
and the fetch suite:

```sh
bash scripts/fetch-native.sh --verify-only
bash tests/run.sh native-fetch
```

`--verify-only` checks the feature switch, the path overrides, the Android
target row, the opentui libc hunks, the Android TLS gate and the rewritten
lock without fetching or patching.

## Known limitations

- **aarch64 only.** The package is `Architecture: aarch64`, built for
  `aarch64-linux-android` with API 29. There is no 32-bit ARM, x86 or
  x86_64 build.
- **Dynamic OpenTUI.** The binary has no rpath that survives the final link
  to the library. Start it through the `opencode-native` wrapper, which sets
  `LD_LIBRARY_PATH`. Running `opencode-native.bin` directly needs that
  variable set by hand. The build is not a static single binary.
- **No GUI.** `opencode-native` is a terminal client. The OpenCode desktop
  GUI lives in the private, archival
  [`GeneralKaos666/opencode-rune-android`](https://github.com/GeneralKaos666/opencode-rune-android)
  repository and is not published from this repository.
- **Upstream preview.** The client is released from `packages/cli-rs` as
  `cli-rs-v*` preview tags. It tracks that client, not the TypeScript TUI
  feature for feature.
- **Bun for TypeScript plugins.** The TUI plugin host needs Bun. Script
  plugins work without it.

## Troubleshooting

### `could not find opencode.bin`

The wrapper looked for `$PREFIX/libexec/opencode/opencode.bin`, then for
`opencode` on `PATH`, and found neither.

```sh
pkg install opencode
command -v opencode
ls -l "$PREFIX/libexec/opencode/opencode.bin"
```

If the server lives somewhere else, point the wrapper at it:

```sh
OPENCODE_TS_BIN=/path/to/opencode opencode-native
```

The deb normally pulls `opencode` in through `Depends`. An older
`opencode-native` installed by hand may not have the server.

### `library "libopentui.so" not found`

The dynamic linker could not find the OpenTUI library. Check that the
installed package still has it and that the binary needs it:

```sh
ls -l "$PREFIX/libexec/opencode-native/libopentui.so"
readelf -d "$PREFIX/libexec/opencode-native/opencode-native.bin" | grep NEEDED
LD_LIBRARY_PATH="$PREFIX/libexec/opencode-native" \
  ldd "$PREFIX/libexec/opencode-native/opencode-native.bin" | grep 'not found'
```

The last command should print nothing. Reinstall the package if the file is
missing:

```sh
pkg install --reinstall opencode-native
```

If you unpack the release zip manually, `libopentui.so` sits next to
`opencode-native.bin` at the zip root. Keep those files together. Do not copy
the `.bin` away from its library.

### The plugin host fails to start

The TypeScript plugin host runs on Bun:

```sh
command -v bun
bun --version
pkg install bun
```

The package declares `bun`, so `pkg install opencode-native` should already
have installed it. If the host still fails, script-only plugins do not need
Bun and can be used to confirm that the TUI itself works.

### A build keeps using an old tag or server version

`work/native-source.env` from an earlier fetch pins the tag and the bundled
server. Inspect it and remove it, or override both explicitly:

```sh
cat work/native-source.env
rm -f work/native-source.env
NATIVE_COMMIT=268ed10d9081d01bd87b1abf74ada173dd19361e \
  NATIVE_SERVER_VERSION=2.6.5 \
  bash scripts/fetch-native.sh
```

`make clean` removes `work/`, `out/` and the rest of the generated tree. If
the failure names `opentui-dynamic-link.patch`, the pin is current but the
patch context moved; see [the patch section](#the-vendored-opentui-patch).

## Verification status

As of 2026-12-09:

- **Verified in CI:** the bats suites pass. They cover tag resolution, fetch
  and patch order, the patched tree, the wrapper, and deb/zip/pacman
  metadata and layout. The test workflow is
  [`.github/workflows/tests.yml`](../.github/workflows/tests.yml).
- **Cross-build verified:** the Android/aarch64 cross-build passed in spike run
  48412459733 and again in the reusable pipeline. `out/native/opencode-native`
  links `libopentui.so` (`NEEDED`, dynamic), carries no glibc or musl symbol
  versions, and passes `scripts/check-elf.sh`.
- **Published:** `native-v0.1.0-preview.4-android-r1` (and `-r2`, a rebuild for
  the loader-order fix), `native-v0.1.0-preview.5-android-r1`,
  `native-v0.1.0-preview.6-android-r1` and `-r2` are on GitHub Releases, and
  `opencode-native 0.1.0~preview.6-2` is in the signed APT repository. The
  first dev snapshot, `0.1.0-preview.6.dev.268ed10d90` from `packages/cli-rs`
  commit `268ed10d9081d01bd87b1abf74ada173dd19361e` with server floor `2.6.5`,
  is published as `native-v0.1.0-preview.6.dev.268ed10d90-android-r1` and
  `opencode-native 0.1.0~preview.6.dev.268ed10d90-1`. New scheduled builds
  follow upstream `dev` commits touching `packages/cli-rs`.
- **Device run:** the packaged deb installs and starts on a device. The first
  attempt died with `cannot locate symbol "ot_image_destroy"`, because the
  wrapper put `$PREFIX/lib` first on `LD_LIBRARY_PATH` and a stale
  `$PREFIX/lib/libopentui.so` from an older opencode install shadowed this
  package's copy. Fixed in `df22ef8`; re-verification with `-r2` is the
  remaining step.
- **Still open:** a live TUI session (rendering, a completed prompt, the
  `/plugin` host) has not been recorded from the packaged deb. [Tracking issue
  #12](https://github.com/GeneralKaos666/opencode-android/issues/12) covered the
  cross-build failure and is closed. Do not describe the package as
  device-verified until the checklist below is run on a `-r2` install and its
  result is added here.

Manual on-device checklist:

```sh
pkg install opencode-native
cd ~/some-project
opencode-native
```

Confirm all of these:

- The TUI renders and the terminal is restored on exit.
- The client connects to the `opencode` server.
- A prompt completes against a configured provider.
- `/plugin` starts its host with `bun`.
- `LD_LIBRARY_PATH="$PREFIX/libexec/opencode-native" ldd "$PREFIX/libexec/opencode-native/opencode-native.bin"`
  reports no `not found`.

Record the device, Android version, Termux version and observed result here
after the run.

## See also

- [`README.md`](../README.md) for the `opencode` package and the repository.
- [`tests/README.md`](../tests/README.md) for the automated suites and the
  separate Bun CLI smoke test.
- [`vendor/README.md`](../vendor/README.md) for the native cache and the
  OpenTUI build.
- Upstream [`packages/cli-rs`](https://github.com/anomalyco/opencode/tree/HEAD/packages/cli-rs)
  and [`anomalyco/opentui`](https://github.com/anomalyco/opentui).
