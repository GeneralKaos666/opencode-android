# Repository Size Cleanup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop committing Android natives and APT pool history, then rewrite history to shrink the repository from 919 MB to tens of megabytes.

**Architecture:** Vendor `.so` files move to a rolling GitHub release tagged `vendors`, addressed through `vendor/manifest.txt` checksums and a fetch script that CI and local builds call before falling back to a source build. `gh-pages` is rebuilt as a single orphan commit on every publish. A one-time `git filter-repo` pass removes the archived binaries and the old pool blobs.

**Tech Stack:** Bash, bats, GitHub Actions, `gh` CLI, `git filter-repo`, GitHub Releases, APT (`dpkg-deb`, `gpg`).

**Spec:** `docs/specs/2026-12-01-repo-bloat-cleanup-design.md`

## Global Constraints

- Manifest format is exactly `<sha256><two spaces><filename>` (the `sha256sum -c` format).
- `fetch-vendors.sh` exit codes: `0` ok, `2` usage, `3` asset unavailable, `4` checksum mismatch, `5` filename missing from manifest.
- Checksum mismatch (exit `4`) must fail the build; it must never fall back to a source build.
- Asset unavailable (exit `3`) must fall back to a source build, and must not fail offline builds.
- Vendored binaries are never committed again: only `vendor/manifest.txt`, `vendor/README.md`, `vendor/patches/` live in `vendor/`.
- Every publish rewrites `gh-pages` as one orphan commit and force-pushes it.
- All commits are GPG-signed (`git commit -S`, `git verify-commit HEAD` must show `G`).
- Do not run the history rewrite (Task 7) without the mirror backup from the same task verified first.

## Review Focus

- Offline or unauthenticated build host: `curl`/`gh` failure must produce exit `3` and a source build, never a hang or hard failure.
- Release asset bytes differ from the manifest (forced rebuild of the same version): must stop with exit `4` and no partial file left in `vendor/`.
- Legacy daemon version absent from the `vendors` release: `build-daily.yml` must embed upstream musl instead of failing the release.
- Re-publishing a `.deb` whose filename already existed: the orphan branch must contain exactly the files the fresh `Packages` index references.
- Interrupted force-push during rewrite: backup restore must reproduce `master`, every tag, and `gh-pages`.

---

### Task 1: Vendor fetch script and manifest

**Files:**
- Create: `scripts/fetch-vendors.sh`
- Create: `vendor/manifest.txt`
- Create: `tests/fetch-vendors.bats`
- Test: `tests/fetch-vendors.bats`

**Interfaces:**
- Consumes: nothing.
- Produces: `bash scripts/fetch-vendors.sh <filename> [--dir DIR] [--manifest FILE] [--base-url URL]` with the exit codes in Global Constraints. Env: `VENDORS_RELEASE_TAG` (default `vendors`), `VENDORS_BASE_URL` (overrides the default `https://github.com/<slug>/releases/download/<tag>`), `GH_TOKEN` (enables `gh release download`; unset means `curl` only).
- Produces: `vendor/manifest.txt` covering the natives currently in `vendor/` plus the historical versions enumerated in Task 6.

- [ ] **Step 1: Write the failing test**

Create `tests/fetch-vendors.bats`:

