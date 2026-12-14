#!/bin/bash
# Main-thread and periodic work under many agent panes (#689; docs/internals/testing.md "Performance").
#   scripts/perf/bench.sh LABEL APP [COUNTS] [RUNS]   e.g. scripts/perf/bench.sh before /path/to/cmds.app "10 20 30" 3
# Each run starts APP as an isolated instance (open -g, sync off), loads it with scripts/perf/load.py (20 s warm-up,
# 60 s measured), quits it and removes its folder and defaults, also when a run fails. One JSON line per run goes to
# build/perf/results-LABEL.jsonl; scripts/perf/compare.py prints the medians side by side. Use a DEBUG build
# (debug.perf), optimised (SWIFT_OPTIMIZATION_LEVEL=-O), and alternate the builds being compared in the same window.
set -euo pipefail
label=$1; app=${2%/}; counts=${3:-"10 20 30"}; runs=${4:-3}
case "$app" in
  /Applications/*|"$HOME"/Applications/*) echo "bench.sh: use a build outside Applications, not the installed cmds" >&2; exit 2 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
results="$here/../../build/perf"
mkdir -p "$results"
out="$results/results-$label.jsonl"; : > "$out"
stubdir=$(mktemp -d /tmp/cmds-perf-stub.XXXXXX)
ln -s "$here/agent-stub.sh" "$stubdir/claude"   # recognised as Claude Code by its name
dir=""; pid=""

# Stops this run's instance and removes its folder and defaults (each run, and on any exit).
end_run() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; sleep 3; fi
  if [ -n "$dir" ]; then
    for path in "$dir" "/private$dir"; do
      defaults delete "tokyo.n-n.cmds.isolated.$(printf %s "$path" | shasum -a 256 | cut -c1-16)" 2>/dev/null || true
    done
    rm -rf "$dir"
  fi
  dir=""; pid=""
}
trap 'end_run; rm -rf "$stubdir"' EXIT

for n in $counts; do
  for run in $(seq 1 "$runs"); do
    dir=$(mktemp -d /tmp/cmds-perf.XXXXXX)
    open -g -n --env CMDS_SUPPORT_DIR="$dir" --env CMDS_SYNC_DISABLED=1 --env CMDS_SYNC_NO_BONJOUR=1 \
      --env CMDS_SYNC_NO_BLUETOOTH=1 "$app"
    for _ in $(seq 1 60); do [ -S "$dir/cmds.sock" ] && break; sleep 1; done
    [ -S "$dir/cmds.sock" ] || { echo "bench.sh: the instance did not start (no socket in 60 s)" >&2; exit 1; }
    # The instance's own pid: the process listening on its socket.
    pid=$(lsof -t "$dir/cmds.sock" 2>/dev/null | head -1)
    [ -n "$pid" ] || { echo "bench.sh: no process holds $dir/cmds.sock" >&2; exit 1; }
    sleep 2
    python3 -I "$here/load.py" "$dir/cmds.sock" "$n" 20 60 "$stubdir/claude" "$pid" | sed "s/^{/{\"run\": $run, /" >> "$out"
    end_run
    echo "$label n=$n run=$run done"
  done
done
