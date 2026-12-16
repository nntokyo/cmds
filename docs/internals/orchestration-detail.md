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

The kind is taken from the pane's agent usage (`AgentKind`) when the agent reports one. Otherwise it comes from the foreground process (`AgentProcessClassifier`, extended below). Failing both, it comes from the title: an agent spinner glyph (`AgentTitle.parse`) means `agent`, and anything else means `terminal`.

`AgentProcessClassifier.agent` keeps returning `AgentKind` for Claude Code, Codex and agy. A new `otherAgentName(executablePath:arguments:) -> String?` recognises further agent CLIs by executable or script name:
- `gemini` (Gemini CLI)
- `aider`
- `opencode`
- `cursor-agent`
- `amp`
- `goose`
- `qwen`

The list is a table with a unit test for each entry. Adding an agent CLI means adding a row. A pane running one of them is an `agent` member named after it ("Gemini CLI").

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
    public var contextPercent: Double?  // from the status line / session file, where reported
    public var costUSD: Double?
    public var limits: [UsageLimit]?
    public var queued: Int              // instructions waiting (PaneQueue)
    public var last: String?            // see 2.3
    public var lastCommand: FinishedCommand?  // terminals: the last finished command
    public var isSelf: Bool             // the pane that asked
}

public struct TeamBoardInfo: Codable, Sendable {
    public var members: [TeamMember]
    public var at: Date
}
```

A field that a kind cannot give stays nil. It is never filled with a guess.

## 2. Rules (pure, in `TeamBoard`)

### 2.1 Input per pane

`TeamBoard.Observation` holds:
- kind and agent name;
- `AgentActivity` (none, idle, busy, needsInput);
- `subagentRunning`;
- `foreground` (`PaneForeground`: shell, agent, other, unknown);
- `choiceOnScreen` and `inputBoxMissing` (as `PaneQueueHold` uses them);
- the turn error (2.2);
- `lastCommand`;
- `agentExited` (the agent process was seen leaving).

The app builds this from the pane, as `PaneQueueRunner` does for `PaneQueueHold`.

### 2.2 State, first match wins

| # | Condition | State |
|---|---|---|
| 1 | agent kind, activity `needsInput`, or a numbered choice on screen | `asks` |
| 2 | agent kind, activity `busy` | `working` |
| 3 | agent kind, a turn error detected below the last reply | `error` |
| 4 | agent kind, a subagent runs | `background` |
| 5 | agent kind, agent exited and a shell is in the foreground | `stopped` |
| 6 | agent kind | `idle` |
| 7 | terminal, foreground `other` (a program runs) | `working` |
| 8 | terminal, at the prompt, last command exit code ≠ 0 and nothing typed since | `error` (`exit`, code) |
| 9 | terminal | `idle` |

For agent kinds, `busy` and `needsInput` come from the evidence each kind already has: hooks for Claude Code, and the title spinner and screen for Codex, agy and other agent CLIs (`AgentSignals`). No new busy detection is added.

Row 3 needs the turn error rules (2.4). For a kind without rules, row 3 never matches, and `TeamMember.error` stays nil.

An SSH pane's foreground is `unknown`. Rows 5 and 7 cannot match there, so a remote terminal is `idle` unless its shell integration reports a command.

### 2.3 `last`

| Kind | `last` |
|---|---|
| Claude Code | the first line of the last reply (the last row starting `⏺ `, excluding tool-call rows such as `⏺ Bash(`) |
| Codex | the first line of the last reply (the last row starting `• ` that is not a tool row) |
| agy, other agents | the title's topic (`AgentTitle.parse(...).topic`) |
| terminal | the title (the shell sets it to the running or last command), plus the last command's result: `npm test · exit 1 after 42 s` |

`last` is cut to 100 characters, from the visible screen only (no scrollback). It never includes the input box.

### 2.4 `AgentTurnError`

`AgentTurnError.detect(kind:screen:) -> TurnError?` looks only at the rows between the last reply marker (2.3) and the input box (`AgentInputBox`). A turn that started after the error therefore clears it: the new reply is below it.

| Kind | Matches (case-insensitive) | TurnError.Kind |
|---|---|---|
| Claude Code | `API Error`, `Overloaded`, `5\d\d` status in an API error line | `api` |
| | `Connection error`, `Network`, `went to sleep mid-response`, `Resend your message` | `network` |
| | `token has expired`, `run /login`, `Invalid API key` | `login` |
| | `ClaudeLimitDetector.kind(of:) != nil` | `limit` |
| Codex | `stream error`, `error sending request`, `Reconnecting` (still failing) | `network` |
| | `unexpected status 5\d\d`, `Internal server error` | `api` |
| | `Your access token could not be refreshed`, `log in again` | `login` |
| | `usage limit` | `limit` |
| agy | added with screens captured from a failing agy turn | |
| other agents, terminal | none (terminal errors are exit codes, 2.2 row 8) | |

Codex and agy rules ship in the release after phase 1, each with test screens taken from real failures.

### 2.5 `since`

`TeamStateClock`, a pure value, keeps the last state per pane and when it changed:
- `update(pane:state:now:) -> Date`
- `forget(pane:)` when the pane closes

The app updates it on the queue runner's existing tick (every 2 s), so a state seen only between two board requests still counts. Before the first tick for a pane, `since` is the time cmds began watching it (`IdlePanes`' `watchedSince`).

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
p14    web        codex   error/api   12m   18%  -     45/20%   1      stream error: …
p15    docs       agent   idle        40m   -    -     -        0      Gemini CLI · Translate the guide
p16    build      term    error/exit  2m    -    -     -        0      npm test · exit 1 after 42 s
p11    manager    claude  self        -     55%  $9    30/12%   0
```

`--json` gives `TeamBoardInfo`. The exit code is 0, or 1 when the app cannot be reached.

### 3.3 MCP tool `team_status`

The arguments are `all` and `group`. It returns the table above as text, plus a short legend for the states.

Privacy: `last` shows a line of another pane's work. The CLI is the user's own shell, so it always shows it. The MCP tool shows it only to a **manager pane**:
- the user names one with `cmds team manager P`, or in Settings › Orchestration;
- the name is stored by tag, so it survives a restart;
- for any other caller, `last` is left out.

Every other field is no more than `list_agents` already gives an agent.

## 4. Files

| File | Content |
|---|---|
| `Packages/CmdsCore/Sources/CmdsCore/Team/TeamMember.swift` | 1.1 to 1.4 |
| `…/Team/TeamBoard.swift` | `Observation`, `state(_:)`, `last(kind:screen:title:lastCommand:)` |
| `…/Team/AgentTurnError.swift` | 2.4 |
| `…/Team/TeamStateClock.swift` | 2.5 |
| `…/CodexRollout.swift` | `AgentProcessClassifier.otherAgentName` |
| `App/Sources/Team/TeamBoardSource.swift` | builds the observations from panes, runs the clock on the queue tick, answers `team.status` |
| `App/Sources/API/APIServer.swift` | `team.status` |
| `Packages/CmdsCore/Sources/cmds-cli/TeamCommands.swift` | `cmds team`, `cmds team manager` |
| `…/cmds-cli/MCPServer.swift` | `team_status` |
| a new user guide page for the team board, and `docs/reference/cli.md` | written when phase 1 ships |

## 5. Tests

| Test | Covers |
|---|---|
| `TeamBoardTests` | every row of 2.2 for every kind; SSH (`unknown` foreground); `stopped` |
| `AgentTurnErrorTests` | Claude screens: API 500/529, overloaded, connection error, sleep notice, expired login, usage limit; an error above a newer reply is not reported; the input box is ignored |
| `TeamLastLineTests` | Claude and Codex replies vs. tool rows; title topic; terminal title plus result; 100-character cut |
| `TeamStateClockTests` | `since` kept while the state holds, reset on change, `forget` |
| `AgentProcessClassifierTests` | each new agent CLI name, through a launcher and as a script |
| `TeamCommandTests` (CLI) | table layout, `--all`, `--group`, the `self` row |
| isolated instance | a Claude pane, a shell running `sleep`, a shell after `false`, a pane running a fake `gemini` script with a spinner title: the board shows `working`, `working`, `error/exit`, `agent working` |

## 6. Later phases (types kept stable)

### Phase 2: orders

`<support dir>/orders.jsonl` holds one JSON object per line:
- `id`, `from` (pane or tag), `to` (pane or tag), `kind` (the member kind when sent);
- `text` (the first 200 characters);
- `queuedAt`, `typedAt`, `checkAt`;
- `outcome`: `waiting`, `typed`, `worked`, `noWork`, `cancelled`.

`team.send` adds a queue item and an order. The queue's typing rules decide when the text goes in, for every kind. A terminal takes text only at an empty, settled prompt (`PaneReadiness`).

At `checkAt` the outcome is decided:
- `worked`: the target was `working` at some point after `typedAt` (`TeamStateClock` history);
- `noWork`: otherwise. The sender is told once through the stall-notice path.

For a terminal order, `--wait` waits for the command's end instead (`pane.wait_command`, with the queue's `commandSeq`).

### Phase 3: recovery rules

The settings key is `orchestration.recovery`:

```json
{"enabled": false, "afterMinutes": 3, "line": "Please carry on from where you stopped.", "survey": true}
```

- These are per kind, applied only to kinds with turn error rules: `api` and `network` errors.
- The line is typed through the queue (so all typing rules apply), once per error. The error's `line`, `since` and pane form its identity.
- The survey dismissal applies only to Claude Code's rating prompt.
- No rule for terminals.
- `login` and `limit` are left to account switching.

### Phase 4: events and the skill

- `StallNotice.Kind` gains `error` and `idleEmpty` (idle, nothing queued, for N minutes). Their texts go to the manager pane.
- A built-in skill, `orchestrate`, describes a manager loop with `team_status`, `team_send` and the notices.
