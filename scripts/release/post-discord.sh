#!/bin/bash
# Posts a release announcement to the cmds Discord channel through its webhook.
#
#   scripts/release/post-discord.sh MESSAGE_FILE [--dry-run]
#
# MESSAGE_FILE: the post as Markdown (at most 2000 characters, Discord's limit), e.g. build/release/discord-X.Y.Z.md.
# --dry-run prints the payload and posts nothing (no webhook needed).
# The webhook URL is a secret: it is never in the repository. It is read from ~/.config/cmds-release/discord-webhook
# (one line; mode 600, not a symlink), or from $CMDS_DISCORD_WEBHOOK (the file is better: an inline variable ends up
# in the shell history). Mentions (@everyone, @here, users, roles) are not pinged.
# Don't run it with `bash -x`: the trace would print the URL.
set -euo pipefail

usage() { echo "usage: post-discord.sh MESSAGE_FILE [--dry-run]" >&2; exit 2; }
[[ $# -ge 1 && $# -le 2 ]] || usage
message_file="$1"
dry_run=false
if [[ $# -eq 2 ]]; then
    [[ "$2" == "--dry-run" ]] || usage  # a mistyped flag must not post
    dry_run=true
fi
config="$HOME/.config/cmds-release/discord-webhook"

payload="$(python3 -I - "$message_file" <<'PY'
import json, sys
try:
    text = open(sys.argv[1], encoding="utf-8").read().strip()
except OSError as error:
    sys.exit(f"error: {error.strerror}: {sys.argv[1]}")
if not text:
    sys.exit("error: the message is empty")
if len(text) > 2000:
    sys.exit(f"error: the message has {len(text)} characters; Discord allows 2000")
print(json.dumps({"content": text, "allowed_mentions": {"parse": []}}, ensure_ascii=False))
PY
)"

if $dry_run; then
    echo "$payload"
    exit 0
fi

webhook="${CMDS_DISCORD_WEBHOOK:-}"
unset CMDS_DISCORD_WEBHOOK  # not passed on to curl, whose environment the user's processes can read
if [[ -z "$webhook" && -e "$config" ]]; then
    if [[ -L "$config" ]] || (( 8#$(stat -f '%Lp' "$config") & 8#077 )); then
        echo "error: $config must be a plain file only you can read (chmod 600)" >&2
        exit 1
    fi
    webhook="$(head -n 1 "$config" | tr -d '\r')"
fi
if [[ ! "$webhook" =~ ^https://(discord\.com|discordapp\.com)/api/webhooks/[0-9]+/[A-Za-z0-9_-]+$ ]]; then
    echo "error: no Discord webhook URL (write it to $config, or set CMDS_DISCORD_WEBHOOK)" >&2
    exit 1
fi

# -q first: ~/.curlrc is not read (verbose or trace there would print the URL). The URL goes to curl through a
# config on stdin, so it does not show in the process list. No redirects are followed.
status="$(printf 'url = "%s"\n' "$webhook" | curl -q -sS --connect-timeout 10 --max-time 30 -o /dev/null \
    -w '%{http_code}' --config - -H 'Content-Type: application/json' --data-binary "$payload")"
if [[ "$status" != "204" && "$status" != "200" ]]; then
    echo "error: Discord answered HTTP $status" >&2
    exit 1
fi
echo "Posted to Discord."
