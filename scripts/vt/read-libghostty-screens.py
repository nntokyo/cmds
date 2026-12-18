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


def read_case(sock_path, name, scratch):
    folder = os.path.join(CORPUS, name)
    meta = json.load(open(os.path.join(folder, "case.json")))
    output = output_records(os.path.join(folder, "output.rec"))
    # Parts between the resizes; each is written at its own size.
    cuts = [(0, meta["columns"], meta["rows"])]
    for r in sorted(meta.get("resizes", []), key=lambda r: r["offset"]):
        cuts.append((min(r["offset"], len(output)), r["columns"], r["rows"]))
    parts, sizes = [], []
    for n, (start, columns, rows) in enumerate(cuts):
        end = cuts[n + 1][0] if n + 1 < len(cuts) else len(output)
        path = os.path.join(scratch, f"{name}-{n}.bin")
        with open(path, "wb") as f:
            f.write(output[start:end])
        parts.append(path)
        sizes += [columns, rows]
    screen = rpc(sock_path, "debug.vt_replay", {"parts": parts, "sizes": sizes})
    with open(os.path.join(folder, "libghostty.json"), "w") as f:
        json.dump(screen, f, ensure_ascii=False, indent=1)
        f.write("\n")
    print(f"{name}: {len(screen['rows'])} rows, {len(screen['history'])} history rows, cursor {screen['cursor']}")


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    app = os.path.realpath(sys.argv[1].rstrip("/"))
    if app.startswith("/Applications/") or app.startswith(os.path.expanduser("~/Applications/")):
        print("use a DEBUG build outside Applications, not the installed cmds", file=sys.stderr)
        return 2
    if not os.path.isdir(CORPUS):
        print("run from the repository root", file=sys.stderr)
        return 2
    names = sys.argv[2:] or sorted(n for n in os.listdir(CORPUS) if not n.startswith("."))
    support = tempfile.mkdtemp(prefix="cmds-vt-")
    scratch = tempfile.mkdtemp(prefix="cmds-vt-parts-")
    pid = None
    try:
        subprocess.run(["open", "-g", "-n", "--env", f"CMDS_SUPPORT_DIR={support}", "--env", "CMDS_SYNC_DISABLED=1",
                        "--env", "CMDS_SYNC_NO_BONJOUR=1", "--env", "CMDS_SYNC_NO_BLUETOOTH=1", app], check=True)
        sock_path = os.path.join(support, "cmds.sock")
        for _ in range(60):
            if os.path.exists(sock_path):
                break
            time.sleep(1)
        else:
            raise RuntimeError("the instance did not start (no socket in 60 s)")
        # The instance's own pid: the process listening on its socket.
        found = subprocess.run(["lsof", "-t", sock_path], capture_output=True, text=True).stdout.split()
        if not found:
            raise RuntimeError(f"no process holds {sock_path}")
        pid = int(found[0])
        time.sleep(2)
        for name in names:
            read_case(sock_path, name, scratch)
    finally:
        if pid:
            subprocess.run(["kill", str(pid)])
            time.sleep(3)
        for path in (support, "/private" + support):
            digest = hashlib.sha256(path.encode()).hexdigest()[:16]
            subprocess.run(["defaults", "delete", f"tokyo.n-n.cmds.isolated.{digest}"], capture_output=True)
        shutil.rmtree(support, ignore_errors=True)
        shutil.rmtree(scratch, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
