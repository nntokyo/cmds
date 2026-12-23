#!/usr/bin/env python3
"""Measures libghostty and the own engine against each other (#1047, docs/internals/terminal-engine.md, stage 4 step 8).

    python3 -I scripts/vt/measure-engines.py /path/to/cmds.app OUT.jsonl [--runs 3] [--only flood,log,japanese,idle,latency,memory]

APP is an optimised DEBUG build (SWIFT_OPTIMIZATION_LEVEL=-O), never the installed cmds. Each run starts it as an isolated
background instance, one engine after the other, with CMDS_TERMINAL_MEASURE=1: both draw and blink though the window is
behind others. One JSON line a run goes to OUT.jsonl, the medians with their ranges are printed. The instances are stopped
and their folders removed.

  flood, log, japanese
              seconds until the shell is back, and CPU seconds of the app until a second later: `seq 1 2000000`, 5.5 MB of
              `git log -p` of this repository with colours, and 5.5 MB of lines of Japanese text, from a file; for the
              first also the images shown a second meanwhile
  idle        CPU milliseconds a second of the app while nothing happens in its terminal, with a steady cursor and with a
              blinking one by turns in the same instance (the median of 4 turns of 5 seconds), and the images shown a
              second (libghostty makes them for a focused steady cursor too; without any in the blinking turns nothing blinked, and
              that figure is left out)
  latency     milliseconds from a key's `keyDown` to other pixels on the view's layer, the program being `cat`
  memory      megabytes of footprint a pane, over 8 panes: empty, and after 20,000 lines of output (the images of the
              one pane that is shown are there before and after, so they do not count)
"""
import ctypes
import importlib.util
import json
import os
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("images", os.path.join(here, "compare-engine-images.py"))
images = importlib.util.module_from_spec(spec)
spec.loader.exec_module(images)
screens = images.screens
rpc = screens.rpc
PANES, TURNS, IDLE = 8, 4, 5
TEXT = 5_500_000  # bytes of the files shown


libc = ctypes.CDLL(None)
timebase = (ctypes.c_uint32 * 2)()
libc.mach_timebase_info(timebase)


def usage(pid):
    """The process's CPU seconds so far and its physical footprint in MB, as Activity Monitor shows it."""
    info = (ctypes.c_uint64 * 64)()  # rusage_info_v0: 16 bytes of UUID, user and system time, ..., the footprint tenth
    if libc.proc_pid_rusage(pid, 0, info) != 0:
        raise RuntimeError(f"no process {pid}")
    return (info[2] + info[3]) * timebase[0] / timebase[1] / 1e9, info[9] / 1048576


def cpu(pid):
    return usage(pid)[0]


def footprint(pid):
    return usage(pid)[1]


def type_line(sock, pane, text):
    rpc(sock, "pane.send_text", {"pane": pane, "text": text + "\n"})


def wait_for(path, seconds=120):
    end = time.time() + seconds
    while not os.path.exists(path):
        if time.time() > end:
            raise RuntimeError(f"{os.path.basename(path)} did not appear")
        time.sleep(0.01)


def work(sock, pid, pane, command, folder):
    done = os.path.join(folder, "done")
    if os.path.exists(done):
        os.remove(done)
    before, start = cpu(pid), time.time()
    type_line(sock, pane, f"{command}; touch {done}")
    wait_for(done)
    wall = time.time() - start
    time.sleep(1)  # the last frames
    return {"wall_s": wall, "cpu_s": cpu(pid) - before}


def first_pane(sock):
    panes = rpc(sock, "pane.list", {})
    panes = panes.get("panes", panes) if isinstance(panes, dict) else panes
    return panes[0]["id"]


