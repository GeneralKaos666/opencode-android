# opencode-android

[![latest release](https://img.shields.io/github/v/release/GeneralKaos666/opencode-android)](https://github.com/GeneralKaos666/opencode-android/releases)
[![build](https://github.com/GeneralKaos666/opencode-android/actions/workflows/build-daily.yml/badge.svg)](https://github.com/GeneralKaos666/opencode-android/actions/workflows/build-daily.yml)

Native Android/aarch64 builds of OpenCode for Termux. There is no proot,
no glibc, and no emulation. Two packages are built from this repository:

- `opencode2`: the OpenCode v2 terminal UI. One self-contained binary with
  the renderer and PTY natives embedded.
- `opencode-rune`: the optional OpenCode (Rune) desktop GUI, an X11 client
  of Termux:X11. It is a front end only: it ships no server and needs
  `opencode2`'s local service. See [`docs/rune.md`](docs/rune.md).

![opencode TUI running on Termux](assets/demo.gif)

## Quick start

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh)
opencode auth login   # connect a provider
opencode              # start the TUI
```

The installer registers a signed package repository, installs `opencode2`,
and links `opencode` to it. Later updates arrive through `pkg upgrade`.

Want the GUI as well? It is not a standalone app. It connects to the local
service from `opencode2`, and its package depends on `opencode2`. Run
`pkg install opencode-rune`, start the service with
`opencode serve --service`, then launch the GUI. See
[Rune GUI](#rune-gui-termuxx11).

## Requirements

- Termux from [F-Droid](https://f-droid.org/packages/com.termux/) or
  [GitHub](https://github.com/termux/termux-app/releases). The Play Store
  build is outdated. Run Termux natively, without proot.
- Android 10 or newer (API 29+) on aarch64. Check with `uname -m`; it must
  print `aarch64`. There is no 32-bit build.
- About 500 MB free during install and about 200 MB after. The binary is
  large because the renderer and native modules are embedded.
- Network access to `generalkaos666.github.io` (package repository),
  `raw.githubusercontent.com` and `github.com` (installer and key
  fallback), and your provider's API endpoints at runtime.
- No root. The installer fetches `curl` if needed. The package pulls in
  `ripgrep` and `libc++` automatically.

For the Rune GUI only, you also need Termux:X11 (display `:0`) and Vulkan
through lavapipe (`mesa-vulkan-icd-swrast`). The GUI package declares those
dependencies and also depends on `opencode2`, so apt installs the TUI with
it. Start `opencode2`'s local service (`opencode serve --service`) before
launching the GUI.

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

The default install puts the program in `opencode2` and creates an
`opencode` link to it. Use `opencode` for everything unless you have a
reason to call `opencode2` directly.

The installer verifies the install with `opencode2 --version`. If that
command fails, run `pkg install ripgrep libc++`. See
[Installer options](#installer-options) for other command names.

## Update

```sh
pkg upgrade
```

`pkg upgrade` updates `opencode2`, `opencode-rune` if installed, and the
rest of your packages. The installer sets up the repository for you. To
redo that setup by hand:

```sh
curl -fsSL https://generalkaos666.github.io/opencode-android/opencode-android.gpg \
  -o "$PREFIX/etc/apt/trusted.gpg.d/opencode-android.gpg"
echo "deb https://generalkaos666.github.io/opencode-android stable main" \
  > "$PREFIX/etc/apt/sources.list.d/opencode-android.list"
pkg update
pkg install opencode2
```

The repository is published from every `*-android` release by
[`.github/workflows/apt-repo.yml`](.github/workflows/apt-repo.yml); see
[`apt/README.md`](apt/README.md). `InRelease` is signed with
`0212C5C1A9B09BE76DEC928E83F5DEDF46D11B7F`
(`opencode-android <noreply@example.com>`). It keeps the newest deb of each
package independently, so a Rune release does not evict `opencode2`, or the
other way round.

### Zip and pacman installs

`install.sh --zip` downloads the release zip, checks it against
`SHA256SUMS`, and copies the files into `$PREFIX`. It works the same way,
but `pkg upgrade` will not update it.

Every release also ships a pacman package for a direct file install:

```sh
pacman -U ./opencode2-<ver>-<rev>-aarch64.pkg.tar.xz
pacman -R opencode2     # uninstall (runs the remove hooks, stops the service)
```

Unlike the zip path, the deb and pacman packages run maintainer scripts.
They stop a stale background daemon on install or upgrade (otherwise the
new TUI can time out waiting for the old service), verify `--version`, and
clean up on removal. They also own the `opencode` link, so dpkg or pacman
can remove it cleanly later.

## Uninstall

Package install (the default):

```sh
pkg uninstall opencode2    # or: apt remove opencode2
```

This also removes the `opencode` link, because the package owns it. Remove
the GUI separately:

```sh
pkg uninstall opencode-rune
```

Remove the repository as well:

```sh
rm -f "$PREFIX/etc/apt/sources.list.d/opencode-android.list" \
      "$PREFIX/etc/apt/trusted.gpg.d/opencode-android.gpg"
pkg update
```

Zip install (adjust to the command you chose):

```sh
rm -f  "$PREFIX/bin/opencode2" "$PREFIX/bin/opencode"
rm -rf "$PREFIX/libexec/opencode2" "$PREFIX/libexec/opencode"
rm -f  "$PREFIX/share/doc/opencode2/LICENSE" "$PREFIX/share/doc/opencode/LICENSE"
```

## Rune GUI (Termux:X11)

`opencode-rune` is the OpenCode (Rune) desktop client. It runs as an X11
client of `termux-x11`, without proot or glibc. It is an add-on, not a
standalone app: it has no server of its own and uses the local service from
`opencode2`.

```sh
pkg install opencode-rune    # pulls in opencode2 from the same repo
opencode serve --service     # start the service the GUI connects to
termux-x11 :0 &              # or open the Termux:X11 app; display :0
opencode-rune
```

`pkg install opencode-rune` pulls in `opencode2` automatically. The GUI
cannot start the service for you, so start `opencode serve --service`
before launching `opencode-rune`.

The wrapper sets `DISPLAY=:0`, uses Vulkan through lavapipe, and connects
to Termux's registered OpenCode service
(`$XDG_STATE_HOME/opencode/service-android-termux.json`). The deb ships a
desktop entry and the upstream icon set, so the app also appears in the
launcher.

Rune releases use tags like `rune-v<version>-android-r<rev>`. The
[`build-daily.yml`](.github/workflows/build-daily.yml) scheduler checks
the latest `anomalyco/opencode-rune` tag four times a day (00:00, 06:00,
12:00 and 18:00 UTC, same checks as the CLI) and on `workflow_dispatch`, then calls the reusable
[`build-rune.yml`](.github/workflows/build-rune.yml) only when that release
is missing or a manual force rebuild is requested.
It takes the framework rev from that tag's `Cargo.toml`, so both sources
move together. The package version is the tag without `v`, for example
`0.0.0-dev-520`, with Debian epoch `1` so it upgrades the older `0.1.0`
packages. Patches, build steps and known gaps are in
[`docs/rune.md`](docs/rune.md).

## Installer options

Append options to the installer command:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh) --cmd opencode
```

| Option | Effect |
| --- | --- |
| `--cmd opencode` | Install only the `opencode` command plus `libexec/opencode/opencode.bin`. No `opencode2` name, no link. Uses `--zip`, because the deb always ships both names. |
| `--cmd opencode2` | Default: install `opencode2` and link `opencode` to it. |
| `--link` | With `--cmd opencode2`, create or refresh the `opencode` link. This is the default. |
| `--no-link` | Install `opencode2` but leave an existing `$PREFIX/bin/opencode` alone. Keeps a v1 command working. Uses `--zip`. |
| `--force` | Replace an existing `opencode` that this installer does not manage. It names the package owner when it finds one. |
| `--apt` | Force the package-manager path. This is the default unless `--cmd opencode` or `--no-link` select `--zip`. |
| `--zip` | Download the release zip, verify it against `SHA256SUMS`, and copy the files by hand. |
| `--no-verify` | Zip path only. Skip the `SHA256SUMS` check. Emergency use only. |

`OPENCODE_CMD` and `OPENCODE_FORCE=1` are the environment equivalents of
`--cmd` and `--force`.

If `$PREFIX/bin/opencode` already exists from a hand install (not owned by
any package) and this installer does not manage it:

- Package path (default): the installer stops before changing anything and
  gives you two choices. Use `--zip --no-link` to keep v2 as `opencode2`
  and leave the old command alone, or `--force` to take over `opencode`.
- Zip path: it installs v2 as `opencode2`, leaves the existing `opencode`
  alone, and tells you how to take over later with `--force` or
  `--cmd opencode`.

A dpkg-installed v1 is removed cleanly by apt instead. See
[Migrating from v1](#migrating-from-v1).

## Migrating from v1

- Package path (default): `opencode2` declares
  `Conflicts: opencode, opencode1` and `Replaces: opencode, opencode1`, so
  apt removes a dpkg-installed v1 before installing.
- Hand installs: this installer never silently overwrites a non-package
  `opencode`. It stops and asks you to choose `--zip --no-link` or
  `--force`.
- Zip path: it never overwrites an existing, non-managed `opencode`. You
  get a note plus v2 as `opencode2`. Choose `--force` to take over,
  `--no-link` to keep both untouched, or `--cmd opencode` to install v2
  under that name.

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

**`opencode2 --version` fails right after install.** Run
`pkg install ripgrep libc++`. The package normally pulls these in
automatically.

**`opencode-rune` does not open a window or reports no Vulkan device.**
Start the display first (`termux-x11 :0 &`, display `:0`) and install
`mesa-vulkan-icd-swrast`. Lavapipe is the only ICD that exposes the X11
surface extensions. The wrapper sets `DISPLAY`, `WGPU_BACKEND=vulkan` and
`VK_ICD_FILENAMES` for you.

**`opencode-rune` cannot reach its server.** The GUI is not standalone and
has no bundled server. Install `opencode2`, then start its service with
`opencode serve --service`. Check
`$XDG_STATE_HOME/opencode/service-android-termux.json`.

**Provider login fails.** The installer and package repository need
`generalkaos666.github.io`, `raw.githubusercontent.com` and `github.com`.
After that, `opencode auth login` reaches your provider's own API
endpoints. Check those are reachable from the device.

**How do I know it works?** Run the on-device smoke test,
`bash tests/smoke-device.sh`. It checks the service, PTY, sessions, TUI
frames and file watching with no provider auth needed.

## Releases

TUI releases are built four times a day (00:00, 06:00, 12:00 and 18:00
UTC) from the latest stable upstream `v2.*` tag
([`anomalyco/opencode`](https://github.com/anomalyco/opencode)), plus
manual runs. Scheduled runs create a release only when upstream moved. A
manual run rebuilds the chosen tag. A new revision gets a `-rN` tag, and a
manual run that replaces an existing revision deletes that release first.

TUI releases use tags like `v<ver>-android` or `v<ver>-android-r<rev>`:

| Artifact | What it is for |
| --- | --- |
| `opencode2-<ver>-android-aarch64.zip` | Direct download, used by the `--zip` installer |
| `opencode2_<ver>-<rev>_aarch64.deb` | Termux package, also published to the APT repository |
| `opencode2-<ver>-<rev>-aarch64.pkg.tar.xz` | pacman package for direct install |
| `SHA256SUMS` | Checksums checked by the `--zip` installer |

Rune releases use tags like `rune-v<ver>-android-r<rev>`:

| Artifact | What it is for |
| --- | --- |
| `opencode-rune_<ver>-<rev>_aarch64.deb` | Termux package, also published to the APT repository |
| `opencode-rune-<ver>-<rev>-aarch64.zip` | Direct download (wrapper plus `opencode-desktop`) |
| `opencode-rune-<ver>-<rev>-SHA256SUMS` | Checksums for the deb and zip |

Rune releases are created with `--latest=false`, so the newest `opencode2`
release stays GitHub's Latest release.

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
- GUI: `opencode-rune` is a Rust build of `anomalyco/opencode-rune` at the
  latest upstream tag, against the `anomalyco/rune` rev declared by that
  tag's `Cargo.toml`. Its Ghostty terminal crate is built for the Android
  ABIs. Patches teach winit and wgpu to use X11 instead of the NativeActivity
  backend, enable `arboard` for X11, and preload a shim that raises Bionic's
  pthread TLS key limit. See [`docs/rune.md`](docs/rune.md).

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
`apt-repo.sh`, and the GUI and native cache: `rune-source`, `vendor`,
`fetch-vendors`, `build-vendors` and `archive-vendors`. CI runs them on every
push and pull request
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
make package UPSTREAM_TAG=v2.2.4   # zip/deb/pacman from a prebuilt CLI
make rune               # fetch latest Rune tag, build the GUI
make package-rune       # deb/zip from out/rune/opencode-desktop
make apt-repo           # signed APT repo from out/*.deb (SIGN=0 skips gpg)
make clean              # remove work/, out/, upstream/, dist/, apt-repo/
```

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
`vendor/manifest.txt`. `.github/workflows/build-vendors.yml` is the manual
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

The Rune GUI builds with `make rune`, which resolves the latest upstream
tag, takes the framework rev from its `Cargo.toml`, clones and patches both
sources, then runs `cargo build --target aarch64-linux-android`. Set
`OPENCODE_RUNE_TAG` (and optionally `OPENCODE_RUNE_REV` or `RUNE_REV`) to
pin a build. Package it with `make package-rune`. CI runs both from
[`.github/workflows/build-daily.yml`](.github/workflows/build-daily.yml),
which calls the reusable `build-cli.yml` and `build-rune.yml` workflows. You
need Android NDK r28b, Zig 0.17.x (for the Ghostty VT build script), Rust
with the Android target, and the crate checksum in `rune.env`. Scheduled
builds follow tags automatically; if upstream changes the patch context,
regenerate `patches/` and raise `RUNE_VERSION_SUFFIX`. Full steps are in
[`docs/rune.md`](docs/rune.md).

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
  prior art for OpenCode on Termux. This installer reuses its `opencode2`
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
  renderer, PTY and Rune natives for bionic.
- [**anomalyco/rune**](https://github.com/anomalyco/rune) and
  [**anomalyco/opencode-rune**](https://github.com/anomalyco/opencode-rune):
  the GUI framework and desktop client packaged as `opencode-rune`.
- **The Termux community**: the packages, ports and notes that make native
  builds like this possible.

## License

MIT. See [`LICENSE`](LICENSE).
