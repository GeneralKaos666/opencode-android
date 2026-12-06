# opencode-rune Plasma Wayland Support Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `opencode-rune` launch and render inside Plasma 6.8's Wayland session on Termux while keeping the X11/termux-x11 path working, from one package and one binary.

**Architecture:** Rename Rune's `android-x11` marker feature to `android-desktop`, enable both `winit` backends plus `arboard`'s Wayland support, and let winit/arboard choose the session at runtime. The wrapper selects the display environment (Wayland wins when a reachable socket exists, X11 otherwise) and only pins lavapipe for X11.

**Tech Stack:** Rust (`opencode-rune`, `rune`, vendored `winit`/`wgpu-hal`/`arboard`), POSIX shell wrapper, Debian packaging, bats tests.

**Spec:** `docs/specs/2026-12-06-opencode-rune-wayland-design.md`

## Global Constraints

- One deb, one binary: no separate Wayland build or second executable.
- Winit picks the backend at runtime; X11 (`termux-x11`) must keep working.
- Under Wayland the loader chooses the GPU (Adreno); lavapipe stays the X11/software path and remains a package dependency.
- Every commit is GPG-signed: unlock with `sh "$HOME/.config/opencode/skills/gpg-commit/scripts/unlock-gpg.sh"`, commit with `git commit -S`, then `git verify-commit HEAD`.
- Patch file names stay `patches/rune-android-x11.patch` and `patches/arboard-android-x11.patch`.
- Tests must run offline: no network, no device, no upstream checkout in `tests/`.
- Bump `RUNE_VERSION_SUFFIX` so the rebuilt package outranks the installed `1:0.0.0-dev-544-2`.

## File Structure

- `scripts/rune-wrapper.sh` — new: the shipped Termux wrapper (extracted from `package-rune.sh` so it can be tested).
- `scripts/package-rune.sh` — installs the wrapper template, adds `libwayland` to `Depends`, updates the package README text.
- `scripts/build-rune.sh` — static checks that the built binary keeps X11 and gains Wayland.
- `scripts/patch-opencode-rune-deps.py` — Rune feature list `android-x11` → `android-desktop`.
- `patches/rune-android-x11.patch` — marker rename, winit Wayland gate, Rune Wayland desktop gates.
- `tests/rune-wrapper.bats` — new: wrapper env matrix.
- `tests/rune-patch.bats` — new: static contract of the Rune patch.
- `tests/rune-deps.bats` — expected feature name.
- `tests/README.md`, `tests/run.sh` — new suites.
- `README.md`, `docs/rune.md` — runtime, troubleshooting, known gaps.

## Review Focus

- Wayland session without Xwayland: wrapper must leave `DISPLAY`/`VK_ICD_FILENAMES` alone and the app must still launch (test in Task 1, device check in Task 3).
- Plain X11 session (`wayland-x11`, `WAYLAND_DISPLAY` unset): wrapper must default `DISPLAY=:0` and pin lavapipe exactly as today (test in Task 1).
- `WAYLAND_DISPLAY` set but the socket is gone (stale variable after a compositor restart): wrapper must drop it and take the X11 path instead of failing (test in Task 1).
- Installed X11 users upgrading: `pkg upgrade` must not break the old `termux-x11` launch (regression tests in Task 1 and Task 4).
- No hardware Vulkan under Wayland: loader falls back to lavapipe; the app still renders (device check in Task 3).

---

### Task 1: Wrapper chooses Wayland or X11 and is testable

**Files:**
- Create: `scripts/rune-wrapper.sh`
- Create: `tests/rune-wrapper.bats`
- Modify: `scripts/package-rune.sh` (replace the `cat > .../bin/opencode-rune <<'WEOF'` heredoc with an install of the template)
- Modify: `tests/run.sh` (suite hint list)
- Modify: `tests/README.md` (suite table)

