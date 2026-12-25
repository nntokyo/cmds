#!/bin/sh
# Stops when an app lacks the files its terminal needs (#1315: 0.172.0 went out without them). Reads only.
#
#   scripts/release/check-app-resources.sh cmds.app | cmds-X.Y.Z.dmg
#
# Shell integration (command marks, folders of new panes, notices, queued commands), terminfo, themes, fonts and the CLI.
# The build phase, build-dmg.sh, make-appcast.sh and deploy-site.sh run it.
set -eu
[ $# = 1 ] && [ -e "$1" ] || { echo "usage: check-app-resources.sh <cmds.app|dmg>" >&2; exit 2; }
app=$1
case "$1" in
  *.dmg)
    mnt=$(mktemp -d)
    trap 'hdiutil detach "$mnt" >/dev/null 2>&1 || true; rmdir "$mnt" 2>/dev/null || true' EXIT
    hdiutil attach -nobrowse -readonly -mountpoint "$mnt" "$1" >/dev/null 2>&1 || { echo "cannot open $1 (already open in the Finder? eject it)" >&2; exit 1; }
    [ -d "$mnt/cmds.app" ] || { echo "$1 did not open at $mnt (already open in the Finder? eject it), or has no cmds.app" >&2; exit 1; }
    app="$mnt/cmds.app" ;;
esac
res="$app/Contents/Resources"
missing=
for f in ghostty/shell-integration/zsh/ghostty-integration ghostty/shell-integration/bash/ghostty.bash \
         ghostty/shell-integration/fish/vendor_conf.d/ghostty-shell-integration.fish terminfo/78/xterm-ghostty ghostty/themes/Dracula \
         Fonts/JetBrainsMono-Variable.ttf Fonts/JetBrainsMono-Italic-Variable.ttf Fonts/SymbolsNerdFont-Regular.ttf bin/cmds; do
  [ -s "$res/$f" ] || missing="$missing $f"
done
[ -z "$missing" ] || {
  echo "$1 lacks files its terminal needs:$missing" >&2
  echo "(was vendor/ghostty/zig-out/share missing in the checkout it was built in? docs/internals/release.md, One-time setup)" >&2
  exit 1
}
echo "terminal resources complete: $(basename "$1")"
