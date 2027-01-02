# cmds documentation

> Index of every document: start with the guides, look things up in the reference, read the internals before
> changing the code.

Overview, requirements and build steps: [project README](../README.md) ([日本語](../README.ja.md)).

## User guides

| Document | What it covers |
|---|---|
| [guide/getting-started.md](guide/getting-started.md) | Install, first workspace, basic moves, the `cmds` command, where data is kept |
| [guide/workspaces-and-panes.md](guide/workspaces-and-panes.md) | Workspaces and sidebar, splits, attention ring, browser and preview panes, SSH workspaces, worktree workspaces, session restore, keeping the Mac awake, language |
| [guide/files.md](guide/files.md) | Files panes: browsing a folder, preview, copy and move between two panes, conflicts, rename, Trash, Follow Terminal, dropping files on a terminal, folders on SSH hosts, the transfer queue |
| [guide/mail.md](guide/mail.md) | The mail pane: adding an IMAP account, reading, writing and sending, attachments, what is kept and who can read it |
| [guide/iphone.md](guide/iphone.md) | The iPhone/iPad companion: pairing (QR or manual), what it shows, local network / Bluetooth / SSH relay, troubleshooting |
| [guide/schedules.md](guide/schedules.md) | Schedules: start a workspace or continue a Claude Code session at a time, on weekdays or when a limit resets; safety rules, missed runs, history |
| [guide/team.md](guide/team.md) | Team board (`cmds team`, MCP `team_status`): every agent pane's state, usage and last line, for you or a manager agent; permission prompts stay yours |
| [guide/feedback.md](guide/feedback.md) ([日本語](guide/feedback.ja.md)) | Send Feedback: a problem or a wish from inside cmds as a public issue; what is sent, drafts, without the GitHub CLI |
| [guide/diagrams.md](guide/diagrams.md) | Diagrams: Mermaid roadmaps (`gantt`) and mind maps (`mindmap`) drawn in the preview, as GitHub draws them, with issue links |
| [guide/queue.md](guide/queue.md) | Kept instructions (`cmds queue`): hand work to a busy agent, typed in when it is free; `cmds idle`: panes with nothing in progress |
| [guide/stall-notice.ja.md](guide/stall-notice.ja.md) | 詰まりの通知（`cmds stall`）を使う手順（日本語、1 枚）: 入れる 1 行、届く 1 行、理由の語、切り方 |
| [guide/local-models.md](guide/local-models.md) | Local models through Ollama: the server, `cmds llm` (installed and loaded models, a question to a model, freeing memory); Apple's on-device model for agents (`ask_on_device`) |
| [guide/ai-agents.md](guide/ai-agents.md) | Claude Code hooks and status line, the MCP server, the cmds skill, Codex, usage and limits, resuming sessions, moving to a new version, agents on servers |
| [guide/assistant.md](guide/assistant.md) | The voice assistant (macOS 26+, beta): turning it on, what to say in Japanese and English, confirming actions, the HUD, privacy |
| [guide/devices.md](guide/devices.md) | Simulators and emulators: `cmds device` and the `device_*` MCP tools, a Flutter check, memory, files |
| [guide/video.md](guide/video.md) | Video editing: the preview pane's editing bar, the `video_*` MCP tools, the edit format, `cmds video`, limits |

## Reference

| Document | What it covers |
|---|---|
| [reference/cli.md](reference/cli.md) | Every `cmds` command, targeting, exit codes, export/import bundle format |
| [reference/api.md](reference/api.md) | Socket API: wire format, methods, events, types |
| [reference/shortcuts.md](reference/shortcuts.md) | Keyboard shortcuts of the Mac app |
| [reference/environment.md](reference/environment.md) | `CMDS_*` environment variables, test switches, launch arguments |

## Internals

