#!/usr/bin/env python3
"""Runs one end-to-end test of the updater at a time and leaves Sparkle's settings as they were (#1318):

    python3 -I scripts/release/update-test.py -- COMMAND [ARGUMENTS...]

All copies of cmds share Sparkle's cache, its installer and the `SU*` defaults of `tokyo.n-n.cmds`, those of the cmds in use
included. So:
- a second test on this Mac does not start while one runs (exit 75), nor while a copy of cmds with a test feed runs. The lock ends
  with this process, also when it is killed: so COMMAND must not end before every cmds it opened has quit and its update is
  installed.
- a copy with a test feed that COMMAND leaves behind (`open` starts it apart from COMMAND) is asked to quit: it writes the `SU*`
  keys also later, when it quits. Only when it is gone are they put back for good. When it does not quit, the exit status is 76,
  and the next test does not start before it is gone. A copy that Sparkle has started again has no test feed and is not found.
- the test does not start while an update waits to be installed (exit 77), such as that of the cmds in use, which installs it when
  it quits: Sparkle finds its installer by the bundle identifier, and a copy then downloads nothing (#1449). `-- true` runs all the same.
- after COMMAND, however it ends, every `SU*` key has the value from before: changed ones are put back, new ones removed. The
  values are also in a file meanwhile. When this program itself was killed, run `update-test.py -- true` at once: the next
  start puts them back first. A file older than 6 hours is not used by itself: settings may have been changed on purpose since.

What the cmds in use notes about its own check during the test is put back too (it may check once more), and so is an update
setting a person changes there meanwhile. Dates keep whole seconds.
Its exit status is COMMAND's. `--domain NAME` is for the tests of this program (test_update_test.py).
"""
import argparse
import contextlib
import fcntl
import os
import plistlib
import signal
import subprocess
import sys
import time
from pathlib import Path

DOMAIN = "tokyo.n-n.cmds"
BUSY = 75
LEFT = 76
WAITING = 77
APP = "/Contents/MacOS/cmds"
FEED = "CMDS_UPDATE_FEED_URL="
# As `Updater.testFeed`: an installed cmds ignores a test feed, so it is never the copy of a test.
INSTALLED = ("/Applications/", f"{Path.home()}/Applications/")
OLD = 6 * 3600


def defaults(*arguments):
    """In a session of its own: Ctrl-C in the terminal does not end it halfway."""
    return subprocess.run(["/usr/bin/defaults", *arguments], stdout=subprocess.PIPE, check=True, start_new_session=True).stdout


def settings(domain):
    """The domain's SU* keys. None: also what `defaults export` answers for a domain it does not know."""
    return {key: value for key, value in plistlib.loads(defaults("export", domain, "-")).items() if key.startswith("SU")}


def put_back(domain, before):
    now = settings(domain)
    for key in sorted(now.keys() - before.keys()):
        defaults("delete", domain, key)
    changed = sorted(key for key in before if key not in now or now[key] != before[key] or type(now[key]) is not type(before[key]))
    for key in changed:
        # The value alone, as `defaults write` reads it: `<integer>3</integer>`, `<date>…</date>`.
        text = plistlib.dumps(before[key]).decode()
        value = text[text.index("<plist version=\"1.0\">") + len("<plist version=\"1.0\">"):text.rindex("</plist>")].strip()
        defaults("write", domain, key, value)
    if settings(domain) != before:
        sys.exit(f"the SU* keys of {domain} could not be put back; the values from before are in {saved_file(domain)}")
    return sorted((now.keys() - before.keys()) | set(changed))


def ps(*arguments):
    run = subprocess.run(["/bin/ps", "-ww", *arguments], stdout=subprocess.PIPE, start_new_session=True)
    rows = (line.split(None, 1) for line in run.stdout.decode(errors="replace").splitlines())
    return {int(row[0]): row[1] for row in rows if len(row) == 2}


def copies(domain):
    """The running copies of cmds that use Sparkle with a test feed. By the program's own path first: a shell or an editor can
    have both texts in its arguments. The tests of this program see only theirs (a feed that starts with their domain)."""
    running = ps("-Ax", "-o", "pid=,comm=")
    if not running:
        sys.exit("ps names no process: whether a copy of cmds still runs is not known")
    programs = [pid for pid, path in running.items() if path.endswith(APP) and not path.startswith(INSTALLED)]
    if not programs:
        return []
    mark = " " + FEED + ("" if domain == DOMAIN else domain)
    return sorted(pid for pid, text in ps("-E", "-p", ",".join(map(str, programs)), "-o", "pid=,command=").items() if mark in text)


