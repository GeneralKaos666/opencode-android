# Repository size cleanup

Date: 2026-12-01
Status: approved design, implementation pending

## Problem

GitHub reports this repository at 939,831 KB, close to the 1 GB soft limit.
The local clone's `.git` is 919 MB. Measuring every reachable blob by path
(`git rev-list --objects --all` plus `git cat-file --batch-check`) gives
1782.5 MB of unique blob bytes:

| Source | Unique blob bytes | Blobs | Cause |
|---|---|---|---|
| `gh-pages` | 1510.6 MB | 147 | ~20 `.deb` files of 68–81 MB each, kept forever |
| `vendor/` | 269.9 MB | 40 | per-version `.so` files committed as a build cache |
| `assets/demo.gif` | 0.06 MB | 1 | not a problem |

Two mechanisms cause the growth:

1. `.github/workflows/apt-repo.yml` clones the existing `gh-pages` branch,
   adds the fresh `.deb` files to `pool/`, commits, and pushes. Every release
   therefore preserves every earlier `.deb` forever.
2. `vendor/` holds compiled natives. Git cannot delta-compress them, so each
   version bump adds another 22–27 MB object permanently.

`assets/demo.gif` is 59 KB and needs no work.

## Goals

- Stop future growth from both sources.
- Reclaim the historical bytes with a one-time history rewrite.
- Keep CI able to resolve natives without network access being a hard
  requirement (source build is the fallback).
- Keep the signed APT repository functional for installs and upgrades.
- Keep old tags readable and rebuildable with a documented manual step.

Non-goals: changing package contents, changing the CLI build, moving the
APT repository off GitHub Pages, introducing Git LFS.

## Design

### 1. Vendor natives move to a rolling `vendors` release

A single release tagged `vendors` holds every native as an individual asset:

- `libopentui-<version>-android-aarch64.so`
- `librust_pty-<version>-android-aarch64.so`
- `opencode-pty-<version>-android-aarch64` (legacy daemons)
- a `.sha256` sidecar next to each

Assets are append-only. The release tag is created once and never force-moved.

The repository keeps text only:

- `vendor/manifest.txt` lists `<sha256>  <filename>` for every archived native.
  It is the single source of truth for vendor checksums and replaces
  `tests/golden/vendor.sha256`, which is deleted.
- `vendor/README.md` and `vendor/patches/` stay.
- No `.so` or daemon binary is committed.

A new `scripts/fetch-vendors.sh <filename> [--dir DIR]` resolves one native:

1. Download from the `vendors` release using `gh release download` when
   `GH_TOKEN` is set; otherwise use the unauthenticated release URL with
   `curl`.
2. Verify the SHA-256 against `vendor/manifest.txt`.
3. Exit non-zero on mismatch; exit 3 when the asset does not exist, so the
   caller can fall back to a source build.

`scripts/build-vendors.sh` changes its resolution order to:

1. local file present and checksum valid;
2. fetch from the `vendors` release, then verify;
3. build from source with the existing scripts.

`--plan` runs the fetch before reporting `need_libopentui` / `need_pty`, so the
heavy toolchain steps stay conditional. `--commit` becomes `--publish`: a
successful source build uploads the new asset and its checksum with
`gh release upload`, then appends the manifest line and commits only that text
file. `build-vendors.yml` follows the same flow.

### 2. `gh-pages` becomes a single orphan commit

`apt-repo.yml` stops cloning the branch. Every publish:

1. creates a fresh repository in the runner temp directory with
   `git init` + `git checkout --orphan gh-pages`;
2. populates `pool/` with the `.deb` files for the release being published;
3. regenerates `Packages`, `Release`, `InRelease` with the committed signing
   key through the existing `scripts/apt-repo.sh`;
4. commits once and pushes with `--force`.

The `reset` input disappears because a reset is now the only mode. The
`APT_POOL_MODE` switch is unchanged (`pool` today, `none` remains supported).
Because only the current `.deb` files are present, the branch stays at roughly
80 MB. Historical packages remain downloadable from their GitHub Releases, so a
rollback is a manual `dpkg -i` or a republish dispatch for that tag.

### 3. One-time history rewrite

Preconditions: a verified mirror backup, CI disabled, and the `vendors` release
uploaded.

Steps:

1. `git clone --mirror` to
   `~/.local/share/opencode/backups/opencode-android-<date>.git`, plus
   `git bundle create <path> --all`; verify both with `git fsck`.
2. `gh workflow disable` for `build-daily`, `build-vendors`, `apt-repo`,
   `tests`.
