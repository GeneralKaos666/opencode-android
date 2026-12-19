# opencode-android

[![latest release](https://img.shields.io/github/v/release/GeneralKaos666/opencode-android)](https://github.com/GeneralKaos666/opencode-android/releases)
[![build](https://github.com/GeneralKaos666/opencode-android/actions/workflows/build-daily.yml/badge.svg)](https://github.com/GeneralKaos666/opencode-android/actions/workflows/build-daily.yml)

Native Android/aarch64 builds of OpenCode for Termux. There is no proot,
no glibc, and no emulation. This repository builds two packages:

- `opencode`: the OpenCode v2 server, CLI and TypeScript TUI. One
  self-contained binary with the renderer and PTY natives embedded.
- `opencode-native`: the Rust TUI client from upstream `packages/cli-rs`.
  It runs against `opencode` and links the OpenTUI shared library. See
  [`docs/native.md`](docs/native.md).

![opencode TUI running on Termux](assets/demo.gif)

## Not affiliated with the OpenCode team

This repository is an independent, community packaging project. It is not
built, maintained, endorsed, or supported by the OpenCode team, and it is not
affiliated with them in any way. The name "OpenCode" is used only to describe
the upstream software this project packages.

## Quick start

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh)
opencode auth login   # connect a provider
opencode              # start the TUI
```

The installer registers a signed package repository, installs `opencode`,
and puts the command on `$PATH`. Later updates arrive through `pkg upgrade`.

## Requirements

- Termux from [F-Droid](https://f-droid.org/packages/com.termux/) or
  [GitHub](https://github.com/termux/termux-app/releases). The Play Store
  build is outdated. Run Termux natively, without proot.
- Android 10 or newer (API 29+) on aarch64. Check with `uname -m`; it must
  print `aarch64`. There is no 32-bit build.
- About 500 MB free during install and about 300 MB after. The binary is
  large because the renderer and native modules are embedded.
- Network access to `generalkaos666.github.io` (package repository),
  `raw.githubusercontent.com` and `github.com` (installer and key
  fallback), and your provider's API endpoints at runtime.
- No root. The installer fetches `curl` if needed. The package pulls in
  `ripgrep` and `libc++` automatically.

## Install

1. Run the installer:

   ```sh
   bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh)
   ```

2. Connect a provider:

   ```sh
   opencode auth login
   ```

3. Start the TUI:

   ```sh
   opencode
   ```

The installer puts the wrapper in `$PREFIX/bin/opencode` and the binary in
`$PREFIX/libexec/opencode/opencode.bin`. Use `opencode` for everything.

The installer verifies the install with `opencode --version`. If that
command fails, run `pkg install ripgrep libc++`. See
[Installer options](#installer-options) for the remaining flags.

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
Package: opencode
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

## Update

```sh
pkg upgrade
```

`pkg upgrade` updates `opencode` and the rest of your packages. The installer
sets up the repository for you. To redo that setup by hand:

```sh
curl -fsSL https://generalkaos666.github.io/opencode-android/opencode-android.gpg \
  -o "$PREFIX/etc/apt/trusted.gpg.d/opencode-android.gpg"
echo "deb https://generalkaos666.github.io/opencode-android stable main" \
  > "$PREFIX/etc/apt/sources.list.d/opencode-android.list"
pkg update
pkg install opencode
```

The repository is published from every `*-android` release by
[`.github/workflows/apt-repo.yml`](.github/workflows/apt-repo.yml); see
[`apt/README.md`](apt/README.md). `InRelease` is signed with
`0212C5C1A9B09BE76DEC928E83F5DEDF46D11B7F`
(`opencode-android <noreply@example.com>`). It keeps the newest deb of each
package independently.

Existing `opencode2` installs migrate automatically: `opencode` declares
`Breaks: opencode2` and `Replaces: opencode2`, so `pkg upgrade` removes the old
package and its command, then installs `opencode`.

### Zip and pacman installs

`install.sh --zip` downloads the release zip, checks it against
`SHA256SUMS`, and copies the files into `$PREFIX`. It works the same way,
but `pkg upgrade` will not update it.

Every release also ships a pacman package for a direct file install:

```sh
pacman -U ./opencode-<ver>-<rev>-aarch64.pkg.tar.xz
pacman -R opencode     # uninstall (runs the remove hooks, stops the service)
```

Unlike the zip path, the deb and pacman packages run maintainer scripts.
They stop a stale background daemon on install or upgrade (otherwise the
new TUI can time out waiting for the old service), verify `--version`, and
clean up on removal. The package owns `$PREFIX/bin/opencode`, so dpkg or
pacman can remove it cleanly later.

## Uninstall

Package install (the default):

```sh
pkg uninstall opencode    # or: apt remove opencode
```

This removes the package-owned wrapper and binary.

Remove the repository as well, including the optional pin from the warning
above:

```sh
rm -f "$PREFIX/etc/apt/sources.list.d/opencode-android.list" \
      "$PREFIX/etc/apt/trusted.gpg.d/opencode-android.gpg" \
      "$PREFIX/etc/apt/preferences.d/opencode-android.pref"
pkg update
```

Zip install:

```sh
rm -f  "$PREFIX/bin/opencode"
rm -rf "$PREFIX/libexec/opencode"
rm -f  "$PREFIX/share/doc/opencode/LICENSE"
```

## Rust TUI (`opencode-native`)

`opencode-native` is OpenCode's Rust terminal client, built from upstream
`packages/cli-rs`. It is a client, not a server and not a GUI: it talks to
the `opencode` server, uses the same provider login, and links the Android
OpenTUI shared library at the version the fetched client pins (0.9.18 today;
see [the OpenTUI pin](docs/native.md#the-opentui-pin)).

**Preview:** `opencode-native` is published in the same signed APT repository
and on GitHub Releases. Builds follow the newest upstream `dev` commit
touching `packages/cli-rs` as `<latest cli-rs version>.dev.<shortsha>`
revisions; a released tag can still be pinned. A live TUI session on a device
is still being verified; see the
[verification status](docs/native.md#verification-status).

```sh
pkg install opencode-native
```

The package depends on `opencode` at or above the bundled server version,
and on `bun`, so `pkg` installs the server and Bun automatically. Bun is
required for TypeScript TUI plugins; plain script plugins work without it.
Start the client with `opencode-native` in any project. `opencode` remains
the server, login and CLI command.

Build commands, pinning, limitations and troubleshooting are in
[`docs/native.md`](docs/native.md).

## GUI (moved to its own repository)

The OpenCode desktop GUI now lives in
[`GeneralKaos666/opencode-rune-android`](https://github.com/GeneralKaos666/opencode-rune-android).
That repository is private and archival. This repository no longer builds or
publishes the GUI: the APT index stops listing `opencode-rune` at its next
publish, so update it from the new repository instead.

## Installer options

Append options to the installer command:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh) --zip
```

| Option | Effect |
| --- | --- |
| `--force` | Replace an existing `$PREFIX/bin/opencode` that this installer does not manage. It names the package owner when it finds one. |
| `--apt` | Force the package-manager path. This is the default. |
| `--zip` | Download the release zip, verify it against `SHA256SUMS`, and copy the files by hand. |
| `--no-verify` | Zip path only. Skip the `SHA256SUMS` check. Emergency use only. |

`OPENCODE_FORCE=1` is the environment equivalent of `--force`.

If `$PREFIX/bin/opencode` already exists from a hand install (not owned by
any package) and this installer does not manage it, the installer stops before
changing anything. Re-run with `--force` to replace it, or remove the old
command first.

A dpkg-installed v1 is removed cleanly by apt instead. See
[Migrating from v1](#migrating-from-v1).

## Migrating from v1

- Package path (default): apt replaces a dpkg-installed `opencode` in place.
  The package also declares `Conflicts: opencode1` and
  `Replaces: opencode1` for repositories that published v1 under that name.
- Hand installs: this installer never silently overwrites a non-package
  `opencode`. Re-run with `--force` after removing the old command, or remove
  the old command first.
- Existing `opencode2` installs: `pkg upgrade` removes the old package through
  `opencode`'s `Breaks`/`Replaces`, and the command becomes `opencode`.

## Troubleshooting

**`uname -m` does not print `aarch64`.** There is no 32-bit build. This only
runs on 64-bit ARM (API 29 or newer).

**Termux from the Play Store is missing packages or fails.** Install Termux
from [F-Droid](https://f-droid.org/packages/com.termux/) or
[GitHub](https://github.com/termux/termux-app/releases), and make sure it
runs natively without proot.

**The TUI times out waiting for an old background service.** A stale
`opencode-pty` daemon from an earlier install is still running. The deb and
pacman packages stop it on install or upgrade. The zip path does not, so
kill it with `pkill -f opencode-pty` or switch to the package path.

**Errors about `/tmp` not being writable.** The PTY daemon socket lives
under `$TMPDIR`, not `/tmp`. Android does not let a non-root app write to
`/tmp`. Do not unset `TMPDIR`.

**`opencode --version` fails right after install.** Run
`pkg install ripgrep libc++`. The package normally pulls these in
automatically.

**Provider login fails.** The installer and package repository need
`generalkaos666.github.io`, `raw.githubusercontent.com` and `github.com`.
After that, `opencode auth login` reaches your provider's own API
endpoints. Check those are reachable from the device.

**How do I know it works?** Run the on-device smoke test,
`bash tests/smoke-device.sh`. It checks the service, PTY, sessions, TUI
frames and file watching with no provider auth needed.

## Releases

`opencode` releases are built four times a day (00:00, 06:00, 12:00 and
18:00 UTC) from the latest stable upstream `v2.*` tag
([`anomalyco/opencode`](https://github.com/anomalyco/opencode)), plus
manual runs. Scheduled runs create a release only when upstream moved. A
manual run rebuilds the chosen tag. A new revision gets a `-rN` tag, and a
manual run that replaces an existing revision deletes that release first.

`opencode` releases use tags like `v<ver>-android` or `v<ver>-android-r<rev>`:

| Artifact | What it is for |
| --- | --- |
| `opencode-<ver>-android-aarch64.zip` | Direct download, used by the `--zip` installer |
| `opencode_<ver>-<rev>_aarch64.deb` | Termux package, also published to the APT repository |
| `opencode-<ver>-<rev>-aarch64.pkg.tar.xz` | pacman package for direct install |
| `SHA256SUMS` | Checksums checked by the `--zip` installer |

## How it works

- CLI: `bun build --compile` with Bun's official `android` base binary,
  plus small patches in `patches/` that map the build onto Android:
  watcher `android-arm64` binding, pty `android` to `musl` slot mapping,
  musl opentui selection, loader `android` to `linux-musl` mapping, and
  `getBackend` `android` to `inotify`.
- Renderer: `libopentui.so` is cross-compiled for bionic with Zig 0.17 and
  NDK r28, published per version on the `vendors` GitHub release, and
  embedded into the CLI. CI fetches the verified asset and builds from
  source only when a new opentui version is absent. See
  [`vendor/README.md`](vendor/README.md).
- PTY: the `opencode-pty` daemon is upstream's static musl build
  (`@opencode/pty-linux-arm64-musl`, embedded through the android to musl
  slot). It runs on bionic.
  `patches/daemon-pty-socket-android.patch` points its socket root at
  `$TMPDIR`. The `librust_pty` cdylib is cross-compiled with cargo and NDK
  r28, published per version, and swapped into bun-pty's slot before the
  build because bun-pty ships no Android prebuild. The wrapper sets
  `LD_LIBRARY_PATH` for `libc++_shared.so`.

The full build story is in [`docs/REPORT.md`](docs/REPORT.md).

## Testing

Automated tests use bats. They cover the installer, packaging and shipped
artifacts, and need no device or upstream access. The runner clones a
pinned bats-core once if `bats` is not installed.

```sh
bash tests/run.sh                  # syntax checks plus all suites
bash tests/run.sh install          # one suite
```

Suites cover `install.sh`, `package.sh`, the shipped wrapper,
`apt-repo.sh`, the repository layout, the native cache (`repo`, `vendor`,
`fetch-vendors`, `build-vendors`, `archive-vendors`) and the native client
(`native-source`, `native-fetch`, `native-package`, `native-wrapper`). CI
runs them on every push and pull request
([`.github/workflows/tests.yml`](.github/workflows/tests.yml)). See
[`tests/README.md`](tests/README.md) for details.

On-device acceptance is separate. `tests/smoke-device.sh` runs on a real
Termux device against the installed build. The maintainer runs it before
publishing a release and pastes the report into the release notes. It
checks service lifecycle, PTY spawn, session create and delete, TUI frames,
watcher subscribe plus inotify, and native-load failure signatures, with no
provider auth needed.

```sh
bash tests/smoke-device.sh          # --cmd NAME to probe another command
```

## Building from source

The full native build runs in CI on Linux x86_64. Local `make` targets
reproduce the stages that do not need the toolchain (`make help` lists
them):

```sh
make test               # bats suite (TEST=install for one suite)
make lint               # shellcheck, plus actionlint if installed
make check-vendor       # manifest checksums and ELF gates for vendor/
make vendors            # verify the vendor cache, stage natives into out/
make package UPSTREAM_TAG=v2.4.5   # zip/deb/pacman from a prebuilt CLI
make apt-repo           # signed APT repo from out/*.deb (SIGN=0 skips gpg)
make clean              # remove work/, out/, upstream/, dist/, apt-repo/
```

`opencode-native` has its own stages: `scripts/fetch-native.sh`,
`scripts/build-native.sh`, then `make package-native`. See
[`docs/native.md`](docs/native.md) for the required NDK, Rust toolchain and
version variables.

`make package` needs the CI-built CLI at
`dist/cli/cli-linux-arm64-android/bin/opencode`. Override the workspace with
`WORKSPACE=...`. It also needs `zip`, `dpkg-deb` and `xz`: install
`zip dpkg xz-utils` on Termux, or `zip dpkg-dev xz-utils` on Debian or
Ubuntu. It fails clearly when the binary or `UPSTREAM_TAG` is missing.
`SUFFIX=2` makes a packaging-only rebuild.

Vendor rebuilds use `scripts/build-vendors.sh` through `make vendors`. The
script resolves each native in order: a local file, a verified fetch from
the `vendors` release, then a source build. It builds only what is missing.

```sh
make vendors VENDORS=pty FORCE=1   # rebuild librust_pty (needs cargo and NDK)
```

A source rebuild needs Zig 0.17 plus NDK r28 for the renderer, or cargo
plus NDK r28 for `librust_pty`. Local runs stage the result into `out/` and
leave `vendor/` untouched. CI runs the script with `--publish`, which
uploads the new native to the `vendors` release and commits only
`vendor/manifest.txt` through GitHub's GraphQL API (signed by GitHub, so
protected branches accept it). `.github/workflows/build-vendors.yml` is the manual
counterpart: pick `vendors`, set `force`, and optionally resolve versions
from `upstream_tag`.

Old tags whose natives predate the release can be rebuilt after a manual
download:

```sh
gh release download vendors -p 'libopentui-0.9.9-android-aarch64.so' -O vendor/
```

To reproduce the full build by hand you need Zig 0.17, Android NDK r28b,
Rust with the `aarch64-linux-android` target, and the Bun version pinned per
release. Natives published on the `vendors` release let repeat builds skip
the toolchain entirely. See
[`.github/workflows/build-daily.yml`](.github/workflows/build-daily.yml)
and [`vendor/README.md`](vendor/README.md).

## Repository size

Compiled natives live on the `vendors` GitHub release. The APT pool is a
single orphan commit on `gh-pages`. Neither grows the main branch. History
was rewritten on 2026-12-01, so clones made before that date must be
re-cloned. `git fetch` cannot reconcile the rewritten commits.

## Credits

This project builds on the work of many:

- [**anomalyco/opencode**](https://github.com/anomalyco/opencode):
  upstream OpenCode v2, and its `bun build --compile` pipeline that made an
  Android base binary possible.
- [**guysoft/opencode-termux**](https://github.com/guysoft/opencode-termux):
  prior art for OpenCode on Termux. This installer reuses its `opencode`
  wrapper layout, its `v2-android.patch` (bionic includes,
  pthread/miniaudio/Yoga shims), and its Zig dependency prep notes.
- **dextune** and **Thr45hx**: earlier attempts (v1 with Bun and WebKit
  cross-compiled from source) that mapped out what breaks on Termux.
- [**Bun**](https://bun.sh): the official `android` base binary that
  removed the need for a source-built runtime.
- [**anomalyco/opentui**](https://github.com/anomalyco/opentui): the TUI
  renderer. Its sources cross-compile to a bionic `libopentui.so`.
- [**anomalyco/opencode**](https://github.com/anomalyco/opencode) (its
  `packages/process-daemon` crate, published as `@opencode/pty`) and
  [**sursaone/bun-pty**](https://github.com/sursaone/bun-pty): the PTY
  daemon and the `rust-pty` cdylib cross-compiled for Android.
- [**@parcel/watcher**](https://github.com/parcel-bundler/watcher):
  directory watching through its official `android-arm64` (inotify)
  binding.
- [**ripgrep**](https://github.com/BurntSushi/ripgrep): file finding
  through the ripgrep fallback. The fff native indexer is disabled because
  it segfaults the server on some project trees.
- [**Zig**](https://ziglang.org) and the
  [**Android NDK**](https://developer.android.com/ndk): cross-compiling the
  renderer and PTY natives for bionic.
- **The Termux community**: the packages, ports and notes that make native
  builds like this possible.

## License

MIT. See [`LICENSE`](LICENSE).