def installers(domain):
    """Sparkle's installers for this bundle identifier: `…/Autoupdate <bundle identifier> …`. One runs from the end of a download
    until the app has quit and is replaced."""
    running = ps("-Ax", "-o", "pid=,comm=")
    if not running:
        sys.exit("ps names no process: whether an update waits is not known")
    programs = [pid for pid, path in running.items() if path.endswith("/Autoupdate")]
    if not programs:
        return []
    return sorted(pid for pid, text in ps("-p", ",".join(map(str, programs)), "-o", "pid=,command=").items()
                  if f"/Autoupdate {domain} " in f"{text} ")


def end_copies(domain, limit):
    """Asks the copies COMMAND left behind to quit; gives those that still run after `limit` seconds."""
    end = time.time() + limit
    asked = set()
    while left := copies(domain):
        for pid in left:
            if pid not in asked:
                asked.add(pid)
                print(f"a copy of cmds still runs after the test: asking {pid} to quit", file=sys.stderr)
                with contextlib.suppress(ProcessLookupError, PermissionError):
                    os.kill(pid, signal.SIGTERM)
        if time.time() > end:
            break
        time.sleep(0.2)
    return left


def folder():
    path = Path.home() / "Library" / "Caches" / "cmds-update-test"
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    return path


def saved_file(domain):
    return folder() / f"{domain}.plist"


def finish(domain, keep=False):
    """Puts back what the file says, then removes it: a break in between does it again at the next start. `keep`: the file stays."""
    file = saved_file(domain)
    if not file.exists():
        return None
    keys = put_back(domain, plistlib.loads(file.read_bytes()))
    if not keep:
        file.unlink()
    return keys


def main():
    parser = argparse.ArgumentParser(description="One updater test at a time; Sparkle's settings are put back.")
    parser.add_argument("--domain", default=DOMAIN)
    parser.add_argument("--quit-limit", type=float, default=60, help="seconds a copy left behind may take to quit")
    parser.add_argument("--installer-limit", type=float, default=30, help="seconds the installer of the test before may still take")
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
    if running := copies(options.domain):
        print(f"a copy of cmds with a test feed runs (process {', '.join(map(str, running))}): it changes Sparkle's settings. "
              "Quit it, then start this one", file=sys.stderr)
        return BUSY
    file = saved_file(options.domain)
    if file.exists() and (age := time.time() - file.stat().st_mtime) > OLD:
        sys.exit(f"{file} is {age / 3600:.0f} h old, from a test that was cut off: compare it with `defaults export {options.domain} -`, "
                 "put back what the test changed, then remove the file")
    left = finish(options.domain)
    if left is not None:
        print(f"put back from a test that was cut off: {', '.join(left) or 'nothing had changed'}", file=sys.stderr)
    if command != ["true"] and installers(options.domain):
        print(f"an installer of {options.domain} runs: waiting up to {options.installer_limit:g} s for its end", file=sys.stderr)
    end = time.time() + options.installer_limit
    while command != ["true"] and (waiting := installers(options.domain)):
        if time.time() > end:
            print(f"an update of {options.domain} waits to be installed (process {', '.join(map(str, waiting))}), probably for the cmds in use "
                  "to quit: a copy would download nothing. Start this one after that", file=sys.stderr)
            return WAITING
        time.sleep(0.2)
    before = settings(options.domain)
    if not before:
        # Never delete by such an answer afterwards.
        sys.exit(f"{options.domain} has no SU* setting: it was not read, or cmds never ran here")
    child = None
    pending = []

    def tell(number):
        # The whole group: a shell alone would wait for the program it runs, or leave it running.
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(child.pid, number)

    def stop(number, _frame):
        if child is None:
            pending.append(number)
        elif child.poll() is None:
            tell(number)

    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, stop)
    part = file.with_suffix(".part")
    part.write_bytes(plistlib.dumps(before))
    part.rename(file)

    status = 127
    try:
        # In a session of its own: Ctrl-C reaches it once, through `stop`.
        child = subprocess.Popen(command, start_new_session=True)
        for number in pending:
            tell(number)
        status = child.wait()
    except OSError as error:
        print(f"{command[0]}: {error.strerror}", file=sys.stderr)
    finally:
        # First at once, for the cmds in use; again when nothing can change them any more.
        keys = []
        try:
            keys = finish(options.domain, keep=True) or []
        except (SystemExit, subprocess.CalledProcessError) as error:
            # A copy that still runs wrote at the same moment.
            print(f"not put back yet, again when no copy runs: {error}", file=sys.stderr)
        left = end_copies(options.domain, options.quit_limit)
        keys = sorted({*keys, *(finish(options.domain, keep=bool(left)) or [])})
        print(f"SU* settings put back: {', '.join(keys) or 'nothing had changed'}", file=sys.stderr)
        if left:
            print(f"still running: {', '.join(map(str, left))}. It can change the settings again: quit it, then run "
                  "`update-test.py -- true`, which puts them back", file=sys.stderr)
            status = LEFT
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main())
