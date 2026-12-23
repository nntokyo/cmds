#!/usr/bin/env python3
"""Reads libghostty's screen for every terminal corpus case (#1047, docs/internals/terminal-engine.md "Corpus").

    python3 -I scripts/vt/read-libghostty-screens.py /path/to/Debug/cmds.app [CASE ...]

Starts APP (a DEBUG build, never the installed cmds) as an isolated instance in the background (`open -g -n`, its own
support folder, sync off), replays each case's output into an off-screen libghostty surface with `debug.vt_replay`
(the case's resizes taken between the parts), and writes the screen to the case's `libghostty.json`. The instance is
stopped and its folder and defaults removed at the end, also when a case fails.
"""
import hashlib
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

CORPUS = os.path.join("Packages", "CmdsCore", "Tests", "CmdsCoreTests", "VTCorpus")


def rpc(sock_path, method, params, timeout=120):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(timeout)
    s.connect(sock_path)
    s.sendall((json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n").encode())
    buf = b""
    while not buf.endswith(b"\n"):
        chunk = s.recv(1 << 20)
        if not chunk:
            break
        buf += chunk
    s.close()
    r = json.loads(buf, strict=False)
    if "error" in r:
        raise RuntimeError(f"{method}: {r['error']}")
    return r.get("result")


def output_records(path):
    """The output bytes of a macOS `script -r` recording (as VTCorpus.outputRecords reads them)."""
    data = open(path, "rb").read()
    out, i = bytearray(), 0
    while i < len(data):
        if len(data) - i < 24:
            raise ValueError(f"{path}: truncated record at {i}")
        length = int.from_bytes(data[i:i + 8], "little")
        direction = int.from_bytes(data[i + 20:i + 24], "little")
        i += 24
        if length > len(data) - i:
            raise ValueError(f"{path}: truncated record at {i - 24}")
        if direction == ord("o"):
            out += data[i:i + length]
        i += length
    return bytes(out)


def read_case(sock_path, index, name, scratch):
    folder = os.path.join(CORPUS, name)
    meta = json.load(open(os.path.join(folder, "case.json")))
    output = output_records(os.path.join(folder, "output.rec"))
    # Parts between the resizes; each is written at its own size.
    cuts = [(0, meta["columns"], meta["rows"])]
    for r in sorted(meta.get("resizes", []), key=lambda r: r["offset"]):
        if not 0 <= r["offset"] <= len(output):
            raise ValueError(f"{name}: resize offset {r['offset']} outside the output ({len(output)} bytes)")
        cuts.append((r["offset"], r["columns"], r["rows"]))
    parts, sizes = [], []
    for n, (start, columns, rows) in enumerate(cuts):
        end = cuts[n + 1][0] if n + 1 < len(cuts) else len(output)
        path = os.path.join(scratch, f"{index}-{n}.bin")
        with open(path, "wb") as f:
            f.write(output[start:end])
        parts.append(path)
        sizes += [columns, rows]
    screen = rpc(sock_path, "debug.vt_replay", {"parts": parts, "sizes": sizes})
    with open(os.path.join(folder, "libghostty.json"), "w") as f:
        json.dump(screen, f, ensure_ascii=False, indent=1, sort_keys=True)
        f.write("\n")
    print(f"{name}: {len(screen['rows'])} rows, {len(screen['history'])} history rows, cursor {screen['cursor']}")


def refuse(app):
    """Why APP may not be used: the installed cmds, not an app bundle, or not a DEBUG build; None when it may."""
    for path in (os.path.abspath(app), os.path.realpath(app)):
        if "/applications/" in path.lower() + "/":
            return "use a DEBUG build outside Applications, not the installed cmds"
    if not app.endswith(".app") or not os.path.isdir(app):
        return "not an app bundle"
    macos = os.path.join(app, "Contents", "MacOS")
    # A method's name that is in DEBUG builds only (in the binary or Xcode's debug dylib next to it); one of more than 15
    # letters, as an optimised build has shorter ones in its code.
    if not os.path.isfile(os.path.join(macos, "cmds")) or subprocess.run(
            ["grep", "-r", "-q", "-a", "-F", "debug.offscreen_snapshot", macos]).returncode != 0:
        return "not a DEBUG build of cmds (no debug.offscreen_snapshot)"
    return None


def holder(sock_path, app):
    """The pid of the app's process holding its socket."""
    found = subprocess.run(["lsof", "-t", sock_path], capture_output=True, text=True).stdout.split()
    for pid in found:
        command = subprocess.run(["ps", "-o", "comm=", "-p", pid], capture_output=True, text=True).stdout.strip()
        if os.path.realpath(command) == os.path.realpath(os.path.join(app, "Contents", "MacOS", "cmds")):
            return int(pid)
    return None


def stop(pid):
    """SIGTERM, then SIGKILL if it is still running after 10 s; returns once it is gone."""
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    for _ in range(100):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.1)
    os.kill(pid, signal.SIGKILL)
    for _ in range(50):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.1)


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    app = os.path.abspath(sys.argv[1].rstrip("/") or "/")
    why = refuse(app)
    if why:
        print(why, file=sys.stderr)
        return 2
    if not os.path.isdir(CORPUS):
        print("run from the repository root", file=sys.stderr)
        return 2
    names = [n.strip("/") for n in sys.argv[2:]] or sorted(
        n for n in os.listdir(CORPUS) if not n.startswith(".") and os.path.isdir(os.path.join(CORPUS, n)))
    for name in names:
        if "/" in name or name in ("", ".", "..") or not os.path.isdir(os.path.join(CORPUS, name)):
            print(f"no such case: {name}", file=sys.stderr)
            return 2
    # A SIGTERM ends the script through `finally` too.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    support = tempfile.mkdtemp(prefix="cmds-vt-")
    scratch = tempfile.mkdtemp(prefix="cmds-vt-parts-")
    sock_path = os.path.join(support, "cmds.sock")
    pid = None
    try:
        subprocess.run(["open", "-g", "-n", "--env", f"CMDS_SUPPORT_DIR={support}", "--env", "CMDS_SYNC_DISABLED=1",
                        "--env", "CMDS_SYNC_NO_BONJOUR=1", "--env", "CMDS_SYNC_NO_BLUETOOTH=1", app], check=True)
        for _ in range(60):
            if os.path.exists(sock_path) and holder(sock_path, app):
                break
            time.sleep(1)
        pid = holder(sock_path, app)
        if not pid:
            raise RuntimeError("the instance did not start (no socket held by it in 60 s)")
        time.sleep(2)
        for index, name in enumerate(names):
            read_case(sock_path, index, name, scratch)
    finally:
        # The instance may have come up after a failure above: look once more for it.
        pid = pid or (holder(sock_path, app) if os.path.exists(sock_path) else None)
        if pid:
            stop(pid)
        for path in {support, os.path.realpath(support), "/private" + support}:
            digest = hashlib.sha256(path.encode()).hexdigest()[:16]
            subprocess.run(["defaults", "delete", f"tokyo.n-n.cmds.isolated.{digest}"], capture_output=True)
        shutil.rmtree(support, ignore_errors=True)
        shutil.rmtree(scratch, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
