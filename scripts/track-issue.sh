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

# "Issue OPEN", "Issue CLOSED", "PullRequest MERGED" … for a number of this repository.
issue_state() {
  gh api graphql -f query='query($n: Int!) { repository(owner: "nntokyo", name: "cmds") { issueOrPullRequest(number: $n) { __typename ... on Issue { state } ... on PullRequest { state } } } }' \
    -F n="$1" -q '.data.repository.issueOrPullRequest | "\(.__typename) \(.state)"' 2>/dev/null || true
}

# "fresh" when the number is an open issue of this repository that the signed-in user opened in the last 15 minutes
# (what a gh issue create just made), else "no".
fresh_issue() {
  gh api graphql -f query='query($n: Int!) { viewer { login } repository(owner: "nntokyo", name: "cmds") { issueOrPullRequest(number: $n) { __typename ... on Issue { state createdAt author { login } } } } }' \
    -F n="$1" -q '.data as $d | $d.repository.issueOrPullRequest as $i | if $i.__typename == "Issue" and $i.state == "OPEN" and $i.author.login == $d.viewer.login and (now - ($i.createdAt | fromdateiso8601)) < 900 then "fresh" else "no" end' 2>/dev/null || echo no
}

# Every open issue with its dates on the project, one JSON object a line. Asked from the issues: one point of GitHub's hourly GraphQL
# limit per 100 of them. `gh project item-list` costs about 100 points per 100 items, closed ones too, and this runs with every message.
open_issues() {
  gh api graphql --paginate -f query='query($endCursor: String) { repository(owner: "nntokyo", name: "cmds") {
    issues(states: OPEN, first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor } nodes { number projectItems(first: 10) { nodes {
      project { number }
      start: fieldValueByName(name: "Start date") { ... on ProjectV2ItemFieldDateValue { date } }
      target: fieldValueByName(name: "Target date") { ... on ProjectV2ItemFieldDateValue { date } } } } } } } }' \
    -q '.data.repository.issues.nodes[]'
}

if [ "${1:-}" = "--hook" ]; then
  # stdin: the hook's JSON. Prints "<status> <numbers>" for the gh commands that change an issue's state.
  # scripts/track-issue-parse.py reads the command like a shell: quoted text and here-documents are never commands.
  plan=$(python3 -I "$(dirname "$0")/track-issue-parse.py" "$(cd "$(dirname "$0")/.." && pwd -P)")
  [ -n "$plan" ] || exit 0
  out=""
  while read -r kind rest; do
    case "$kind" in
      new)
        # Only an issue the user just made (the URL could be any text the command printed).
        [ "$(fresh_issue "$rest")" = "fresh" ] || continue
        out+="$("$0" "$rest" 2>&1)"$'\n' ;;
      Done)
        # Only an issue of this repository that GitHub says is closed (never a pull request).
        [ "$(issue_state "$rest")" = "Issue CLOSED" ] || continue
        out+="$("$0" "$rest" --status Done 2>&1)"$'\n' ;;
      In)
        n="${rest#progress }"
        [ "$(issue_state "$n")" = "Issue OPEN" ] || continue
        out+="$("$0" "$n" --status "In progress" 2>&1)"$'\n' ;;
      pr)
        # The issues the merged PR closes (Closes #N): Done.
        state=$(gh pr view "$rest" --repo "$REPO" --json state -q .state 2>/dev/null || true)
        [ "$state" = "MERGED" ] || continue
        # Only GitHub's own link (a body's words could name any issue).
        closes=$(gh pr view "$rest" --repo "$REPO" --json closingIssuesReferences -q '.closingIssuesReferences[].number' 2>/dev/null || true)
        for n in $closes; do
          [ "$(issue_state "$n")" = "Issue CLOSED" ] || continue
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
         "and update the wiki Roadmap/Releases. Do not ask the owner about issue bookkeeping. The repository is public: "
         "write issues as summaries in English without personal data, local paths, account details, credentials or "
         "other projects; keep anything private out of them.")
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
  issues=$(open_issues) || exit 2
  python3 -I -c '
import json, sys
bad = []
for issue in map(json.loads, sys.argv[2].splitlines()):
    item = next((i for i in issue["projectItems"]["nodes"] if i["project"]["number"] == int(sys.argv[1])), None)
    if not item: bad.append("#%d: not on the project" % issue["number"])
    elif not item["start"] or not item["target"]: bad.append("#%d: no start or target date" % issue["number"])
print("\n".join(bad) if bad else "every open issue is on the project with both dates")
sys.exit(1 if bad else 0)' "$PROJECT" "$issues"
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
current=$(gh api graphql -f id="$item" -f query='query($id: ID!) { node(id: $id) { ... on ProjectV2Item {
    start: fieldValueByName(name: "Start date") { ... on ProjectV2ItemFieldDateValue { date } }
    target: fieldValueByName(name: "Target date") { ... on ProjectV2ItemFieldDateValue { date } }
    status: fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name } } } } }' \
  -q '.data.node | [.start.date // "-", .target.date // "-", .status.name // "-"] | @tsv')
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
