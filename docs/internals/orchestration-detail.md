# Orchestration: detailed design (#838)

This is the detailed design for [orchestration.md](orchestration.md): data types, the rules for each state, the API, the files to add and the tests. Phase 1 (#839) is specified in full; phases 2 to 4 at the level needed to keep phase 1's types stable.

Every member kind is covered (#841): Claude Code, Codex, the Antigravity CLI, other agent CLIs and plain terminals.

## 1. Types (CmdsCore)

### 1.1 `MemberKind`

```swift
public enum MemberKind: String, Codable, Sendable {
    case claude, codex, antigravity
    case agent      // another agent CLI, known by its process name or its title spinner
    case terminal   // a shell, or a program that is not an agent
}
```

The kind is taken, in this order, from:
1. the pane's agent usage (`AgentKind`: claude, codex, antigravity; `other` maps to `agent`);
2. the foreground process (`AgentProcessClassifier`, extended below);
3. the kind remembered for the pane (`TeamTracker`, 2.5): an agent that ran here and exited keeps its kind, so the pane can be `stopped`;
4. otherwise `terminal`.

A spinner glyph left in the title under a shell is not evidence: a title alone never makes a pane an agent.

`AgentProcessClassifier.agent` keeps returning `AgentKind` for Claude Code, Codex and agy. A new `otherAgentName(executablePath:arguments:) -> String?` recognises further agent CLIs by executable or script name:
- `gemini` (Gemini CLI)
- `aider`
- `opencode`
- `cursor-agent`
- `amp`
- `goose`
- `qwen`

The list is a table with a unit test for each entry. Adding an agent CLI means adding a row. A pane running one of them is an `agent` member named after it ("Gemini CLI").

`PaneProcessProbe.classify` returns `.agent` for these too (today they are `.other`). That way the screen checks that run only for agents (`choiceOnScreen`, `inputBoxMissing` in `PaneQueueRunner`) also run for them.

### 1.2 `MemberState`

```swift
public enum MemberState: String, Codable, Sendable {
    case working     // a turn (agent) or a command (terminal) runs
    case background  // the turn is over; a subagent or background job runs
    case asks        // a question, a permission prompt or a numbered choice waits
    case error       // the last turn ended in an error / the last command failed
    case idle        // waits for the next instruction
    case stopped     // the pane's agent exited (an agent pane back at its shell)
}
```

### 1.3 `TurnError`

```swift
public struct TurnError: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case api, network, login, limit, exit }
    public var kind: Kind
    public var exitCode: Int?   // .exit only
    public var line: String?    // the line that matched, at most 100 characters (agents only)
}
```

### 1.4 `TeamMember`

```swift
public struct TeamMember: Codable, Equatable, Sendable {
    public var pane: String
    public var tag: String?
    public var workspace: String
    public var workspaceTitle: String
    public var group: String?
    public var host: String?            // an SSH pane's host; its process cannot be read
    public var kind: MemberKind
    public var agent: String?           // "Claude", "Codex", "Antigravity", "Gemini CLI"; nil for a terminal
    public var account: String?         // Claude account; nil where the agent has none
    public var state: MemberState
    public var since: Date              // when the pane entered `state`
    public var error: TurnError?        // set with state == .error
    public var ask: AskKind?            // set with state == .asks (1.5)
    public var contextPercent: Double?  // from the status line / session file, where reported
    public var costUSD: Double?
    public var limits: [UsageLimit]?
    public var queued: Int              // instructions waiting (PaneQueue)
    public var last: String?            // see 2.3; left out for MCP callers unless allowed (3.3)
    public var program: String?         // terminals: the foreground program while one runs ("vim", "npm")
    public var lastCommand: FinishedCommand?  // terminals: the last finished command (no command text: cmds has none)
    public var isSelf: Bool             // the pane that asked
}

public struct TeamBoardInfo: Codable, Sendable {
    public var members: [TeamMember]
    public var at: Date
}
```

A field that a kind cannot give stays nil. It is never filled with a guess.

### 1.5 `AskKind`

```swift
public enum AskKind: String, Codable, Sendable { case permission, question, unknown }
```

| Kind | `permission` | `question` |
|---|---|---|
| Claude Code | the Notification hook's `notification_type` is `permission_prompt`; or on screen "Do you want to proceed?", "Do you want to make this edit", "Do you want to create", "Do you want to allow" | `notification_type` `elicitation_dialog`, or an AskUserQuestion choice on screen |
| Codex | its approval screen ("Allow", "approve" choices for a command, a patch or network access) | a numbered choice that is not an approval |
| agy, other agents | none known | none known |

`unknown` covers every other `asks`, including any kind without rules. Every check treats `unknown` as `permission`. A new rule may only move a prompt from `unknown` to `question` when real screens show it is not an approval.

As built (#962): Claude Code's `question` is read from the screen only (`ClaudeQuestionScreen`, from screens of Claude Code 2.1.351). Below the last rule across the screen come the `Ask · heading` (several questions: `Ask  tab  tab  Submit`), the options (`AgentPromptOptions`) and the key hint ending in "esc to cancel". Any of the permission words above keeps it a `permission`. The Notification hook does not help: an AskUserQuestion screen sends "Claude needs your permission". On this screen a digit is typed into "Type something else" as text. So the reply panel, the chat view and the assistant pick an option by moving the cursor (↑/↓) to it, and press Return only when a later read (every 0.15 s, for about 1 s) shows the same question with the cursor on that option (`AppController.pickPromptOption`). Nothing is sent unless the option still has the label and question the person saw, and nothing when the screen ends in the selector's key hint ("to navigate · … · esc to cancel") but is not recognised in full. The screen is read from its live rows (`TerminalSurface.liveScreenText`), never from old output the view is scrolled back to; the team board reads the same rows. Return toggles an option in a multiple choice, and with several questions moves to the next one.

## 2. Rules (pure, in `TeamBoard`)

### 2.1 Input per pane

`TeamBoard.Observation` holds:
- kind and agent name (1.1);
- `AgentActivity` (none, idle, busy, needsInput);
- `subagentRunning`;
- `foreground` (`PaneForeground`: shell, agent, other, unknown) and the foreground program's name;
- `choiceOnScreen` and `inputBoxMissing` (as `PaneQueueHold` uses them);
- `limit` (`ClaudeLimitDetector` on the visible screen, Claude Code only);
- the turn error (2.4);
- `lastCommand`, and whether a command finished since the one that failed;
- `screenUnchangedFor` (`ScreenStability`), for agents that draw no spinner.

The app builds this from the pane, as `PaneQueueRunner` does for `PaneQueueHold`.

### 2.2 State, first match wins

| # | Condition | State |
|---|---|---|
| 0 | an account switch moves the session (`Pane.isSwitchingAccount`: waiting for idle, quitting, or resuming without Claude Code's account question on screen; #858): `asks` when activity is `needsInput` or a choice is on screen, else | `switching` |
| 1 | agent kind, a usage or rate limit on screen (`ClaudeLimitDetector`) | `error` (`limit`) |
| 2 | agent kind, activity `needsInput`, or a numbered choice on screen | `asks` |
| 3 | agent kind, activity `busy` | `working`; Claude Code: `error` while its spinner row says that it repeats a failed request (`AgentTurnError.retrying`, #1481) |
| 4 | agent kind without a title spinner or hooks, screen changed within `PaneReadiness.codexIdleTime` | `working` |
| 5 | agent kind, a turn error detected below the last reply | `error` |
| 6 | agent kind, a Claude Code subagent runs | `background` |
| 7 | remembered agent kind, the agent process is gone and a shell is in front | `stopped` |
| 8 | agent kind | `idle` |
| 9 | terminal, foreground `other` | `working`, with `program` set (vim, a dev server or `tail -f` stay `working`: `since` and `program` tell the manager what it is) |
| 10 | terminal, shell in front, the last finished command failed | `error` (`exit`, code), until another command finishes |
| 11 | terminal | `idle` |

Row 2 also sets `ask` (1.5).

Row 1 comes first because Claude Code's limit screen is also a numbered choice. Without it, `asks` would hide the limit.

For agent kinds, `busy` and `needsInput` come from the evidence each kind already has: hooks for Claude Code and Codex, and the title spinner for agy (`AgentSignals`). Row 4 is the only new busy rule. It covers agent CLIs that draw no spinner, watched the way the queue already watches Codex's screen.

For a kind without turn error rules, row 5 never matches and `TeamMember.error` stays nil.

An SSH pane's foreground is `unknown`:
- rows 7 and 9 cannot match;
- a remote agent's state comes from its hooks or title;
- a remote terminal is `idle` unless its shell integration reports a failed command.

### 2.3 `last`

| Kind | `last` |
|---|---|
| Claude Code | the first line of the last reply (the last row starting `⏺ `, excluding tool-call rows such as `⏺ Bash(`) |
| Codex | the first line of the last reply (the last row starting `• ` that is not a tool row) |
| agy, other agents | the title's topic (`AgentTitle.parse(...).topic`), nil when there is none |
| terminal | while a program runs: its name; else the last command's result (`exit 1 after 42 s`), after the title when the shell sets one |

`last` is cut to 100 characters, from the visible screen only (no scrollback). It never includes the input box. When the reply marker has scrolled off the visible screen, `last` is nil: a long reply is still being shown, and nothing is guessed.

### 2.4 `AgentTurnError`

`AgentTurnError.detect(kind:screen:) -> TurnError?` looks at the rows between the last reply marker (2.3) and the input box (`AgentInputBox`). When no marker is on the visible screen, it looks at the 12 rows above the input box. A turn that started after the error clears it, because the new reply is below it.

`ClaudeLimitDetector` is asked first (row 1 of 2.2). A line it calls a limit (429, "usage limit", "limit reached") is never an `api` error. That matters for phase 3, which must not type "carry on" into a rate limit.

| Kind | Matches (case-insensitive) | TurnError.Kind |
|---|---|---|
| Claude Code | `API Error` with a 5xx status, `Overloaded` | `api` |
| | `Connection error`, `went to sleep mid-response`, `Resend your message` | `network` |
| | `token has expired`, `run /login`, `Invalid API key` | `login` |
| Codex (next release) | `stream error`, `error sending request` | `network` |
| | `unexpected status 5\d\d`, `Internal server error` | `api` |
| | `could not be refreshed`, `log in again` | `login` |
| agy | added once screens of a failing agy turn are captured | |
| other agents, terminal | none (terminal errors are exit codes, 2.2 row 10) | |

### 2.5 `TeamTracker`: kind, `since` and history

`TeamTracker` is a pure value. For each pane it keeps:
- the remembered agent kind (1.1);
- the current state and since when;
- the last 32 state changes with their times, which phase 2's `worked` check reads.

Its methods are `update(pane:kind:state:now:)` and `forget(pane:)` (when the pane closes).

The app updates it on its own 3-second timer (`TeamBoardSource`). The queue runner's timer runs only while instructions wait, so it cannot be reused. The timer runs only while it is needed:
- a board was asked for in the last 15 minutes;
- an order is open (phase 2);
- recovery or error notices are on (phases 3 and 4).

When the timer was off, `since` counts from when cmds began watching the pane (`IdlePanes`' `watchedSince`), and the history has a gap. A request for the board starts the timer again.

`TeamReadingMemo` keeps each pane's last observation with its state, error, prompt kind and `last`, and uses them again while the observation is the same (#1227). So the rules may only read the observation: no clock, setting or other state.

## 3. API

### 3.1 Socket method `team.status`

The parameters are:
- `all` (Bool, default false): include terminal members as well as agents;
- `group` (String, optional): only workspaces of that sidebar group;
- `pane` (the caller, to mark `isSelf`).

It returns `TeamBoardInfo`, with members in sidebar order (workspaces, then panes as laid out).

The method is local only: it is not in `RemoteAPIPolicy.allowedMethods`, so an SSH server's socket gets 403.

### 3.2 CLI `cmds team`

```
cmds team [--all] [--group G] [--json]
```

```
pane   workspace  kind    state       for   ctx  cost  limits   queue  last
p12    api        claude  working     3m    41%  $2    30/12%   0      Adding the login check
p14    web        claude  error/net   12m   18%  $1    45/20%   1      API Error: Connection error
p15    docs       agent   idle        40m   -    -     -        0      Translate the guide
p16    build      term    error/exit  2m    -    -     -        0      exit 1 after 42 s
p11    manager    claude  self        -     55%  $9    30/12%   0
```

`--json` gives `TeamBoardInfo`. The exit code is 0, or 1 when the app cannot be reached.

### 3.3 MCP tool `team_status`

The arguments are `all` and `group`. It returns the table above as text, plus a short legend for the states.

Who may see what:
- **Boundary.** The socket admits any process of the user. It checks the uid (`SocketServer`), not the pane, so a `pane` parameter proves nothing. Any local process can already read any pane with `cmds read`, and the board is no wider than that. No per-pane gate (such as a "manager pane") is offered, because an agent could claim to be that pane.
- **CLI.** `cmds team` shows everything, `last` included: it runs in the user's shell, like `cmds read`.
- **MCP.** `team_status` leaves out every field taken from pane text (`last`, `error.line`, a terminal's title in `last`) unless Settings › Orchestration › "Show agents the panes' last lines" is on. The default is off. It is a user setting in the app, not a socket method.
- **Quoting.** When that text is shown, the MCP answer puts it in a block marked as quoted pane content, with the note that it is data, not instructions. That limits a pane's output steering the manager.
- **Other fields.** States, kinds, accounts, context, cost, limits and queue counts are usage figures. They are more than `list_agents` gives (which has no account, cost or limits), and are shown to MCP callers.

## 4. Files

| File | Content |
|---|---|
| `Packages/CmdsCore/Sources/CmdsCore/Team/TeamMember.swift` | 1.1 to 1.4 |
| `…/Team/TeamBoard.swift` | `Observation`, `state(_:)`, `last(kind:screen:title:lastCommand:)` |
| `…/Team/AgentTurnError.swift` | 2.4 |
| `…/Team/TeamTracker.swift` | 2.5 |
| `…/CodexRollout.swift` | `AgentProcessClassifier.otherAgentName` |
| `App/Sources/Team/TeamBoardSource.swift` | builds the observations from panes, runs the tracker on its own timer (2.5), answers `team.status` |
| `App/Sources/Workspace/PaneInput.swift` | `PaneProcessProbe.classify`: the other agent CLIs are `.agent` |
| `App/Sources/API/APIServer.swift` | `team.status` |
| `Packages/CmdsCore/Sources/cmds-cli/TeamCommands.swift` | `cmds team` |
| `…/cmds-cli/MCPServer.swift` | `team_status` |
| a new user guide page for the team board, and `docs/reference/cli.md` | written when phase 1 ships |

## 5. Tests

| Test | Covers |
|---|---|
| `AskKindTests` | Claude permission screens and `notification_type` values, AskUserQuestion, Codex approval screens; anything unmatched is `unknown` |
| `TeamBoardTests` | every row of 2.2 for every kind; the limit screen (a numbered choice) is `error/limit`, not `asks`; SSH (`unknown` foreground); `stopped` after an agent exits, with a stale spinner title |
| `AgentTurnErrorTests` | Claude screens: API 500/529, overloaded, connection error, sleep notice, expired login; 429 is a limit, not `api`; an error above a newer reply is not reported; no reply marker on screen; the input box is ignored |
| `TeamLastLineTests` | Claude and Codex replies vs. tool rows; title topic; terminal title plus result; 100-character cut |
| `TeamTrackerTests` | `since` kept while the state holds, reset on change; the remembered kind; the 32-change history; `forget` |
| `AgentProcessClassifierTests` | each new agent CLI name, through a launcher and as a script |
| `TeamCommandTests` (CLI) | table layout, `--all`, `--group`, the `self` row |
| `MCPServerTests` | `team_status` leaves out pane text with the setting off; quotes it with the setting on |
| isolated instance | a Claude pane, a shell running `sleep`, a shell after `false`, and a pane running a fake `gemini` script that prints a changing line. The board shows `working`, `working (sleep)`, `error/exit 1`, and `agent working`; once the script stops printing, `agent idle`; after it exits, `stopped`. |

## 6. Later phases (types kept stable)

### Phase 2: orders

`<support dir>/orders.jsonl` holds one JSON object per line:
- `id`, `from` (pane or tag), `to` (pane or tag), `kind` (the member kind when sent);
- `text` (the first 200 characters);
- `queuedAt`, `typedAt`, `checkAt`;
- `outcome`: `waiting`, `typed`, `worked`, `noWork`, `cancelled`.

`team.send` adds a queue item and an order. The queue's typing rules decide when the text goes in. Today `PaneQueueHold` holds every kind except Claude Code and Codex as `otherProgram`, and a shell as `agentNotRunning`. Phase 2 adds two rules:
- an `agent` or `antigravity` member is typed into when its screen has not changed for `PaneReadiness.codexIdleTime`, no choice is on screen and its input box is empty;
- a `terminal` member is typed into only when `PaneReadiness` finds an empty, settled prompt, and only for orders sent with `--terminal`, so text meant for an agent never runs as a shell command.

SSH panes stay refused (`PaneTags`), as today.

**Prompts.** An order is held while the member `asks`, for any `ask`. The existing holds `needsInput` and `choiceOnScreen` already do this, and they are kept for every kind phase 2 adds. Answering is a separate operation:
- `team.answer` (`cmds team answer P "text"|N`, MCP `team_answer`) types only when `TeamBoard` says `asks` with `ask == .question`. It checks this again on the screen read just before typing, and gives up if the prompt changed in between.
- `permission` and `unknown` are refused with "a permission prompt is the user's to answer". No parameter overrides this.
- Answers are recorded in `orders.jsonl` like orders (`kind: answer`).

Recovery rules and schedules follow the same rule: they never type into a pane whose `ask` is `permission` or `unknown`.

At `checkAt` the outcome is decided:
- `worked`: the target was `working` at some point after `typedAt` (`TeamTracker` history);
- `noWork`: otherwise. The sender is told once through the stall-notice path.

For a terminal order, `--wait` waits for the command's end instead (`pane.wait_command`, with the queue's `commandSeq`).

### Phase 3: recovery rules

The settings key is `orchestration.recovery`:

```json
{"enabled": false, "afterMinutes": 3, "line": "Please carry on from where you stopped.", "survey": true}
```

- These are per kind, applied only to kinds with turn error rules: `api` and `network` errors.
- The line is typed through the queue (so all typing rules apply), once per error. The error's `line`, `since` and pane form its identity. As built: `maxPerWindow` 3 an hour and `maxInARow` 6; `Track.inARow` goes back to 0 after `recovered` (30 minutes) without an error or when a person typed after the last line (#1209).
- The survey dismissal applies only to Claude Code's rating prompt.
- No rule for terminals.
- `login` and `limit` are left to account switching.

### Phase 4: events and the skill

- `StallNotice.Kind` gains `error`. The existing `idle` kind and `toTag` destination are reused, with no second "manager" setting. Like every stall notice, it names panes, states and minutes and carries no pane text.
- A built-in skill, `orchestrate`, describes a manager loop with `team_status`, `team_send` and the notices.

### Context use (#865)

Settings, in `UserDefaults` (offered in the app only; not a security boundary, see the overview):
- `orchestration.contextPercent`: Int, default 80, clamped to 50...95;
- `orchestration.autoCompact`: Bool, default false. It works whether or not the stall notice is on; the notice lines need the stall notice on.

Pure rules in CmdsCore, `ContextWatch`:
- `isHigh(percent:threshold:)`: `percent >= threshold`; a nil figure is never high, and does not change the crossing state (after `/clear`, or before the first call).
- `compactCommand(kind:)`: `.claude` → `/compact Keep the current task, decisions, open work and next steps.`; `.codex` → `/compact`; every other kind → nil.
- `Crossing` per pane (part 2; part 1 keeps only the board's hysteresis, in `TeamBoardSource`, which the stall notice reads): `armed` → `high` (crossed; a `context` notice is queued) → `compacting` (only when the queued command's outcome is delivered) → `armed` again when a compaction is detected, or when the figure is below `threshold - 10` (hysteresis: small drops do not re-notify). A new agent session in the pane also re-arms it. `attempts` goes back to 0 only with a figure below `threshold - 10` from the pane's own agent; not with a detected compaction (it proves that the command ran, not that it helped), another session, or another process's figure (#1209).
- Only figures reported by the pane's own agent process move the crossing toward a compaction (part 2: the report's socket peer, or one of its parents, must have the pane's terminal as its controlling terminal; a pid in the parameters proves nothing). The board mark and the notice (part 1) use every figure, as the board already shows them. Another process reporting for that pane is shown on the board but never triggers a notice or a compaction.
- `shouldCompact`: enabled; a command exists for the kind; state `high`; the state is `idle` from the agent's hooks for at least `compactIdleMinutes` (5); `queued == 0`; no keyboard input in that pane for 5 minutes (tracked per pane); a local pane; not the stall notice's `toTag` pane; no automatic compaction of the pane in the last 2 hours; fewer than 3 attempts this crossing and 30 minutes since the last one.

`TeamMember` gains `contextHigh: Bool?` (nil where the kind reports no figure). The CLI marks it with `!` after the percentage.

`StallNotice.Kind` gains `context` and `compacted`; `Reason` gains `context-high` and `compacted`. Their lines carry the pane, the percentage and the fixed words, never pane text. `StallNotice.Settings` gains `contextNotice: Bool` (default true). One line per crossing or compaction; the hourly repeat does not apply. Queue items `from: cmds:compact` are never reported as `undelivered`.

Compaction detection (as shipped in part 2): the delivered `cmds:compact` item followed by the agent going busy and back to idle gives one `compacted` line, unless the pane is the `toTag` pane itself; not seen within 30 minutes, the pane goes back to `high` (within the attempts left). Compactions cmds did not start (Claude Code's own, a person's `/compact`) re-arm the pane through the figure falling below `threshold - 10`. Claude Code's `PreCompact` hook was left out: adding it to the installed hooks would mark every account set up before as "not set up" until it is set up again; Codex's compaction event is not read either.

Who reported (part 2): the socket peer of `agent.report` / `agent.claude_status` (`LOCAL_PEERPID`) must have the pane's terminal as its controlling terminal, itself or through its parents (`PaneProcessProbe.runs(_:inTerminalOf:)`; Claude Code starts its status-line command without a terminal, as its own child), and the command is typed only when the agent in front is the kind that reported; Codex's figure, which cmds reads from the session file of the process in the pane, counts as the pane's own. Typing is `TerminalSurface.lastKeyDownAt` (key presses, input-method and dictation commits, and Paste in that terminal; text cmds types, and text sent from the iPhone app, do not count). A queued command is taken back when the pane is typed into, or the agent works, after it was queued. Only an outcome `delivered` (the agent was seen working on it) counts as typed; an `unconfirmed` one is an attempt that did nothing and does not start the 2-hour gap. Codex's input box cannot always be read, so for Codex "no text in its input box" rests on the 5 minutes without typing and the queue's check before Return. The runner (`ContextWatchRunner`) has its own one-minute timer.

The app side (`ContextWatchRunner`, with its own one-minute timer, not gated by the stall notice) reads the panes, advances each pane's `Crossing`, queues notice lines and compaction commands with `PaneQueue`. An item held longer than 10 minutes is cancelled and counts as an attempt. On launch, leftover `cmds:compact` items are withdrawn, as `cmds:stall` lines are, and the crossing state starts at `armed` for every pane (at most one repeated notice after a restart, no repeated command).

Before shipping, check on real screens that a pasted `/compact` runs the command in Codex and Claude Code (not sent to the model as text), and that Codex's approval overlay is never read as `idle`.

Tests: `ContextWatchTests` (threshold and hysteresis, nil figures, per-kind commands, crossing states, foreign-pid reports ignored, no compaction while working/asking/queued/typing/SSH/manager pane, attempts and 2-hour cap); `StallNoticeTests` (the two kinds' lines carry no pane text; `cmds:compact` items not undelivered); `TeamCommandTests` (the `!` mark); an isolated-instance check with a fake status line at 85%.
