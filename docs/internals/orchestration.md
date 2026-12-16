# Orchestration (#838)

One pane, the **manager**, keeps several other panes (the **team**) moving.
- The manager is usually an agent, of any kind.
- A team member may be any agent CLI or a plain terminal that runs builds, jobs and servers. Claude Code is one kind among several. To do that it has to:

- see how each team member stands;
- get the stopped ones going again;
- hand out instructions without typing over anyone;
- remember what it asked and follow up.

cmds already does most of the hard parts one by one. A manager still has to glue them together with its own scripts:
- `cmds ls --json` and `cmds read` for every pane, then regular expressions to tell working, waiting, error and idle apart;
- `cmds send` wrapped in checks for a busy agent or text in the input box;
- a log file of what it sent.

Each manager rebuilds this, and it breaks when an agent's screen changes. Orchestration moves the shared part into the app. The manager keeps the judgement: what to ask, whom to consult, what to decide.

Detailed design (types, rules per kind, API, files, tests): [orchestration-detail.md](orchestration-detail.md).

## What exists

| Need | Already there |
|---|---|
| Is the agent working, done, asking? | `AgentActivity` per pane (busy, idle, needsInput), subagents (`cmds agents --subagents`) |
| Usage | `cmds agents`: context, cost, account limits |
| Idle panes | `cmds idle --minutes N` |
| Instruction for a busy pane | `cmds queue add`: typed in when the agent is free, held with a reason (`PaneQueueHold`): busy, asks, a choice on screen, typed text, no input box |
| Stuck panes | `cmds stall`, `cmds stall notice`: tells one pane about others stuck on a question or an undelivered instruction |
| Account limit | `cmds accounts switch`, `cmds accounts auto` |
| Regular runs | schedules (`cmds schedule`) |

## Gaps

1. **No single board.** The state a manager needs is spread over `ls`, `agents`, `idle`, `queue list` and the screen. Some states are missing:
   - a turn that ended in an API, network or sign-in error looks "idle";
   - a background task still running after the turn is not shown;
   - nothing gives the agent's last message without reading the whole screen.
2. **Recovery needs screen parsing.** Typing "carry on" after an error, or dismissing Claude Code's rating survey, needs the manager to recognise those screens itself.
3. **No record of orders.** The queue forgets an instruction once it is typed. Who asked for it, when it went in, and whether a follow-up is due live in the manager's own files.
4. **Polling.** The manager learns of a change only on its next cycle.

## Any agent, or none (#841)

Nothing in orchestration assumes Claude Code. Every member is described the same way, from the evidence cmds has for its kind. Where a kind gives no evidence for a field, the field is left empty; it is never guessed.

| Kind | How cmds knows | working / asks / idle | error | usage |
|---|---|---|---|---|
| Claude Code | hooks, status line, title spinner, screen | hooks, title, screen | screen patterns (`AgentTurnError`, Claude rules) | context, cost, 5h/7d limits, account |
| Codex | session file, title spinner, screen | title spinner and screen (no hooks); asks from its approval screen | screen patterns (Codex rules: stream or API errors after the turn) | context, usage windows (primary, secondary) |
| Antigravity CLI (`agy`) | its status line, title, screen | title and screen | screen patterns (agy rules) | per-model quota windows (`gemini-5h`, …) |
| Another agent CLI (Gemini CLI, Aider, …) | the title's spinner glyph (`AgentTitle`) and the foreground process name | title spinner; asks when a numbered choice or a y/n prompt is on screen | none: left empty | none |
| Plain terminal | shell integration (OSC 133: a command runs, it finished with an exit code), foreground process, progress reports (OSC 9;4) | `working` = a command runs; `idle` = at the prompt | the last command's non-zero exit code (`failed`) | none |

