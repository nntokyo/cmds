#!/usr/bin/env python3
"""Compares what libghostty and the own engine show, pixel by pixel (#1047, docs/internals/terminal-engine.md).

    python3 -I scripts/vt/compare-engine-images.py /path/to/Debug/cmds.app OUT [FILE ...]

Starts APP (a DEBUG build, never the installed cmds) twice as isolated background instances, one with each engine, writes
each FILE to a terminal in both, and saves the images as OUT/NAME-ghostty.png and OUT/NAME-cmds.png. FILE is raw terminal
output, or the output.rec of a corpus case (Packages/CmdsCore/Tests/CmdsCoreTests/VTCorpus/NAME/output.rec, written at the
window's size); without one a built-in page of styles is shown. The environment variable FONT names the font family (Menlo
without it, the engines' default when empty), CONFIG a Ghostty config file both engines read before the user's own in Application Support (its
theme names are looked up in the folder themes beside it). Prints how many pixels differ by more than 3 of 255, in bands of 32 pixels;
with Pillow installed only (without it, compare the files yourself). The instances are stopped and their folders removed.
"""
import hashlib
import importlib.util
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("screens", os.path.join(here, "read-libghostty-screens.py"))
screens = importlib.util.module_from_spec(spec)
spec.loader.exec_module(screens)

STYLES = "\r\n".join([
    "The quick brown fox jumps over the lazy dog 0123456789 {}[]()<>|\\/~`!@#$%^&*",
    "\x1b[1mbold\x1b[0m \x1b[3mitalic\x1b[0m \x1b[1;3mboth\x1b[0m \x1b[2mfaint\x1b[0m \x1b[7minverse\x1b[0m "
    "\x1b[8mhidden\x1b[0m \x1b[9mstruck\x1b[0m \x1b[53moverline\x1b[0m",
    "\x1b[4msingle\x1b[0m \x1b[4:2mdouble\x1b[0m \x1b[4:3mcurly gjpq\x1b[0m \x1b[4:4mdotted\x1b[0m "
    "\x1b[4:5mdashed\x1b[0m \x1b[4;58:2::255:80:80mcoloured line\x1b[0m",
    "".join(f"\x1b[3{i}mfg{i} \x1b[9{i}mhi{i} " for i in range(8)) + "\x1b[0m",
    "".join(f"\x1b[4{i}m bg{i} \x1b[10{i}m hi{i} " for i in range(8)) + "\x1b[0m",
    "".join(f"\x1b[48;5;{i}m " for i in range(16, 88)) + "\x1b[0m",
    "".join(f"\x1b[48;2;{i * 3};{255 - i * 3};128m " for i in range(80)) + "\x1b[0m",
    "日本語の文字、かな、カナ。한국어 中文 ｆｕｌｌ",
    "e\u0301 a\u0308 n\u0303 o\u0302\u0301 W\u0308 fi fl ffi != => -> ===",
    "┌──┬──┐ ╔══╦══╗ ╭──╮ ▁▂▃▄▅▆▇█ ░▒▓ ▖▗▘▝ ⠿⣿ ◢◣ \ue0b0\ue0b1\ue0b2",
    "├──┼──┤ ╠══╬══╣ ╰──╯ ▏▎▍▌▋▊▉█ \x1b[31m█▌\x1b[44m▐\x1b[0m",
    "→ ⇒ ✓ ✗ ★ ● ■ … ± × ÷ © ® ™ ⌘ ⏎ ☃",
    "\U0001F600 \U0001F44D\U0001F3FD \U0001F468\u200d\U0001F469\u200d\U0001F467 \U0001F1EF\U0001F1F5 "
    "\u2764\ufe0f \u2764 \U0001F680 ok",
]) + "\r\n"


def domains(support):
    """The defaults domains the app may have made for its support folder."""
    for path in {support, os.path.realpath(support), "/private" + support}:
        yield "tokyo.n-n.cmds.isolated." + hashlib.sha256(path.encode()).hexdigest()[:16]


def start(app, engine, support, extra=()):
    # The same font in both: libghostty's own default is built into it.
    for domain in domains(support):
        subprocess.run(["defaults", "write", domain, "TerminalFontFamily", os.environ.get("FONT", "Menlo")], check=True)
    environment = [f"CMDS_SUPPORT_DIR={support}", "CMDS_SYNC_DISABLED=1", "CMDS_SYNC_NO_BONJOUR=1",
                   "CMDS_SYNC_NO_BLUETOOTH=1", "CMDS_AGENT_RESUME=never", f"CMDS_TERMINAL_ENGINE={engine}", *extra]
    if config := os.environ.get("CONFIG"):
        folder = os.path.join(support, "xdg", "ghostty")
        os.makedirs(folder)
        shutil.copy(config, os.path.join(folder, "config"))
        themes = os.path.join(os.path.dirname(os.path.abspath(config)), "themes")
        if os.path.isdir(themes):
            shutil.copytree(themes, os.path.join(folder, "themes"))
        environment.append(f"XDG_CONFIG_HOME={os.path.join(support, 'xdg')}")
    subprocess.run(["open", "-g", "-n"] + [a for e in environment for a in ("--env", e)] + [app], check=True)
    path = os.path.join(support, "cmds.sock")
    for _ in range(60):
        if os.path.exists(path) and (pid := screens.holder(path, app)):
            return path
        time.sleep(0.5)
    raise RuntimeError(f"the {engine} instance did not start")