```bash
#!/usr/bin/env bats
# Offline tests for scripts/fetch-vendors.sh: every case serves assets from a
# file:// base URL, so no GitHub access is needed.

load helpers

setup() {
    BASE="$BATS_TEST_TMPDIR/base"
    DEST="$BATS_TEST_TMPDIR/vendor"
    mkdir -p "$BASE" "$DEST"
    printf 'native-bytes\n' > "$BASE/libopentui-9.9.9-android-aarch64.so"
    SHA="$(sha256sum "$BASE/libopentui-9.9.9-android-aarch64.so" | awk '{print $1}')"
    printf '%s  libopentui-9.9.9-android-aarch64.so\n' "$SHA" > "$BATS_TEST_TMPDIR/manifest.txt"
    unset GH_TOKEN
}

fetch() {
    run env VENDORS_BASE_URL="file://$BASE" \
        bash "$REPO_ROOT/scripts/fetch-vendors.sh" "$1" \
        --dir "$DEST" --manifest "$BATS_TEST_TMPDIR/manifest.txt"
}

@test "fetch copies an asset that matches the manifest" {
    fetch libopentui-9.9.9-android-aarch64.so
    assert_success
    [ -f "$DEST/libopentui-9.9.9-android-aarch64.so" ]
}

@test "fetch leaves no file and exits 4 when the checksum differs" {
    printf 'corrupt\n' > "$BASE/libopentui-9.9.9-android-aarch64.so"
    fetch libopentui-9.9.9-android-aarch64.so
    assert_status 4
    [ ! -e "$DEST/libopentui-9.9.9-android-aarch64.so" ]
}

@test "fetch exits 3 when the asset is unavailable" {
    rm -f "$BASE/libopentui-9.9.9-android-aarch64.so"
    fetch libopentui-9.9.9-android-aarch64.so
    assert_status 3
}

@test "fetch exits 5 when the manifest has no entry for the file" {
    fetch librust_pty-9.9.9-android-aarch64.so
    assert_status 5
}

@test "fetch is a no-op when the destination already matches" {
    cp "$BASE/libopentui-9.9.9-android-aarch64.so" "$DEST/libopentui-9.9.9-android-aarch64.so"
    fetch libopentui-9.9.9-android-aarch64.so
    assert_success
}

@test "fetch refuses to overwrite a corrupt local file" {
    printf 'corrupt\n' > "$DEST/libopentui-9.9.9-android-aarch64.so"
    fetch libopentui-9.9.9-android-aarch64.so
    assert_status 4
    [ "$(cat "$DEST/libopentui-9.9.9-android-aarch64.so")" = "corrupt" ]
}
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run.sh tests/fetch-vendors.bats`
Expected: FAIL — `scripts/fetch-vendors.sh: No such file or directory`.

- [ ] **Step 3: Implement `scripts/fetch-vendors.sh`**

Header comment documents usage, environment, and exit codes. Required behavior:

- Parse `<filename>` plus `--dir` (default `$REPO_ROOT/vendor`), `--manifest` (default `$REPO_ROOT/vendor/manifest.txt`), `--base-url` (default `$VENDORS_BASE_URL` or the release URL built from `$GITHUB_REPOSITORY` / `git remote get-url origin`).
- Look up `$sha` from the manifest with `awk -v f="$file" '$2 == f {print $1}'`; no match → exit `5`.
- If `$dir/$file` exists: `sha256sum` it; match → exit `0`; mismatch → message plus exit `4` without deleting or replacing it.
- Download to `$dir/.$file.part`: use `gh release download "$TAG" --repo "$slug" --pattern "$file" --dir "$dir" --clobber` when `GH_TOKEN` is set and `--base-url` was not given; otherwise `curl -fsSL "$base_url/$file" -o "$part"`. Any download failure (404, offline, DNS, non-2xx) removes the part file and exits `3`.
- Verify the part file with `printf '%s  %s\n' "$sha" "$part" | sha256sum -c -`; on mismatch remove the part file, exit `4`.
- `mv` the part file into place and exit `0`.

- [ ] **Step 4: Generate `vendor/manifest.txt` from the current tree**

Run:

```bash
cd vendor && sha256sum *-android-aarch64 *-android-aarch64.so 2>/dev/null | sort > manifest.txt
```

Then verify every listed file exists and matches: `bash tests/run.sh vendor` still passes at this point because `vendor/*.sha256` sidecars and natives are untouched.

- [ ] **Step 5: Run the fetch tests**

Run: `bash tests/run.sh tests/fetch-vendors.bats`
Expected: 6 tests pass.

- [ ] **Step 6: Commit**

```bash
git add scripts/fetch-vendors.sh vendor/manifest.txt tests/fetch-vendors.bats
git commit -S -m "feat(vendor): fetch natives from the vendors release via manifest"
```

---

### Task 2: Build script resolves through fetch, publishes new natives

