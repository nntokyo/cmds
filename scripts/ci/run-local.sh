#!/bin/sh
# Runs the CI jobs of .github/workflows/ci.yml on this Mac (docs/internals/ci.md), for when GitHub Actions is
# unavailable or out of minutes, or to check a change before pushing it.
#
#   scripts/ci/run-local.sh                  # every job: site, links, repeats, design, strings, secrets, core, ssh, ios
#   scripts/ci/run-local.sh site strings     # only these jobs
#   scripts/ci/run-local.sh --release site   # site job with the release DMG check (network; no download when
#                                            # build/release has the release's DMG)
#   scripts/ci/run-local.sh --post 69        # every job, then the summary as a comment on PR 69
#
# Heavy jobs (core, ssh: Swift builds and tests) run one after another and only while memory pressure is normal
# (kern.memorystatus_vm_pressure_level 1, or 2 "warn" with at least 40% of memory free) and fewer than two other
# Swift/Xcode builds are running; otherwise the
# script waits up to 10 minutes, then stops. The summary is in build/ci/summary.md, each job's log in build/ci/.
set -u
cd "$(dirname "$0")/../.."
root=$PWD
out=$root/build/ci
mkdir -p "$out"

release=
post=
jobs=
while [ $# -gt 0 ]; do
  case "$1" in
    # The DMG built on this Mac when it is the release's asset (same digest), else one download kept in build/ci-dmg:
    # a download adds to the release's public download count.
    --release) release="--release --dmg-cache build/ci-dmg --built-dmg-dir build/release" ;;
    --post) post=${2:?--post needs a PR number}; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    site|links|repeats|design|strings|secrets|core|ssh|ios) jobs="$jobs $1" ;;
    *) echo "unknown job or option: $1" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$jobs" ] || jobs="site links repeats design strings secrets core ssh ios"

# Heavy jobs: memory pressure normal and at most one other Swift/Xcode build. macOS can stay at "warn" (2) long after
# memory was freed (seen with half the memory free for hours), so warn counts as room while at least 40% is free;
# critical (4) never does.
wait_for_room() {
  waited=0
  while :; do
    level=$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null || echo 1)
    free=$(memory_pressure -Q 2>/dev/null | sed -n 's/.*free percentage: \([0-9]*\)%.*/\1/p')
    # The programs themselves, not a shell whose command line names one.
    others=$(ps -Ao comm= | grep -cE '(^|/)(swift-build|swift-test|xcodebuild)$')
    room=0
    [ "$level" -le 1 ] && room=1
    [ "$level" -eq 2 ] && [ "${free:-0}" -ge 40 ] && room=1
    [ "$room" -eq 1 ] && [ "$others" -le 1 ] && return 0
    [ "$waited" -ge 600 ] && { echo "memory pressure $level (${free:-?}% free), $others builds running: gave up after 10 minutes" >&2; return 1; }
    echo "waiting: memory pressure $level (${free:-?}% free), $others other builds running" >&2
    sleep 30; waited=$((waited + 30))
  done
}

run_job() {
  name=$1
  log=$out/$name.log
  start=$(date +%s)
  case "$name" in
    site) python3 -I scripts/ci/site_check.py $release ;;
    links) python3 -I scripts/check-links.py ;;
    # Nothing that acts on its own without an entry, each loop guard in use (#1209).
    repeats) python3 -I scripts/ci/repeats_check.py ;;
    # Contrast of the colours in docs/design/visual-design.html (#1494).
    design) python3 -I scripts/ci/design_contrast_check.py ;;
    strings)
      tmp=$(mktemp -d)
      status=0
      for catalog in $(git ls-files '*.xcstrings'); do
        echo "compile $catalog"
        xcrun xcstringstool compile "$catalog" --output-directory "$tmp" || status=1
      done
      rm -rf "$tmp"
      [ "$status" = 0 ]
      ;;
    # Keys and tokens committed by mistake, in every commit (the repository is public): gitleaks' rules, made-up test
    # secrets left out in .gitleaks.toml, checked false positives in .gitleaksignore. Local only (brew install gitleaks).
    secrets)
      if command -v gitleaks >/dev/null; then
        gitleaks git --no-banner --no-color --redact --config .gitleaks.toml .
      else
        echo "gitleaks is not installed (brew install gitleaks): skipped"
      fi
      ;;
    core) python3 scripts/release/test_update_test.py && python3 scripts/release/test_clean_up.py && wait_for_room && (cd Packages/CmdsCore && swift test) ;;
    ssh) wait_for_room && (cd Packages/CmdsSSH && swift test) ;;
    # The iOS companion compiles against CmdsCore (#373: a CmdsCore change once broke it unnoticed). No signing.
    ios) wait_for_room && xcodegen generate >/dev/null && xcodebuild -scheme CmdsCompanion \
           -destination 'generic/platform=iOS Simulator' -derivedDataPath build/ci-ios CODE_SIGNING_ALLOWED=NO build ;;
  esac > "$log" 2>&1
  status=$?
  secs=$(( $(date +%s) - start ))
  if [ "$status" = 0 ]; then result=pass; else result=FAIL; fi
  # Swift jobs: one "Executed N tests, ..." per test bundle; others: the last line.
  last=$(grep -A1 "\.xctest' \(passed\|failed\)" "$log" | grep -o 'Executed .*failures' | paste -sd ';' -)
  [ -n "$last" ] || last=$(tail -1 "$log")
  printf '| %s | %s | %ss | %s |\n' "$name" "$result" "$secs" "$(echo "$last" | tr '|' '/' | cut -c1-160)" >> "$out/summary.md.tmp"
  echo "$name: $result (${secs}s, log $log)"
  return "$status"
}

{
  echo "Local CI ($(git rev-parse --short HEAD), $(sw_vers -productVersion), $(xcodebuild -version 2>/dev/null | head -1)), \`scripts/ci/run-local.sh$release${jobs:+ }$(echo $jobs)\`"
  [ -z "$(git status --porcelain)" ] || echo "Uncommitted changes in the checkout."
  echo
  echo "| Job | Result | Time | Last line |"
  echo "|---|---|---|---|"
} > "$out/summary.md.tmp"

failed=0
for job in $jobs; do
  run_job "$job" || failed=1
done
mv "$out/summary.md.tmp" "$out/summary.md"
echo
cat "$out/summary.md"

if [ -n "$post" ]; then
  gh pr comment "$post" --body-file "$out/summary.md"
fi
exit "$failed"
