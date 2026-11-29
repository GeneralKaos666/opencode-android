#!/usr/bin/env python3
"""Record and render the README demo GIF of the opencode TUI.

asciinema's --headless mode does not forward stdin, so this wraps asciinema in
a PTY and injects keystrokes itself. It records a clean first-run session
(`--standalone` with isolated XDG dirs) so no real sessions, model or config
leak into the public GIF, then renders the cast with agg.

Requires: pkg install asciinema agg
Usage:    python3 scripts/demo-gif.py [out.gif]   (default: assets/demo.gif)
"""
import fcntl
import os
import pty
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

COLS, ROWS = 100, 30
TYPED = b"build a termux package"


def build_schedule():
    """(seconds after readiness, bytes) pairs: type, then open the palette."""
    sched = []
    t = 0.8
    for ch in TYPED:
        sched.append((t, bytes([ch])))
        t += 0.06
    sched += [
        (t + 1.2, b"\x10"),  # ctrl+p -> command palette
        (t + 3.0, b"\x1b"),  # esc -> close palette, back to the prompt
    ]
    return sched, t + 4.2  # stable tail so the final frame is the settled TUI


def record(cast_path, iso):
    cmd = [
        "asciinema", "rec",
        "--window-size", f"{COLS}x{ROWS}",
        "--idle-time-limit", "2",
        "-c",
        f"XDG_DATA_HOME={iso}/data XDG_CONFIG_HOME={iso}/config "
        f"XDG_STATE_HOME={iso}/state XDG_CACHE_HOME={iso}/cache "
        f"opencode --standalone",
        "--overwrite", cast_path,
    ]
    sched, end = build_schedule()

    pid, master = pty.fork()
    if pid == 0:  # child
        os.execvp("asciinema", cmd)
        os._exit(127)

    fcntl.ioctl(master, termios.TIOCSWINSZ,
                struct.pack("HHHH", ROWS, COLS, 0, 0))

    # Wait until the TUI has actually rendered (version badge) before typing,
    # otherwise a fresh --standalone boot eats the keystrokes.
    deadline = time.time() + 15
    seen = b""
    while time.time() < deadline:
        r, _, _ = select.select([master], [], [], 0.05)
        if r:
            try:
                data = os.read(master, 65536)
            except OSError:
                break
            if not data:
                break
            seen += data
            if b"android-termux" in seen:
                break

    start = time.time()
    idx = 0
    while True:
        t = time.time() - start
        if t > end:
            break
        while idx < len(sched) and t >= sched[idx][0]:
            try:
                os.write(master, sched[idx][1])
            except OSError:
                pass
            idx += 1
        r, _, _ = select.select([master], [], [], 0.05)
        if r:
            try:
                data = os.read(master, 65536)
            except OSError:
                break
            if not data:
                break

    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.kill(pid, sig)
        except OSError:
            pass
        time.sleep(0.4)
    try:
        os.waitpid(pid, 0)
    except OSError:
        pass


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "assets/demo.gif"
    prefix = os.environ.get("PREFIX", "/data/data/com.termux/files/usr")
    font_dir = os.path.join(prefix, "share", "fonts", "TTF")

    tmp = tempfile.mkdtemp(prefix="opencode-demo-")
    iso = os.path.join(tmp, "iso")
    for d in ("data", "config", "state", "cache"):
        os.makedirs(os.path.join(iso, d), exist_ok=True)
    cast = os.path.join(tmp, "demo.cast")
    try:
        record(cast, iso)
        agg = ["agg", "--theme", "github-dark", "--font-size", "14",
               "--font-family", "JetBrains Mono"]
        if os.path.isdir(font_dir):
            agg += ["--font-dir", font_dir]
        agg += [cast, out]
        subprocess.run(agg, check=True)
        print(f"wrote {out} ({os.path.getsize(out)} bytes)")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