**Files:**
- Modify: `scripts/build-vendors.sh` (header 1-18, constants 79-90, ensure functions 132-162, commit block 167-190)
- Delete: `vendor/*.sha256` (10 sidecar files)
- Modify: `tests/vendor.bats`
- Test: `tests/vendor.bats`

**Interfaces:**
- Consumes: `scripts/fetch-vendors.sh` and `vendor/manifest.txt` from Task 1.
- Produces: `scripts/build-vendors.sh --plan` reports `need_libopentui=false` after a successful fetch; `--publish` (alias `--commit`) uploads to the `vendors` release and commits only `vendor/manifest.txt`.
- Produces: manifest verification helper behavior — a native matches when `grep -F "  $base" vendor/manifest.txt | sha256sum -c -` succeeds from `vendor/`.

- [ ] **Step 1: Rewrite the failing vendor tests first**

In `tests/vendor.bats`, replace the golden-file tests with manifest tests (keep the three `check-elf` tests, guarding them with `[ ${#VENDORED[@]} -gt 0 ] || skip "no natives present"`):

```bash
@test "manifest entries are well-formed sha256sum lines" {
    [ -f "$REPO_ROOT/vendor/manifest.txt" ]
    run awk 'NF != 2 || length($1) != 64 { print; bad=1 } END { exit bad }' \
        "$REPO_ROOT/vendor/manifest.txt"
    assert_success
}

@test "every vendored native matches its manifest entry" {
    local f base missing=0
    while IFS= read -r f; do
        base="$(basename "$f")"
        grep -qF "  $base" "$REPO_ROOT/vendor/manifest.txt" || { echo "no manifest entry: $base"; missing=1; continue; }
        (cd "$REPO_ROOT/vendor" && grep -F "  $base" manifest.txt | sha256sum -c -) || missing=1
    done < <(find "$REPO_ROOT/vendor" -name '*-android-aarch64*' ! -name '*.sha256' -print)
    [ "$missing" -eq 0 ]
}

@test "vendor/ carries no checksum sidecars" {
    run bash -c "ls '$REPO_ROOT'/vendor/*.sha256 2>/dev/null"
    assert_failure
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run.sh vendor`
Expected: FAIL — sidecars still exist and `vendor.bats` still references `tests/golden/vendor.sha256`.

- [ ] **Step 3: Implement resolution in `scripts/build-vendors.sh`**

Replace the `missing_lib`/`missing_pty` predicates with a three-stage resolver. Exact shape:

```bash
manifest_ok() {
    local base; base="$(basename "$1")"
    (cd "$REPO_ROOT/vendor" && grep -F "  $base" manifest.txt | sha256sum -c -) >/dev/null 2>&1
}

fetch_native() {  # exit 0 fetched, 3 unavailable; 4 mismatch propagates
    bash "$REPO_ROOT/scripts/fetch-vendors.sh" "$(basename "$1")" --dir "$REPO_ROOT/vendor"
}
```

`ensure_lib` becomes: file present and `manifest_ok` → "[ok] ... vendored"; else `fetch_native` → "[ok] ... fetched"; else build, ELF-gate, write `<name>.sha256` into `$OUT`, and set `BUILT_LIB=1`. `ensure_pty` mirrors it. `--plan` runs the fetch for each wanted native, then prints `need_*=true` only when fetch exited `3`; propagate exit `4` (checksum mismatch) as a hard failure with the message `vendor manifest mismatch: <file>`.

Rename `COMMIT` to `PUBLISH`, accept `--publish` and keep `--commit` as a deprecated alias. Publishing:

```bash
gh release upload "$VENDORS_RELEASE_TAG" "$REPO_ROOT/$LIB_FILE" "$OUT/$(basename "$LIB_FILE").sha256" --clobber
```

then rewrite the manifest line for that filename (`grep -vF "  $base"` into a temp file, append `sha256sum` line, `sort -k2`), `git add vendor/manifest.txt`, commit `vendor libopentui <ver> android-aarch64 (CI-built)`, and `git push`.

- [ ] **Step 4: Delete the sidecars and refresh the manifest**

```bash
git rm vendor/*.sha256
cd vendor && sha256sum *-android-aarch64* | grep -v '\.sha256$' | sort > manifest.txt
```

