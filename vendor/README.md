# Vendored natives

The Android natives are **published, not committed**. `vendor/` holds only
their checksums:

- `manifest.txt` — `<sha256>  <filename>` for every native ever published,
  including versions that are no longer in the working tree.
- `patches/opentui-android-skip-static-lib.patch` — applied from opentui
  0.9.4 on, when the source gained a `bundle-libcxx` step: that step runs
  `zig build-lib` without the NDK libc config, so it cannot link for a
  bionic target. Android ships the shared library only, so the build drops
  the static archive.

The binaries live on the rolling `vendors` GitHub release as individual
assets (`<name>` plus a `<name>.sha256` sidecar):

| Asset | What it is |
|---|---|
| `libopentui-<version>-android-aarch64.so` | bionic renderer built with Zig 0.17 + NDK r28 (see `../scripts/build-libopentui-ci.sh`) |
| `librust_pty-<version>-android-aarch64.so` | bionic cdylib from `sursaone/bun-pty`'s rust-pty crate (cargo + NDK r28, `../scripts/build-rust-pty-android-ci.sh`); overwrites bun-pty's glibc `librust_pty_arm64.so` pre-build, because the loader picks that filename for arm64, including Android |
| `opencode-pty-<version>-android-aarch64` | **legacy** bionic daemons (`anomalyco/opencode-pty` + `patches/opencode-pty-socket-tmpdir.patch`, built by the old `scripts/build-pty-android-ci.sh`; patch and script are in git history). Kept only so `workflow_dispatch` rebuilds of pre-`0.3.3` tags still embed a daemon whose socket root honours `$TMPDIR`. Current releases embed upstream's static musl package instead |

`vendors` is a lightweight tag pointing at the newest app commit at the time
the release was created. Treat it as a release anchor, not a version: assets
are append-only, and `--clobber` replaces one only when the same native
version is rebuilt.

## Resolution order

`scripts/build-vendors.sh` resolves each native in this order:

1. **Local file** in `vendor/` whose SHA-256 matches `manifest.txt`.
2. **Fetch** from the `vendors` release with `scripts/fetch-vendors.sh`,
   verified against the manifest. Exit 3 (asset unavailable) moves on;
   exit 4 (checksum mismatch) is a hard failure.
3. **Source build** with the matching `build-*-ci.sh`, ELF-gated by
   `scripts/check-elf.sh`.

A source build is uploaded to `vendors` and its manifest line committed, so
each version costs one build ever. In CI this happens through
`bash scripts/build-vendors.sh --publish`; locally, run it without
`--publish` to stage into `out/` only.

To support a new `@opentui/core` version:

```sh
make vendors VENDORS=libopentui        # local: builds + stages into out/
# or dispatch the build-vendors workflow by hand with --publish semantics
```

Then verify (`NEEDED libm/libc/libdl`, no `__errno_location`, 425/425 dlopen
symbols per `../docs/REPORT.md`).

## Rebuilding an old tag

Tags created before the natives moved off Git no longer carry their binaries.
Fetch the exact version first:

```sh
gh release download vendors -p 'libopentui-<version>-android-aarch64.so' -O vendor/
```

`fetch-vendors.sh` does the same automatically when the release is reachable,
and `scripts/archive-vendors.sh` republishes natives found in local Git
history (see `../Makefile` targets `vendors` and `check-vendor`).
