#!/bin/bash
# Keeps a release's debug symbols (#714): hang reports (`sample`) of a shipped build name cmds' frames only with the
# dSYM of that exact build, so it must outlive the archive and the derived data.
#   scripts/release/keep-dsyms.sh VERSION SOURCE
# SOURCE: an .xcarchive (its dSYMs folder) or a folder holding *.dSYM (a Release build's Products/Release).
# Copies them to build/dsyms/VERSION/ (ignored by git, indexed by Spotlight, so `sample` and atos find them by UUID)
# and prints their UUIDs. scripts/symbolicate-hang.py reads them.
set -euo pipefail
version=${1:?usage: keep-dsyms.sh VERSION SOURCE}; source=${2:?usage: keep-dsyms.sh VERSION SOURCE}; source=${source%/}
# A plain version label only: an empty or ".." one would point rm -rf at build/dsyms or build itself.
[[ $version =~ ^[0-9A-Za-z._-]+$ && $version != *..* ]] || { echo "keep-dsyms.sh: bad version '$version'" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
[ -d "$source/dSYMs" ] && source="$source/dSYMs"
shopt -s nullglob
found=("$source"/*.dSYM)
[ ${#found[@]} -gt 0 ] || { echo "keep-dsyms.sh: no .dSYM in $source" >&2; exit 1; }
dest="$here/../../build/dsyms/$version"
rm -rf "$dest"; mkdir -p "$dest"
for dsym in "${found[@]}"; do
  ditto "$dsym" "$dest/$(basename "$dsym")"
  ( cd "$dest" && dwarfdump --uuid "$(basename "$dsym")" )
done
