# Rename `opencode2` to `opencode`

Date: 2026-12-03
Status: approved design, pending implementation plan

## Goal

Rename the TUI package and command from `opencode2` to `opencode`. Upstream
OpenCode 2.4.4 is the current line, and the v1 line is no longer developed.
Keeping the `2` suffix suggests a coexistence scheme users no longer need.

The change must:

- Install the TUI as `opencode` with no `opencode2` command.
- Keep the existing wrapper/binary split that sets the Android runtime
  environment.
- Migrate existing `opencode2` users through `pkg upgrade` without manual
  steps.
- Clarify in the README that this project is not an official OpenCode
  project and is not affiliated with the OpenCode team.

## Non-goals

- Changing the upstream OpenCode version or build pipeline.
- Rewriting dated historical documents under `docs/specs/` and `docs/plans/`.
- Keeping v1 (`opencode` 1.x) coexistence support.
- Renaming the repository or upstream release tags.

## User-visible result

| Before | After |
| --- | --- |
| package `opencode2` | package `opencode` |
| command `opencode2` | command `opencode` |
| `$PREFIX/libexec/opencode2/opencode2.bin` | `$PREFIX/libexec/opencode/opencode.bin` |
| `opencode` was a symlink to `opencode2` | `opencode` is the real wrapper |
| asset `opencode2-<ver>-android-aarch64.zip` | asset `opencode-<ver>-android-aarch64.zip` |
| deb `opencode2_<ver>-<rev>_aarch64.deb` | deb `opencode_<ver>-<rev>_aarch64.deb` |
| pacman `opencode2-<ver>-<rev>-aarch64.pkg.tar.xz` | pacman `opencode-<ver>-<rev>-aarch64.pkg.tar.xz` |

`opencode2` remains a package name only, as a transition alias with no files
and no command.

## Package layout

The wrapper stays separate from the binary because it sets runtime
environment variables the binary needs on Android:

- `$PREFIX/bin/opencode` (wrapper)
- `$PREFIX/libexec/opencode/opencode.bin`
- `$PREFIX/share/doc/opencode/LICENSE`

The wrapper keeps the current behavior: `LD_LIBRARY_PATH`, disabled fff
indexer, and the three candidate `.bin` locations, rewritten for the new
names.

## Migration

Every TUI release ships two debs:

1. `opencode_<ver>-<rev>_aarch64.deb`, the real package.
2. `opencode2_<ver>-<rev>_aarch64.deb`, a transition alias.

The real package control fields:

```
Package: opencode
Conflicts: opencode1
Breaks: opencode2 (<< <ver>-<rev+1>)
Replaces: opencode2 (<< <ver>-<rev+1>), opencode1
```

The transition package control fields:

```
Package: opencode2
Version: <ver>-<rev+1>
Depends: opencode (= <ver>-<rev>)
```

The transition package carries one Debian revision above the real package.
That keeps it above an old real `opencode2` built from the same upstream tag
and revision, so a forced same-version republish still migrates. The real
package's `Breaks`/`Replaces` use the same bound, which lets the new alias at
that revision coexist while the old real package is replaced.

Because the transition package keeps the `opencode2` name and depends on the
real package, a plain `pkg upgrade` upgrades the old real `opencode2` to the
alias and installs `opencode` in the same transaction. Running the installer
again also works: `pkg install opencode` resolves the `Breaks` relation by
upgrading `opencode2` to the alias.

The transition deb installs no files. Removing the old `opencode2` files is
handled by dpkg. The new package maintainer scripts also remove a stale
`$PREFIX/bin/opencode2` wrapper and `$PREFIX/libexec/opencode2` directory when
they are leftovers from this project.

The transition deb ships only in the APT repository and releases. No pacman
transition package is built; the pacman package declares
`conflict = opencode2` and `replaces = opencode2` so a direct `pacman -U`
replaces the old package.

## Third-party APT repositories

Other Termux repositories may publish a package also named `opencode`, with a
higher version. APT picks one package by name and normally prefers the highest
version, so an unrelated repository can win. This project does not add an
epoch or an automatic pin; it documents the conflict and the manual override
in the README.

The README gets a warning in the Install section:

> ### Third-party APT repositories
>
> Some other Termux repositories provide a package named `opencode`. If one of
> them is enabled, APT may prefer its version, because APT chooses the highest
> version across sources. Check with:
>
> ```sh
> apt-cache policy opencode
> ```
>
> To make this repository win regardless of the other version, pin it:
>
> ```sh
> mkdir -p "$PREFIX/etc/apt/preferences.d"
> cat > "$PREFIX/etc/apt/preferences.d/opencode-android.pref" <<'EOF'
> Package: opencode opencode2 opencode-rune
> Pin: release o=opencode-android
> Pin-Priority: 1001
> EOF
> pkg update
> apt-cache policy opencode
> ```
>
> The candidate's source line must now show
> `https://generalkaos666.github.io/opencode-android`. If another build is
> already installed at a higher version, remove it first; `pkg upgrade` does
> not downgrade a package.
>
> Remove the pin to let another repository win again:
>
> ```sh
> rm -f "$PREFIX/etc/apt/preferences.d/opencode-android.pref"
> pkg update
> ```

