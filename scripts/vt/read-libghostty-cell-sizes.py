#!/usr/bin/env python3
"""Reads libghostty's cell size for fonts and sizes (#1047 stage 4 step 1, docs/internals/terminal-engine.md).

    python3 -I scripts/vt/read-libghostty-cell-sizes.py /path/to/Debug/cmds.app

For each font and size below, starts APP (a DEBUG build, never the installed cmds) as an isolated instance in the
background with that terminal font (Settings › Terminal font, written into the instance's own defaults), replays a
short output with `debug.vt_replay`, and keeps the cell size in pixels and the backing scale libghostty reported.
The results go to VTFixtures/cell-sizes.json, which VTFontMetricsTests compares the own metrics with. Each instance is
stopped and its folder and defaults removed, also when a step fails.
"""
import hashlib
import importlib.util
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURE = os.path.join("Packages", "CmdsCore", "Tests", "CmdsCoreTests", "VTFixtures", "cell-sizes.json")
# Families every Mac has and libghostty's built-in font (""), at sizes people use.
FONTS = [("Menlo", 11), ("Menlo", 13), ("Menlo", 16), ("Monaco", 12), ("Courier New", 14), ("Andale Mono", 13),
         ("", 11), ("", 12), ("", 13), ("", 14), ("", 16)]


def screens_module():
    spec = importlib.util.spec_from_file_location("screens", os.path.join(HERE, "read-libghostty-screens.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def domains(support):
    return {f"tokyo.n-n.cmds.isolated.{hashlib.sha256(p.encode()).hexdigest()[:16]}"
            for p in (support, os.path.realpath(support), "/private" + support)}


def read_one(screens, app, family, points, scratch):
    support = tempfile.mkdtemp(prefix="cmds-vt-")
    sock_path = os.path.join(support, "cmds.sock")
    pid = None
    try:
        for domain in domains(support):
            subprocess.run(["defaults", "write", domain, "TerminalFontFamily", "-string", family], check=True)
            subprocess.run(["defaults", "write", domain, "TerminalFontSize", "-float", str(points)], check=True)
        subprocess.run(["open", "-g", "-n", "--env", f"CMDS_SUPPORT_DIR={support}", "--env", "CMDS_SYNC_DISABLED=1",
                        "--env", "CMDS_SYNC_NO_BONJOUR=1", "--env", "CMDS_SYNC_NO_BLUETOOTH=1", app], check=True)
        for _ in range(60):
            if os.path.exists(sock_path) and screens.holder(sock_path, app):
                break
            time.sleep(1)
        pid = screens.holder(sock_path, app)
        if not pid:
            raise RuntimeError("the instance did not start (no socket held by it in 60 s)")
        time.sleep(2)
        part = os.path.join(scratch, "part.bin")
        with open(part, "wb") as f:
            f.write(b"cell size\r\n")
        screen = screens.rpc(sock_path, "debug.vt_replay", {"parts": [part], "sizes": [80, 24]})
        if len(screen.get("cell", [])) != 2:
            raise RuntimeError("this build does not report the cell size (debug.vt_replay without `cell`)")
        return {"family": family, "points": points, "scale": screen["scale"], "cell": screen["cell"]}
    finally:
        pid = pid or (screens.holder(sock_path, app) if os.path.exists(sock_path) else None)
        if pid:
            screens.stop(pid)
        for domain in domains(support):
            subprocess.run(["defaults", "delete", domain], capture_output=True)
        shutil.rmtree(support, ignore_errors=True)


def main():
    if len(sys.argv) != 2:
        print(__doc__.strip().splitlines()[2].strip(), file=sys.stderr)
        return 2
    app = os.path.abspath(sys.argv[1].rstrip("/") or "/")
    screens = screens_module()
    reason = screens.refuse(app)
    if reason:
        print(f"{app}: {reason}", file=sys.stderr)
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    scratch = tempfile.mkdtemp(prefix="cmds-vt-parts-")
    try:
        results = []
        for family, points in FONTS:
            result = read_one(screens, app, family, points, scratch)
            print(f"{family} {points} pt at {result['scale']}x: {result['cell'][0]} x {result['cell'][1]} px")
            results.append(result)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    with open(FIXTURE, "w") as f:
        json.dump(results, f, indent=1)
        f.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