**Interfaces:**
- Consumes: `$PREFIX`, `$WAYLAND_DISPLAY`, `$DISPLAY`, `$XDG_RUNTIME_DIR`, `$VK_ICD_FILENAMES`.
- Produces: `scripts/rune-wrapper.sh`, invoked as `sh scripts/rune-wrapper.sh [args...]`, executing `$PREFIX/libexec/opencode-rune/opencode-desktop "$@"`. It exports `DISPLAY` only on the X11 path, `VK_ICD_FILENAMES` only on the X11 path, `XAUTHORITY` only when discovered and unset, and always `LD_LIBRARY_PATH`, `LD_PRELOAD` (when the shim exists) and `OPENCODE_DESKTOP_SERVER_CHANNEL`.

- [ ] **Step 1: Write the failing wrapper tests**

Create `tests/rune-wrapper.bats`:

```bash
#!/usr/bin/env bats
# Env matrix for the shipped opencode-rune wrapper: display selection, lavapipe
# pinning and XAUTHORITY handling. The wrapper is run with the host's sh.

load helpers

setup() {
    SANDBOX="$BATS_TEST_TMPDIR/prefix"
    mkdir -p "$SANDBOX/libexec/opencode-rune" \
        "$SANDBOX/share/vulkan/icd.d" "$SANDBOX/tmp/.X11-unix"
    printf '{}\n' >"$SANDBOX/share/vulkan/icd.d/lvp_icd.aarch64.json"
    cat >"$SANDBOX/libexec/opencode-rune/opencode-desktop" <<'EOF'
#!/bin/sh
printf 'DISPLAY=%s\n' "${DISPLAY-}"
printf 'VK_ICD_FILENAMES=%s\n' "${VK_ICD_FILENAMES-}"
printf 'XAUTHORITY=%s\n' "${XAUTHORITY-}"
printf 'LD_PRELOAD=%s\n' "${LD_PRELOAD-}"
EOF
    chmod 755 "$SANDBOX/libexec/opencode-rune/opencode-desktop"
    WRAPPER="$REPO_ROOT/scripts/rune-wrapper.sh"
}

@test "Wayland session leaves DISPLAY and lavapipe alone" {
    touch "$SANDBOX/tmp/wayland-1"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY=wayland-1 XDG_RUNTIME_DIR="$SANDBOX/tmp" \
        sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY="
    assert_not_contains "$output" "DISPLAY=:0"
    assert_contains "$output" "VK_ICD_FILENAMES="
    assert_not_contains "$output" "VK_ICD_FILENAMES=$SANDBOX/share/vulkan"
}

@test "X11 session defaults to :0 and pins lavapipe" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:0"
    assert_contains "$output" "VK_ICD_FILENAMES=$SANDBOX/share/vulkan/icd.d/lvp_icd.aarch64.json"
}

@test "explicit DISPLAY is respected" {
    run env -u WAYLAND_DISPLAY DISPLAY=:3 -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:3"
}

@test "stale WAYLAND_DISPLAY falls back to X11" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u DISPLAY -u VK_ICD_FILENAMES -u XAUTHORITY \
        PREFIX="$SANDBOX" WAYLAND_DISPLAY=wayland-9 XDG_RUNTIME_DIR="$SANDBOX/tmp" \
        sh "$WRAPPER"
    assert_success
    assert_contains "$output" "DISPLAY=:0"
}

@test "neither display reachable fails with a clear message" {
    run env -u WAYLAND_DISPLAY -u DISPLAY -u XAUTHORITY \
        PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_failure
    assert_contains "$output" "no display found"
    assert_contains "$output" "WAYLAND_DISPLAY"
    assert_contains "$output" "DISPLAY"
}

@test "keeps a pre-set XAUTHORITY" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u DISPLAY XAUTHORITY=/tmp/cookie PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "XAUTHORITY=/tmp/cookie"
}

@test "sets LD_PRELOAD only when the TLS shim exists" {
    touch "$SANDBOX/tmp/.X11-unix/X0"
    run env -u WAYLAND_DISPLAY -u XAUTHORITY PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "LD_PRELOAD="
    assert_not_contains "$output" "LD_PRELOAD=$SANDBOX/libexec"

    touch "$SANDBOX/libexec/opencode-rune/libtlskeys.so"
    run env -u WAYLAND_DISPLAY -u XAUTHORITY PREFIX="$SANDBOX" sh "$WRAPPER"
    assert_success
    assert_contains "$output" "LD_PRELOAD=$SANDBOX/libexec/opencode-rune/libtlskeys.so"
}

@test "wrapper must be POSIX-sh clean" {
    run sh -n "$REPO_ROOT/scripts/rune-wrapper.sh"
    assert_success
}
```

