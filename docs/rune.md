# opencode-rune (GUI package)

The OpenCode (Rune) desktop client, built natively for Termux/aarch64 (bionic) and run as an X11
client of `termux-x11`. No proot, no glibc.

It is an add-on, not a standalone app: it ships no server and attaches to the local service from
`opencode2`. The package depends on `opencode2`, so apt installs it with the GUI. Start
`opencode serve --service` before launching the GUI.

## Runtime

```sh
pkg install opencode-rune    # pulls in opencode2 from the same repo
opencode serve --service     # the GUI attaches to this local service
termux-x11 :0 &              # or open the Termux:X11 app; display :0
opencode-rune
```

The wrapper sets `DISPLAY=:0`, `WGPU_BACKEND=vulkan`, the lavapipe ICD
(`mesa-vulkan-icd-swrast`), and reads `$XDG_STATE_HOME/opencode/service-android-termux.json` to pass
`--server http://127.0.0.1:<port>` with `OPENCODE_DESKTOP_SERVER_CHANNEL=android-termux` (the GUI
reads that file for the service password).

## Sources and patches

Pinned in `rune.env`:

- `RUNE_REV` — `anomalyco/rune` commit (the framework).
- `OPENCODE_RUNE_REV` — `anomalyco/opencode-rune` commit (the app).
- `RUNE_APP_VERSION` — package version; `RUNE_VERSION_SUFFIX` is the Termux revision.

`patches/rune-android-x11.patch`:

- winit: on Android, ask for X11 instead of the NativeActivity backend (`android-x11` feature).
- wgpu-hal: request the X11 WSI extensions on Android (`VK_KHR_xlib_surface`/`xcb`).
- rune: `android-x11` feature routes `App::run`, window specs, clipboard, `open_url` and the
  `run` export through the desktop path; the Android host stays compiled but unused.

`patches/opencode-rune-android.patch`:

- `crates/terminal/build.rs`: Android ABIs for Ghostty VT plus the `ANDROID_NDK_HOME` preflight.
- `Cargo.toml`: Rune crates point at the sibling `../rune` clone and enable `android-x11`;
  `arboard` is patched to `vendor/arboard`.
- `crates/opencode-kit/src/local_service.rs`: `OPENCODE_DESKTOP_SERVER_CHANNEL=<name>` reads
  `service-<name>.json` (Termux registers `service-android-termux.json`).
- `crates/browser-pane` and `apps/desktop`: compile the engine protocol on Android with no
  engine artifact (`EngineStatus::Unsupported`, no download/spawn).
- `rust-toolchain.toml`: left at 1.100.1 for Cargo features; it does not change TLS.
- `scripts/tlskeys.c`: preloaded by the wrapper. Bionic allows 128 pthread keys, while rustup's
  `aarch64-linux-android` std uses pthread-key TLS and this app registers 131
  (`fatal runtime error: out of TLS keys`). The preload maps keys to virtual slots backed by one
  real key, and runs their destructors at thread exit. Termux's own rustc is patched for native
  TLS, which is why a device build does not need it.

`patches/arboard-android-x11.patch` applies to the pinned `arboard` crate (`ARBOARD_VERSION`,
SHA-256 in `rune.env`): its X11 platform is enabled for Android and Wayland compiled out.
`scripts/fetch-rune.sh` downloads the crate from crates.io, verifies the checksum, applies the
patch and stages it as the `vendor/arboard` path dependency.

## Build and package

```sh
make rune           # fetch pinned sources + patches, cargo build aarch64-linux-android
make package-rune   # out/opencode-rune_<version>_aarch64.deb + zip + SHA256SUMS
```

`scripts/fetch-rune.sh` clones both sources into `work/` side by side (the app manifest points at
`../rune/...`) and applies the patches. `scripts/build-rune.sh` needs `ANDROID_NDK_HOME` and Zig
0.17.x; the Ghostty VT build script uses both.

The deb ships a desktop entry in `share/applications/` plus the upstream Linux icon set
(`apps/desktop/assets/icon/linux/*.png`) in `share/icons/hicolor/<n>x<n>/apps/`, and its `postinst`
refreshes the desktop/icon caches. Menus (Kickoff, XFCE, GNOME) resolve `Icon=opencode-rune` from
there. A Plasma *desktop* icon is a separate thing: the desktop view shows the contents of
`~/Desktop`, so copy or link the entry there (`cp $PREFIX/share/applications/opencode-rune.desktop
~/Desktop/ && chmod +x ~/Desktop/opencode-rune.desktop`) or use "Add to Desktop" from the menu.

## CI

`.github/workflows/build-rune.yml` runs on `workflow_dispatch` and weekly. It builds, packages,
creates `rune-v<version>-android-r<rev>`, and dispatches `apt-repo.yml`. The apt repo now
collects the newest deb of each package (`opencode2`, `opencode-rune`) independently, so a GUI
release does not evict the TUI package.

## Bumping sources

1. Update `RUNE_REV` / `OPENCODE_RUNE_REV` in `rune.env`.
2. Regenerate both patches against the new commits (`git apply --check` must pass on fresh
   clones).
3. Bump `RUNE_VERSION_SUFFIX` for a rebuild of the same sources.

## Known gaps

- Browser panes show unsupported (no CEF build for Android).
- The terminal pane needs the local OpenCode server for persistent PTYs; the GUI itself runs
  against the registered service.
- Native menus are unsupported on Linux/Android; the app logs a warning and continues.
