# Agent panes: CLI and chat view: basic design

| | |
|---|---|
| Issue | #593 |
| Version | 0.1 (draft) |
| Status | For review by the owner |
| Mode | Forward (designed before it is built) |
| Code read | `d2f7ba4` (master after 0.61.0's version bump) |

## Revision history

| Version | Date | Change |
|---|---|---|
| 0.1 | 2026-12-11 | First draft |

## Glossary

| Term | Meaning |
|---|---|
| CLI view | The agent's own terminal UI (Claude Code, Codex, agy) running in a cmds terminal pane, as today |
| Chat view | A cmds-drawn view of the same conversation: messages, tool calls, questions as buttons, an input box |
| Headless run | The agent started without its terminal UI, exchanging JSON lines with cmds (Claude Code `-p … stream-json`, Codex `exec --json` / app-server, agy `--print … stream-json` / `acp`) |
| Session | One agent conversation, named by its id (`AgentSession.sessionID`, `Packages/CmdsCore/Sources/CmdsCore/AgentSession.swift`) |
| Hand-over | Switching a pane from one view to the other: the side that runs stops, the other resumes the same session |

## 1. Purpose, scope, assumptions

### Purpose

Let a person read and drive an agent session as a chat (easier to read, copy, scroll and answer questions with the mouse) or as the
agent's CLI (full control, the agent's own commands), and switch between the two at any time without losing the conversation.

### Requirements (from the owner, 2026-12-11)

| ID | Requirement |
|---|---|
| REQ-01 | An agent pane can show its session as the CLI or as a chat view |
| REQ-02 | The person can switch between the two views at any time, per pane, for the same conversation |
| REQ-03 | Claude Code, Codex and Antigravity (agy) are all supported |

### Scope of the first version