- [ ] **Step 2: Run it to confirm it fails**

Run: `bash tests/run.sh tests/rune-wrapper.bats`
Expected: FAIL / error, `scripts/rune-wrapper.sh` missing.

- [ ] **Step 3: Write `scripts/rune-wrapper.sh`**

Termux shebang `#!/data/data/com.termux/files/usr/bin/sh`, `set -eu`, existing exports copied from the current heredoc, plus this selection logic:

```sh
# Display selection: Wayland when the session socket is reachable, otherwise X11.
wayland_socket="${XDG_RUNTIME_DIR:-$PREFIX/tmp}/${WAYLAND_DISPLAY:-}"
if [ -n "${WAYLAND_DISPLAY:-}" ] && [ -e "$wayland_socket" ]; then
    : # Wayland: no DISPLAY override, no lavapipe pin
else
    [ -n "${WAYLAND_DISPLAY:-}" ] && unset WAYLAND_DISPLAY
    if [ -z "${DISPLAY:-}" ]; then
        for x in "$PREFIX/tmp/.X11-unix/X0" "/tmp/.X11-unix/X0"; do
            [ -S "$x" ] || [ -e "$x" ] || continue
            DISPLAY=:0
            break
        done
    fi
    if [ -z "${DISPLAY:-}" ]; then
        echo "opencode-rune: no display found (set WAYLAND_DISPLAY or DISPLAY, or start termux-x11)" >&2
        exit 1
    fi
    export DISPLAY
    export WGPU_BACKEND="${WGPU_BACKEND:-vulkan}"
    if [ -z "${VK_ICD_FILENAMES:-}" ] && [ -f "$PREFIX/share/vulkan/icd.d/lvp_icd.aarch64.json" ]; then
        export VK_ICD_FILENAMES="$PREFIX/share/vulkan/icd.d/lvp_icd.aarch64.json"
    fi
    # Xwayland started by a Wayland desktop keeps its cookie in -auth; discover it when absent.
    if [ -z "${XAUTHORITY:-}" ] && command -v pgrep >/dev/null 2>&1; then
        for pid in $(pgrep -f '[X]wayland' 2>/dev/null || true); do
            auth="$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null |
                awk '$0 == "-auth" { getline; print; exit }')"
            if [ -n "$auth" ] && [ -r "$auth" ]; then
                XAUTHORITY="$auth"
                export XAUTHORITY
                break
            fi
        done
    fi
fi
```

Replace the unconditional `LD_PRELOAD` export with an existence check:

```sh
if [ -f "$PREFIX/libexec/opencode-rune/libtlskeys.so" ]; then
    export LD_PRELOAD="$PREFIX/libexec/opencode-rune/libtlskeys.so${LD_PRELOAD:+:$LD_PRELOAD}"
fi
```

- [ ] **Step 4: Run the wrapper tests**

Run: `bash tests/run.sh tests/rune-wrapper.bats`
Expected: all tests pass.

- [ ] **Step 5: Install the template from the packager**

In `scripts/package-rune.sh`, delete the `cat > "$PREFIX_DIR/bin/$PKG" <<'WEOF' ... WEOF` block and replace it with:

```sh
install -m 755 "$REPO_ROOT/scripts/rune-wrapper.sh" "$PREFIX_DIR/bin/$PKG"
```

Keep `chmod 755`.

- [ ] **Step 6: Registers the suite**

Add `rune-wrapper` to the hint string in `tests/run.sh` and a row to the `tests/README.md` table:

```
| `rune-wrapper.bats` | `scripts/rune-wrapper.sh`: Wayland/X11 selection, stale `WAYLAND_DISPLAY`, lavapipe pinning, XAUTHORITY, TLS shim | none |
```