The kind decides the rules, while the board's fields and states stay the same for all:
- **State names.** `working`, `asks`, `error`, `idle` and `stopped` apply to every kind. `background` applies only where a kind reports background work: Claude subagents, background shell jobs counted by the shell integration.
- **`kind` field.** It names the evidence (`claude`, `codex`, `antigravity`, `agent`, `terminal`), so a manager can tell "no error seen" from "errors cannot be seen for this kind".
- **`last`.** For an agent, the start of its last reply. For a terminal, the last command line and its result (`npm test → exit 1 after 42 s`).
- **Error rules** are per kind, in CmdsCore, with unit tests built from real screens. A new agent CLI gets rules by adding a detector, not by changing the board.
- **Sending** uses the queue for every kind. For an agent: typed in when it is idle, nothing is typed in its box and no choice is on screen (`PaneQueueHold`). For a terminal: typed in only at an empty, settled prompt (`PaneReadiness`), never while a command runs. A terminal order can be followed by a wait for its result (`cmds wait`) instead of a check time.
- **Recovery rules** (phase 3) are per kind and off unless that kind has one. A terminal has none: the app never re-runs a failed command by itself.

Panes cmds does not host are not members: an editor's own agent window, or a desktop app. Their agents can still take part by running in a cmds pane, or by calling the cmds CLI.

## Design

### Phase 1: team board (#839)

`cmds team [--group G] [--all] [--json]` and the MCP tool `team_status` (no arguments) return one entry per agent pane in every workspace. With `--all`, every terminal pane is included as well, plain shells too:

| Field | Source |
|---|---|
| pane, tag, workspace, group | the pane and its workspace |
| kind, agent, account | the evidence used (see above), the agent's name, its account where the agent has one |
| state | `working` (a turn runs), `background` (turn over, a subagent or background task runs), `asks` (a question, permission or choice on screen), `error` (the last turn ended in an error), `idle`, `stopped` (no agent runs) |
| since | when the pane entered that state (minutes in the CLI table) |
| context, cost, limits | the status line report (`cmds agents`) |
| queued | instructions waiting for the pane (`cmds queue list`) |
| last | the first line of the agent's last message, or a terminal's last command and its result, at most 100 characters |
| self | true for the pane that asked |

`error` is new. A detector in CmdsCore (`AgentTurnError`), with rules per kind, reads the rows below the agent's last message; a terminal's error is its last command's exit code. The Claude rules ship first; Codex and agy rules follow with real screens to test against. It reports:
- `api` (API Error, 5xx, overloaded);
- `network` (connection error, the "went to sleep mid-response" notice);
- `login` (an expired token, "run /login");
- `limit` (a usage limit; this reuses `ClaudeLimitDetector`).

A newer turn, or a reply after the error, clears it. The kind goes in the entry (`errorKind`).

Safety:
- The board is read-only and served on the local socket only. It is not in `RemoteAPIPolicy.allowedMethods`, so an SSH server's agent cannot read the Mac's team.
- `last` is one line of the agent's own reply, never the input box or the screen around it.

The board replaces the manager's snapshot script. Reading a pane in full stays `cmds read`.

### Phase 2: orders with a record

`cmds team send P "text" [--check 60m]` (MCP `team_send`) is `cmds queue add` plus a record in `<support dir>/orders.jsonl`:
- id, from pane, to pane (or tag);
- first line, queued at, typed in at;
- check time.

`cmds team orders` lists them. At the check time, if the target has not worked since the order went in, the sender is told once, through the stall-notice path. The queue's safety stays as it is: an instruction never goes in while the agent works, asks, or has typed text in its box.

### Phase 3: recovery rules (opt-in, off by default)

These live under Settings › Orchestration, with `cmds team recover on|off`:
- After an `error` of kind `api` or `network` that has lasted N minutes (default 3), type a set line ("Please carry on from where you stopped.") once per error.
- Dismiss Claude Code's rating survey.

`login` and `limit` are left to `cmds accounts auto`. Permission prompts and questions are never answered by the app: they stay the manager's or the user's.

### Phase 4: events and a skill

- Stall notice gains `error` and "idle with nothing queued", so the manager is told rather than polling.
- A built-in skill, `orchestrate`, describes a manager loop with these tools: read the board, recover, decide (the manager's own consultations), send with a check time, follow up.

## Out of scope

The app does not:
- make decisions, or consult other agents for the manager (its own subagents do that);
- type into panes that run no agent;
- approve permission prompts.

## First release

Phase 1, the team board (#839), ships first: it is read-only and replaces the most fragile script. It lists every agent kind and, with `--all`, every terminal. It includes `error` rules for Claude Code and terminal exit codes. Codex and agy error rules follow in the next release. Phases 2 to 4 follow, each in its own release.
