"""Load for scripts/perf/bench.sh (#689): N workspaces in an isolated cmds, each running the stub agent as `claude`,
reported as a working Claude Code session (status every second, a UserPromptSubmit hook). After a warm-up, measures the
app's CPU and memory (ps) and `debug.perf` (main-thread busy time and PerfProbe sections). Prints one JSON line.

usage: load.py SOCKET N WARM_S MEASURE_S CLAUDE_STUB APP_PID"""
import json, socket, subprocess, sys, threading, time, uuid

sock_path, n, warm, measure, stub, app_pid = sys.argv[1], int(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4]), sys.argv[5], int(sys.argv[6])

def rpc(method, params):
    s = socket.socket(socket.AF_UNIX)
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

panes = []
for i in range(n):
    ws = rpc("workspace.create", {"cwd": "/tmp", "name": f"perf{i}"})
    panes.append((ws["panes"][0]["id"], str(uuid.uuid4())))
time.sleep(2)
for pane, _ in panes:
    rpc("pane.send_text", {"pane": pane, "text": stub + "\n"})
time.sleep(2)

def status(pane, sid):
    rpc("agent.claude_status", {"pane": pane, "input": {
        "session_id": sid, "model": {"id": "claude-opus-5-5", "display_name": "Opus"}, "cwd": "/tmp",
        "workspace": {"current_dir": "/tmp"}, "context_window": {"used_percentage": 40}}})

for pane, sid in panes:
    status(pane, sid)
    rpc("agent.claude_hook", {"pane": pane, "input": {"session_id": sid, "hook_event_name": "UserPromptSubmit",
                                                      "cwd": "/tmp", "prompt": "work"}})

stop = False
def reporter():
    while not stop:
        started = time.time()
        for pane, sid in panes:
            status(pane, sid)
        time.sleep(max(0, 1 - (time.time() - started)))
threading.Thread(target=reporter, daemon=True).start()
time.sleep(warm)

def cputime():
    out = subprocess.run(["ps", "-o", "time=,rss=", "-p", str(app_pid)], capture_output=True, text=True).stdout.split()
    minutes, seconds = out[0].split(":")
    return int(minutes) * 60 + float(seconds), int(out[1])

rpc("debug.perf", {"reset": True})
c0, _ = cputime()
t0 = time.time()
time.sleep(measure)
c1, rss = cputime()
t1 = time.time()
perf = rpc("debug.perf", {})
stop = True
print(json.dumps({"n": n, "cpu_pct": round((c1 - c0) / (t1 - t0) * 100, 1), "rss_mb": round(rss / 1024), "perf": perf}))