- [ ] **Step 7: Run the full suite**

Run: `bash tests/run.sh`
Expected: PASS (package suites may skip without `zip`/`dpkg-deb`).

- [ ] **Step 8: Commit**

```bash
sh "$HOME/.config/opencode/skills/gpg-commit/scripts/unlock-gpg.sh"
git add scripts/rune-wrapper.sh scripts/package-rune.sh tests/rune-wrapper.bats tests/run.sh tests/README.md
git commit -S -m "feat(rune): choose Wayland or X11 in the wrapper" -m "Extract the shipped wrapper into a template and select the display from the live session: Wayland when the socket is reachable, X11 with lavapipe otherwise. Discover Xwayland's -auth cookie when XAUTHORITY is unset."
git verify-commit HEAD
```

---

### Task 2: Rename the marker and enable winit's Wayland backend

**Files:**
- Create: `tests/rune-patch.bats`
- Modify: `patches/rune-android-x11.patch`
- Modify: `scripts/patch-opencode-rune-deps.py`
- Modify: `tests/rune-deps.bats`
- Modify: `tests/run.sh`, `tests/README.md`

**Interfaces:**
- Consumes: feature name `android-desktop` (replaces `android-x11` everywhere).
- Produces: patch applies to a clean `anomalyco/rune` tree; `winit` compiles both `x11_platform` and `wayland_platform` when `target_os = "android"` and the matching features are on.

- [ ] **Step 1: Write the failing patch-contract test**

Create `tests/rune-patch.bats`:

```bash
#!/usr/bin/env bats
# Static contract for patches/rune-android-x11.patch: one marker feature that
# enables both display backends, and no leftover X11-only naming.

load helpers

PATCH="$REPO_ROOT/patches/rune-android-x11.patch"

@test "marker feature enables X11 and Wayland and is renamed" {
    grep -F 'android-desktop = ["dep:arboard", "winit/x11", "winit/wayland"]' "$PATCH"
    ! grep -F 'android-x11' "$PATCH"
}

@test "winit keeps its Unix platform with either backend on Android" {
    grep -F 'android_platform: { all(target_os = "android", not(feature = "x11"), not(feature = "wayland")) }' "$PATCH"
    grep -F 'wayland_platform: { all(feature = "wayland", free_unix, not(redox)) }' "$PATCH"
}

@test "wgpu-hal still requests both WSI extension sets" {
    grep -F 'khr::xlib_surface::NAME' "$PATCH"
    grep -F 'khr::wayland_surface::NAME' "$PATCH"
}

@test "patch applies to the pinned upstream tree when one is present" {
    [ -d "$REPO_ROOT/work/rune/.git" ] || skip "no work/rune checkout; fetch-rune.sh verifies this in CI"
    TMP="$BATS_TEST_TMPDIR/tree"
    mkdir -p "$TMP"
    git -C "$REPO_ROOT/work/rune" archive HEAD | tar -x -C "$TMP"
    ( cd "$TMP" && git init -q && git apply --check "$PATCH" )
}
```

- [ ] **Step 2: Run it to confirm it fails**

Run: `bash tests/run.sh tests/rune-patch.bats`
Expected: FAIL on the feature line and the winit line.

- [ ] **Step 3: Rename the marker across the Rune patch**

```bash
sed -i 's/android-x11/android-desktop/g' patches/rune-android-x11.patch
```

Then check the Rune feature line in the patch reads:

```
+android-desktop = ["dep:arboard", "winit/x11", "winit/wayland"]
```

and update the comment above it to mention both backends.

- [ ] **Step 4: Enable winit's Wayland platform on Android**

In the `vendor/winit/build.rs` hunk of the patch, replace the added lines:

```
android_platform: { all(target_os = "android", not(feature = "x11")) },
...
wayland_platform: { all(feature = "wayland", free_unix, not(target_os = "android"), not(redox)) },
```

with:

```
android_platform: { all(target_os = "android", not(feature = "x11"), not(feature = "wayland")) },
...
wayland_platform: { all(feature = "wayland", free_unix, not(redox)) },
```