- [ ] **Step 5: Run the tests**

Run: `bash tests/run.sh vendor` — expected: PASS.
Run: `bash scripts/build-vendors.sh --plan --vendors all` in a tree with the natives present — expected: `need_libopentui=false`, `need_pty=false`.
Then move one native aside and run `VENDORS_BASE_URL=<missing dir> bash scripts/build-vendors.sh --plan` — expected: `need_libopentui=true` (exit 3 path), no build started.

- [ ] **Step 6: Commit**

```bash
git add scripts/build-vendors.sh tests/vendor.bats vendor/manifest.txt
git commit -S -m "refactor(vendor): resolve natives through fetch before building"
```

---

### Task 3: Workflows publish natives instead of committing them

**Files:**
- Modify: `.github/workflows/build-vendors.yml:135-141`
- Modify: `.github/workflows/build-daily.yml:255-262` and `:350-359`

**Interfaces:**
- Consumes: `--publish` from Task 2; fetch exit codes from Task 1.
- Produces: both workflows pass `GH_TOKEN` and `GITHUB_REPOSITORY` so the build script can upload assets and download archived ones.

- [ ] **Step 1: Update `build-vendors.yml`**

Rename the step to `Build vendors (publish natives to the vendors release)`, pass `GH_TOKEN: ${{ github.token }}`, and run `bash scripts/build-vendors.sh --publish` instead of `--commit`. Update the header comment that says results are committed back to `vendor/`.

- [ ] **Step 2: Update `build-daily.yml`**

At the `Ensure vendors` step, keep the step name, replace the command with `bash scripts/build-vendors.sh --publish`, and add `GH_TOKEN: ${{ github.token }}` to its env. Add the same `GH_TOKEN` to the `Resolve vendors` plan step (`build-daily.yml:160-168`) so the fetch inside `--plan` can reach the release. Immediately before the `LEGACY_DAEMON` check in `Swap CI natives into embed slots`, insert:

```bash
# Old daemons live in the vendors release now: fetch when archived, and fall
# back to upstream musl on exit 3 (asset unavailable / offline).
rc=0
bash scripts/fetch-vendors.sh "opencode-pty-${PTY_VERSION}-android-aarch64" || rc=$?
[ "$rc" -eq 0 ] || [ "$rc" -eq 3 ] || exit "$rc"
```

- [ ] **Step 3: Lint the workflows**

Run: `make lint`
Expected: `shellcheck` clean; `actionlint` clean when installed.

- [ ] **Step 4: Commit**

```bash
git add .github/workflows/build-vendors.yml .github/workflows/build-daily.yml
git commit -S -m "ci(vendor): publish natives to the vendors release"
```

---

### Task 4: Drop the golden checksum workflow

**Files:**
- Modify: `tests/run.sh:7`, `:22-38`
- Modify: `tests/README.md:14`, `:38-43`
- Modify: `README.md:259`, `:282`, `:297-320`
- Modify: `vendor/README.md`
- Delete: `tests/golden/vendor.sha256`

**Interfaces:**
- Consumes: `vendor/manifest.txt` as the checksum source.
- Produces: `bash tests/run.sh` no longer offers `--update-golden`.

- [ ] **Step 1: Delete the golden file and the update path**

```bash
git rm tests/golden/vendor.sha256
```

Remove the `update_golden()` function and the `--update-golden` branch from `tests/run.sh`; drop the flag from its header comment.

- [ ] **Step 2: Update the docs**

- `tests/README.md`: replace the golden paragraph with "`vendor/manifest.txt` pins the SHA-256 of every native, including archived versions; fetched files are verified against it."
- `README.md`: replace `--update-golden` with `bash scripts/archive-vendors.sh --dry-run` in the testing snippet; change the renderer/PTY bullets to say natives are fetched from the `vendors` release and only built when absent; rewrite the "Vendor rebuilds" paragraph to describe `--publish` and the manual `gh release download vendors -p '<native>' -O vendor/` step for old tags.
- `vendor/README.md`: state the new layout (`manifest.txt`, no binaries), the resolution order (local → fetch → build), how to publish a rebuild, and the old-tag download command.

