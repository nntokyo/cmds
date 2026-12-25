#!/usr/bin/env python3
"""Runs one end-to-end test of the updater at a time and leaves Sparkle's settings as they were (#1318):

    python3 -I scripts/release/update-test.py -- COMMAND [ARGUMENTS...]

All copies of cmds share Sparkle's cache, its installer and the `SU*` defaults of `tokyo.n-n.cmds`, those of the cmds in use
included. So:
- a second test on this Mac does not start while one runs (exit 75). The lock ends with the process, also when it is killed.
- after COMMAND, however it ends, every `SU*` key has the value from before: changed ones are put back, new ones removed. The
  values are also in a file meanwhile, so when this program itself was killed, the next start puts them back first.

What the cmds in use notes about its own check during the test is put back too: at worst it checks once more.
Its exit status is COMMAND's. `--domain NAME` is for the tests of this program (test_update_test.py).
"""
import argparse
import fcntl
import os
import plistlib
import signal
import subprocess
import sys
from pathlib import Path

DOMAIN = "tokyo.n-n.cmds"
BUSY = 75


def settings(domain):
    """The domain's SU* keys; an error when they cannot be read, so that nothing is ever taken for "none"."""
    out = subprocess.run(["/usr/bin/defaults", "export", domain, "-"], capture_output=True, check=True).stdout
    return {key: value for key, value in plistlib.loads(out).items() if key.startswith("SU")}


def put_back(domain, before):
    now = settings(domain)
    for key in sorted(now.keys() - before.keys()):
        subprocess.run(["/usr/bin/defaults", "delete", domain, key], check=True)
    changed = sorted(key for key in before if key not in now or now[key] != before[key] or type(now[key]) is not type(before[key]))
    for key in changed:
        # The value alone, as `defaults write` reads it: `<integer>3</integer>`, `<date>…</date>`.
        text = plistlib.dumps(before[key]).decode()
        value = text[text.index("<plist version=\"1.0\">") + len("<plist version=\"1.0\">"):text.rindex("</plist>")].strip()
        subprocess.run(["/usr/bin/defaults", "write", domain, key, value], check=True)
    if settings(domain) != before:
        sys.exit(f"the SU* keys of {domain} could not be put back; the values from before are in {saved_file(domain)}")
    return sorted((now.keys() - before.keys()) | set(changed))


def folder():
    path = Path.home() / "Library" / "Caches" / "cmds-update-test"
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    return path


def saved_file(domain):
    return folder() / f"{domain}.plist"


def finish(domain):
    """Puts back what the file says, then removes it: a break in between does it again at the next start."""
    file = saved_file(domain)
    if not file.exists():
        return None
    keys = put_back(domain, plistlib.loads(file.read_bytes()))
    file.unlink()
    return keys


def main():
    parser = argparse.ArgumentParser(description="One updater test at a time; Sparkle's settings are put back.")
    parser.add_argument("--domain", default=DOMAIN)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    options = parser.parse_args()
    command = options.command[1:] if options.command[:1] == ["--"] else options.command
    if not command:
        parser.error("no command: update-test.py -- COMMAND")
    # Not inherited by COMMAND (Python's default): a program it leaves behind does not keep the lock.
    lock = open(folder() / f"{options.domain}.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("another update test runs on this Mac: start this one when it has ended", file=sys.stderr)
        return BUSY
    left = finish(options.domain)
    if left is not None:
        print(f"put back from a test that was cut off: {', '.join(left) or 'nothing had changed'}", file=sys.stderr)
    file = saved_file(options.domain)
    part = file.with_suffix(".part")
    part.write_bytes(plistlib.dumps(settings(options.domain)))
    part.rename(file)

    child = None

    def stop(number, _frame):
        if child is not None and child.poll() is None:
            child.send_signal(number)
        elif child is None:
            raise SystemExit(128 + number)

    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, stop)
    try:
        child = subprocess.Popen(command)
        status = child.wait()
    finally:
        keys = finish(options.domain)
        print(f"SU* settings put back: {', '.join(keys or []) or 'nothing had changed'}", file=sys.stderr)
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main())