- Mac app, local panes (not SSH panes; see section 10).
- Claude Code first, then Codex and agy (order in section 9, D-05).
- Not in scope: the iPhone companion, VS Code (#592), Windows (#560).

### Assumptions and constraints

- One session runs in at most one place at a time: two processes appending to the same session would interleave or fork it
  (要確認 per agent, section 10). The hand-over therefore stops one side before the other starts.
- cmds does not call model APIs itself: the agent CLIs do, under the person's own sign-ins, as today.
- The CLIs' headless formats are versioned by their vendors and change; cmds must tolerate unknown events (show them as raw text).
- Nothing here may force a new sign-in (owner's rule, #438).

## 2. System structure

```mermaid
flowchart LR
  person([Person]) --> pane[Agent pane]
  pane -->|CLI view| term[Terminal surface<br/>agent TUI in the shell]
  pane -->|Chat view| chat[Chat view<br/>cmds-drawn]
  chat <-->|JSON lines| driver[Headless driver]
  driver <-->|stdin/stdout| cli[claude -p / codex exec or app-server / agy --print or acp]
  term --> tui[claude / codex / agy TUI]
  cli --> store[(Agent's own session files)]
  tui --> store
  driver --> app[AppController<br/>usage, needs-input, schedules, resume]
  term --> app
```

- **Agent pane**: today's terminal pane gains a view mode (CLI or chat). Its id, workspace place, working directory and
  remembered session stay the same whichever view shows.
- **Headless driver** (new, one per chat-view pane): starts the agent headless on the pane's session id, writes the person's
  messages and answers to its stdin, parses its JSON output into chat items, and reports usage and state to `AppController` the
  way `agent.report` does today (`App/Sources/Workspace/AppController+Agents.swift`).
- **Adapters** (new, one per agent): the command line to start and resume headless, and the mapping from that agent's events
  to chat items. Claude Code, Codex, agy.
- Runs on: the Mac app (AppKit), the drivers as child processes of cmds like terminal shells are.

## 3. Function list

| ID | Function | REQ |
|---|---|---|
| F-01 | Show a session as a chat: user and agent messages (Markdown, code blocks, diffs), tool calls folded with their results, images | REQ-01 |
| F-02 | Send a message from the chat input box (multi-line, paste of files and images as paths) | REQ-01 |
| F-03 | Answer the agent's questions and permission requests with buttons (Allow / Deny, numbered choices) | REQ-01 |
| F-04 | Stop the agent's current turn (the CLI's Esc) | REQ-01 |
| F-05 | Switch the pane to the chat view: the CLI is asked to exit, its session id is taken, the headless driver resumes it | REQ-02 |
| F-06 | Switch the pane to the CLI view: the driver is stopped between turns, the CLI is started with its resume command (`AgentResume.command`) | REQ-02 |
| F-07 | Load the conversation so far into the chat view from the agent's session file when switching (history) | REQ-02 |
| F-08 | Claude Code adapter | REQ-03 |
| F-09 | Codex adapter | REQ-03 |
| F-10 | Antigravity (agy) adapter | REQ-03 |
| F-11 | Keep what panes do today in the chat view: usage and limits in the sidebar, needs-input notifications, schedules that type into the pane, resume after restarts | REQ-01, REQ-02 |

## 4. Screens

### Screen list

| ID | Screen | Main items |
|---|---|---|
| SC-01 | Agent pane, CLI view | Today's terminal; a "Chat" switch in the pane's title bar when an agent session runs or is remembered |
| SC-02 | Agent pane, chat view | Message list; folded tool calls; question cards with buttons; input box with Send and Stop; a "CLI" switch in the title bar |
| SC-03 | Hand-over in progress | The pane dimmed with "Switching to chat…" / "Switching to CLI…" and Cancel; an error with the reason when the session could not be taken over |

### Transitions

```mermaid
stateDiagram-v2
  [*] --> SC01
  SC01 --> SC03: Chat (⌥⌘C) / Pane › Show as Chat
  SC03 --> SC02: session resumed headless
  SC03 --> SC01: failed or Cancel
  SC02 --> SC03: CLI (⌥⌘C) / Pane › Show as CLI
  SC03 --> SC01: CLI resumed
  SC02 --> SC02: send, answer, stop
```

### Main inputs and checks

- The switch is offered only for a local pane with a supported agent session (`AgentResume.supports`) and a valid id
  (`AgentResume.isValidSessionID`).
- Switching while the agent works: the person chooses "Switch after this turn" (default) or "Stop and switch".
- The chat input box sends nothing while a question card waits for an answer.
- Shortcut and menu names are proposals (TBD-04).

## 5. External interfaces

| ID | Interface | Use |
|---|---|---|
| API-01 | Claude Code `claude -p --resume <id> --input-format stream-json --output-format stream-json --verbose` (+ `--include-partial-messages` for streaming text) | Headless driver for Claude Code |
| API-02 | Codex `codex exec resume <id> --json` per turn, or the app-server (experimental) for a long-lived session | Headless driver for Codex |
| API-03 | agy `--print --conversation <id> --input-format stream-json --output-format stream-json`, or `agy acp` (Agent Client Protocol) | Headless driver for agy |
| API-04 | Agents' session files (Claude Code transcripts under its config directory, Codex rollouts under `~/.codex/sessions`, agy conversations under its own folder) | Read only: history for the chat view (F-07) |
| API-05 | cmds socket API: `pane.view` (get/set a pane's view), events for chat items | The CLI (`cmds view chat|cli`), MCP and the iPhone later |

Permission questions in headless mode: Claude Code through its permission prompt tool / hooks, Codex and agy through their own
approval events (要確認 per agent version).

## 6. Data (logical)

```mermaid
erDiagram
  PANE ||--o| AGENT_SESSION : remembers
  PANE {
    string id
    string view "cli | chat"
  }
  AGENT_SESSION {
    string agent
    string sessionID
    string cwd
  }
  PANE ||--o{ CHAT_ITEM : shows
  CHAT_ITEM {
    string kind "user | agent | tool | question | error"
    string text
    date at
  }
```

- `view` is saved per pane in `session.json`, so a pane comes back in the view it had (with Resume, section 4 of
  docs/guide/ai-agents.md).
- Chat items are not stored by cmds: the agent's own session file is the record, read again on switch and relaunch (F-07). Only
  the visible items are kept in memory.

## 8. Non-functional policy

| Category | Policy |
|---|---|
| Availability | A driver that crashes leaves the session intact on disk; the pane shows the error with "Resume in CLI". Nothing is lost when cmds quits: the session is resumed as today |
| Performance | The chat view draws only visible items; long sessions load the last 200 items first, older ones on scroll. Streaming text is drawn at most 30 times a second |
| Operation and maintenance | Each adapter is versioned against the CLI version it was checked with; unknown events show as raw JSON in a folded item, never as a failure |
| Migration | Panes saved before this feature have no `view`: CLI. Older cmds ignore the field |
| Security and privacy | The headless agent runs with the same permissions and sign-ins as the CLI would; cmds never answers a permission question by itself; ids and paths go through the existing checks (`AgentResume`); message text is never logged; nothing leaves the Mac except what the agent sends itself |
| System environment | macOS 14+, Apple silicon, the agent CLIs installed by the person (versions in TBD-01) |

## 9. Design decisions and risks

| ID | Decision | Reason |
|---|---|---|
| D-01 | One session runs in one place at a time; switching hands it over | Two writers would fork or corrupt the session |
| D-02 | The chat view drives the agent headless instead of reading the terminal screen | Screen scraping cannot tell messages from UI reliably; the headless formats are structured |
| D-03 | cmds keeps no copy of the conversation | The agent's session file is already the record; no second store to keep private |
| D-04 | View mode per pane, not app-wide | The owner chose per pane (2026-12-11) |
| D-05 | Order: Claude Code, then Codex, then agy | Claude Code's headless stream-json is the most complete; Codex's app-server and agy's ACP are newer |

| Risk | Effect | Handling |
|---|---|---|
| Headless formats change between CLI versions | Chat items missing or wrong | Tolerant parsing, raw fallback, a test fixture per checked version |
| Hand-over while the agent works | Lost or doubled turn | Default to switching after the turn; "Stop and switch" sends the stop first |
| A CLI-only feature (slash commands, its own menus) has no chat equivalent | The person cannot do it in chat | Offer "Open in CLI" for such input; list unsupported commands (TBD-03) |
| Permission questions behave differently headless | A run stalls or a tool runs unasked | Never auto-allow; show every request as a card; test per agent |

## 10. Open questions and traceability

| ID | Open question |
|---|---|
| TBD-01 | Agent versions to support first (checked here: Claude Code 2.1.345, Codex 0.165.0, agy 1.5.29) |
| TBD-02 | Does resuming a session headless append to the same session (no fork) for each agent? Claude Code: yes unless `--fork-session` (要確認); Codex `exec resume` and agy `--conversation`: 要確認 |
| TBD-03 | Which CLI slash commands the chat view supports, which open the CLI |
| TBD-04 | Shortcut and menu names |
| TBD-05 | SSH panes (the agent runs on the server): later, or not at all |
| TBD-06 | The iPhone companion showing the chat view (it shows terminals today) |

| REQ | F | SC / API |
|---|---|---|
| REQ-01 | F-01, F-02, F-03, F-04, F-11 | SC-01, SC-02, API-01–05 |
| REQ-02 | F-05, F-06, F-07, F-11 | SC-01, SC-02, SC-03, API-04, API-05 |
| REQ-03 | F-08, F-09, F-10 | API-01, API-02, API-03 |
