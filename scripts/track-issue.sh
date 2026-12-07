#!/bin/bash
# Puts an issue on the cmds GitHub Project (nntokyo, project 6) with its Start date and Target date, and a Status.
# Every issue gets both dates (the owner's rule: finish each issue within a week).
#
#   scripts/track-issue.sh <issue number or URL> [--start YYYY-MM-DD] [--target YYYY-MM-DD] [--status Todo|"In progress"|Done]
#   scripts/track-issue.sh --check          # list open issues that are not on the project or lack a date (exit 1 if any)
#   scripts/track-issue.sh --hook           # Claude Code PostToolUse hook (Bash): tracks the issues a `gh issue create` made
#
# Defaults: start today, target start + 7 days, status "In progress". A date or status already set is kept unless given.
# The owner's Claude Code hook (.claude/settings.local.json, PostToolUse on Bash) runs `--hook` after `gh issue create`.
set -euo pipefail

OWNER=nntokyo
PROJECT=6
PROJECT_ID=PVT_kwHOCDmOG84BuzM0
START_FIELD=PVTF_lAHOCDmOG84BuzM0zhs18KQ
TARGET_FIELD=PVTF_lAHOCDmOG84BuzM0zhs18KU
STATUS_FIELD=PVTSSF_lAHOCDmOG84BuzM0zhs18GY
REPO=nntokyo/cmds

status_option() {
  case "$1" in
    Todo) echo f75ad846 ;;
    "In progress") echo 47fc9ee4 ;;
    Done) echo 98236657 ;;
    *) echo "unknown status: $1" >&2; exit 2 ;;
  esac
}

items_json() { gh project item-list "$PROJECT" --owner "$OWNER" --format json --limit 1000; }

if [ "${1:-}" = "--hook" ]; then
  # stdin: the hook's JSON. Only a Bash call that ran `gh issue create`; the new issues' URLs are in its output.
  numbers=$(python3 -I -c '
import json, re, sys
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
command = (d.get("tool_input") or {}).get("command") or ""
if "gh issue create" not in command:
    sys.exit(0)
response = d.get("tool_response")
text = json.dumps(response) if not isinstance(response, str) else response
print(" ".join(sorted(set(re.findall(r"github\.com/nntokyo/cmds/issues/(\d+)", text)))))')
  [ -n "$numbers" ] || exit 0
  out=""
  for n in $numbers; do out+="$("$0" "$n" 2>&1)"$'\n'; done
  python3 -I -c 'import json, sys; print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": "Project 6 (scripts/track-issue.sh): " + sys.argv[1].strip() + ". Change the dates with scripts/track-issue.sh N --start D --target D when the plan differs."}}))' "$out"
  exit 0
fi

if [ "${1:-}" = "--check" ]; then
  items=$(items_json)
  open=$(gh issue list --repo "$REPO" --state open --limit 500 --json number -q '.[].number')
  python3 -I -c '
import json, sys
items = {i["content"].get("number"): i for i in json.loads(sys.argv[1])["items"] if i.get("content", {}).get("type") == "Issue"}
bad = []
for n in sys.argv[2].split():
    it = items.get(int(n))
    if not it: bad.append(f"#{n}: not on the project")
    elif not it.get("start date") or not it.get("target date"): bad.append(f"#{n}: no start or target date")
print("\n".join(bad) if bad else "every open issue is on the project with both dates")
sys.exit(1 if bad else 0)' "$items" "$open"
  exit $?
fi

[ $# -ge 1 ] || { sed -n 2,9p "$0"; exit 2; }
issue="${1##*/}"; shift
[[ "$issue" =~ ^[0-9]+$ ]] || { echo "not an issue: $issue" >&2; exit 2; }
start="" target="" status=""
while [ $# -gt 0 ]; do
  case "$1" in
    --start) start="$2"; shift 2 ;;
    --target) target="$2"; shift 2 ;;
    --status) status="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

url="https://github.com/$REPO/issues/$issue"
item=$(gh project item-add "$PROJECT" --owner "$OWNER" --url "$url" --format json -q .id)
current=$(items_json | python3 -I -c '
import json, sys
for i in json.load(sys.stdin)["items"]:
    if i.get("id") == sys.argv[1]: print(i.get("start date") or "-", i.get("target date") or "-", i.get("status") or "-", sep="\t")' "$item")
cur_start=$(printf '%s' "$current" | cut -f1); [ "$cur_start" = "-" ] && cur_start=""
cur_target=$(printf '%s' "$current" | cut -sf2); [ "$cur_target" = "-" ] && cur_target=""
cur_status=$(printf '%s' "$current" | cut -sf3); [ "$cur_status" = "-" ] && cur_status=""
status=${status:-${cur_status:-In progress}}
start=${start:-${cur_start:-$(date +%F)}}
target=${target:-${cur_target:-$(date -j -v+7d -f %F "$start" +%F)}}

gh project item-edit --project-id "$PROJECT_ID" --id "$item" --field-id "$START_FIELD" --date "$start" >/dev/null
gh project item-edit --project-id "$PROJECT_ID" --id "$item" --field-id "$TARGET_FIELD" --date "$target" >/dev/null
gh project item-edit --project-id "$PROJECT_ID" --id "$item" --field-id "$STATUS_FIELD" --single-select-option-id "$(status_option "$status")" >/dev/null
echo "#$issue on project $PROJECT: $status, start $start, target $target"