| Document | What it covers |
|---|---|
| [design/basic-design.html](design/basic-design.html) | Basic design: purpose, functions, windows, parts, data, outside services, release |
| [design/detailed-design.html](design/detailed-design.html) | Detailed design: folders, how a request runs, API groups, phone connection, data, typing by itself, logs, tests |
| [design/visual-design.html](design/visual-design.html) | Visual design for 1.0.0 (draft): principles, colours with measured contrast, type, space, motion, what not to do |
| [../AGENTS.md](../AGENTS.md) | For coding agents: map, commands, rules, common mistakes |
| [internals/architecture.md](internals/architecture.md) | Repository layout, targets, key concepts, resource and agent usage, keep-awake implementation |
| [internals/age-signal.md](internals/age-signal.md) | The iPhone app's age range question and a parent's consent: when it asks, what is kept, limits |
| [internals/sync-protocol.md](internals/sync-protocol.md) | Companion sync protocol v2: transports, messages, pairing, Mac identity, threat model |
| [internals/ssh.md](internals/ssh.md) | SSH panes: the `ssh` command, forwarded socket and its allowlist, `cmds-remote.sh`, server requirements |
| [internals/files-sftp.md](internals/files-sftp.md) | Files panes on SSH hosts: the `ssh` command, the SFTP client, connections, transfers, the server's Trash |
| [internals/orchestration.md](internals/orchestration.md) | Orchestration (design): one manager agent running a team of agent panes; team board, orders, recovery rules, events |
| [internals/orchestration-detail.md](internals/orchestration-detail.md) | Orchestration detailed design: types, state rules per member kind, `team.status`, files and tests |
| [internals/account-switch.md](internals/account-switch.md) | Account switches (#858): what went wrong in a real switch, following Claude Code's session copies, never typing over unsent text, keeping background work and jobs, Codex/agy sign-ins, orchestration across a switch, reconnect backoff |
| [internals/account-switch-detail.md](internals/account-switch-detail.md) | Detailed design of account switches: lineage, the account question, the input-line rule, notes, backoff, background commands, moving every pane, per-sign-in limits, tests |
| [internals/devices.md](internals/devices.md) | Device simulators (#861): iOS Simulator and Android Emulator in cmds, screens in panes, apps, screenshots and logs for any agent, simulators only |
| [internals/devices-detail.md](internals/devices-detail.md) | Detailed design of device simulators: device model and filters, process runner, the device pane, API/CLI/MCP, security checks, tests |
| [internals/maps.md](internals/maps.md) | Diagrams (design): roadmaps, mind maps and ER diagrams as Mermaid `gantt`, `mindmap` and `erDiagram` blocks drawn in the preview, generated from issues, the team board and schemas |
| [internals/maps-detail.md](internals/maps-detail.md) | Diagrams detailed design: syntax subsets, types, layout, links and escaping, files and tests |
| [internals/terminal-engine.md](internals/terminal-engine.md) | Own terminal engine (#1047, design): what libghostty does for cmds, the `TerminalSurface` boundary, the inventory of `ghostty_*` calls, stages and risks |
| [internals/localization.md](internals/localization.md) | String Catalogs, adding strings, what stays English, Japanese style |
| [internals/pane-arrangement.md](internals/pane-arrangement.md) | What each kind of pane answers to each way of moving it, and what must stay |
| [internals/testing.md](internals/testing.md) | Unit tests, isolated instances, sync and SSH end-to-end tests, device driver, UI tests, machine load |
| [internals/release.md](internals/release.md) | Versions, signing, building a release |
| [internals/ci.md](internals/ci.md) | GitHub Actions checks and running them locally, website deploys from a Mac |

## Elsewhere in the repository

- [CHANGELOG.md](../CHANGELOG.md): what changed, per version.
- [integrations/claude/skills/cmds/SKILL.md](../integrations/claude/skills/cmds/SKILL.md): Claude Code / Codex skill (Japanese).
- [design/icon/README.md](../design/icon/README.md): app icon artwork and how to regenerate the icons.
- `scripts/check-links.py`: checks every relative link and anchor in the Markdown files
  (`python3 scripts/check-links.py`).
