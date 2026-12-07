#!/usr/bin/env python3
"""Point opencode-rune's Rune dependencies at the sibling checkout in $WORK.

Upstream pins every Rune crate to the same `rev = "<sha>"`, and that sha changes
with each dev tag. A patch carrying those exact lines stops applying on the next
tag, so rewrite them here instead: this script only depends on the dependency
names and on the `anomalyco/rune` URL, not on the revision.

Usage: patch-opencode-rune-deps.py <opencode-rune-root>
"""

import pathlib
import re
import sys

# Workspace crates resolved to `../rune/...` by scripts/fetch-rune.sh.
WORKSPACE_PATHS = {
    "rune": "../rune/crates/rune",
    "rune-kit": "../rune/crates/rune-kit",
    "rune-mermaid": "../rune/crates/rune-mermaid",
    "rune-theme-opencode": "../rune/themes/opencode",
    "rune-fx": "../rune/crates/rune-fx",
    "rune-i18n": "../rune/crates/rune-i18n",
    "procwatch": "../rune/crates/procwatch",
    "rune-knobs": "../rune/crates/rune-knobs",
    "rune-mac": "../rune/crates/rune-mac",
    "rune-notify": "../rune/crates/rune-notify",
    "rune-perf": "../rune/crates/rune-perf",
    "rune-perf-monitor": "../rune/crates/rune-perf-monitor",
    "rune-register": "../rune/crates/rune-register",
    "rune-psychoscript": "../rune/crates/rune-psychoscript",
}

# Vendored crates that opencode-rune also pulls from the Rune repo.
VENDOR_PATHS = {
    "wgpu-hal": "../rune/vendor/wgpu-hal",
    "winit": "../rune/vendor/winit",
    "sctk-adwaita": "../rune/vendor/sctk-adwaita",
    "accesskit_windows": "../rune/vendor/accesskit_windows",
    "accesskit_macos": "../rune/vendor/accesskit_macos",
    "parley_engine": "../rune/vendor/parley_engine",
    "naga": "../rune/vendor/naga",
    "accesskit_atspi_common": "../rune/vendor/accesskit_atspi_common",
}

# The Android build needs Rune's desktop backends (Wayland, or X11 through termux-x11) instead of
# the native Android host.
RUNE_LINE = (
    'rune = { path = "../rune/crates/rune", default-features = false, '
    'features = ["accessibility", "android-desktop", "dbus", "metal-backend", "svg"] }'
)
ARBOARD_LINE = 'arboard = { path = "vendor/arboard" }'

RUNE_GIT = re.compile(r'git\s*=\s*"https://github\.com/anomalyco/rune"')


def die(message: str) -> None:
    print(f"patch-opencode-rune-deps: {message}", file=sys.stderr)
    raise SystemExit(1)


def main() -> int:
    if len(sys.argv) != 2:
        die("usage: patch-opencode-rune-deps.py <opencode-rune-root>")
    manifest = pathlib.Path(sys.argv[1]) / "Cargo.toml"
    if not manifest.is_file():
        die(f"missing {manifest}")

    lines = manifest.read_text().splitlines()
    out = []
    seen = set()
    for line in lines:
        key = line.split("=", 1)[0].strip() if "=" in line else ""
        if not RUNE_GIT.search(line):
            out.append(line)
            continue
        if key == "rune":
            out.append(RUNE_LINE)
        elif key in WORKSPACE_PATHS:
            out.append(f'{key} = {{ path = "{WORKSPACE_PATHS[key]}" }}')
        elif key in VENDOR_PATHS:
            out.append(f'{key} = {{ path = "{VENDOR_PATHS[key]}" }}')
        else:
            die(f"unmapped Rune git dependency: {key or line}")
        seen.add(key)

    if not any(line.strip() == "[patch.crates-io]" for line in out):
        die("Cargo.toml has no [patch.crates-io] table")
    if not any(line.split("=", 1)[0].strip() == "arboard" for line in out):
        for i, line in enumerate(out):
            if line.strip() == "[patch.crates-io]":
                out[i + 1 : i + 1] = [
                    "# arboard 3.7 ships no Android platform; its X11 backend is what a Termux X11 build needs.",
                    ARBOARD_LINE,
                ]
                break
    if not any(line.split("=", 1)[0].strip() == "wayland-cursor" for line in out):
        for i, line in enumerate(out):
            if line.strip() == "[patch.crates-io]":
                out[i + 1 : i + 1] = [
                    "# wayland-cursor uses rustix::shm, which Android's libc does not provide.",
                    'wayland-cursor = { path = "../rune/vendor/wayland-cursor" }',
                ]
                break
    if not any(line.split("=", 1)[0].strip() == "smithay-client-toolkit" for line in out):
        for i, line in enumerate(out):
            if line.strip() == "[patch.crates-io]":
                out[i + 1 : i + 1] = [
                    "# smithay-client-toolkit uses rustix::shm for its shm pool, absent on Android.",
                    'smithay-client-toolkit = { path = "../rune/vendor/sctk" }',
                ]
                break

    remaining = [line for line in out if RUNE_GIT.search(line)]
    if remaining:
        die(f"Rune git dependency left behind: {remaining[0].strip()}")

    text = "\n".join(out) + "\n"
    original = manifest.read_text()
    if text != original:
        manifest.write_text(text)
    print(f"patched: {manifest} ({len(seen)} Rune deps)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