The installer still registers only this repository and runs `pkg install
opencode`. It does not add preferences. Users choose the pin when they want it.

## Installer

`install.sh` becomes single-command:

- Default apt path registers the repository and runs `pkg install opencode`.
- Verification uses `$PREFIX/bin/opencode --version`.
- Zip path installs `bin/opencode` and `libexec/opencode/opencode.bin`.
- `--cmd`, `--link`, `--no-link`, and `OPENCODE_CMD` are removed.
- `--force`, `--apt`, `--zip`, and `--no-verify` stay.
- The foreign-command guard still refuses to overwrite a non-managed
  `$PREFIX/bin/opencode` without `--force`.
- Service shutdown still probes the old `opencode2` command during migration,
  then the new `opencode` command.

## Repository and CI

- `scripts/apt-repo.sh` logic is package-name agnostic; only comments and
  examples change.
- `.github/workflows/apt-repo.yml` tracks `opencode`, `opencode2` (transition
  alias), and `opencode-rune`.
- `apt-worker/worker.js` accepts both `opencode_` and `opencode2_` deb
  prefixes, so cached indexes and old releases keep resolving.
- `scripts/package-rune.sh` depends on `opencode` and updates its README and
  control description.
- Release notes and workflow comments use the new name.

## README disclaimer

Add a short section near the top of `README.md`:

> ## Not affiliated with the OpenCode team
>
> This repository is an independent, community packaging project. It is not
> built, maintained, endorsed, or supported by the OpenCode team, and it is
> not affiliated with them in any way. The name "OpenCode" is used only to
> describe the upstream software this project packages.

The same point stays visible in the credits or footer if the README is
restructured later.

## Tests

Update the bats fixtures and assertions to the new names. Add coverage for:

- Artifact names: zip, deb, pacman, and SHA256SUMS use `opencode`.
- Real deb metadata: `Package: opencode`, `opencode1` conflict, versioned
  `opencode2` breaks/replaces.
- Transition deb: `Package: opencode2`, exact `Depends: opencode (= ...)`,
  and no payload files.
- Package layout: `bin/opencode` is a real file, no `bin/opencode2`, binary
  under `libexec/opencode`.
- Pacman metadata: `pkgname = opencode`, `conflict`/`replaces` for
  `opencode2`, install script named `opencode.install`.
- Installer: apt path runs `pkg install opencode`; zip path installs the new
  layout; removed flags are rejected; foreign `opencode` guard still works.
- Wrapper: resolves `libexec/opencode/opencode.bin` and reports the new error
  text.

Run `make test` and `make lint`.

## Documentation

Update live documents:

- `README.md`, including quick start, install, update, uninstall, installer
  options, migration, troubleshooting, releases, credits, the third-party APT
  repository warning with the pin commands, and the new disclaimer.
- `docs/rune.md`
- `docs/REPORT.md`
- `docs/comparison-vs-opencode-termux.md`
- `apt/README.md`
- `apt-worker/README.md`

Leave dated records untouched:

- `docs/specs/2026-12-01-repo-bloat-cleanup-design.md`
- `docs/plans/2026-12-01-repo-size-cleanup.md`

## Risks

- **Third-party repository wins.** Another repository may publish `opencode`
  at a higher version, so APT prefers it. The README warning tells users how to
  check with `apt-cache policy opencode` and pin this repository with
  `Pin-Priority: 1001`. The project does not add an epoch or automatic pin.
- **Installed foreign build.** `pkg upgrade` does not downgrade an already
  installed higher-version `opencode` from another repository. The README says
  to remove that package first. Package managers cannot silently swap two
  builds that share a name.
- **Stale old package.** A user who never upgrades keeps the old package.
  Nothing can force a new package name onto a system that does not upgrade.
- **Old worker cache.** Devices may hold an index pointing at
  `pool/main/opencode2/...`. The worker keeps serving that prefix.
- **Pacman migration.** There is no automatic alias. Users installing the
  pacman file get `conflict`/`replaces` behavior instead. Pacman has no apt
  pin, so the same-name collision is documented as an APT-only concern.

## Rollback

Re-publish the previous release artifacts under the old names and revert the
packaging scripts. Users who already installed `opencode` keep it until they
remove it. The transition deb makes rollback noisier, so do not publish a
partial rename.
