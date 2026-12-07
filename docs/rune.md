# opencode-rune (GUI package)

The OpenCode (Rune) desktop client, built natively for Termux/aarch64 (bionic) and run as a
Wayland client (for example under Plasma) or as an X11 client of `termux-x11`. No proot, no
glibc.

It is an add-on, not a standalone app: it ships no server and uses the local service from
`opencode`. The package depends on `opencode`, so apt installs it with the GUI. If no service is
running, the GUI starts `opencode serve --service` itself; starting it first is optional.

## Runtime

```sh
pkg install opencode-rune    # pulls in opencode from the same repo
opencode-rune                # inside the Plasma Wayland session
# or, on an X11 desktop:
termux-x11 :0 &              # or open the Termux:X11 app; display :0
opencode-rune
```

With Chameleon, start the desktop first (`chameleon startplasma-wayland`) and launch
Rune from the Plasma launcher. `chameleon opencode-rune` starts a new session with no
compositor, so the GUI has nothing to open a window on; use
`chameleon kwin_wayland opencode-rune` to get the compositor and the GUI in one session.

The wrapper selects the display at launch. Compositor sockets are looked up in
`$XDG_RUNTIME_DIR`, `$PREFIX/tmp` and `/tmp`, because Termux KWin publishes
`wayland-*` in `$PREFIX/tmp` while a shell often carries `XDG_RUNTIME_DIR=$HOME/.tmp`.
An absolute `WAYLAND_DISPLAY` is used as-is. Without one, the compositor still
parented by `plasma_session` wins, then the newest reachable socket;
`WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR` are exported to match. Liveness matters
after a crash or a second start: finished sessions leave their `kwin_wayland`
behind, and those sockets accept clients but show nothing. Inside a Chameleon session
sockets owned by another session are ignored as well, because the device layer below
each program belongs to its own `chameleon-kernel`. A compositor whose `CHAMELEON_INIT`
process has ended is dead even while its `kwin_wayland` still runs, so the wrapper
requires that session process to be alive.

Wayland pins lavapipe through `VK_ICD_FILENAMES`. The Adreno driver cannot present
through this compositor: Termux KWin advertises no `zwp_linux_dmabuf_v1`, which the
freedreno WSI needs. Under Chameleon the session exports its own card driver
(`libvulkan_chameleon.so` in `VK_ADD_DRIVER_FILES`), but that driver reports no
adapters here, and it has the same dmabuf requirement. SwiftShader's ICD (shipped
with chromium) is skipped as well, because it segfaults during adapter enumeration.
Set `VK_ICD_FILENAMES` yourself to pick another driver; the wrapper does not
override it, and it unsets a `VK_DRIVER_FILES` that packages such as `mfac-mesa`
export, since that variable outranks `VK_ICD_FILENAMES` in the loader.

Without a Wayland socket the wrapper uses X11: `DISPLAY` defaults to `:0`, lavapipe
is pinned the same way, and `XAUTHORITY` is taken from a running Xwayland's `-auth`
argument when unset. It always sets `LD_LIBRARY_PATH`,
`OPENCODE_DESKTOP_SERVER_CHANNEL=android-termux` and, when present, the
`libtlskeys.so` preload.

## Sources and patches

The GUI follows upstream tags. `scripts/rune-source.sh` resolves, per build:

- `OPENCODE_RUNE_TAG` — newest `v*` tag of `anomalyco/opencode-rune`.
- `OPENCODE_RUNE_REV` — the commit that tag points at.
- `RUNE_REV` — the `anomalyco/rune` rev declared by that tag's `Cargo.toml`.
- `RUNE_APP_VERSION` — package version, the tag without `v` (for example
  `0.0.0-dev-537`).