def clean_up(app, support):
    """Stops the instance, also one that came up late, and removes what it left."""
    path = os.path.join(support, "cmds.sock")
    for _ in range(20):
        if os.path.exists(path):
            break
        time.sleep(0.5)
    if pid := screens.holder(path, app):
        screens.stop(pid)
    for domain in domains(support):
        subprocess.run(["defaults", "delete", domain], capture_output=True)
    # That leaves an empty file, written a moment later.
    time.sleep(1)
    for domain in domains(support):
        path = os.path.expanduser(f"~/Library/Preferences/{domain}.plist")
        if os.path.exists(path):
            os.remove(path)
    shutil.rmtree(support, ignore_errors=True)


def inputs(paths, folder):
    """NAME to the file with its raw output."""
    files = {}
    for path in paths:
        path = os.path.abspath(path)
        name = os.path.basename(path)
        if name == "output.rec":
            name = os.path.basename(os.path.dirname(path))
            raw = os.path.join(folder, name)
            with open(raw, "wb") as f:
                f.write(screens.output_records(path))
            path = raw
        if name in files:
            raise SystemExit(f"two files are called {name}")
        files[name] = path
    if not files:
        files["styles"] = os.path.join(folder, "styles")
        with open(files["styles"], "w", newline="") as f:
            f.write(STYLES)
    return files


def show(sock_path, pane, files, scratch, name):
    script = os.path.join(scratch, "show.sh")
    if not os.path.exists(script):
        with open(script, "w") as f:
            f.write('stty raw -echo\nwhile :; do for f in "$1"/*.go; do [ -e "$f" ] || continue\n'
                    'printf "\\033c"; cat "${f%.go}"; rm "$f"; done; sleep 0.1; done\n')
        screens.rpc(sock_path, "pane.send_text", {"pane": pane, "text": f"exec /bin/sh {script} {scratch}\n"})
    shutil.copy(files[name], os.path.join(scratch, name))
    open(os.path.join(scratch, name + ".go"), "w").close()
    for _ in range(100):
        if not os.path.exists(os.path.join(scratch, name + ".go")):
            break
        time.sleep(0.1)
    else:
        raise RuntimeError(f"{name} was not shown")
    time.sleep(0.5)


def compare(a, b, name):
    try:
        from PIL import Image, ImageChops
    except ImportError:
        return print(f"{name}: saved (no Pillow, not compared)")
    a, b = Image.open(a).convert("RGB"), Image.open(b).convert("RGB")
    if a.size != b.size:
        return print(f"{name}: sizes differ, {a.size} and {b.size}")
    difference = ImageChops.difference(a, b)
    bands = difference.split()
    worst = ImageChops.lighter(ImageChops.lighter(bands[0], bands[1]), bands[2])
    count = sum(worst.histogram()[4:])
    print(f"{name}: {count} of {a.size[0] * a.size[1]} pixels differ, by at most {worst.getextrema()[1]}")
    for top in range(0, a.size[1], 32):
        band = worst.crop((0, top, a.size[0], min(top + 32, a.size[1])))
        n = sum(band.histogram()[4:])
        if n:
            box = band.point(lambda v: 255 if v > 3 else 0).getbbox()
            print(f"  y {top}: {n}, by at most {band.getextrema()[1]}, x {box[0]}-{box[2]}")


def main():
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    app, out = os.path.abspath(sys.argv[1].rstrip("/")), os.path.abspath(sys.argv[2])
    if why := screens.refuse(app):
        print(why, file=sys.stderr)
        return 2
    os.makedirs(out, exist_ok=True)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    page = tempfile.mkdtemp(prefix="cmds-vt-page-")
    supports, scratches = [], [page]
    try:
        files = inputs(sys.argv[3:], page)
        for engine in ("ghostty", "cmds"):
            supports.append(tempfile.mkdtemp(prefix="cmds-vt-"))
            sock_path = start(app, engine, supports[-1])
            time.sleep(2)
            panes = screens.rpc(sock_path, "pane.list", {})
            panes = panes.get("panes", panes) if isinstance(panes, dict) else panes
            pane = panes[0]["id"]
            scratch = tempfile.mkdtemp(prefix="cmds-vt-show-")
            scratches.append(scratch)
            for name in files:
                show(sock_path, pane, files, scratch, name)
                size = screens.rpc(sock_path, "debug.terminal_image",
                                   {"pane": pane, "path": os.path.join(out, f"{name}-{engine}.png")})
                print(engine, name, size)
        for name in files:
            compare(*(os.path.join(out, f"{name}-{engine}.png") for engine in ("ghostty", "cmds")), name)
    finally:
        for support in supports:
            try:
                clean_up(app, support)
            except Exception as e:  # the other instance is still to be stopped
                print(f"{support}: {e}", file=sys.stderr)
        for path in scratches:
            shutil.rmtree(path, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