Keep the hunk line counts unchanged: replace comment text on existing lines, add no lines.

- [ ] **Step 5: Run the patch-contract test**

Run: `bash tests/run.sh tests/rune-patch.bats`
Expected: PASS (apply check passes when `work/rune` exists).

- [ ] **Step 6: Update the dependency rewriter**

In `scripts/patch-opencode-rune-deps.py`, change `RUNE_LINE` to:

```python
RUNE_LINE = (
    'rune = { path = "../rune/crates/rune", default-features = false, '
    'features = ["accessibility", "android-desktop", "dbus", "metal-backend", "svg"] }'
)
```

In `tests/rune-deps.bats`, change the expected grep to `android-desktop`.

- [ ] **Step 7: Run the dependency-suite test**

Run: `bash tests/run.sh tests/rune-deps.bats`
Expected: PASS.

- [ ] **Step 8: Registers the suite**

Add `rune-patch` to the `tests/run.sh` hint list and this row to `tests/README.md`:

```
| `rune-patch.bats` | `patches/rune-android-x11.patch`: marker feature name, both winit platforms, wgpu-hal WSI extensions, clean apply | `tar`, `git` (apply test skipped without `work/rune`) |
```

- [ ] **Step 9: Commit**

```bash
git add patches/rune-android-x11.patch scripts/patch-opencode-rune-deps.py tests/rune-patch.bats tests/rune-deps.bats tests/run.sh tests/README.md
git commit -S -m "feat(rune): build winit's Wayland and X11 backends on Android" -m "Rename the android-x11 marker to android-desktop and stop excluding target_os = android from winit's Wayland platform. Both backends compile and winit selects one at runtime."
git verify-commit HEAD
```

---

### Task 3: Build the binary and gate both backends in CI

**Files:**
- Modify: `scripts/build-rune.sh`
- Modify: `.github/workflows/build-rune.yml` (release notes, dependency install if needed)

**Interfaces:**
- Consumes: `work/opencode-rune`, `work/rune`, NDK, Zig, the `android-desktop` feature.
- Produces: a binary that contains both X11 and Wayland backends; `scripts/build-rune.sh` fails with a named message when either is missing.

- [ ] **Step 1: Build and inspect the binary**

Run:

```bash
bash scripts/fetch-rune.sh
bash scripts/build-rune.sh
strings -a out/rune/opencode-desktop | grep -E 'VK_KHR_(xlib|wayland)_surface|libwayland-client|libX11' | sort -u
```

Expected: the build succeeds and the output lists at least one X11 marker and one Wayland marker. If compilation fails inside `winit`/`rune` on Android-only APIs, widen the specific failing gate in the patch (same pattern as the existing substitutions: `not(target_os = "android")` → `any(not(target_os = "android"), feature = "android-desktop")`), re-run the build, and keep every change inside `patches/rune-android-x11.patch`.

- [ ] **Step 2: Add the static backend checks**

In `scripts/build-rune.sh`, after the existing NativeActivity check, add checks that fail with explicit messages:

```bash
if ! grep -a -q 'VK_KHR_xlib_surface' "$BIN"; then
    echo "built binary lacks the X11 Vulkan surface path" >&2
    exit 1
fi
if ! grep -a -q 'VK_KHR_wayland_surface' "$BIN"; then
    echo "built binary lacks the Wayland Vulkan surface path (check rune's android-desktop feature)" >&2
    exit 1
fi
if ! grep -a -q 'libwayland-client' "$BIN"; then
    echo "built binary was not linked against winit's Wayland client loader" >&2
    exit 1
fi
```

Use the exact markers observed in Step 1 if a different literal is present.

- [ ] **Step 3: Run the build gate against the existing binary**

Run: `bash scripts/build-rune.sh` (reuses `work/` and the cargo cache)
Expected: the script prints `built: out/rune/opencode-desktop (...)`.

- [ ] **Step 4: Update release notes**

In `.github/workflows/build-rune.yml`, change the `--notes` text: replace "Requires Termux:X11 (display :0)" with "Runs in a Wayland session (Plasma) or on X11 via Termux:X11."

