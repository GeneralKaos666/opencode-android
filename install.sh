#!/data/data/com.termux/files/usr/bin/bash
#
# Installer for pure Android/aarch64 OpenCode builds (opencode-android).
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/GeneralKaos666/opencode-android/master/install.sh)
#
# Default: registers the signed APT repository
# (https://generalkaos666.github.io/opencode-android) and installs/upgrades the
# opencode package with the system package manager. Later updates then
# arrive through `pkg upgrade`, like any other program.
#
# Options (append after the command):
#   --force            replace an existing opencode this installer doesn't manage
#   --apt              force the package-manager path (default)
#   --zip              legacy direct-download path (zip asset + SHA256SUMS check)
#   --no-verify        (zip only) skip SHA256SUMS verification (emergency only)
#
set -e

REPO="GeneralKaos666/opencode-android"
APT_ROOT="https://generalkaos666.github.io/opencode-android"
# The key URL is overridable for tests; the raw.githubusercontent copy is the
# fallback for devices reaching GitHub before Pages serves the branch.
APT_KEY_URL="${APT_KEY_URL:-$APT_ROOT/opencode-android.gpg}"
APT_KEY_FALLBACK="https://raw.githubusercontent.com/${REPO}/master/apt/opencode-android.gpg"
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

FORCE="${OPENCODE_FORCE:-0}"
VERIFY=1
METHOD="auto"

usage() {
    cat <<'EOF'
opencode-android installer

Usage: install.sh [options]

Options:
  --force       Replace an existing $PREFIX/bin/opencode that this installer
                does not manage (e.g. a v1 install).
  --apt         Install through the system package manager (default):
                registers the signed APT repository and runs
                `pkg install opencode`. Later updates arrive via `pkg upgrade`.
  --zip         Legacy path instead: download the release zip, verify it
                against SHA256SUMS, and copy the files by hand.
  --no-verify   (zip only) Skip SHA256SUMS verification. The installer
                verifies the download digest by default; only use this in an
                emergency.
  -h, --help    Show this help.

Environment: OPENCODE_FORCE=1 (same as --force).

Examples:
  install.sh                      # opencode via pkg (default)
  install.sh --zip                # same layout, direct download instead of pkg
EOF
}

die() {
    echo "FAILED: $*" >&2
    exit 1
}

# Is $1 a binary/link managed by this project (and not a foreign/v1 install)?
is_ours() {
    if [ -L "$1" ]; then
        # The old package owned $PREFIX/bin/opencode as a link to our
        # $PREFIX/bin/opencode2. Resolve the target: a foreign link that
        # merely has "opencode2" somewhere in its path is not ours.
        [ "$(readlink -f "$1" 2>/dev/null || true)" = "$PREFIX/bin/opencode2" ]
        return
    fi
    [ -f "$1" ] || return 1
    grep -q "wrapper for OpenCode 2 CLI" "$1" 2>/dev/null
}

# Who owns a path according to the package manager (best effort, for hints)?
owner_of() {
    if command -v dpkg >/dev/null 2>&1; then
        dpkg -S "$1" 2>/dev/null | head -n 1 || true
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Qo "$1" 2>/dev/null || true
    fi
}

# ── options ────────────────────────────────────────────────────────────
while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=1; shift ;;
        --apt) METHOD="apt"; shift ;;
        --zip) METHOD="zip"; shift ;;
        --no-verify) VERIFY=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ "$METHOD" = "auto" ]; then
    METHOD="apt"
fi

stop_ours() {
    for c in opencode opencode2; do
        if [ -x "$PREFIX/bin/$c" ] && is_ours "$PREFIX/bin/$c"; then
            "$PREFIX/bin/$c" service stop >/dev/null 2>&1 || true
        fi
    done
    if command -v pkill >/dev/null 2>&1; then
        pkill -f "libexec/opencode" >/dev/null 2>&1 || true
    fi
}

# Remove the old command and runtime from a previous opencode2 install. Only
# touch the wrapper this project wrote; never delete another package's binary.
cleanup_old_layout() {
    if [ -f "$PREFIX/bin/opencode2" ] &&
        grep -q "wrapper for OpenCode 2 CLI" "$PREFIX/bin/opencode2" 2>/dev/null; then
        rm -f "$PREFIX/bin/opencode2" || true
    fi
    if [ -e "$PREFIX/libexec/opencode2/opencode2.bin" ]; then
        rm -rf "$PREFIX/libexec/opencode2" || true
    fi
}

