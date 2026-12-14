"""Medians of scripts/perf/bench.sh runs, label by label: CPU, main-thread busy share and the busiest sections.
usage: python3 scripts/perf/compare.py before after [--sections 5]"""
import json, os, statistics, sys

results = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "perf")

args = [a for a in sys.argv[1:] if not a.startswith("--")]
top = int(sys.argv[sys.argv.index("--sections") + 1]) if "--sections" in sys.argv else 5
labels = [a for a in args if not a.isdigit()]
data = {label: [json.loads(line) for line in open(os.path.join(results, f"results-{label}.jsonl")) if line.strip()] for label in labels}
for n in sorted({r["n"] for rows in data.values() for r in rows}):
    for label, rows in data.items():
        runs = [r for r in rows if r["n"] == n]
        if not runs:
            continue
        busy = statistics.median(r["perf"]["main_busy_ms"] / r["perf"]["elapsed_s"] / 10 for r in runs)
        cpu = statistics.median(r["cpu_pct"] for r in runs)
        print(f"n={n:<3} {label:10} runs {len(runs)}  cpu {cpu:5.1f}%  main busy {busy:5.2f}%")
        sections = {}
        for r in runs:
            for name, s in r["perf"]["sections"].items():
                sections.setdefault(name, []).append((s["ms"] / r["perf"]["elapsed_s"], s.get("max_ms", 0)))
        for name, values in sorted(sections.items(), key=lambda kv: -statistics.median(v[0] for v in kv[1]))[:top]:
            print(f"      {name:30} {statistics.median(v[0] for v in values):7.2f} ms/s  max {max(v[1] for v in values):6.2f} ms")
