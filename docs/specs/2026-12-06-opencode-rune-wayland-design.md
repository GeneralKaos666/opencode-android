# opencode-rune on Plasma 6.8 (Wayland) for Termux

Date: 2026-12-06
Status: approved design, pending implementation plan

## Goal

Make `opencode-rune` run inside the Wayland session of KDE Plasma on Termux
(`startplasma-wayland`, `kwin_wayland`), while keeping the existing X11 path
(`termux-x11`) working. One package, one binary, backend chosen at runtime.

## Problem

The GUI is built as an X11-only client:

- `patches/rune-android-x11.patch` enables `winit/x11` and routes Rune's
  desktop paths on `target_os = "android"` through the `android-x11` marker
  feature.
- The wrapper forces `DISPLAY=:0` and `VK_ICD_FILENAMES` to lavapipe.

Plasma 6.8 on Termux is Wayland. Measured on the affected device:

1. `XAUTHORITY` is unset in the Termux shell, while Xwayland runs with
   `-auth $PREFIX/tmp/xauth_*`:
   ```
   Authorization required, but no authorization protocol specified
   event loop: os error ... Failed to open connection to X server
   ```
2. With `XAUTHORITY` set, presentation still fails because Xwayland has no
   DRI3, and lavapipe needs DRI3 for X11 present:
   ```
   MESA: info: vulkan: No DRI3 support detected - required for presentation
   could not create the window ...: no GPU adapter: ... vulkan not compatible
   with provided surface, gl not compatible with provided surface
   ```
3. A separate X server is not an option: Termux:X11 already serves the Plasma
   session (`Termux:X11 already has an active X server connection`), and no
   `startplasma-x11` is installed.

A Wayland Vulkan surface does work: a probe using `wl_compositor` plus
`VK_KHR_wayland_surface` reports `Adreno (TM) 830 present=1 formats=40
modes=3`. The hardware driver is usable on Wayland; only the X11 WSI path is
unavailable.

## Non-goals

- Full parity for clipboard, IME, accessibility, and global shortcuts on
  Wayland. They keep working where the existing code supports them; anything
  that needs separate work is a follow-up.
- Changing the upstream `opencode-rune` or `rune` versions.
- Shipping two binaries or a Wayland-only package.
- Supporting Plasma X11 sessions (not installed on the device).

## Design

### One marker feature, two winit backends