# ── package-manager path ─────────────────────────────────────────────
install_apt() {
    command -v pkg >/dev/null 2>&1 ||
        die "pkg not found — the package-manager path needs Termux (use --zip elsewhere)"
    command -v curl >/dev/null 2>&1 || pkg install -y curl

    echo "[1] Checking for a foreign 'opencode'..."

    # dpkg-owned v1 is handled by the deb itself (Conflicts/Replaces); only a
    # hand-installed file needs the explicit guard. Runs first so a refusal
    # happens before anything is registered or downloaded.
    L="$PREFIX/bin/opencode"
    if { [ -e "$L" ] || [ -L "$L" ]; } && ! is_ours "$L" && ! owner_of "$L" | grep -q .; then
        if [ "$FORCE" = 1 ]; then
            echo "WARNING: replacing existing $L (--force)"
        else
            die "$L already exists and is not managed by this installer.
Options:
  • replace it with this build:          install.sh --force
Nothing was installed."
        fi
    fi

    echo "[2] Registering the package repository..."

    SOURCES_DIR="$PREFIX/etc/apt/sources.list.d"
    KEYRING_DIR="$PREFIX/etc/apt/trusted.gpg.d"
    mkdir -p "$SOURCES_DIR" "$KEYRING_DIR"

    printf 'deb %s stable main\n' "$APT_ROOT" > "$SOURCES_DIR/opencode-android.list"
    if curl -fL --retry 3 -o "$KEYRING_DIR/opencode-android.gpg.tmp" "$APT_KEY_URL" 2>/dev/null ||
        curl -fL --retry 3 -o "$KEYRING_DIR/opencode-android.gpg.tmp" "$APT_KEY_FALLBACK"; then
        mv -f "$KEYRING_DIR/opencode-android.gpg.tmp" \
            "$KEYRING_DIR/opencode-android.gpg"
        echo "repository key installed"
    else
        rm -f "$KEYRING_DIR/opencode-android.gpg.tmp"
        die "could not fetch the repository key from
  $APT_KEY_URL
  $APT_KEY_FALLBACK
Nothing was installed."
    fi

    echo "[3] Updating package lists..."

    pkg update -y

    echo "[4] Stopping existing OpenCode..."

    stop_ours
    sleep 1

    echo "[5] Installing opencode (re-run any time to update)..."

    pkg install -y opencode

    echo "[6] Verifying..."

    "$PREFIX/bin/opencode" --version

    echo
    echo "================================"
    echo " OpenCode installed successfully"
    echo "================================"
    echo
    echo "Installed (package manager):"
    echo "  $PREFIX/bin/opencode"
    echo "  $PREFIX/libexec/opencode/opencode.bin"
    echo "  repository: $APT_ROOT"
    echo
    echo "Update later like any other program:"
    echo "  pkg upgrade"
    echo
    echo "Uninstall:"
    echo "  pkg uninstall opencode"
    echo
    echo "Run:"
    echo "  opencode auth   # connect a provider"
    echo "  opencode        # TUI"
}