- [ ] **Step 3: Verify nothing still references the golden file**

Run: `grep -rn "vendor.sha256\|update-golden" --exclude-dir=.git --exclude-dir=docs/specs .`
Expected: no hits outside `docs/specs/` and `docs/plans/`.

- [ ] **Step 4: Run the full suite**

Run: `bash tests/run.sh`
Expected: PASS for install, package, wrapper, fetch-vendors, vendor.

- [ ] **Step 5: Commit**

```bash
git add -A tests/run.sh tests/README.md README.md vendor/README.md
git commit -S -m "docs(vendor): document manifest-based vendor resolution"
```

---

### Task 5: `gh-pages` publishes one orphan commit

**Files:**
- Modify: `.github/workflows/apt-repo.yml` (trigger inputs 21-31, header 3-11, prepare steps 69-94, regenerate 127-135, push 137-158)
- Modify: `apt/README.md` (pool mode paragraph)
- Modify: `apt-worker/README.md:32`

**Interfaces:**
- Consumes: `scripts/apt-repo.sh` unchanged, called with `--keep 1`.
- Produces: after any publish, `git rev-list --count origin/gh-pages` equals `1` and the tree holds only current pool files plus metadata.

- [ ] **Step 1: Rewrite the prepare step**

Remove the `reset` input and the `RESET_BRANCH` env. The step always runs:

```bash
rm -rf "$RUNNER_TEMP/repo"
mkdir -p "$RUNNER_TEMP/repo"
cd "$RUNNER_TEMP/repo" || exit 1
git init --quiet
git checkout --quiet --orphan "$PAGES_BRANCH"
git config user.name "github-actions[bot]"
git config user.email "github-actions[bot]@users.noreply.github.com"
```

Update the header comment: the branch is recreated on every publish so no `.deb` history accumulates.

- [ ] **Step 2: Cap the pool and always force-push**

Add `--keep 1` to the `apt-repo.sh` invocation. Replace the conditional push with a single `git push --force --quiet <url> "$PAGES_BRANCH"`, and drop the now-unused `if git diff --cached --quiet` early exit (an orphan commit is always new content; leave the guard only if it still skips an empty commit cleanly).

- [ ] **Step 3: Update the apt docs**

`apt/README.md`: pool mode keeps the current `.deb` only and every publish rewrites the branch, so branch history does not grow. `apt-worker/README.md`: step 4 becomes "dispatch `apt-repo` with the release tag; the branch is recreated on every run".

- [ ] **Step 4: Validate the YAML locally**

Run: `make lint` (actionlint must accept the workflow).
Run: `bash -n scripts/apt-repo.sh`.
Expected: clean.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/apt-repo.yml apt/README.md apt-worker/README.md
git commit -S -m "ci(apt): publish gh-pages as a single orphan commit"
```

---

### Task 6: Archive every historical native before the rewrite

**Files:**
- Create: `scripts/archive-vendors.sh`
- Create: `tests/archive-vendors.bats`
- Modify: `vendor/manifest.txt` (regenerated with historical versions)

**Interfaces:**
- Consumes: `vendor/manifest.txt`, git history under `vendor/`.
- Produces: `bash scripts/archive-vendors.sh [--dry-run] [--repo OWNER/NAME]` uploads missing assets to the `vendors` release and rewrites `vendor/manifest.txt`. `--dry-run` prints `would upload <name>` / `present <name>` lines and changes nothing. Exit `0` when every history native is present or uploaded.
- Produces: release `vendors` exists with `--notes` "Prebuilt Android aarch64 natives for opencode-android (libopentui, librust_pty, legacy opencode-pty daemons)."

- [ ] **Step 1: Write the failing dry-run test**

```bash
#!/usr/bin/env bats
# Dry-run coverage for scripts/archive-vendors.sh: no network, no uploads.

load helpers

@test "--dry-run lists every native found in history" {
    run bash "$REPO_ROOT/scripts/archive-vendors.sh" --dry-run
    assert_success
    case "$output" in
        *"would upload"*|*"present "*) ;;
        *) echo "unexpected output"; echo "$output"; return 1 ;;
    esac
}

