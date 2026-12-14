#!/bin/bash
# A stand-in for a working Claude Code (scripts/perf/bench.sh, #689): run as `claude` (a symlink of that name), it
# prints a spinner line four times a second and an Update line every two seconds, forever.
i=0
while :; do
  i=$((i+1))
  printf '\r\033[K\033[33m✻\033[0m Working… (%ds · esc to interrupt)' "$i"
  sleep 0.25
  if [ $((i % 8)) = 0 ]; then printf '\n⏺ Update(src/file%d.swift)\n  ⎿  Updated with 3 additions\n' "$i"; fi
done
