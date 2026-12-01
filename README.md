# opencode-android

[![latest release](https://img.shields.io/github/v/release/GeneralKaos666/opencode-android)](https://github.com/GeneralKaos666/opencode-android/releases)
[![build](https://github.com/GeneralKaos666/opencode-android/actions/workflows/build-daily.yml/badge.svg)](https://github.com/GeneralKaos666/opencode-android/actions/workflows/build-daily.yml)

Pure Android/aarch64 builds of upstream OpenCode, for native Termux —
no proot, no glibc runners, true bionic single binaries.

![opencode TUI running on Termux](assets/demo.gif)

## Quick start

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh)
opencode auth login   # connect a provider
opencode              # TUI
```

The default installs `opencode2` and links `opencode` → `opencode2`, so
`opencode` is v2. Want a different name? See [Installer options](#installer-options).
Updates arrive through `pkg upgrade`.

What you get:

- True bionic build — no proot, no glibc runners, no patchelf shims.
- Everything embedded: `opencode2` + `opencode2.bin`, no sidecar libraries.
- TUI, recursive file watching, and PTY/shell execution verified on-device.
- Updates through `pkg upgrade`, like any other program.

A separate `opencode-rune` package carries the OpenCode (Rune) GUI for Termux:X11 (see
[`docs/rune.md`](docs/rune.md)).

## Contents

- [Prerequisites](#prerequisites)
- [Installation](#installation)
- [Installer options](#installer-options)
- [Uninstall](#uninstall)
- [Install and update via the package manager](#install-and-update-via-the-package-manager)
- [Migrating from v1](#migrating-from-v1)
- [Releases](#releases)
- [How it works](#how-it-works)
- [Testing](#testing)
- [Building from source](#building-from-source)
- [Troubleshooting](#troubleshooting)
- [Credits](#credits)
- [License](#license)

## Prerequisites

- **Termux** (get it from [F-Droid](https://f-droid.org/packages/com.termux/)
  or [GitHub](https://github.com/termux/termux-app/releases) — the Play
  Store build is outdated), running natively (no proot).
- **Android 10 or newer** (API 29+) on **aarch64** (`uname -m` must print
  `aarch64`; there is no 32-bit build).
- **~500 MB free** while installing (~200 MB once installed: the
  single-binary build plus its `ripgrep`/`libc++` dependencies).
- **Network access** to `generalkaos666.github.io/opencode-android`
  (package repository), `raw.githubusercontent.com` and `github.com`
  (installer/key fallback), plus your provider's API endpoints at runtime.
- No root needed. The installer fetches its own dependencies (`curl`;
  the package pulls in `ripgrep` and `libc++` automatically).

## Installation

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh)
```

Then:

```sh
opencode auth login   # connect a provider
opencode              # TUI
```

The installer registers the signed APT repository
(`https://generalkaos666.github.io/opencode-android`), installs the `opencode2`
package with the system package manager (linking `opencode` → `opencode2`),
and verifies with `opencode2 --version`. Later updates arrive through
`pkg upgrade`, like any other program.

### Which command name do you want?

| You want | Use |
| --- | --- |
| v2 as plain `opencode`, no `opencode2` name, no symlink | `--cmd opencode` |
| The default: `opencode2` + an `opencode` → `opencode2` link | (no flag) |
| Keep an existing hand-installed `opencode` (e.g. v1) untouched | `--zip --no-link` |
| Replace a non-managed `opencode` command | `--force` |

Full flags below.

### Installer options

Append options to the command:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh) --cmd opencode
```

| Option | Effect |
| --- | --- |
| `--cmd opencode` | **Run from just the `opencode` command.** Installs `opencode` + `libexec/opencode/opencode.bin` only — no `opencode2` name, no symlink (uses `--zip`; the deb always ships both names). |
| `--cmd opencode2` | Default: install `opencode2` and link `opencode` → `opencode2`. |
| `--link` | (with `--cmd opencode2`) Create/refresh the `opencode` → `opencode2` symlink — the default. |
| `--no-link` | Install `opencode2` but never touch an existing `$PREFIX/bin/opencode` (keeps a v1 command working; uses `--zip`). |
| `--force` | Replace an existing `opencode` that this installer does not manage (it names the package owner if one is found). |
| `--apt` | Force the package-manager path (default unless `--cmd opencode` / `--no-link` imply `--zip`). |
| `--zip` | Legacy path: download the release zip, **verify it against `SHA256SUMS`**, and copy the files by hand. |
| `--no-verify` | (zip only) Skip the `SHA256SUMS` check — emergency use only; verification is on by default. |

`OPENCODE_CMD` / `OPENCODE_FORCE=1` are the environment equivalents of
`--cmd` / `--force`.

If `$PREFIX/bin/opencode` already exists from a hand install (not owned by
any package) and is not managed by this installer:

- **Package path (default):** the installer **stops before changing
  anything** and offers two explicit choices: `--zip --no-link` (v2 stays
  available as `opencode2`, the old command is untouched) or `--force`
  (take over the `opencode` command).
- **Zip path:** it installs v2 as `opencode2`, leaves the existing
  `opencode` alone, and notes how to take over later (`--force`, or
  `--cmd opencode`).

A dpkg-installed v1 is removed cleanly by apt instead (see Migrating from
v1).

### Uninstall

Package install (the default):

```sh
pkg uninstall opencode2   # or: apt remove opencode2
```

This also removes the `opencode` → `opencode2` link (owned by the package).
To drop the repository itself as well:

```sh
rm -f "$PREFIX/etc/apt/sources.list.d/opencode-android.list" \
      "$PREFIX/etc/apt/trusted.gpg.d/opencode-android.gpg"
pkg update
```

Zip install (adjust to the command you chose):

```sh
rm -f  "$PREFIX/bin/opencode2" "$PREFIX/bin/opencode"   # drop the ones you have
rm -rf "$PREFIX/libexec/opencode2" "$PREFIX/libexec/opencode"
rm -f  "$PREFIX/share/doc/opencode2/LICENSE" "$PREFIX/share/doc/opencode/LICENSE"
```

## Install and update via the package manager

The installer registers a signed APT repository and installs `opencode2`
through `pkg`, so updates behave like any other program:

```sh
pkg upgrade            # updates opencode2 together with everything else
```

Manual setup (if you ever need to redo it by hand — the installer does this):

```sh
curl -fsSL https://generalkaos666.github.io/opencode-android/opencode-android.gpg \
  -o "$PREFIX/etc/apt/trusted.gpg.d/opencode-android.gpg"
echo "deb https://generalkaos666.github.io/opencode-android stable main" \
  > "$PREFIX/etc/apt/sources.list.d/opencode-android.list"
pkg update
pkg install opencode2
```

The repository is published from every `*-android` release by
`.github/workflows/apt-repo.yml` (see `apt/README.md`); `InRelease` is
signed with `0212C5C1A9B09BE76DEC928E83F5DEDF46D11B7F`
(`opencode-android <noreply@example.com>`).

Prefer the legacy path? `install.sh --zip` downloads the release zip
directly (SHA256SUMS-verified) and copies the files by hand — same layout,
but `pkg upgrade` will not update it. Every release also still ships a
pacman `.pkg.tar.xz` for direct download:

```sh
# pacman (direct file install, not a repository)
pacman -U ./opencode2-<ver>-<rev>-aarch64.pkg.tar.xz
pacman -R opencode2     # uninstall (runs the remove hooks, stops the service)
```

The packages carry maintainer scripts the zip path cannot: they stop a
stale background daemon on install/upgrade (otherwise the new TUI times out
waiting for the old service), verify `--version`, and clean up on removal.
They also ship the `opencode` → `opencode2` link, so dpkg/pacman own it —
no out-of-band `ln -sf` over another package's file.

Upgrades: the `.deb` is published to the APT repository above, so
`pkg upgrade` fetches new versions automatically — no need to revisit the
release page. (The pacman archive is still a direct download: re-run
`pacman -U …` per release.) The package manager tracks ownership, so
`pkg uninstall` / `pacman -R` fully uninstall.

## Migrating from v1

- **Package path (default):** `opencode2` declares
  `Conflicts: opencode, opencode1` and `Replaces: opencode, opencode1`, so
  apt removes a dpkg-installed v1 cleanly before installing. A
  hand-installed (non-dpkg) `opencode` is never silently overwritten: the
  installer stops and tells you to pick `--zip --no-link` or `--force`.
- **Zip path (`--zip`):** never silently overwrites an existing, non-managed
  `opencode` command. You get an explicit note plus v2 as `opencode2`, and
  decide: `--force` to take over, `--no-link` to keep both untouched, or
  `--cmd opencode` to install v2 directly under that name.

## Releases

Built four times a day (00:00, 06:00, 12:00 & 18:00 UTC) from the latest
stable upstream `v2.*` tag (`anomalyco/opencode`), plus manual runs. On
scheduled runs a release is created only when upstream moved; a manual run
rebuilds the chosen tag (same revision replaces its existing release).

| Artifact | What it's for |
| --- | --- |
| `opencode2-<ver>-android-aarch64.zip` | Direct download, used by the `--zip` installer |
| `opencode2_<ver>-<rev>_aarch64.deb` | Termux package; also published to the APT repo, so `pkg upgrade` picks it up |
| `opencode2-<ver>-<rev>-aarch64.pkg.tar.xz` | pacman package for direct install |
| `SHA256SUMS` | Checksums; the `--zip` installer verifies against this |


## How it works

- CLI: `bun build --compile` with Bun's official `android` base binary,
  plus small patches (`patches/`) mapping the build onto Android
  (watcher `android-arm64` binding, pty `android→musl` slot mapping,
  musl opentui selection, loader android→linux-musl mapping,
  `getBackend` android→inotify).
- Renderer: `libopentui.so` cross-compiled for bionic with Zig 0.17 + NDK
  r28, **published per version** on the `vendors` GitHub release and
  embedded into the CLI (CI fetches the verified asset and builds from
  source only when a new opentui version is absent — see
  `vendor/README.md`). No android asset exists upstream, so the musl
  slot + loader mapping is the only embedding path (by design).
- PTY: the `opencode-pty` daemon is upstream's static musl build
  (`@opencode/pty-linux-arm64-musl`, embedded through the android→musl
  slot) — it runs on bionic, and `patches/daemon-pty-socket-android.patch`
  points its socket root at `$TMPDIR` (`/tmp` is not writable on Android).
  The `librust_pty` cdylib is cross-compiled with cargo + NDK r28
  (**published per version**) and swapped into bun-pty's slot pre-build
  (bun-pty ships no Android prebuild). Wrapper sets `LD_LIBRARY_PATH`
  for `libc++_shared.so`. Node-pty SEA path stays unused (Bun binary only).

Full story: [`docs/REPORT.md`](docs/REPORT.md).

## Testing

Automated tests (bats) cover the installer, packaging and the shipped
artifacts — no device or upstream access needed (the runner clones a pinned
bats-core once if `bats` is not installed):

```sh
bash tests/run.sh                  # syntax checks + all suites
bash tests/run.sh install          # one suite
```

CI runs them on every push and PR (`.github/workflows/tests.yml`).
See [`tests/README.md`](tests/README.md) for details.

On-device acceptance (`tests/smoke-device.sh`) is separate: the maintainer
runs it on a real Termux device before publishing a release — it probes the
installed build (service lifecycle, PTY spawn, session CRUD, TUI frames,
watcher subscribe + inotify, native-load signature scan) with no provider
auth needed, and prints a report block to paste into the release notes:

```sh
bash tests/smoke-device.sh          # --cmd NAME to probe another command
```

## Building from source

Fast, local stages work anywhere via `make` (`make help` lists targets):

```sh
make test               # bats suite (TEST=install for one suite)
make lint               # shellcheck (+ actionlint if installed)
make check-vendor       # manifest checksums + ELF gates for vendor/
make vendors            # verify vendor cache, stage natives into out/
make package UPSTREAM_TAG=v2.2.4   # zip/deb/pacman from a prebuilt CLI (SUFFIX=2 for a packaging-only rebuild)
make apt-repo           # signed APT repo from out/*.deb (SIGN=0 skips gpg)
make clean              # remove work/, out/, upstream/, dist/, apt-repo/
```

`make package` needs the CI-built CLI at
`dist/cli/cli-linux-arm64-android/bin/opencode`
(override the workspace with `WORKSPACE=...`), plus `zip`, `dpkg-deb` and
`xz` (`pkg install zip dpkg xz-utils` on Termux, `apt install zip
dpkg-dev xz-utils` on Debian/Ubuntu). It fails clearly when the binary or
`UPSTREAM_TAG` is missing.

Vendor rebuilds (`scripts/build-vendors.sh`, also via `make vendors`) resolve
each native in order — local file, verified fetch from the `vendors` release,
source build — and only build what is missing:

```sh
make vendors VENDORS=pty FORCE=1   # rebuild librust_pty (needs cargo + NDK)
```

Rebuilding from source needs Zig 0.17 + NDK r28 (renderer) or cargo +
NDK r28 (librust_pty). Local runs stage the result into `out/` and leave
`vendor/` untouched; CI runs the script with `--publish`, which uploads the
new native to the `vendors` release and commits only `vendor/manifest.txt`.
`.github/workflows/build-vendors.yml` is the manual counterpart (dispatch:
pick `vendors`, set `force`, optionally resolve versions from
`upstream_tag`).

Old tags whose natives predate the release can still be rebuilt after a
manual download:

```sh
gh release download vendors -p 'libopentui-0.9.9-android-aarch64.so' -O vendor/
```

The full native build (upstream clone → patches → Zig/NDK renderer +
cargo/NDK librust_pty → Bun compile → package → release) runs in CI on
Linux x86_64 — see [`.github/workflows/build-daily.yml`](.github/workflows/build-daily.yml).
To reproduce it by hand you need Zig 0.17, Android NDK r28b, Rust with the
`aarch64-linux-android` target, and the Bun version pinned per release;
natives published on the `vendors` release make repeat builds skip the
toolchain entirely (see `vendor/README.md`).

## Repository size

Compiled natives live on the `vendors` GitHub release and the APT pool is a
single orphan commit on `gh-pages`, so neither grows the repository. History
was rewritten on 2026-12-01: clones made before that date must be re-cloned
(`git fetch` cannot reconcile the rewritten commits).

## Troubleshooting

**`uname -m` doesn't print `aarch64`.** There is no 32-bit build. This only
runs on 64-bit ARM (API 29+).

**Termux from the Play Store is missing packages or fails.** The Play Store
build is outdated and unmaintained. Install Termux from
[F-Droid](https://f-droid.org/packages/com.termux/) or
[GitHub](https://github.com/termux/termux-app/releases), and make sure it
runs natively (no proot).

**The TUI times out waiting for an old background service.** A stale
`opencode-pty` daemon from an earlier install is still running. The `.deb`
and `.pkg.tar.xz` packages stop it on install/upgrade; the `--zip` path does
not, so kill it manually (`pkill -f opencode-pty`) or switch to the package
path.

**Errors about `/tmp` not being writable.** The PTY daemon socket lives under
`$TMPDIR`, not `/tmp` (which Android does not allow a non-root app to write).
Don't unset `TMPDIR`.

**`opencode2 --version` fails right after install.** Run
`pkg install ripgrep libc++` — those are dependencies the package normally
pulls in automatically.

**How do I know it works?** Run the on-device smoke test —
`bash tests/smoke-device.sh` — which probes the service, PTY, sessions, TUI
frames, and file watching with no provider auth needed.

**Provider login fails.** The installer and package repository need
`generalkaos666.github.io`, `raw.githubusercontent.com` and `github.com`;
after that, `opencode auth login` reaches your provider's own API endpoints.
Check those are reachable from the device.

## Credits

This project builds on the work of many:

- [**anomalyco/opencode**](https://github.com/anomalyco/opencode) —
  upstream OpenCode v2, and its `bun build --compile` pipeline that made an
  Android base binary possible in the first place.
- [**guysoft/opencode-termux**](https://github.com/guysoft/opencode-termux) —
  prior art for OpenCode on Termux: the `opencode2` wrapper layout this
  installer reuses, the `v2-android.patch` used here (bionic includes,
  pthread/miniaudio/Yoga shims), and the Zig dependency prep notes.
- **dextune** and **Thr45hx** — earlier attempts (v1 with Bun + WebKit
  cross-compiled from source) that mapped out what breaks on Termux.
- [**Bun**](https://bun.sh) — the official `android` base binary that
  removed the need for a source-built runtime.
- [**anomalyco/opentui**](https://github.com/anomalyco/opentui) — the TUI
  renderer; its sources cross-compile cleanly to a bionic `libopentui.so`.
- [**anomalyco/opencode**](https://github.com/anomalyco/opencode) (its
  `packages/process-daemon` crate, published as `@opencode/pty`) and
  [**sursaone/bun-pty**](https://github.com/sursaone/bun-pty) — the PTY
  daemon and the `rust-pty` cdylib cross-compiled for Android.
- [**@parcel/watcher**](https://github.com/parcel-bundler/watcher) — directory
  watching via its official `android-arm64` (inotify) binding.
- [**ripgrep**](https://github.com/BurntSushi/ripgrep) — file finding via
  the ripgrep fallback (the fff native indexer is disabled: it segfaults
  the server on some project trees).
- [**Zig**](https://ziglang.org) and the [**Android NDK**](https://developer.android.com/ndk) —
  cross-compiling the renderer and PTY natives for bionic.
- **The Termux community** — the packages, ports, and hard-won knowledge
  that make native builds like this possible.

## License

MIT — see [`LICENSE`](LICENSE).
