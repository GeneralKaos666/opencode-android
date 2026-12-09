# Repository layout tests: packaging files that belong to another repository
# must not come back. The Rune GUI moved to GeneralKaos666/opencode-rune-android.
#
# Each artifact gets its own test so one regression cannot mask another. The
# named files were rune-only build inputs even though some names never say
# "rune", so a name-based glob alone would miss them. Globs are expanded by the
# test shell itself: no `bash -c`, so a repo path with quotes or brackets
# cannot make the command fail for an unrelated reason.

load helpers

@test "no rune-named scripts are left" {
    set -- "$REPO_ROOT"/scripts/*rune*
    if [ -e "$1" ]; then
        echo "rune script present: $1"
        return 1
    fi
}

@test "no rune-named patches are left" {
    set -- "$REPO_ROOT"/patches/*rune*
    if [ -e "$1" ]; then
        echo "rune patch present: $1"
        return 1
    fi
}

@test "no rune-named tests are left" {
    set -- "$REPO_ROOT"/tests/*rune*
    if [ -e "$1" ]; then
        echo "rune test present: $1"
        return 1
    fi
}

@test "no wayland-cursor patch remains" {
    if [ -e "$REPO_ROOT/patches/wayland-cursor-android.patch" ]; then
        echo "wayland-cursor patch present: $REPO_ROOT/patches/wayland-cursor-android.patch"
        return 1
    fi
}

@test "no smithay-client-toolkit patch remains" {
    if [ -e "$REPO_ROOT/patches/sctk-android.patch" ]; then
        echo "sctk patch present: $REPO_ROOT/patches/sctk-android.patch"
        return 1
    fi
}

@test "no arboard X11 patch remains" {
    if [ -e "$REPO_ROOT/patches/arboard-android-x11.patch" ]; then
        echo "arboard patch present: $REPO_ROOT/patches/arboard-android-x11.patch"
        return 1
    fi
}

@test "no pthread TLS preload shim remains" {
    if [ -e "$REPO_ROOT/scripts/tlskeys.c" ]; then
        echo "TLS preload shim present: $REPO_ROOT/scripts/tlskeys.c"
        return 1
    fi
}

@test "no rune env file remains" {
    if [ -e "$REPO_ROOT/rune.env" ]; then
        echo "rune env present: $REPO_ROOT/rune.env"
        return 1
    fi
}

@test "no rune documentation page remains" {
    if [ -e "$REPO_ROOT/docs/rune.md" ]; then
        echo "rune doc present: $REPO_ROOT/docs/rune.md"
        return 1
    fi
}

@test "no rune build workflow remains" {
    if [ -e "$REPO_ROOT/.github/workflows/build-rune.yml" ]; then
        echo "rune workflow present: $REPO_ROOT/.github/workflows/build-rune.yml"
        return 1
    fi
}