`rune.env` holds the Debian epoch (`RUNE_EPOCH`, currently `1`, so these
builds upgrade the older un-epoch'd `0.1.0` packages) and the `arboard` pin.
Override a build with `OPENCODE_RUNE_TAG` (the commit is resolved
automatically), and optionally `OPENCODE_RUNE_REV`, `RUNE_REV` or
`RUNE_APP_VERSION`. `RUNE_VERSION_SUFFIX` is the Termux revision.

`patches/rune-android-x11.patch`:

- winit: on Android, build the Unix platform with both the X11 and Wayland backends
  (`android-desktop` feature) instead of the NativeActivity host; winit picks one at runtime.
- wgpu-hal: request the X11 and Wayland WSI extensions on Android
  (`VK_KHR_xlib_surface`/`xcb`/`wayland_surface`).
- rune: `android-desktop` routes `App::run`, window specs, clipboard, `open_url` and the
  `run` export through the desktop path; the Android host stays compiled but unused.

`patches/opencode-rune-android.patch`:

- `crates/terminal/build.rs`: Android ABIs for Ghostty VT plus the `ANDROID_NDK_HOME` preflight.
- `crates/opencode-kit/src/local_service.rs`: `OPENCODE_DESKTOP_SERVER_CHANNEL=<name>` reads
  `service-<name>.json` (Termux registers `service-android-termux.json`).
- `apps/desktop/src/workspace/servers/sidecar/mod.rs`: the service manager waits on the same
  `service-<name>.json`, so a launch with no service starts one and adopts the registration
  instead of timing out on `service.json`.
- `crates/browser-pane` and `apps/desktop`: compile the engine protocol on Android with no
  engine artifact (`EngineStatus::Unsupported`, no download/spawn).
- `rust-toolchain.toml`: left at 1.100.1 for Cargo features; it does not change TLS.
- `scripts/tlskeys.c`: preloaded by the wrapper. Bionic allows 128 pthread keys, while rustup's
  `aarch64-linux-android` std uses pthread-key TLS and this app registers 131
  (`fatal runtime error: out of TLS keys`). The preload maps keys to virtual slots backed by one
  real key, and runs their destructors at thread exit. Termux's own rustc is patched for native
  TLS, which is why a device build does not need it.

The app's `Cargo.toml` is not patched. Every Rune crate is pinned to the tag's framework rev, which
moves with each dev tag, so `scripts/patch-opencode-rune-deps.py` rewrites those entries to the
sibling `../rune` paths, enables `android-desktop` on `rune`, and adds the `arboard` path dependency. An
unmapped Rune crate fails the fetch instead of silently leaving a git dependency.

`patches/wayland-cursor-android.patch` and `patches/sctk-android.patch` apply to
the pinned `wayland-cursor` and `smithay-client-toolkit` crates
(`WAYLAND_CURSOR_VERSION`, `SCTK_VERSION`, SHA-256 in `rune.env`): both fall
back to `rustix::shm`, which rustix compiles out on Android, so the patches keep
the `memfd_create` path and drop the `shm_open` fallback. `fetch-rune.sh`
downloads the crates, verifies the checksums, applies the patches and stages
them as `vendor/wayland-cursor` and `vendor/sctk` inside the Rune checkout; the
app manifest patches both crates to those paths.

`patches/arboard-android-x11.patch` applies to the pinned `arboard` crate (`ARBOARD_VERSION`,
SHA-256 in `rune.env`): its X11 platform is enabled for Android and Wayland compiled out.
`scripts/fetch-rune.sh` downloads the crate from crates.io, verifies the checksum, applies the
patch and stages it as the `vendor/arboard` path dependency.

## Build and package

```sh
make rune           # resolve the latest tag, clone + patch, cargo build
make package-rune   # out/opencode-rune_<version>_aarch64.deb + zip + SHA256SUMS
```

`scripts/fetch-rune.sh` calls `scripts/rune-source.sh`, clones both sources into `work/` side by
side (the app manifest points at `../rune/...`), applies the patches, rewrites the app's Rune
dependency lines, and records the resolved tag/revs in `work/rune-source.env`. `make package-rune`
reuses that file, so the deb version matches what was built. `scripts/build-rune.sh` needs
`ANDROID_NDK_HOME` and Zig 0.17.x; the Ghostty VT build script uses both.

The deb ships a desktop entry in `share/applications/` plus the upstream Linux icon set
(`apps/desktop/assets/icon/linux/*.png`) in `share/icons/hicolor/<n>x<n>/apps/`, and its `postinst`
refreshes the desktop/icon caches. Menus (Kickoff, XFCE, GNOME) resolve `Icon=opencode-rune` from
there. A Plasma *desktop* icon is a separate thing: the desktop view shows the contents of
`~/Desktop`, so copy or link the entry there (`cp $PREFIX/share/applications/opencode-rune.desktop
~/Desktop/ && chmod +x ~/Desktop/opencode-rune.desktop`) or use "Add to Desktop" from the menu.

## CI

`.github/workflows/build-daily.yml` schedules this build four times a day (00:00, 06:00,
12:00 and 18:00 UTC, same checks as the CLI). It resolves the newest upstream tag, skips when that release already exists,
and otherwise calls the reusable `.github/workflows/build-rune.yml` to build, package, create
`rune-v<version>-android-r<rev>`, and dispatch `apt-repo.yml`. The release is created with
`--latest=false`, so the newest `opencode` release stays GitHub's Latest release. A manual
dispatch with `target=rune` (or `all`) can pass `opencode_rune_tag` to build a specific tag;
set `force` to rebuild and replace an existing release for the same version.
The apt repo collects the newest deb of each package (`opencode`, `opencode-rune`)
independently, so a GUI release does not evict the TUI package.

## Bumping sources

Normally there is nothing to bump: scheduled runs follow upstream tags.

`scripts/fetch-rune.sh` applies each patch with fallbacks: exact `git apply`, then
`git apply --3way` (upstream moved lines), then `patch --fuzz=2` (shifted context). The
fallbacks keep a tag build alive when upstream only moves code around; a patch still fails
loudly when the changed lines themselves no longer exist.

1. If upstream changed the patch context, regenerate both patches against the new commits
   (`git apply --check` must pass on fresh clones).
2. To pin a build, set `OPENCODE_RUNE_TAG` (its commit is resolved automatically) and optionally
   `OPENCODE_RUNE_REV` or `RUNE_REV`, or pass `opencode_rune_tag` on dispatch.
3. Bump `RUNE_VERSION_SUFFIX` for a rebuild of the same tag, and `RUNE_EPOCH` only if the package
   epoch has to move.

## Known gaps

- Builds run in CI. `make rune` on the device aborts in rustc codegen
  (Termux rustc 1.100.1) after type checking passes; release binaries come from
  `.github/workflows/build-rune.yml`.
- Browser panes show unsupported (no CEF build for Android).
- The terminal pane needs the local OpenCode server for persistent PTYs; the GUI itself runs
  against the registered service.
- Native menus are unsupported on Linux/Android; the app logs a warning and continues.
- Wayland renders through lavapipe (software). Adreno presentation needs
  `zwp_linux_dmabuf_v1`, which Termux KWin does not advertise, so the freedreno
  driver reports no compatible adapter for the surface.
- Wayland parity follow-ups: clipboard (arboard's Wayland path is compiled out on Android, so
  copy/paste only works on X11), KWin global shortcuts (GlobalShortcuts portal), and any
  double-decoration or scaling differences.