@test "--dry-run leaves the manifest untouched" {
    cp "$REPO_ROOT/vendor/manifest.txt" "$BATS_TEST_TMPDIR/before"
    run bash "$REPO_ROOT/scripts/archive-vendors.sh" --dry-run
    assert_success
    diff -q "$BATS_TEST_TMPDIR/before" "$REPO_ROOT/vendor/manifest.txt"
}

@test "--dry-run covers every version pinned in the current manifest" {
    run bash "$REPO_ROOT/scripts/archive-vendors.sh" --dry-run
    assert_success
    while read -r _ name; do
        assert_contains "$output" "$name"
    done < "$REPO_ROOT/vendor/manifest.txt"
}
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run.sh tests/archive-vendors.bats`
Expected: FAIL — script missing.

- [ ] **Step 3: Implement `scripts/archive-vendors.sh`**

Enumerate the union of `git -C "$REPO_ROOT" rev-list --objects --all -- vendor/` and the current `vendor/manifest.txt`, filter names matching `*-android-aarch64*` and excluding `*.sha256`, deduplicate by basename keeping the newest bytes. For each name, extract bytes with `git cat-file blob <oid>`, hash them, and compare with the manifest entry. In dry-run print `would upload <name>` when absent from the local manifest, else `present <name>`; when not dry-run, upload missing assets with the hash sidecar:

```bash
printf '%s  %s\n' "$sha" "$name" > "$tmp/$name.sha256"
gh release upload vendors "$tmp/$name" "$tmp/$name.sha256" --clobber
```

Write the regenerated manifest sorted by filename. Create the release first when missing: `gh release create vendors --target "$(git rev-parse master)" --title "Vendored Android natives" --notes "<the notes line above>"`.

- [ ] **Step 4: Run the tests and a real archive**

Run: `bash tests/run.sh tests/archive-vendors.bats` — expected: PASS.
Run: `bash scripts/archive-vendors.sh`
Expected: every history native reports an upload or `present`; `git diff --stat` shows only `vendor/manifest.txt`.
Run: `gh release view vendors --json assets --jq '.assets | length'`
Expected: 40 assets (20 natives + 20 sidecars).

- [ ] **Step 5: Commit**

```bash
git add scripts/archive-vendors.sh tests/archive-vendors.bats vendor/manifest.txt
git commit -S -m "feat(vendor): archive historical natives to the vendors release"
```

---

### Task 7: History rewrite (gated, destructive)

**Files:**
- Modify: `README.md` (post-rewrite clone note)

**Interfaces:**
- Consumes: Tasks 1-6 merged on `master` and pushed; `vendors` release populated.
- Produces: rewritten `master`, tags, and a deleted `gh-pages` branch; repository size under 1 GB with unique blobs under 25 MB.

- [ ] **Step 1: Back up and verify the mirror**

```bash
BK="$HOME/.local/share/opencode/backups/opencode-android-$(date +%Y%m%d)"
mkdir -p "$BK"
git clone --mirror . "$BK/mirror.git"
git bundle create "$BK/all-refs.bundle" --all
git -C "$BK/mirror.git" fsck --full
git bundle verify "$BK/all-refs.bundle"
```

Expected: `fsck` reports no errors; `bundle verify` says the bundle is okay. Do not continue otherwise.

- [ ] **Step 2: Freeze CI**

```bash
for wf in build-daily build-vendors apt-repo tests; do gh workflow disable "$wf"; done
```

Expected: each command prints the workflow name as disabled.

- [ ] **Step 3: Rewrite in a scratch mirror**

```bash
git clone --mirror . "$BK/rewrite.git"
cd "$BK/rewrite.git"
git filter-repo --invert-paths \
  --path-glob 'vendor/*.so' \
  --path-glob 'vendor/*.sha256' \
  --path-glob 'vendor/opencode-pty-*'
