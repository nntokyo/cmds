# Orchestration (#838)

One agent pane, the **manager**, keeps several agent panes (the **team**) moving. To do that it has to:

- see how each team member stands;
- get the stopped ones going again;
- hand out instructions without typing over anyone;
- remember what it asked and follow up.

cmds already does most of the hard parts one by one. A manager still has to glue them together with its own scripts:
- `cmds ls --json` and `cmds read` for every pane, then regular expressions to tell working, waiting, error and idle apart;
- `cmds send` wrapped in checks for a busy agent or text in the input box;
- a log file of what it sent.

Each manager rebuilds this, and it breaks when an agent's screen changes. Orchestration moves the shared part into the app. The manager keeps the judgement: what to ask, whom to consult, what to decide.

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

## Design

### Phase 1: team board (#839)

`cmds team [--group G] [--json]` and the MCP tool `team_status` (no arguments) return one entry per agent pane in every workspace:

| Field | Source |
|---|---|
| pane, tag, workspace, group | the pane and its workspace |
| agent, account | the pane's agent usage and Claude account |
| state | `working` (a turn runs), `background` (turn over, a subagent or background task runs), `asks` (a question, permission or choice on screen), `error` (the last turn ended in an error), `idle`, `stopped` (no agent runs) |
| since | when the pane entered that state (minutes in the CLI table) |
| context, cost, limits | the status line report (`cmds agents`) |
| queued | instructions waiting for the pane (`cmds queue list`) |
| last | the first line of the agent's last message, at most 100 characters |
| self | true for the pane that asked |

`error` is new. A detector in CmdsCore (`AgentTurnError`) reads the rows below the agent's last message. It reports:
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

Phase 1, the team board (#839), ships first: it is read-only and replaces the most fragile script. Phases 2 to 4 follow, each in its own release.