`android-x11` becomes `android-desktop` in
`patches/rune-android-x11.patch`. The marker keeps its current meaning ("this
Android build uses the Unix desktop host, not NativeActivity") and now enables:

- `winit/x11` and `winit/wayland`;
- `arboard` with X11 and `wayland-data-control` support.

`arboard` chooses Wayland at runtime when `WAYLAND_DISPLAY` is set
(`src/lib.rs` in 3.7.0) and falls back to X11 otherwise. Winit picks the
backend the same way.

The patch file keeps its name so `scripts/fetch-rune.sh` fallbacks and the
rebase instructions in `docs/rune.md` stay unchanged.

### Winit platform selection

`work/rune/vendor/winit/build.rs` currently excludes Android from the Wayland
platform:

```
wayland_platform: { all(feature = "wayland", free_unix, not(target_os = "android"), not(redox)) },
```

The patch changes it so the Unix platform is used when either display backend
is requested:

```
android_platform: { all(target_os = "android", not(feature = "x11"), not(feature = "wayland")) },
wayland_platform: { all(feature = "wayland", free_unix, not(redox)) },
```

Enabling both backends compiles both and leaves the choice to winit at
runtime. `wgpu-hal` needs no change: the patch already requests
`VK_KHR_xlib_surface`, `VK_KHR_xcb_surface` and `VK_KHR_wayland_surface` for
`cfg!(all(unix, not(target_os = "macos")))`, and its Vulkan
`create_surface` match already handles `RawWindowHandle::Wayland`.

### Rune desktop gates

Every `feature = "android-x11"` gate in the patch becomes
`feature = "android-desktop"`, including the negative gates
(`all(target_os = "android", not(feature = "android-x11"))`). Wayland-side
desktop paths that currently test `not(target_os = "android")` and belong to
the desktop host (clipboard through `wl-clipboard-rs`, `open_url`, window
specs, IME hooks) are widened the same way, so they compile for the Wayland
runtime.

X11-only facilities (x11rb global shortcuts, the XWayland overlay fallback)
stay behind the existing X11 gates. Under Wayland they report unsupported,
matching Rune's Linux Wayland behaviour.

`scripts/patch-opencode-rune-deps.py` swaps `android-x11` for
`android-desktop` in the rewritten `rune` dependency line.

### Wrapper env split

`$PREFIX/bin/opencode-rune` gains one branch:

- `WAYLAND_DISPLAY` set: do not set `DISPLAY`, do not pin
  `VK_ICD_FILENAMES`; the loader picks the Adreno Vulkan driver, with
  lavapipe remaining the fallback if the hardware driver is unavailable.
- Otherwise: current behaviour (`DISPLAY=:0`, lavapipe pin) unchanged.

When no Wayland socket is reachable and `DISPLAY` is set but `XAUTHORITY` is
empty, the wrapper reads the `-auth <file>` argument of the running Xwayland
process (`pgrep -f Xwayland`, `/proc/<pid>/cmdline`) and exports it. This makes
the X11 fallback work on other Wayland desktops. If neither backend is
reachable, the wrapper prints which of `WAYLAND_DISPLAY`/`DISPLAY` it tried and
exits non-zero instead of letting winit fail with a bare X connection error.

The wrapper never starts `termux-x11`: Termux:X11 allows one server
connection, and Plasma already owns it.

### Documentation

`docs/rune.md` runtime section documents both sessions: open the GUI from the
Plasma Wayland session directly, or use `termux-x11` on X11 desktops. Known
gaps note that Plasma Wayland uses the Adreno GPU while lavapipe is only the
X11/software path.

## Error handling

- Missing Wayland socket: winit falls back to X11 (winit's own selection);
  the wrapper's XAUTHORITY discovery covers Xwayland.
- Neither display reachable: explicit wrapper message naming both variables.
- Hardware Vulkan unavailable under Wayland: loader falls back to lavapipe
  (`mesa-vulkan-icd-swrast` stays a package dependency).
- Service startup is unchanged: the GUI still starts `opencode serve
  --service` and adopts `service-android-termux.json`.

## Testing

Static, in `scripts/build-rune.sh` (CI runs it):

1. Keep the NativeActivity rejection (`as passed to android_main()`).
2. Require wayland client markers in the binary (for example
   `libwayland-client` and `VK_KHR_wayland_surface`) in addition to the X11
   path, so a regression to X11-only fails the build.
3. `scripts/fetch-rune.sh` already fails loudly when a patch hunk no longer
   applies.

Wrapper tests (`tests/wrapper.bats`; the marker rename also touches
`tests/rune-deps.bats`):

- With `WAYLAND_DISPLAY` set: `DISPLAY` and `VK_ICD_FILENAMES` are not forced.
- Without it: `DISPLAY=:0` and lavapipe pin are set.
- Neither set and no reachable display: non-zero exit with the explicit
  message.

Device verification:

1. From the Plasma Wayland session run `opencode-rune`; window opens, renders
   on the Adreno GPU, the service connects, keyboard/mouse and the terminal
   pane work.
2. Stop Plasma, run `termux-x11 :0` and `opencode-rune`; the previous X11
   behaviour still works.

## Risks

- Winit's Wayland backend has never been compiled for Android bionic; it may
  touch Linux-only APIs. Mitigation: build early, keep the X11 marker path
  intact so the X11 build still ships if Wayland cannot compile.
- `wayland-client` and `arboard`'s Wayland path use `memfd_create` (Android
  API 30+). The target device is newer; older devices keep using X11.
- Patch churn: renaming the marker touches many hunks per upstream tag. The
  existing three-step apply fallback (`git apply`, `--3way`, `patch
  --fuzz=2`) and the rebase instructions stay in place.
- A binary compiled with the X11 gate may still start X11-only code under
  Wayland. Rune's own `x11` feature stays off, so those blocks do not compile;
  only the marker-gated shared paths run.

## Out of scope / follow-ups

- KWin global shortcuts through the GlobalShortcuts portal.
- Rich clipboard (images/HTML) parity between sessions.
- Avoid double decoration, theme, or scaling differences seen on Wayland.