git count-objects -vH
```

Expected: `size-pack` in the low tens of MB; `git log --oneline -1` still shows the newest commit; `git tag | wc -l` equals 15.

- [ ] **Step 4: Verify the rewritten tree**

```bash
git ls-tree -r --name-only refs/heads/master -- vendor/
```

Expected: only `vendor/README.md`, `vendor/manifest.txt`, `vendor/patches/*`. Then:

```bash
git rev-list --objects --all | git cat-file --batch-check='%(objecttype) %(objectname) %(objectsize) %(rest)' \
  | sed -n 's/^blob //p' | sort -nk2 | tail -3
```

Expected: largest blob under 1 MB.

- [ ] **Step 5: Force-push and recreate `gh-pages`**

```bash
cd "$BK/rewrite.git"
git remote set-url origin "$(git -C /data/data/com.termux/files/home/repos/opencode-android remote get-url origin)"
git push --force origin 'refs/heads/*:refs/heads/*'
git push --force origin 'refs/tags/*:refs/tags/*'
git push origin --delete gh-pages
```

Expected: `master` force-updated, every tag force-updated, `gh-pages` deleted. `gh-pages` is rebuilt by Task 5's workflow in the next step.

- [ ] **Step 6: Re-enable CI and republish the APT repo**

```bash
for wf in build-daily build-vendors apt-repo tests; do gh workflow enable "$wf"; done
gh workflow run apt-repo.yml -f tag=v2.4.3-android
gh run watch "$(gh run list --workflow apt-repo.yml --limit 1 --json databaseId --jq '.[0].databaseId')"
```

Expected: the run succeeds; `git rev-list --count origin/gh-pages` equals `1`; `git ls-tree -r --name-only origin/gh-pages` lists one `pool/main/opencode2/*.deb` plus metadata.

- [ ] **Step 7: Record the new shape in `README.md`**

Add a short "Repository size" note: natives live on the `vendors` release, `gh-pages` is a single commit, and clones made before 2026-12-01 must be re-cloned. Commit with `git commit -S -m "docs: note vendor and gh-pages storage model"`.

- [ ] **Step 8: Verify final size**

```bash
gh api repos/GeneralKaos666/opencode-android --jq '.size'
git clone --depth 1 "$(git remote get-url origin)" "$HOME/.tmp/opencode/size-check" && du -sh "$HOME/.tmp/opencode/size-check/.git"
```

Expected: GitHub size drops toward tens of MB (may lag until garbage collection); shallow clone under ~30 MB.

---

### Task 8: Restore path rehearsal

**Files:**
- Modify: `docs/specs/2026-12-01-repo-bloat-cleanup-design.md` (append the verified backup location)

**Interfaces:**
- Consumes: the mirror backup from Task 7 Step 1.
- Produces: a documented, tested restore command.

- [ ] **Step 1: Prove the backup restores into a scratch clone**

```bash
BK="$HOME/.local/share/opencode/backups/opencode-android-$(date +%Y%m%d)"
git clone "$BK/mirror.git" "$HOME/.tmp/opencode/restore-check"
git -C "$HOME/.tmp/opencode/restore-check" rev-list --count master
git -C "$HOME/.tmp/opencode/restore-check" rev-list --count gh-pages
```

Expected: `master` count 100+ (post-plan commits included), `gh-pages` count 22.

- [ ] **Step 2: Record the backup path in the spec**

Append a `## Backup` section with the absolute mirror path and bundle path, the verification commands above, and the 30-day retention note.

- [ ] **Step 3: Commit**

```bash
git add docs/specs/2026-12-01-repo-bloat-cleanup-design.md
git commit -S -m "docs(specs): record repository backup and restore procedure"
```

---

## Self-Review Notes

- Every spec section maps to a task: fetch/manifest → 1, build resolution → 2, workflows → 3, tests/docs → 4, gh-pages → 5, archive → 6, rewrite → 7, rollback → 7/8.
- Review Focus lines are pinned by tests: offline/exit-3 (Task 1 test 3), mismatch (Task 1 test 2 and 6), legacy daemon fallback (Task 3 Step 2), pool consistency (Task 7 Step 6), restore (Task 8).
- `--commit` stays as an alias in Task 2 so a half-migrated workflow cannot break the build.
