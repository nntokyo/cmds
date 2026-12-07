#!/bin/bash
# Puts an issue on the cmds GitHub Project (nntokyo, project 6) with its Start date and Target date, and a Status.
# Every issue gets both dates (the owner's rule: finish each issue within a week).
#
#   scripts/track-issue.sh <issue number or URL> [--start YYYY-MM-DD] [--target YYYY-MM-DD] [--status Todo|"In progress"|Done]
#   scripts/track-issue.sh --check          # list open issues that are not on the project or lack a date (exit 1 if any)
#   scripts/track-issue.sh --hook           # Claude Code PostToolUse hook (Bash): see below
#   scripts/track-issue.sh --prompt-hook    # Claude Code UserPromptSubmit hook: the issue rules, and what --check finds
#   scripts/track-issue.sh --stop-hook      # Claude Code Stop hook: keeps the turn going while --check finds a gap
#
# Defaults: start today, target start + 7 days, status "In progress". A date or status already set is kept unless given.
# The owner's Claude Code hooks (.claude/settings.local.json) run these, so issue management needs no reminder:
#   --hook after a Bash call: `gh issue create` puts the new issues on the project with dates, `gh issue close` and
#   `gh pr merge` (the issues the PR closes) set Done, `gh issue reopen` sets In progress.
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
  # stdin: the hook's JSON. Prints "<status> <numbers>" for the gh commands that change an issue's state.
  plan=$(python3 -I -c '
import json, re, sys
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
command = (d.get("tool_input") or {}).get("command") or ""
response = d.get("tool_response")
text = json.dumps(response) if not isinstance(response, str) else response
lines = []
if "gh issue create" in command:
    made = sorted(set(re.findall(r"github\.com/nntokyo/cmds/issues/(\d+)", text)))
    if made: lines.append("new " + " ".join(made))
for verb, status in (("close", "Done"), ("reopen", "In progress")):
    for m in re.finditer(r"gh issue " + verb + r"\s+(?:-\S+\s+(?:\x27[^\x27]*\x27|\"[^\"]*\"|\S+)\s+)*#?(\d+)", command):
        lines.append(status + " " + m.group(1))
for m in re.finditer(r"gh pr merge\s+(?:[^;&|]*?\s)?#?(\d+)\b", command):
    lines.append("pr " + m.group(1))
print("\n".join(lines))')
  [ -n "$plan" ] || exit 0
  out=""
  while read -r kind rest; do
    case "$kind" in
      new) for n in $rest; do out+="$("$0" "$n" 2>&1)"$'\n'; done ;;
      Done) out+="$("$0" "$rest" --status Done 2>&1)"$'\n' ;;
      In) out+="$("$0" "${rest#progress }" --status "In progress" 2>&1)"$'\n' ;;
      pr)
        # The issues the merged PR closes (Closes #N): Done.
        state=$(gh pr view "$rest" --repo "$REPO" --json state -q .state 2>/dev/null || true)
        [ "$state" = "MERGED" ] || continue
        closes=$(gh pr view "$rest" --repo "$REPO" --json closingIssuesReferences,body 2>/dev/null | python3 -I -c '
import json, re, sys
d = json.load(sys.stdin)
numbers = {i["number"] for i in d.get("closingIssuesReferences") or []}
numbers |= {int(n) for n in re.findall(r"(?i)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+#(\d+)", d.get("body") or "")}
print(" ".join(map(str, sorted(numbers))))' || true)
        for n in $closes; do
          out+="$("$0" "$n" --status Done 2>&1)"$'\n'
        done ;;
    esac
  done <<< "$plan"
  [ -n "$out" ] || exit 0
  python3 -I -c 'import json, sys; print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": "Project 6 (scripts/track-issue.sh): " + sys.argv[1].strip() + ". Change the dates with scripts/track-issue.sh N --start D --target D when the plan differs."}}))' "$out"
  exit 0
fi

if [ "${1:-}" = "--prompt-hook" ]; then
  # Every message from the owner: the rules (issue management is Claude's job, without being asked), plus any gap.
  gaps=$("$0" --check 2>/dev/null | grep '^#' || true)
  python3 -I -c '
import json, sys
rules = ("Issue management is yours, without being asked (owner, 2026-12-08): if this message asks for new work, "
         "a change of scope or reports a bug, create an issue in nntokyo/cmds (English) or comment on the open one it "
         "belongs to, before or while working; the hook puts new issues on Project 6 with Start/Target dates. Move "
         "the Target date when the plan changes, comment progress, close with Done when it ships (PRs: Closes #N), "
         "and update the wiki Roadmap/Releases. Do not ask the owner about issue bookkeeping.")
gaps = sys.argv[1].strip()
if gaps:
    rules += " Fix these now with scripts/track-issue.sh: " + gaps.replace("\n", "; ")
print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": rules}}))' "$gaps"
  exit 0
fi

if [ "${1:-}" = "--stop-hook" ]; then
  # Once per stop: a turn does not end while an open issue is off the project or lacks a date.
  active=$(python3 -I -c 'import json, sys
try: print(bool(json.load(sys.stdin).get("stop_hook_active")))
except ValueError: print(False)')
  [ "$active" = "True" ] && exit 0
  gaps=$("$0" --check 2>/dev/null | grep '^#' || true)
  [ -n "$gaps" ] || exit 0
  python3 -I -c 'import json, sys; print(json.dumps({"decision": "block", "reason": "Open issues are not fully on Project 6 (scripts/track-issue.sh --check): " + sys.argv[1].strip().replace("\n", "; ") + ". Fix them with scripts/track-issue.sh N, then finish."}))' "$gaps"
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