# ── direct-download path (legacy) ────────────────────────────────────
install_zip() {
    echo "[1] Resolving latest release..."

    # Pick the highest-version *-android release rather than GitHub's "latest"
    # (which tracks creation date: a rev-1 rebuild would shadow a newer rev-N).
    # Tags look like v2.1.4-android (rev 1) or v2.1.4-android-r2 (rev 2); sort -V
    # orders upstream version first, then revision, so tail picks the newest.
    API="https://api.github.com/repos/${REPO}/releases?per_page=100"

    TAG=$(curl -fsSL "$API" |
        grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' |
        cut -d '"' -f 4 |
        grep -E '^v[0-9][0-9.]*-android(-r[0-9]+)?$' |
        sort -V |
        tail -n 1)

    if [ -z "$TAG" ]; then
        die "could not resolve latest release"
    fi

    echo "TAG=$TAG"

    echo "[2] Installing dependencies..."

    pkg update -y
    pkg install -y curl unzip grep ripgrep libc++ coreutils

    echo "[3] Creating temporary directory..."

    TMP=$(mktemp -d)
    trap 'rm -rf "$TMP"' EXIT

    cd "$TMP"

    echo "[4] Getting release information..."

    RELEASE_API="https://api.github.com/repos/${REPO}/releases/tags/${TAG}"

    RELEASE=$(curl -fsSL "$RELEASE_API")

    echo "[5] Finding Android ARM64 binary..."

    ZIP=$(printf '%s\n' "$RELEASE" |
        grep -oE '"name"[[:space:]]*:[[:space:]]*"[^"]*android[^"]*aarch64[^"]*\.zip"' |
        head -n 1 |
        cut -d '"' -f 4)

    if [ -z "$ZIP" ]; then
        echo
        die "could not find Android ARM64 ZIP. Available release assets:
$(printf '%s\n' "$RELEASE" | grep -oE '"name"[[:space:]]*:[[:space:]]*"[^"]+"' | cut -d '"' -f 4)"
    fi

    echo "Found: $ZIP"

    DOWNLOAD="https://github.com/${REPO}/releases/download/${TAG}/${ZIP}"

    echo "[6] Downloading..."

    curl -fL --retry 3 -o "$ZIP" "$DOWNLOAD"

    echo "[7] Verifying download (SHA256SUMS)..."

    if [ "$VERIFY" = 1 ]; then
        command -v sha256sum >/dev/null 2>&1 ||
            die "sha256sum missing (coreutils); refusing to install unverified — fix coreutils or pass --no-verify"
        curl -fL --retry 3 -o SHA256SUMS \
            "https://github.com/${REPO}/releases/download/${TAG}/SHA256SUMS" ||
            die "release $TAG has no SHA256SUMS; pass --no-verify only if you accept an unverified download"
        # 2>/dev/null || true: an unreadable SHA256SUMS must fall through to the
        # explicit "no entry" error below, not die silently under set -e.
        EXPECTED=$(awk -v f="$ZIP" '$2 == f {print $1; exit}' SHA256SUMS 2>/dev/null || true)
        [ -n "$EXPECTED" ] || die "SHA256SUMS contains no entry for $ZIP"
        ACTUAL=$(sha256sum "$ZIP" | awk '{print $1}')
        if [ "$EXPECTED" != "$ACTUAL" ]; then
            die "checksum mismatch for $ZIP
  expected: $EXPECTED
  actual:   $ACTUAL
The download is corrupt or was tampered with; nothing was installed."
        fi
        echo "checksum OK: $ZIP"
    else
        echo "skipped (--no-verify)"
    fi

    echo "[8] Extracting..."

    unzip -o "$ZIP"

    if [ ! -f opencode ]; then
        die "opencode not found in archive"
    fi

    if [ ! -f opencode.bin ]; then
        die "opencode.bin not found in archive"
    fi

    # ── guard: never silently clobber a command we don't own (e.g. v1) ─────
    TARGET="$PREFIX/bin/opencode"
    if { [ -e "$TARGET" ] || [ -L "$TARGET" ]; } && ! is_ours "$TARGET"; then
        OWNER=$(owner_of "$TARGET")
        if [ "$FORCE" = 1 ]; then
            echo "WARNING: replacing existing $TARGET (--force)"
            if [ -n "$OWNER" ]; then echo "  it was provided by: $OWNER"; fi
        else
            die "$TARGET already exists and is not managed by this installer.
${OWNER:+  It is provided by: $OWNER}
Options:
  • replace it with this build:          install.sh --force
Nothing was installed."
        fi
    fi

    echo "[9] Stopping existing OpenCode..."

    stop_ours
    cleanup_old_layout

    sleep 1

    echo "[10] Installing (command: opencode)..."

    mkdir -p "$PREFIX/bin" "$PREFIX/libexec/opencode"
    # A previous install made bin/opencode a symlink to opencode2. Remove it
    # first: cp would otherwise write through the link and leave it in place.
    rm -f "$PREFIX/bin/opencode"
    cp -f opencode "$PREFIX/bin/opencode"
    chmod 755 "$PREFIX/bin/opencode"
    cp -f opencode.bin "$PREFIX/libexec/opencode/opencode.bin"
    chmod 755 "$PREFIX/libexec/opencode/opencode.bin"

    # Ship the license alongside the binary (present in release zips).
    if [ -f LICENSE ]; then
        mkdir -p "$PREFIX/share/doc/opencode"
        cp -f LICENSE "$PREFIX/share/doc/opencode/"
    fi

    echo "[11] Verifying..."

    "$PREFIX/bin/opencode" --version

    echo
    echo "================================"
    echo " OpenCode installed successfully"
    echo "================================"
    echo
    echo "Installed:"
    echo "  $PREFIX/bin/opencode"
    echo "  $PREFIX/libexec/opencode/opencode.bin"
    echo
    echo "Uninstall:"
    echo "  rm -f  $PREFIX/bin/opencode"
    echo "  rm -rf $PREFIX/libexec/opencode"
    echo "  rm -f  $PREFIX/share/doc/opencode/LICENSE"
    echo
    echo "Run:"
    echo "  opencode auth   # connect a provider"
    echo "  opencode        # TUI"
}

case "$METHOD" in
    apt) install_apt ;;
    zip) install_zip ;;
esac