3. Archive every vendor blob ever committed — enumerated from
   `git rev-list --objects --all -- vendor/` — to the `vendors` release as
   asset plus `.sha256`. Generate `vendor/manifest.txt` from that list.
4. In the mirror:
   `git filter-repo --invert-paths --path-glob 'vendor/*.so' --path-glob 'vendor/*.sha256' --path-glob 'vendor/opencode-pty-*'`.
   Annotated tags are remapped; commit messages and dates are preserved.
5. `git push --force --all`, `git push --force --tags`. Delete the remote
   `gh-pages` branch.
6. Re-enable the workflows and dispatch `apt-repo` for the latest release to
   recreate `gh-pages` in the new single-commit shape.

Expected outcome: the repository history drops from 1782.5 MB of unique blob
bytes to about 80 MB, all of it the single current `.deb` in the `gh-pages`
tree; everything else (source, docs, manifest) is under 1 MB. GitHub's
reported size can lag until unreachable objects are garbage-collected; the
repository has zero forks, so no other refs keep them alive.

## Verification

- `shellcheck` on `scripts/fetch-vendors.sh` and the edited
  `scripts/build-vendors.sh`; `tests/run.sh` and `make check` pass.
- Fresh clone without `vendor/*.so`: `bash scripts/build-vendors.sh --plan`
  reports `need_libopentui=false` and `need_pty=false` through the fetch path.
- Corrupting one downloaded byte makes the fetch fail the SHA-256 check; a
  version absent from the release makes `--plan` report `need_*=true`.
- `apt-repo` dispatch: `git rev-list --count origin/gh-pages` is 1, the tree
  contains only active pool files, and `InRelease` verifies with
  `apt/opencode-android.gpg`.
- On device: `apt update` then `apt install opencode2` resolves.
- Size check: history outside the `gh-pages` pool under 2 MB; the pool holds
  exactly one `.deb` (~80 MB); a fresh clone is under ~100 MB.

## Rollback

- Failure before the force-push leaves the remote untouched; re-enable CI.
- Failure after the force-push is recovered from the mirror backup by
  force-pushing all refs and tags, then re-running the archive step. Backups
  are kept for 30 days.

## Risks

- GitHub Pages may serve a cached 404 for a pruned pool path; clients fetch
  `Packages` first, so normal `apt update` is unaffected.
- Reported repository size may stay above 1 GB until GitHub garbage-collects
  unreachable objects; a support request may be needed.
- Old tagged CI rebuilds need the documented manual download:
  `gh release download vendors -p '<native>' -O vendor/`.
- Every existing clone must be re-cloned; this is announced in `README.md` and
  the release notes.

## Affected files

- `scripts/fetch-vendors.sh` (new)
- `scripts/build-vendors.sh`
- `.github/workflows/build-vendors.yml`
- `.github/workflows/apt-repo.yml`
- `.github/workflows/build-daily.yml` (vendor step comments/inputs)
- `vendor/manifest.txt` (new), `vendor/README.md`
- `Makefile` (`check-vendor`), `tests/run.sh`, `tests/golden/vendor.sha256`
  (deleted, replaced by the manifest)
- `README.md`

## Backup

Taken immediately before the rewrite, kept for 30 days:

```
/data/data/com.termux/files/home/.local/share/opencode/backups/opencode-android-20261201/mirror.git
```

Also in that directory: `all-refs.bundle` (complete history) and
`rewrite.git` (the already-rewritten mirror that was pushed).

Verification performed on the restore:

```sh
git clone --mirror "$BK/mirror.git" /tmp/restore-check
git -C /tmp/restore-check rev-list --count refs/heads/master   # 107
git -C /tmp/restore-check rev-list --count refs/heads/gh-pages # 23
git -C /tmp/restore-check cat-file -e refs/heads/master:vendor/libopentui-0.9.9-android-aarch64.so
```

Restore procedure if the rewrite must be undone (`gh auth setup-git` once per
machine so the push can authenticate):

```sh
git clone --mirror "$BK/mirror.git" "$BK/restore.git"
cd "$BK/restore.git"
git remote add origin https://github.com/GeneralKaos666/opencode-android.git
git push --force origin refs/heads/master:refs/heads/master
git push --force origin 'refs/tags/*:refs/tags/*'
```

`gh-pages` is intentionally not restored: its 23-commit, ~1.5 GB pool history
is what this work removed. Recreate the branch by dispatching `apt-repo` after
the restore instead. The `vendors` release assets are unaffected by a source
restore.