- [ ] **Step 5: Commit**

```bash
git add scripts/build-rune.sh .github/workflows/build-rune.yml
git commit -S -m "feat(ci): require both display backends in the Rune binary" -m "Fail the Rune build when the X11 or Wayland Vulkan surface path is missing, and describe both sessions in the release notes."
git verify-commit HEAD
```

---

### Task 4: Package metadata, on-device verification, and docs

**Files:**
- Modify: `scripts/package-rune.sh` (`Depends`, package README heredoc)
- Modify: `rune.env` (add `RUNE_VERSION_SUFFIX` default or rely on Makefile)
- Modify: `README.md`, `docs/rune.md`
- Modify: `tests/README.md` if Task 3 changed suite hints

**Interfaces:**
- Consumes: `scripts/rune-wrapper.sh`, the Wayland-capable binary.
- Produces: a deb whose `Depends` includes `libwayland`, whose README describes both sessions, and a release revision that upgrades the installed package.

- [ ] **Step 1: Add the runtime dependency**

In the `Depends:` line of `scripts/package-rune.sh`, add `libwayland` after `libx11`. Update the package `Description:` to say the GUI runs on Wayland (Plasma) or X11 (`termux-x11`).

- [ ] **Step 2: Update the packaged README**

Replace the "It is an X11 client" paragraph and the runtime paragraph in the `README` heredoc with:

```
It runs inside a Wayland session (for example Plasma on Termux) or as an X11 client of
termux-x11. The wrapper selects the session at launch: Wayland when the compositor socket is
reachable, otherwise X11 on display :0.

Runtime: on Wayland the Vulkan loader picks the device driver (Adreno) and falls back to
lavapipe; on X11 the wrapper pins lavapipe (mesa-vulkan-icd-swrast). Browser panes report
unsupported on Android (no CEF build); the terminal pane needs a local OpenCode server.
```

- [ ] **Step 3: Bump the package revision**

In `rune.env`, add:

```sh
: "${RUNE_VERSION_SUFFIX:=2}"
```

`scripts/package-rune.sh` still prefers an explicit env value, so CI dispatches can override it.

- [ ] **Step 4: Update the docs**

In `README.md`:

- "Rune GUI (Termux:X11)" section: state that on Plasma the GUI launches directly from the Wayland session and `termux-x11` is only needed for X11 desktops; update the code block and the wrapper description.
- Troubleshooting entry "does not open a window or reports no Vulkan device": say Wayland uses the device driver, X11 needs lavapipe, and a session mismatch is the first thing to check.

In `docs/rune.md`:

- Runtime section: add the Wayland launch, keep the X11 recipe, and note the wrapper's socket check.
- Sources and patches: `android-desktop` enables both backends; winit's Wayland platform is no longer excluded on Android.
- Known gaps: Plasma Wayland uses the Adreno driver; lavapipe is the X11/software path; double decoration/clipboard on Wayland remains a follow-up.

- [ ] **Step 5: Verify the package**

Run: `bash tests/run.sh` (all suites) then `bash scripts/package-rune.sh`
Expected: tests pass; `out/opencode-rune_<version>_aarch64.deb` produced; `dpkg-deb -f <deb> Depends` contains `libwayland`.

- [ ] **Step 6: On-device verification (manual, not in CI)**

1. In the Plasma Wayland session run `opencode-rune`: window opens, GPU renders, service connects, keyboard/mouse and terminal pane work. Confirm the log or `ps` shows the app running without `DISPLAY` being forced and without `VK_ICD_FILENAMES`.
2. Close Plasma, run `termux-x11 :0 &` then `opencode-rune`: previous X11 behaviour still works (lavapipe pinned, window opens).
3. Record both results in the release notes or PR description.

- [ ] **Step 7: Commit**

```bash
git add scripts/package-rune.sh rune.env README.md docs/rune.md
git commit -S -m "docs(rune): document Wayland and X11 sessions" -m "Package libwayland, describe the runtime selection in the shipped README, and bump the Termux revision so the rebuild upgrades existing installs."
git verify-commit HEAD
```
