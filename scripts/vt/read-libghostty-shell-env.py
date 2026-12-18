#!/usr/bin/env python3
"""Records what a cmds terminal pane on libghostty gives its shell (#1047 stage 3): the environment and the process
chain, for the own engine's process side to reproduce.

    python3 -I scripts/vt/read-libghostty-shell-env.py /path/to/Debug/cmds.app OUT.json

Starts APP (a DEBUG build, never the installed cmds) isolated and in the background, as read-libghostty-screens.py
does, lets its first terminal pane start the user's login shell, and has the shell write `env -0` and the chain of
its parent processes. OUT.json gets every variable's name and, for the ones a terminal sets, the value with the app's
path, the home folder and the user name replaced by $APP, ~ and $USER. Other values (PATH entries from the user's
own shell files…) are not kept.
"""
import importlib.util
import json
import re
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("screens", os.path.join(HERE, "read-libghostty-screens.py"))
screens = importlib.util.module_from_spec(spec)
spec.loader.exec_module(screens)

# Values kept: the ones a terminal or cmds sets.
KEPT = ("TERM", "COLORTERM", "TERMINFO", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "XDG_DATA_DIRS", "MANPATH",
        "SHLVL", "LANG", "LC_ALL", "LC_CTYPE", "TERM_SESSION_ID", "__CFBundleIdentifier", "ZDOTDIR", "ENV")
KEPT_PREFIXES = ("GHOSTTY_", "CMDS_")


def normalize(value, app):
    home, user = os.path.expanduser("~"), os.environ.get("USER", "")
    for path in {app, os.path.realpath(app)}:
        value = value.replace(path, "$APP")
    value = value.replace(home, "~")
    # The user name as a whole word only (it may be a single letter).
    return re.sub(rf"(?<![\w.-]){re.escape(user)}(?![\w.-])", "$USER", value) if user else value


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    app = os.path.abspath(sys.argv[1].rstrip("/") or "/")
    why = screens.refuse(app)
    if why:
        print(why, file=sys.stderr)
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    support = tempfile.mkdtemp(prefix="cmds-vt-")
    scratch = tempfile.mkdtemp(prefix="cmds-vt-env-")
    sock = os.path.join(support, "cmds.sock")
    cli = ["cmds", "--socket", sock]
    pid = None
    try:
        subprocess.run(["open", "-g", "-n", "--env", f"CMDS_SUPPORT_DIR={support}", "--env", "CMDS_SYNC_DISABLED=1",
                        "--env", "CMDS_SYNC_NO_BONJOUR=1", "--env", "CMDS_SYNC_NO_BLUETOOTH=1", app], check=True)
        for _ in range(60):
            if os.path.exists(sock) and screens.holder(sock, app):
                break
            time.sleep(1)
        pid = screens.holder(sock, app)
        if not pid:
            raise RuntimeError("the instance did not start")
        time.sleep(3)  # the first pane's shell starts
        env_file, chain_file = os.path.join(scratch, "env"), os.path.join(scratch, "chain")
        # The chain: this shell and its parents up to the app (pid, ppid, command).
        script = (f"env -0 > {env_file}; p=$$; while [ \"$p\" -gt 1 ]; do ps -o pid=,ppid=,args= -p $p; "
                  f"p=$(ps -o ppid= -p $p | tr -d ' '); done > {chain_file}.tmp; mv {chain_file}.tmp {chain_file}")
        # A workspace of its own in the scratch folder; its terminal pane runs the login shell.
        made = subprocess.run(cli + ["--json", "new"], cwd=scratch, capture_output=True, text=True)
        if made.returncode != 0:
            raise RuntimeError(f"cmds new: {made.stderr.strip()}")
        panes = json.loads(subprocess.run(cli + ["--json", "ls"], capture_output=True, text=True, check=True).stdout)
        workspaces = panes if isinstance(panes, list) else panes.get("workspaces", [])
        created = json.loads(made.stdout or "{}")
        created_id = created.get("id") or created.get("workspace", {}).get("id") if isinstance(created, dict) else None
        # The new workspace's pane (named explicitly: this script's own CMDS_PANE_ID belongs to another instance).
        pane = next((p.get("id") for w in workspaces if w.get("id") == created_id for p in w.get("panes", [])),
                    None) or workspaces[-1]["panes"][0]["id"]
        time.sleep(3)  # the new pane's shell starts
        sent = subprocess.run(cli + ["send"] + (["--pane", pane] if pane else []) + ["--enter", script],
                              capture_output=True, text=True)
        if sent.returncode != 0:
            raise RuntimeError(f"cmds send: {sent.stderr.strip()} (panes: {json.dumps(panes)[:400]})")
        for _ in range(100):
            if os.path.exists(chain_file):
                break
            time.sleep(0.1)
        with open(env_file, "rb") as f:
            pairs = [item.split(b"=", 1) for item in f.read().split(b"\0") if b"=" in item]
        env = {k.decode(errors="replace"): v.decode(errors="replace") for k, v in pairs}
        with open(chain_file) as f:
            chain = [normalize(" ".join(line.split()[2:]), app) for line in f if line.strip()]
        result = {
            "names": sorted(env),
            "values": {k: normalize(v, app) for k, v in sorted(env.items())
                       if k in KEPT or k.startswith(KEPT_PREFIXES)},
            "PATH_tail": [normalize(p, app) for p in env.get("PATH", "").split(":") if app in p or "cmds" in p],
            "chain": [c for c in chain if "$APP/Contents/MacOS/cmds" not in c or c.endswith("cmds")][:6],
        }
        with open(sys.argv[2], "w") as f:
            json.dump(result, f, indent=1, sort_keys=True)
            f.write("\n")
        print(json.dumps(result["values"], indent=1, sort_keys=True))
        print("\n".join(result["chain"]))
    finally:
        pid = pid or (screens.holder(sock, app) if os.path.exists(sock) else None)
        if pid:
            screens.stop(pid)
        import hashlib
        for path in {support, os.path.realpath(support), "/private" + support}:
            digest = hashlib.sha256(path.encode()).hexdigest()[:16]
            subprocess.run(["defaults", "delete", f"tokyo.n-n.cmds.isolated.{digest}"], capture_output=True)
        shutil.rmtree(support, ignore_errors=True)
        shutil.rmtree(scratch, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
