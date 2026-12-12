# cmds for Windows (Rust): basic design

| | |
|---|---|
| Document | Basic design (基本設計書), forward: designed before it is built |
| Version | 0.1 (draft) |
| Status | For review by the owner |
| Issue | [#560](https://github.com/nntokyo/cmds/issues/560) |
| Read against | the Mac app at commit `749322f` (cmds 0.59.1) |

## Revision history

| Version | Date | Change |
|---|---|---|
| 0.1 | 2026-12-11 | First draft from the owner's decisions of 2026-12-10 and 2026-12-11 |

## Glossary

| Term | Meaning |
|---|---|
| Mac app | Today's cmds: Swift and AppKit, macOS only (this repository) |
| Rust app | The cmds this document designs: Rust, Windows first; the Mac app moves to it later |
| PC | One computer running the Rust app (or, later, the Mac app); also called a *node* |
| Coordinator view | One window that shows and directs the agents of every PC |
| Job | One piece of work given to agents, e.g. "fix these 6 issues" or "run the test suite" |
| Part | A piece of a job that one PC runs |
| Agent | A coding agent in a terminal pane: Claude Code or Codex CLI |
| Pane | Terminal, browser, preview or files area inside a workspace |
| Wire contracts | What programs see from outside: CLI commands and `--json` output, the socket API, the MCP tools, the sync protocol |

## 1. Purpose, scope, assumptions

### Purpose

Give cmds a Windows version, and let one person run agents on several PCs at once: watch and direct them from one place,
and split one job across PCs.

### Requirements (from the owner)

| ID | Requirement | Source |
|---|---|---|
| REQ-01 | A Windows version of cmds | #560, 2026-12-10 |
| REQ-02 | Written in Rust; cmds moves to the Rust version later; the Mac app stays in Swift until then | 2026-12-10 |
| REQ-03 | cmds runs on several PCs in parallel | #560 |
| REQ-04 | One place to watch and direct the agents on every PC (coordinator view) | 2026-12-10 |
| REQ-05 | One job split across PCs (job distribution) | 2026-12-10 |
| REQ-06 | First version: terminals and agents (tabs, splits, Claude Code / Codex states and notifications, the `cmds` CLI and MCP) | 2026-12-11 |
| REQ-07 | First version: browser panes, file previews and files panes | 2026-12-11 |
| REQ-08 | Not urgent: Mac work comes first; the Rust version is designed and built in spare time | 2026-12-11 |

### Scope of the first version

In: REQ-01 … REQ-07 on Windows. Out (later versions, unless the owner moves them in): iPhone companion sync, SSH
workspaces, schedules, voice assistant, widgets, Claude harness, password manager and passkeys, video editing,
workspace export/import. The Mac app itself is not changed by this design, except where section 9 asks it to join
the PC network (TBD-07).

### Assumptions and constraints

- Found in the Mac app (#560): the terminal engine libghostty has no Windows support; browser panes use WKWebView;
  Keychain, Touch ID, Sparkle, AppleScript, WidgetKit and Speech are Apple only.
- About 38k of the about 108k Swift lines (CmdsCore) are platform-neutral logic: models, wire types, parsers. They are
  rewritten in Rust, not linked (REQ-02).
- Agents (Claude Code, Codex CLI) and git are installed by the user on each PC; cmds does not install them.
- Windows version, CPU architecture and the way PCs reach each other are open (TBD-01, TBD-02, TBD-03).

## 2. System structure

### Context

```mermaid
flowchart LR
  user([Person])
  subgraph PC1[PC 1: Windows]
    app1[cmds app] --- node1[cmds node service]
    app1 --- agents1[Agents in terminals]
    cli1[cmds CLI / cmds mcp] --- app1
  end
  subgraph PC2[PC 2: Windows]
    app2[cmds app] --- node2[cmds node service]
    app2 --- agents2[Agents in terminals]
  end
  subgraph PC3[PC 3: Mac, later]
    mac[Mac app or Rust app] --- node3[node service]
  end
  user --> app1
  node1 <-- TLS, pinned --> node2
  node1 <-- TLS, pinned --> node3
  agents1 --> llm[(Claude / OpenAI services)]
  agents2 --> llm
  agents1 --> git[(Git remote)]
  agents2 --> git
```

### Containers on each PC

| Container | Runs as | What it does |
|---|---|---|
| cmds app | Desktop app (one per user session) | Window, workspaces, panes, terminals (ConPTY), browser panes (WebView2), previews, files panes, notifications, the coordinator view |
| cmds node service | Background process of the same user, started by the app (TBD-04: or at sign-in) | Talks to the other PCs: status, commands for panes, job parts; keeps running while the window is closed |
| cmds CLI | Command-line program | Same commands and `--json` output as the Mac app's CLI where they apply; talks to the app over a local pipe |
| cmds mcp | `cmds mcp` (stdio) started by the agent | The MCP tools, as on the Mac, plus tools for the PC network (F-12) |

### Technology stack (proposed; decisions in section 9)

| Part | Proposal |
|---|---|
| Language | Rust (stable), one Cargo workspace: core crates shared by app, node, CLI and MCP |
| Terminal | Windows ConPTY for processes; a Rust terminal engine for parsing and the screen model (TBD-05); GPU drawing through Direct3D / DirectWrite (TBD-06) |
| Browser and previews | Microsoft WebView2 (Evergreen runtime) |
| UI toolkit | TBD-06 |
| Async and network | tokio; TLS 1.3 with rustls; WebSocket |
| Local API | Named pipe `\\.\pipe\cmds-<user>` with JSON lines (the Mac app: Unix socket `cmds.sock`) |
| Secrets | Windows Credential Manager / DPAPI for the node key and pairing tokens |
| Updates | TBD-09 (the Mac app uses Sparkle) |

## 3. Function list

| ID | Function | REQ |
|---|---|---|
| F-01 | Workspaces as vertical tabs: title, working folder, git branch, agent state, attention | REQ-01, REQ-06 |
| F-02 | Panes: split right/down, tabs inside a pane, zoom, close; layout restored on restart | REQ-06 |
| F-03 | Terminal panes: shell (PowerShell, cmd, WSL, Git Bash) through ConPTY, scrollback, copy/paste, links, search | REQ-01, REQ-06 |
| F-04 | Agent states: working / waiting for you / done, from Claude Code and Codex hooks and terminal notifications (OSC 9/777, bell) | REQ-06 |
| F-05 | Notifications: Windows toast and the pane's attention ring; jump to the latest | REQ-06 |
| F-06 | `cmds` CLI: the Mac app's commands that apply to Windows, same names and `--json` shapes | REQ-02, REQ-06 |
| F-07 | Local API on a named pipe: the Mac app's socket API methods that apply, same JSON | REQ-02, REQ-06 |
| F-08 | `cmds mcp`: the Mac app's MCP tools that apply (terminals, panes, browser, open_file, notify, …) | REQ-06 |
| F-09 | Browser panes (WebView2): address bar, tabs, the agents' browser tools (open, snapshot, click, fill, console, network) | REQ-07 |
| F-10 | Preview panes: images, PDF, Markdown, diffs, text; reload when the file changes | REQ-07 |
| F-11 | Files panes: folder list and tree, copy/move, rename, Recycle Bin, open in preview | REQ-07 |
| F-12 | PC network: pair PCs, see which are online, send commands to another PC's panes | REQ-03, REQ-04 |
| F-13 | Coordinator view: every PC's workspaces and agents in one window, their states, reply to an agent, open its terminal | REQ-04 |
| F-14 | Job distribution: define a job, split it into parts, give parts to PCs, follow and collect the results | REQ-05 |
| F-15 | Settings: shell, font, language (Japanese / English), PC network, notifications | REQ-01 |

## 4. Screens

### Screen list

| ID | Screen | Contents | F |
|---|---|---|---|
| SC-01 | Main window | Sidebar (workspaces), pane area, status of this PC | F-01 … F-05, F-09 … F-11 |
| SC-02 | Coordinator view | One section per PC: online state, workspaces, agents and their states; filters (waiting for you, working, done) | F-12, F-13 |
| SC-03 | Agent detail | A remote pane's screen (read), reply box, Open (live terminal of that pane) | F-13 |
| SC-04 | Jobs | Job list; per job: parts, PC, state, results | F-14 |
| SC-05 | New job | Repository, base branch, instructions, how to split (TBD-08), which PCs | F-14 |
| SC-06 | Pair a PC | This PC's pairing code and fingerprint; enter another PC's | F-12 |
| SC-07 | Settings | General, terminal, PC network (paired PCs, remove), notifications, language | F-12, F-15 |

### Transitions

```mermaid
stateDiagram-v2
  [*] --> SC01
  SC01: SC-01 Main window
  SC02: SC-02 Coordinator view
  SC03: SC-03 Agent detail
  SC04: SC-04 Jobs
  SC05: SC-05 New job
  SC06: SC-06 Pair a PC
  SC07: SC-07 Settings
  SC01 --> SC02: View › Coordinator
  SC02 --> SC03: click an agent
  SC03 --> SC01: Open (local pane)
  SC03 --> SC02: back
  SC01 --> SC04: View › Jobs
  SC02 --> SC04: Jobs tab
  SC04 --> SC05: New job
  SC05 --> SC04: Start / Cancel
  SC01 --> SC07: Settings
  SC07 --> SC06: Pair a PC
  SC06 --> SC07: done
```

### Main inputs and checks

| Screen | Input | Check |
|---|---|---|
| SC-03 | Reply text | Sent only to the agent of that pane; refused while the pane is not waiting for input (as the Mac app's queue rules) |
| SC-05 | Repository | A git remote URL or a folder present on every chosen PC (TBD-08) |
| SC-05 | PCs | At least one online, paired PC |
| SC-06 | Pairing code | 6 digits, accepted only while the other PC's pairing window is open, rate-limited (as the Mac app's iPhone pairing) |

### CLI (additions for F-12 … F-14)

| Command | What it does |
|---|---|
| `cmds nodes [--json]` | Paired PCs: name, online, agents working / waiting |
| `cmds --node NAME <command>` | Run a pane command on another PC (allowed set: TBD-10) |
| `cmds job new <spec.json>` / `cmds job ls` / `cmds job status <id>` / `cmds job cancel <id>` | Jobs (F-14) |

Exit codes as the Mac app's CLI: 0 done, 1 failure, 2 usage, 3 cmds not running.

## 5. External interfaces

| ID | Interface | Direction | Contents | Authentication |
|---|---|---|---|---|
| API-01 | Local API (named pipe, JSON lines) | CLI, MCP → app | The Mac app's methods that apply (`system.*`, `workspace.*`, `pane.*`, `browser.*`, `files.*`, `agent.*`, …) with the same names and JSON | Pipe ACL: the same Windows user only |
| API-02 | MCP (stdio) | Agent → `cmds mcp` | The Mac app's MCP tools that apply, plus `list_nodes`, `node_panes`, `job_*` | Runs as the user; acts through API-01 |
| API-03 | Agent hooks | Claude Code / Codex → `cmds hook …` | The hook JSON the Mac app reads today | Local only |
| API-04 | Node protocol (TLS WebSocket, JSON) | Node ↔ node | Hello and versions, status snapshots, pane screen text on request, input to panes, job parts and results | Pinned certificate per PC + pairing token (as the iPhone sync) |
| API-05 | Git | Agents ↔ git remote | Each part works on its own branch or worktree (TBD-08) | The user's git credentials on each PC |
| API-06 | WebView2 | App ↔ runtime | Browser panes, previews | — |
| API-07 | Windows notifications | App → OS | Toasts with Open action | — |

The wire contracts are shared with the Mac app (decision D-02). API-04 reuses the iPhone sync's envelope (`{"type": …}`
JSON objects, unknown keys ignored, protocol version in the hello) so the Mac app can join later (TBD-07).

## 6. Data (logical)

```mermaid
erDiagram
  NODE ||--o{ WORKSPACE : runs
  WORKSPACE ||--|{ PANE : holds
  PANE ||--o| AGENT_SESSION : "may run"
  NODE ||--o{ PAIRING : "trusts"
  JOB ||--|{ PART : "split into"
  PART }o--|| NODE : "runs on"
  PART ||--o| PANE : "uses"
```

| Entity | Main items | Stored where | Kept |
|---|---|---|---|
| NODE | id, name, certificate fingerprint, last seen | Each PC: its own identity (key in DPAPI / Credential Manager); paired PCs in a file in the user's app data folder | Until removed |
| PAIRING | peer node id, token hash | App data folder (tokens hashed, as the Mac app's `sync-devices.json`) | Until removed |
| WORKSPACE, PANE | title, folder, split tree, pane kind, URL / file | Session file in the app data folder (as `session.json`) | Last session |
| AGENT_SESSION | agent kind, session id, state, account | Memory; resume data in the session file | While the pane lives / last session |
| JOB | id, repository, base, instructions, state, created | The PC that created it (coordinator) | TBD-11 |
| PART | id, job id, node, branch, state, result summary | The coordinator; the running PC keeps its own copy until the job ends | TBD-11 |

Terminal contents never leave the PC except as screen text a paired PC asked for (F-13).

## 7. Background work

| Work | Where | When |
|---|---|---|
| Node presence and status | Node service | Every few seconds while online (interval: detailed design) |
| Job dispatch and follow-up | The coordinator's node service | While a job runs |
| Part execution | The chosen PC's app (an agent in a new workspace) | When the part arrives |
| Session save | App | On change and on quit |

## 8. Non-functional policy (IPA 非機能要求グレード)

| Category | Policy |
|---|---|
| Availability | Each PC works alone when the network is down; a PC that goes offline keeps running its parts and reports when back. No server is required (no single point of failure besides the coordinator for its own jobs, TBD-12). |
| Performance and scalability | Targets are not set by the owner (TBD-13). Design limits to start from: up to 10 PCs, 50 agents in the coordinator view; screen text only on request. |
| Operation and maintenance | Logs per PC in the app data folder; `cmds doctor` as on the Mac; versions shown per PC in the coordinator view. |
| Migration | Same wire contracts as the Mac app (D-02), so agents, scripts and skills work on both. The Mac app moves to the Rust app later (REQ-02); its settings and session files are read once at that time (detailed design then). |
| Security and privacy | PCs trust each other only after pairing (pinned certificate + token, as the iPhone sync); everything between PCs is TLS 1.3; the local API is limited to the same Windows user; a paired PC can type into terminals, which gives it the user's rights on that PC (stated in SC-06); no passwords or API keys are sent between PCs; secrets in DPAPI / Credential Manager. Threat model: detailed design, starting from the iPhone sync's. |
| System environment | Windows (versions: TBD-01), x64 and/or ARM64 (TBD-02), WebView2 runtime, ConPTY (Windows 10 1809 or later). Agents and git installed by the user. |

## 9. Design decisions and risks

| ID | Decision | Reason |
|---|---|---|
| D-01 | Rust for the whole app, Windows first, the Mac later | The owner's decision (REQ-02) |
| D-02 | Keep the Mac app's wire contracts (CLI, socket API JSON, MCP tool names, sync envelope) | Agents, skills and scripts must see both apps alike; the Mac app can join the PC network |
| D-03 | A separate node service per PC, no central server | Works on a LAN without setup and keeps running with the window closed; no server to host (cmds is internal, see the owner's decision of 2026-11-25) |
| D-04 | Pairing and trust copied from the iPhone sync (pinned certificate, 6-digit code, hashed tokens) | Proven design with a written threat model |
| D-05 | Job parts are agents in ordinary workspaces on the chosen PC | The person can watch and step in on any part, as with local agents |

| Risk | Effect | Answer |
|---|---|---|
| No Windows terminal engine as good as libghostty | Drawing or input bugs in terminals | Choose after a prototype (TBD-05); keep the engine behind one interface |
| UI toolkit choice | Rewrites if it cannot host terminals and WebView2 side by side | Prototype the main window first (TBD-06) |
| A paired PC has full control of terminals | A lost or compromised PC reaches the others | Remove PCs from any PC; show what a pairing allows; detailed threat model |
| Spare-time pace (REQ-08) | The two apps drift apart | Contract tests on the wire contracts run against both apps |
| Agents differ on Windows (paths, shells) | Hooks or resume behave differently | Test Claude Code and Codex on Windows early |

## 10. Open questions and traceability

### Open questions

| ID | Question |
|---|---|
| TBD-01 | Windows versions to support (10 and 11, or 11 only) |
| TBD-02 | CPU: x64 only, or x64 and ARM64 |
| TBD-03 | How PCs reach each other: same LAN only, or also over the internet (relay through SSH as the iPhone, or a VPN the user has) |
| TBD-04 | Node service: started with the app, or at sign-in so it runs before the window opens |
| TBD-05 | Terminal engine: candidates `alacritty_terminal`, `wezterm-term`, or porting libghostty's core |
| TBD-06 | UI toolkit and drawing: candidates Win32/WinUI through `windows-rs` with Direct3D, or a cross-platform toolkit that also serves the Mac later |
| TBD-07 | Does the Mac app join the PC network before it moves to Rust (needs the node protocol in Swift) |
| TBD-08 | How a job is split: by a list the person writes (one part per item), by the agent planning it, or by test shards; one branch per part or one worktree per part; how results come back (pull requests, a report) |
| TBD-09 | Installer and updates on Windows (MSIX, MSI with an updater, winget), and code signing |
| TBD-10 | Which commands another PC may send (all pane commands, or a smaller set) |
| TBD-11 | How long finished jobs and parts are kept |
| TBD-12 | What happens to a job when the coordinator PC is off: wait, or let another PC take over |
| TBD-13 | Performance targets (number of PCs and agents, update delay in the coordinator view) |

### Traceability

| REQ | F | SC / API |
|---|---|---|
| REQ-01 | F-01, F-03, F-15 | SC-01, SC-07 |
| REQ-02 | F-06, F-07 | API-01, API-02 (D-01, D-02) |
| REQ-03 | F-12 | SC-06, API-04 |
| REQ-04 | F-12, F-13 | SC-02, SC-03, API-04 |
| REQ-05 | F-14 | SC-04, SC-05, API-04, API-05 |
| REQ-06 | F-01 … F-08 | SC-01, API-01, API-02, API-03, API-07 |
| REQ-07 | F-09, F-10, F-11 | SC-01, API-06 |
| REQ-08 | — | Schedule only (section 9 risk) |