def measure(app, engine, only, log):
    support, folder = tempfile.mkdtemp(prefix="cmds-vt-"), tempfile.mkdtemp(prefix="cmds-vt-measure-")
    config = os.path.join(folder, "config")
    with open(config, "w") as f:
        f.write("cursor-style-blink = false\nshell-integration = none\n")
    os.environ["CONFIG"] = config
    result = {}
    try:
        sock = images.start(app, engine, support, ["CMDS_TERMINAL_MEASURE=1"])
        pid = screens.holder(sock, app)
        time.sleep(3)
        pane = first_pane(sock)
        type_line(sock, pane, "exec /bin/sh")
        type_line(sock, pane, "PS1='$ '; clear")
        time.sleep(1)
        if "idle" in only:
            used = {"steady": [], "blinking": []}
            for turn in range(TURNS + 1):
                for name, style in (("steady", 2), ("blinking", 1)):
                    type_line(sock, pane, f"clear; printf '\\033[{style} q'")
                    time.sleep(1.5)
                    if turn == TURNS:  # looking at the images costs time: not while the CPU is measured
                        answer = rpc(sock, "debug.terminal_frames", {"pane": pane, "seconds": 3})
                        result[f"idle_{name}_frames_per_s"] = answer["frames"] / 3
                        continue
                    before = cpu(pid)
                    time.sleep(IDLE)
                    used[name].append((cpu(pid) - before) / IDLE * 1000)
            if not result["idle_blinking_frames_per_s"]:
                del used["blinking"]  # the terminal had no focus: nothing blinked
            for name, values in used.items():
                result[f"idle_{name}_ms_per_s"] = statistics.median(values)
            type_line(sock, pane, "printf '\\033[2 q'")
        if "latency" in only:
            type_line(sock, pane, "clear; cat")
            time.sleep(1)
            answer = rpc(sock, "debug.terminal_latency", {"pane": pane, "count": 60, "gap_ms": 100})
            if times := sorted(answer["ms"]):
                result["latency_ms"] = statistics.median(times)
                result["latency_p95_ms"] = times[int(len(times) * 0.95)]
            result["latency_missed"] = answer["missed"]
            rpc(sock, "pane.send_text", {"pane": pane, "text": "\n\x04"})
            time.sleep(0.5)
        for name, command in (("flood", "seq 1 2000000"), ("log", f"cat {log}"), ("japanese", f"cat {log}.ja")):
            if name in only:
                for key, value in work(sock, pid, pane, command, folder).items():
                    result[f"{name}_{key}"] = value
                if name != "flood":
                    continue  # over too soon to count images
                # The images are counted in a run of their own: looking costs time.
                done = os.path.join(folder, "again")
                type_line(sock, pane, f"for i in 1 2 3 4 5 6 7 8 9; do {command}; done; touch {done}")
                result[f"{name}_frames_per_s"] = rpc(sock, "debug.terminal_frames", {"pane": pane, "seconds": 2})["frames"] / 2
                wait_for(done, 300)
                os.remove(done)
        if "memory" in only:
            # The pane that is shown gets its images for drawing before the first figure, as the one shown at the end has
            # them: they are the window's, not each pane's. No line of this goes into the history.
            type_line(sock, pane, "i=0; while [ $i -lt 3000 ]; do i=$((i+1)); printf '\\033[H%s' $i; done; clear")
            time.sleep(4)
            sizes = [footprint(pid)]
            panes = [rpc(sock, "workspace.create", {"cwd": "/tmp", "name": f"m{i}"})["panes"][0]["id"] for i in range(PANES)]
            time.sleep(5)
            sizes.append(footprint(pid))
            for i, p in enumerate(panes):
                done = os.path.join(folder, f"filled{i}")
                type_line(sock, p, f"seq -f '%0100g' 1 20000; touch {done}")
                wait_for(done)
            time.sleep(5)
            sizes.append(footprint(pid))
            result["memory_empty_mb"] = (sizes[1] - sizes[0]) / PANES
            result["memory_filled_mb"] = (sizes[2] - sizes[0]) / PANES
        return result
    finally:
        images.clean_up(app, support)
        shutil.rmtree(folder, ignore_errors=True)


def japanese():
    """Lines of 10 to 49 characters, every third in green; the same each time."""
    letters, lines, size, n = "日本語の表示を確かめるための文章です。端末の履歴に残る行が増えます", [], 0, 0
    while size < TEXT:
        text = "".join(letters[(n * 7 + i * i) % len(letters)] for i in range(10 + n * 13 % 40))
        lines.append((f"\033[32m{text}\033[m\n" if n % 3 == 0 else text + "\n").encode())
        size += len(lines[-1])
        n += 1
    return b"".join(lines)


def main():
    args = sys.argv[1:]
    options = {"--runs": "3", "--only": "flood,log,japanese,idle,latency,memory"}
    for name in options:
        if name in args:
            i = args.index(name)
            options[name] = args[i + 1]
            del args[i:i + 2]
    if len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    app, out, only = os.path.abspath(args[0].rstrip("/")), args[1], options["--only"].split(",")
    if why := screens.refuse(app):
        print(why, file=sys.stderr)
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))  # the instances are stopped then too
    folder = tempfile.mkdtemp(prefix="cmds-vt-log-")
    log, results = os.path.join(folder, "log"), {"ghostty": [], "cmds": []}
    try:
        with open(log, "wb") as f:
            with subprocess.Popen(["git", "-C", here, "log", "-p", "--color=always"], stdout=subprocess.PIPE) as git:
                text = git.stdout.read(TEXT)
                git.stdout.close()  # git ends with it
            if len(text) < TEXT:
                raise RuntimeError(f"git log gave {len(text)} bytes only")
            f.write(text)
        with open(log + ".ja", "wb") as f:
            f.write(japanese())
        for run in range(int(options["--runs"])):
            for engine in ("ghostty", "cmds") if run % 2 == 0 else ("cmds", "ghostty"):
                result = measure(app, engine, only, log)
                results[engine].append(result)
                line = json.dumps({"engine": engine, "run": run, "load": os.getloadavg()[0], **result})
                print(line, flush=True)
                with open(out, "a") as f:
                    f.write(line + "\n")
    finally:
        shutil.rmtree(folder, ignore_errors=True)
    for key in dict.fromkeys(k for r in results["ghostty"] + results["cmds"] for k in r):
        row = []
        for engine in results:
            values = [r[key] for r in results[engine] if key in r] or [float("nan")]
            row.append(f"{engine} {statistics.median(values):9.2f} ({min(values):.2f}-{max(values):.2f})")
        print(f"{key:24} {'   '.join(row)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
