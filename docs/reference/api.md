# Socket API

> The JSON-lines API on the app's Unix socket: wire format, every method, the event stream and the shared types.

The `cmds` CLI ([cli.md](cli.md)) is a thin client of this API; use `cmds rpc <method> [json]` to call any method by
hand. Server: `App/Sources/API/APIServer.swift`; wire types: `Packages/CmdsCore/Sources/CmdsCore/RPC.swift`.

## Socket

- Path: `~/Library/Application Support/cmds/cmds.sock` (mode 0600; `…/cmds-dev/cmds.sock` for a Debug build, which
  ignores an inherited `CMDS_SOCKET_PATH`), or `$CMDS_SUPPORT_DIR/cmds.sock` for an isolated
  instance ([environment.md](environment.md)).
- Only processes of the same user may connect (the peer uid is checked).
- SSH panes get their own restricted socket per pane, which is forwarded to the server; it accepts only an allowlist
  of methods pinned to that pane ([internals/ssh.md](../internals/ssh.md#what-the-server-may-do-enforced-in-the-app)).

## Wire format

One JSON object per line, in both directions. Lines are capped at 8 MB.

```
→ {"id":1,"method":"workspace.list"}
← {"id":1,"result":[…]}
→ {"id":2,"method":"pane.focus","params":{"pane":"p9"}}
← {"id":2,"error":{"code":404,"message":"pane not found: p9"}}
```

- Responses carry the request `id` and either `result` or `error {code, message}`. Methods without a result return
  `{}`.
- Error codes: `-32700` / `-32600` malformed line (answered with `id: 0`), `-32601` unknown method, `-32602` invalid
  params, `403` refused (restricted sockets), `404` no such workspace/pane, `408` a page did not answer in time
  (`browser.eval`, `browser.wait_for`), `500` anything else (e.g. a JavaScript exception in `browser.eval`).
  Messages are English whatever the app's language (WebKit and system errors included).
- Requests are handled on the main actor in arrival order; `browser.eval` / `browser.snapshot` reply when done
  without blocking other requests.

## Targeting defaults

- `pane?` / `workspace?` default to `CMDS_PANE_ID` / `CMDS_WORKSPACE_ID` (the CLI sends them as explicit params when
  it runs inside a cmds terminal), else the focused pane / selected workspace.
- `browser.*` without `pane` use the focused (else first) browser pane of `workspace?` (default: selected).

## Methods

| Method | Params | Result |
|---|---|---|
| `system.ping` | – | `{"pong": true}`. While the app's main thread has not answered for 5 s or more (a hang), answered from the socket's own thread: `{"pong": true, "busy": true, "mainBlockedSeconds", "waitingForPerson", "hangReport"}` (`waitingForPerson`: true while cmds' own administrator password dialog waits for an answer, which is not recorded as a hang; `hangReport`: the latest sample, see [Hangs](../internals/architecture.md#hangs)) |
| `system.identify` | – | `{"version", "build", "pid", "socketPath", "cliPath"}` |
| `app.doctor` | – | `{"findings": [{"id", "level": "ok"\|"note"\|"warn", "text", "fix"?}]}`, ids `version`/`update`, `resume`, `login`, `schedules`, `session-jobs` (only when a session holds CronCreate jobs not moved), `agy-resume` (only when agy runs interactively in a local pane without reporting to cmds), `hangs`, `memory`, `bluetooth` (only while Bluetooth sync runs); read only; local socket only |
| `app.login_item` | `enabled?` (turn Open cmds at login on or off) | `{"status": "on"\|"off"\|"needsApproval"\|"unavailable", "problem"?}`; `invalidParams` when this copy is not in an Applications folder or macOS refuses. Isolated instances keep it in memory. Local socket only |
| `system.stats` | – | `{"system": SystemStats, "workspaces": [{"id", "cpuPercent", "memoryBytes"}], "agentLimits"?: [AgentLimits], "keepAwake": KeepAwakeStatus}` (`system` is omitted until two samples exist, ~1 s after launch; workspace fields until sampled or without processes; `agentLimits` while any is known; `keepAwake` = `idleAssertion`, `displayAssertion`, `lidCloseDisabled` (system `SleepDisabled`), `lidCloseByCmds`, `lidCloseAvailable`, `onBattery`, see [Keeping the Mac awake](../internals/architecture.md#keeping-the-mac-awake)) |
| `skills.list` | – | `{"enabled": [name], "skills": [{"name", "enabled", "recommended"}]}`: the [skill catalog](../guide/ai-agents.md#skill-catalog) and which skills are on in Settings › Skills (what `cmds mcp` offers). Read only; local socket only |
| `system.processes` | `limit?` (1–500, default 20), `workspace?`, `pane?`, `leftover?` (bool: only leftovers) | `{"processes": [ProcessEntry], "total", "totalMemoryBytes"}`: processes started from cmds terminals (also after their pane or workspace closed), heaviest first; `total` and `totalMemoryBytes` before the limit. From the 2-s scan, nothing is spawned. Local socket only (#193) |
| `system.kill_process` | `pid`, `force?` (SIGKILL instead of SIGTERM), `started?` (`ProcessEntry.started`) | `{"pid", "signal": "TERM"\|"KILL", "name"}`. Only a process the latest scan lists (same pid and start time): any other pid, pid 1 and the app are refused (403), a `started` that no longer matches is 409, a gone pid 404. Local socket only (#193) |
| `sync.status` | – | `SyncStatusReport` (iOS sync: `enabled`, `state`, `port`, `fingerprint`, `bonjour`, `pairingWindowOpen`, `pairedDevices`, `bluetooth` {`allowed`, `disabledByEnvironment`, `authorization`, `managerState`, `advertising`, `psm`, `channels`, `status`, `failures` and `failingSince` while it keeps failing}, `remote` {`enabled`, `host`, `relayPort`, `forwarding`, `status`}, `clients` [{`deviceName`, `authenticated`, `peer`, `path`, `subscribedPanes`, `bytesSent`, `bytesReceived`, `connectedSince`, `connectedSeconds`}]); local socket only, see [Testing on a device](../internals/testing.md#testing-sync-on-a-device) |
| `sync.devices` | – | `[SyncPairedDevice]`: `id`, `name`, `pairedAt`, `lastSeen` (ISO 8601), `connectedFrom` (peers of open sessions); no tokens; local socket only |
| `sync.revoke` | `id` | `{revoked}`: unpairs that device and closes its sessions (`invalidToken`); the others stay paired; 404 for an unknown id; local socket only |
| `agent.report` | `pane?`, `usage` (`AgentUsage`), `pid?` (agent process), `configDir?` (Claude Code's `CLAUDE_CONFIG_DIR`, `""` = not set; names the pane's [Claude account](../guide/ai-agents.md#several-claude-accounts); dropped on SSH panes' sockets) | – (sets the pane's agent usage; its `limits` become that agent's account limits; a window at 100 % marks the pane's Claude account limited) |
| `agent.claude_hook` | `pane?`, `input` (Claude Code hook JSON, object or JSON text) | – (notifies and updates the agent state like `cmds hook claude`; never reads the transcript) |
| `agent.codex_hook` | `pane?` (a hint only), `input` (`hook_event_name`, `session_id?`, `cwd?`, `message?`, `last_assistant_message?`, as `cmds hook codex` forwards them) | – (notifies and updates the agent state of the pane running that Codex session; dropped when no pane can be told; local socket only) |
| `agent.claude_status` | `pane?`, `input` (status-line JSON) | – (like `cmds hook claude-status`, without a pid) |
| `agent.list` | – | `{"panes": [{"workspace", "pane", "usage": AgentUsage}], "limits": [AgentLimits]}` |
| `agent.overview` | – | `AgentOverviewInfo` `{"workspaces": [{"id", "title", "state": "needsUser" \| "working" \| "done" \| "idle" \| "stopped", "agent"?, "topic"?, "notification"?, "waitingSince"? (epoch seconds), "group"?, "panes": [pane id]}]}`: workspaces where an agent ran, in the menu bar's order (MCP `list_agents`, #551). No screen text. Local socket only |
| `agent.notify_user` | `pane?`, `title?`, `body`, `level?`, `speak?` (default true) | `{"spoken": "queued" \| "off" \| "tooSoon", "notification": "posted" \| "notNeeded" \| "off"}` (read from macOS at each call; `posted`: handed to macOS, Focus may still hide it; `notNeeded`: cmds is in front or the pane is shown; `off`: macOS shows no banner for cmds, also before its first permission question is answered, #919): as `notify`, then read out by the [assistant](../guide/assistant.md) when it is on and Settings › Assistant › Read out agents' messages is on (one per workspace every 30 s; quiet times and calls apply). MCP `notify_user` (#551). Local socket only: an SSH pane's server may `notify` but never speak |
| `team.send` | `text` or `command` (as `queue.add`), `pane?` or `workspace?`, `from?`, `checkMinutes?` (1–1440) | `TeamOrder` `{"id", "from"?, "fromTag"?, "toTag", "toPane", "toWorkspace", "summary", "queuedAt", "typedAt"?, "outcome": "waiting" \| "delivered" \| "unconfirmed" \| "cancelled" \| "failed", "checkAt"?, "checkedAt"?, "checkNote"?, "told"?, "stoppedAtLimit"?, "limitDeferredSince"?, "limitSettling"?, "position"}`; `from` must be a local terminal pane (absent: the agent's pane the calling process runs in, if any, #993); kept through `queue.add`'s rules; local socket only |
| `team.orders` | — | `{"orders": [TeamOrder]}`, newest first; local socket only |
| `team.status` | `all?` (terminal panes too), `group?`, `pane?` (the caller: `isSelf`), `forAgent?` (an agent's MCP server: pane text only with Settings › Agents › Orchestration) | `TeamBoardInfo` `{"members": [{"pane", "tag"?, "workspace", "workspaceTitle", "group"?, "host"?, "kind": "claude" \| "codex" \| "antigravity" \| "agent" \| "terminal", "agent"?, "account"?, "switchingTo"?, "state": "working" \| "background" \| "asks" \| "error" \| "idle" \| "stopped" \| "switching", "since", "error"? {"kind": "api" \| "network" \| "login" \| "limit" \| "exit", "exitCode"?, "line"?}, "ask"? ("permission" \| "question" \| "unknown"), "contextPercent"?, "costUSD"?, "limits"?, "queued", "last"?, "program"?, "lastCommand"?, "devices"? (simulators and emulators the pane uses, by name, #861), "isSelf"}], "at", "paneText"}` ([Team board](../guide/team.md)); local socket only |
| `agent.idle` | `minutes?` (default 30; 1–10080) | `IdlePaneReport` `{"minutes", "panes": [{"pane", "workspace", "workspaceTitle", "agent"?, "state": "idle" \| "needsInput", "idleSeconds", "since" (ISO 8601), "sinceIsWatchStart", "queued"}]}`: panes whose agent has had nothing in progress for that long, longest first ([Panes with nothing in progress](../guide/queue.md#panes-with-nothing-in-progress)); local socket only |
| `queue.add` | `text` (an instruction for the pane's agent) or `command` (a one-line shell command for the pane's own shell, typed only at the empty, settled command line its shell integration reports, never into an agent; #841; an older app refuses it for lack of `text`), `pane?` or `workspace?` (a title: its only terminal pane; neither: the focused pane), `from?` (the caller's pane) | `{"id", "pane", "position"}`: the instruction is kept and typed into the pane's agent when it is free ([Kept instructions](../guide/queue.md)); `invalidParams` for an empty or too long text, control characters, a slash command of more than 800 characters (it would arrive as pasted text and not run), a full queue, a pane that is not a local terminal. All `queue.*` methods: local socket only |
| `queue.list` | – | `PaneQueueList` `{"waiting": [{"id", "pane"?, "workspaceTitle"?, "text", "shell"? (a shell command, #841), "createdAt", "position", "hold"?: "busy" \| "needsInput" \| "typedInput" \| "agentNotRunning" \| "otherProgram" \| "otherInput" \| "accountLimited" \| "paneNotFound" \| "agentInPane" \| "notAtPrompt" \| "notOwnShell" \| "noShellIntegration"}], "recent": [{"id", "pane"?, "outcome": "delivered" \| "unconfirmed" \| "failed" \| "cancelled", "endedAt", "leftAtPrompt"? (a failed shell command's text may still be on the prompt line)}]}` |
| `queue.cancel` | `id` | –; `notFound` when it does not wait, `invalidParams` while it is being typed |
| `power.status` | – | `PowerNoticeStatus` `{"settings": {"enabled", "belowPercent", "request"?}, "power"?: {"onBattery", "percent"?}, "lastEvent"?: "onBattery" \| "low", "lastSentAt"? (ISO 8601), "lastPanes"?}`. Local socket only |
| `power.set` | `enabled?`, `below?` (5–95), `request?` (one line; empty: the default sentence) | `PowerNoticeStatus`; saved, and the power source is checked at once (turning it on below the level sends the line now). Local socket only |
| `stall.status` | – | `StallNoticeStatus` `{"settings": {"enabled", "toTag"?, "inputMinutes", "queueMinutes", "idleMinutes", "idleRepeat", "errorMinutes"}, "toPane"?, "stalls": [{"pane"?, "kind": "needsInput" \| "undelivered" \| "idle" \| "error", "minutes", "reason", "key", "percent"?, "panes"?}], "lastSentAt"? (ISO 8601), "lastLines"?, "listFile"? (the path of `stalls.txt`, written at every check while the notice is on)}`; `reason` is `permission-or-question`, `account-question` (several panes in `panes`, `pane` absent), `busy`, `needs-input`, `typed-input`, `no-agent`, `other-program`, `other-input`, `pane-closed`, `unknown`, `idle`, `api-error`, `network-error`, `login`, `limit` or `context-high`. Local socket only |
| `stall.set` | `enabled?`, `to?` (pane id), `input_minutes?`, `queue_minutes?` (1–1440), `idle_minutes?` (0–1440; 0: idle agents are not told), `idle_repeat?` (bool; default false: an idle agent is told once), `error_minutes?` (0–1440, default 3; 0: errors are not told) | `StallNoticeStatus`; saved, and the panes are checked at once. `invalidParams` when it is turned on before a pane was chosen. Local socket only |
| `agent.subagents` | `pane?`, `workspace?` (default: all) | `SubagentList` `{"subagents": [{"id", "workspace", "pane", "agentType"?, "description"?, "state": "running"/"done", "startedAt", "endedAt"?, "action"?, "tokens"?, "elapsedSeconds"}]}`: Claude Code subagents from the `SubagentStart`/`SubagentStop` hooks (dates in seconds since 2001); local socket only |
| `agent.sessions` | `pane?` (default: all panes) | `AgentSessionList` `{"mode": "ask"/"always"/"never", "sessions": [{"workspace", "pane", "state", "session": AgentSession, "command"?}]}` |
| `agent.history` | `limit?` (default 20, all kept) | `[{"session": AgentSession, "pane"?, "state"?, "command"?}]`, newest first: the recent sessions of all panes (`pane`/`state`: the pane holding it now; [Recent sessions](../guide/ai-agents.md#recent-sessions)); local socket only |
| `agent.resume` | `pane?` or `all: true` | `{"queued": [pane], "skipped": [{"pane", "reason"}]}` (types the resume command once the pane's prompt is ready; [Resuming sessions](../guide/ai-agents.md#resuming-sessions)) |
| `account.list` | – | `ClaudeAccountList` `{"accounts": [{"name", "configDir", "exists", "sameSignInAs"?: name (another account signed in to the same Claude account), "needsSetup"?: bool (its `settings.json` lacks cmds's status line or hooks), "limit"?: {"kind": "usageLimit"/"rateLimit", "resetsAt", "estimated", "detectedAt", "message"?}, "sessions": "shared"/"missing"/"separate"/"elsewhere"/"noConfigDir", "panes": [id]}], "autoSwitch", "chromeHostMissing"?: [path] (Claude in Chrome's host scripts a browser's manifest names but that are missing)}` (`limit` only while active). All `account.*` methods: local socket only |
| `account.add` | `name`, `configDir` (absolute or `~/…`) | `ClaudeAccountList` |
| `account.remove` | `name` | – (the folder is left as it is; panes using the account no longer have one) |
| `account.move` | `name`, `index` (0-based, less than the number of accounts; others are refused) | – |
| `account.set` | `autoSwitch?` (bool) | `ClaudeAccountList` |
| `account.login` | `name` | `{"workspace"}`: a new background workspace under the account whose shell runs `claude auth login` (Sign In in the account menu) |
| `account.setup` | `name` | `{"statusLine": "reports"/"missing"/"own", "statusLineAdded", "hooksAdded": [event], "backup"?}`: adds cmds's status line (only when there is none) and hooks to the account's `settings.json`; the previous file is copied to `backup` |
| `account.repair_chrome` | – | `{"written": [path]}`: writes the missing Claude in Chrome host scripts (`…/chrome/chrome-native-host`; a copy of another account's, else `exec claude --chrome-native-host`), never overwriting; the browser's manifest is not changed. `invalidParams` when the missing host is not Claude Code's script ([Claude in Chrome with several accounts](../guide/ai-agents.md#claude-in-chrome-with-several-accounts)) |
| `account.clear_limit` | `name` | – |
| `account.share` | `apply?` (default false: only the plan) | `[{"account", "projects", "action": "none"/"link"/"moveAside"/"skip", "backup"?, "reason"?}]` ([Sharing sessions](../guide/ai-agents.md#sharing-sessions-between-accounts)) |
| `account.config_check` | `all?`, `home?` (an account name; default the one at `~/.claude`, else the first) | `{"home", "findings": [{"account", "item", "state", "keys"?}]}`: read only. Local socket only |
| `account.share_config` | `home?`, `addImport?`, `apply?` (default false: only the plan) | `{"home", "homeFolder", "steps": [{"account", "item", "path", "action": "none"/"link"/"moveAside"/"addImportFile"/"addImportLine"/"keep"/"skip", "backup"?, "copies"?, "conflicts"?, "reason"?}], "failure"?}`; with `apply`, the steps as done, and `failure` when it stopped before the end (the steps listed stay done). Never deletes ([Sharing the instructions](../guide/ai-agents.md#sharing-the-instructions)). Local socket only |
| `account.copy_settings` | `from`, `to` (account names), `keys?`, `apply?` | Without `apply`: `{"differences": [{"key", "inSource", "inTarget", "sensitive"}]}` (names only). With `apply` and `keys`: `{"copied", "backup"?}` after the target's copy is saved. Local socket only |
| `account.switch` | `pane?`, `account?` (default: the next without a limit) | `{"account"}`; the switch waits for Claude Code's idle prompt; refused when the session id is unknown, not reachable from the account, or the pane is an SSH pane |
| `schedule.list` | – | `ScheduleList` `{"schedules": [{"schedule": Schedule, "nextFireAt"?, "activeRun"?: ScheduleRun, "lastRun"?: ScheduleRun, "problem"?, "targetPane"?}], "readOnly"}` (`targetPane`: the pane a `sendText` target names now) (`readOnly`: the files were written by a newer cmds or could not be read; nothing is run or saved). All `schedule.*` methods: local socket only ([Schedules](../guide/schedules.md)) |
| `schedule.add` | `schedule` (a `Schedule` without `id`, `origin`, `createdAt`, `nextFireAt`, `lastDueAt`; `enabled` and `warn` default true, `late` and `notify` default as below; a `sendText` target may be `{"pane": "p3"}`, stored as that pane's tag), `pane?` (the caller's pane, recorded as the origin) | the new entry as in `schedule.list`; `invalidParams` listing every problem (`; `-separated) |
| `schedule.propose` | `schedule` (as for `schedule.add`), `pane?` | `{"proposal"}`: nothing is added. The schedule is checked as `schedule.add` does (`invalidParams` listing the problems) and kept as a proposal (at most 5, 24 h, in memory); the user is notified and reviews it in the schedule editor, where Save adds it with the pane as origin. MCP `propose_schedule` (#551) |
| `schedule.request_run` | `id`, `pane?` | –: a notification asking the user to run the schedule now, with Run Now; nothing runs until it is clicked. MCP `request_schedule_run` (#551) |
| `schedule.update` | `id`, and any of `name`, `enabled`, `trigger`, `action`, `late`, `notify`, `warn`, `until` (`null` removes the end date) to replace | the entry; a new trigger or turning it on recomputes `nextFireAt` from now |
| `schedule.remove` | `id`, `pane?` (the caller's pane, recorded as who removed it) | – (an active run is cancelled; its history is kept; the schedule is kept in Recently Deleted for 30 days) |
| `schedule.session_jobs` | `pane` | `{"pane", "sessionID", "jobs": [{"id"?, "cron", "prompt"}]}`: the live recurring session-only `CronCreate` jobs of the pane's local Claude Code session, from its transcript (prompts in full); `invalidParams` when the pane has none remembered. Read only |
| `schedule.deleted` | – | `{"deleted": [DeletedSchedule]}` newest first: `schedule` (as it was stored, also when it no longer decodes), `deletedAt`, `reason` (`removed` / `dropped`), `problem?` (why it was dropped), `removedBy?` (an origin) |
| `schedule.restore` | `id` | the entry as in `schedule.list` (a new id if the old one is taken; `nextFireAt` from now); `notFound`; `invalidParams` when it cannot be decoded or is invalid now |
| `schedule.run` | `id` | `{"run": ScheduleRun}` (cause `manual`; also for a schedule that is off) |
| `schedule.skip` | `id` | `{"run": ScheduleRun}` (`skipped`, reason `skippedByUser`): the next run is not made and the schedule moves on (a one-shot is turned off); `invalidParams` when it has no next run |
| `schedule.cancel` | `run` (run id) | – (nothing more is typed) |
| `schedule.history` | `id?`, `limit?` (default 20, at most 300) | `{"runs": [ScheduleRun]}`, active runs first, then newest first |
| `state.export` | – | `WorkspaceBundle` (workspaces, layout, per-pane agent sessions; [bundle format](cli.md#moving-workspaces-to-another-cmds)); local socket only |
| `state.import` | `bundle` (object or JSON text), `mode?` (`append` default / `replace`), `resume?` (`ask`/`always`/`never`, default: the app setting) | `{"workspaces": [id], "panes", "closed", "resume", "offers": [{"workspace", "pane", "agent", "sessionID", "command"?}]}`; validates the bundle first; local socket only |
| `remote.location` | `pane?`, `cwd?`, `branch?` | – (SSH panes: remote cwd/branch from `cmds-remote.sh prompt`) |
| `workspace.list` | – | `[WorkspaceInfo]` |
| `workspace.create` | `title?`, `cwd?`, `command?`, `select?` (default true; false: opened in the background, never selected), `account?` (Claude account name or `auto`) or `ssh` (host), `remoteCwd?`; with `worktree` (new branch): also `base?` (branch, remote branch or commit; default: the repository's default branch) and `worktreePath?` (absolute; default `<repo>-worktrees/<branch>` next to the repository); `cwd` is then a folder in the repository (default: the selected workspace's) | `WorkspaceInfo`, with `warning` when `git fetch` failed. git runs off the main thread; an existing branch (local or on the remote), an existing path or one inside the repository is an error ([Worktree workspaces](../guide/workspaces-and-panes.md#worktree-workspaces)) |
| `workspace.changes` | `id?` | `{"pane", "path"}`: Show Changes, the diff (commits since the base, merge base → working tree, untracked files) written to `path` and shown in the workspace's diff preview pane (kept focus) |
| `workspace.select` | `id` | – |
| `workspace.close` | `id`, `removeWorktree?` | – ; with `removeWorktree: true` `{"removed", "branch"}`: also removes the worktree cmds created for the workspace (`git worktree remove`), or fails and leaves the workspace open when it has uncommitted changes, untracked files or unpushed commits, when cmds did not create it or another workspace is in it |
| `view.tile` | one of `off: true`, `all: true`, `workspaces` ([id], at least two); `active?` (workspace to give the keyboard); `zoom?` (bool: show the active tile alone); no params = query | `TileStatus` `{"mode": "off"/"all"/"selected", "workspaces": [id] (display order), "active"?, "zoomed"?, "hidden"}` (`hidden` = left out beyond 9), `"rows"?` ([[id]], top to bottom: only while the user's dragged arrangement is shown; `workspaces` lists the same ids in reading order). Calling with `workspaces` resets to the automatic layout. [Tiled view](../guide/workspaces-and-panes.md#tiled-view); local socket only |
| `workspace.rename` | `id`, `title` | – |
| `workspace.move` | `workspace?`, and `index` (0-based in the whole list; keeps the group) or `by` (-1 / 1: one step in the sidebar); or `group` + `by` (a whole group) | `[WorkspaceInfo]` in the new order (#525) |
| `workspace.groups` | – | `[{"name", "collapsed", "workspaces": [id]}]` in sidebar order |
| `workspace.set_group` | `workspaces?` (ids) or `workspace?` (default: selected), `group` (a name, made when new; `null`: out of its group) | groups as `workspace.groups` |
| `workspace.group_rename` / `workspace.ungroup` / `workspace.group_collapse` | `group`, and `name` / – / `collapsed` | groups as `workspace.groups` |
| `workspace.group_show` | `group`, optional `workspace` (the member with the keyboard) | the tiled view as `view.tile`: the group's workspaces side by side (one member: just that one) |
| `project.show` | `workspace?` | `{path, lines, confirmed}`: the workspace's `.cmds.json` (in its local folder or a parent up to the repository) and whether the user confirmed this version; 404 when there is none, invalid params when it is invalid |
| `shortcuts.list` | – | `{shortcuts: [{id, menu, shortcut, keys, default, custom}]}`: every main menu item with an action, its key now (`⇧⌘D`; `keys` as `cmds shortcuts set` takes it) and by default, and whether the user changed it |
| `shortcuts.set` | `id`, `keys?` | The item's entry as in `shortcuts.list`: `keys` a shortcut (`cmd+shift+d`), `""` none, absent the default. Invalid params for an unknown id, an invalid key, or a key another item has (named) |
| `shortcuts.reset` | – | Every item back to its default; returns `shortcuts.list` |
| `workspace.env` | `workspace?` | `{workspace, variables: [{name, secret, keychain?}]}`: the workspace's environment variables (Workspace › Environment Variables…), names only, never a value; `keychain` is where a secret is kept (`service` or `service/account`) |
| `workspace.set_secret` | `name`, `value`, `workspace?` | Keeps `value` as cmds' own Keychain item (service `cmds.env`, account `name`) and sets `name` in the workspace to it; an empty `value` deletes the item and the variable. Returns what `workspace.env` does |
| `project.run` | `workspace?` | `{path, opened: [{pane, title or url}]}`: runs a confirmed `.cmds.json`; 403 for a new or changed one (Workspace › Run Project Commands shows and confirms it) |
| `pane.list` | `workspace?` | `[PaneInfo]` |
| `pane.split` | `pane?` (to split from; a pane split off a terminal pane, terminal or browser, records it as its `openedBy`, as do `pane.open_file`, `files.open` and `browser.open`), `direction` (`right`/`down`), `kind?` (`terminal`/`browser`), `url?`, `cwd?`, `command?`, `focus?` (default true), `ssh?` (host), `remoteCwd?`, `account?` (local terminals) | `PaneInfo` |
| `pane.open_file` | `path` (absolute, existing file), `pane?` (to split from; a preview pane shows the file itself instead), `direction?` (`right`/`down`), `focus?` (default true), `format?` (`markdown`/`diff`/`quicklook`) | `PaneInfo` (kind `preview`); refused (403) on SSH panes' sockets |
| `files.connect` | `url` (`smb://`, `http(s)://` WebDAV or `afp://`; no password) | `{"path"}`: the mounted share's folder on this Mac, after the user clicks Connect in cmds (403 when declined; macOS asks for the password itself). Local socket only (#499) |
| `files.open` | `path` (absolute, existing folder or file), `pane?` (to split from; a files pane shows the folder itself instead), `direction?` (`right`/`down`), `focus?` (default true); `tree?` (true: show the folder tree, from the folder unless the pane's tree already holds it); `host?` (an SSH host: `path` is then a folder there, absolute, `~/…`, relative to the remote home or empty, checked by the listing) | `PaneInfo` (kind `files`, `workingDirectory` = the folder, `remote` = `{host, connected}` on a host; a file's folder is listed with the file selected); refused (403) on SSH panes' sockets. [Files panes](../guide/files.md) |
| `files.compare` | `left`, `right` (absolute folders on this Mac or `HOST:PATH`), `direction?` (`leftToRight`, `rightToLeft`, `both`; default `both`), `delete?` (one-way: plan extra items for the Trash), `conflicts?` (`newer` (default), `left`, `right`, `skip`), `hidden?`, `same?` (also list identical items) | `FolderCompareInfo`. Compares off the main thread (may take a while for large or remote folders); refused on SSH panes' sockets. [Comparing and syncing](../guide/files.md#comparing-and-syncing-folders) |
| `files.sync` | as `files.compare` (without `same`) | `FolderCompareInfo` with `transfer` = the id of the queued sync (nil when there was nothing to do); compares again first. Error when the comparison stopped at the item limit |
| `video.info` | `path` (absolute) | `VideoInfo` `{"path", "duration", "width", "height", "fps"?, "videoCodec"?, "audioCodec"?, "hasAudio", "bytes"}`; local socket only ([Video editing](../guide/video.md)) |
| `video.render` | `edit` ([`VideoEdit`](../guide/video.md#the-edit), object or JSON text, absolute paths), `wait?` (seconds, 0–300, default 0) | `VideoJobStatus` `{"id", "state": "queued"\|"rendering"\|"done"\|"failed"\|"cancelled", "progress", "output", "duration"?, "bytes"?, "error"?, "waitingFor"?}` after waiting up to `wait`; the edit and its files are checked first (`invalidParams`). One render at a time, at most 8 waiting. Local socket only |
| `video.status` | `job`, `wait?` | `VideoJobStatus` (kept an hour after the end) |
| `video.list` / `video.cancel` | – / `job` | `[VideoJobStatus]` / the job, cancelled (a render in progress stops; nothing is written) |
| `transfer.list` | – | `[TransferInfo]`: the transfer queue, oldest first. All `transfer.*` methods: local socket only. [Transfers](../guide/files.md#transfers) |
| `transfer.pause` / `transfer.resume` / `transfer.cancel` / `transfer.retry` | `id` | – (`retry`: a failed or cancelled transfer; else 400) |
| `transfer.clear` | – | – (removes finished transfers) |
| `pane.reconnect` | `pane?` | – (restarts an SSH pane's `ssh`) |
| `pane.focus` | `pane` | – |
| `pane.tag` | `pane?` (a local terminal pane) | `{"pane", "tag"}`: the pane's tag (`t` + 8 hex), made now if it has none. Unlike the `p…` id it stays the same when cmds restarts, and every `pane` parameter takes it; `pane.list` shows it as `tag` (#733) |
| `pane.new_tab` | `pane?` (beside which; from a terminal pane recorded as `openedBy`), `kind?` (`terminal`/`browser`; default: browser for a browser pane or with `url`, else terminal), `url?`, `cwd?` (terminals), `focus?` (default true; without focus a tab joining the group that has the keyboard stays in the background) | `PaneInfo` of the new tab. Not from SSH panes' sockets |
| `pane.move` | `pane`, and one of: `beside` (a pane, in its workspace, also the moved pane's own) with `side?` (`left`/`right`/`top`/`bottom`, default `right`) or `tab: true` (into `beside`'s tab group, right after it; reorders within its own), `workspace` (beside its focused pane; with `beside`, must be that pane's), `newWorkspace: true` (a new workspace after the pane's own; a pane alone in its workspace stays); `focus?` (default true: the pane takes the keyboard and its workspace is shown) | `{"pane", "workspace"}` (where it is now). The pane keeps its id and what runs in it; an emptied workspace closes; zoom is cleared in the workspaces involved (#218). Not from SSH panes' sockets |
| `pane.swap` | `a`, `b` (two panes, in one workspace or two) | – (they exchange places; each workspace keeps the place of its focused pane focused). Not from SSH panes' sockets |
| `pane.close` | `pane`, `openedBy?` (a terminal pane: close only a pane opened from it, else an invalid-params error) | – |
| `pane.send_text` | `pane?`, `text`, `openedBy?` (a terminal pane: type only into a pane opened from it, never into it, else an invalid-params error; `cmds mcp` terminal_send) | `{"commandSeq"}`: the commands that finished in the pane before this text, for `pane.wait_command`'s `after` |
| `pane.wait_command` | `pane?`, `after?`, `timeout?` (seconds, default 600, at most 3600), `openedBy?` (as for `pane.send_text`; `cmds mcp` terminal_wait) | `{seq, exitCode, seconds, finishedAt}` of the next command that finishes in the terminal pane (shell integration, OSC 133;D): after its `after`-th finished command (one already over answers at once), else after the last one so far. `{timedOut: true, seq}` after `timeout`; not found when the pane closes. A pane's last one is also `lastCommand` in `pane.list` |
| `pane.read_text` | `pane?`, `scrollback?` (lines), `openedBy?` (as for `pane.send_text`; `cmds mcp` terminal_read), `withHistory?` | `{"text": ..., "history"?: N}`; `history` (with `scrollback` and `withHistory: true`) is the rows above the screen, 0 on the alternate screen of a full-screen program (#969) |
| `pane.export` | `pane?`, `path` (absolute; its folder must exist), `ansi?` (colours as SGR escape codes), `force?` (replace an existing file) | `{"path", "rows", "lost", "bytes"}`: the whole scrollback and screen of a terminal pane written to a new file with mode 0600 (written beside it and renamed into place; a symlink at `path` is replaced, never written through). Plain text has wrapped lines joined. Read in chunks of rows with other requests handled in between; `rows` = screen rows written, `lost` = rows the scrollback limit dropped before they were read. An existing file without `force`, a relative path or a missing folder: invalid params. Refused (403) on SSH panes' sockets. [Guide](../guide/workspaces-and-panes.md#exporting-the-scrollback) |
| `notify` | `pane?`, `title?`, `body`, `level?` | – (`level`: `info` (default), `success`, `warning` or `error`: the sidebar text's colour and symbol; `error` lights the ring red. A workspace's `notificationLevel` reports it, absent for `info`) |
| `sidebar.set_status` | `workspace?`, `text`, `level?` | – (sets the sidebar text without ringing; `""` clears; `level` as for `notify`) |
| `browser.open` | `pane?` (terminal to split from), `url`, `focus?` (default true), `tab?` (default: Settings › Browser › Open new pages in tabs, on): a new tab of the pane when it is a browser, else of the workspace's browser pane (the first on screen); a split when there is none or with `tab: false`. `reuse?` (MCP `browser_open` sends it): from a terminal pane, a page it opened before is loaded again in that tab instead (same address, fragment ignored; not after the user typed an address there), and beyond 10 such tabs its oldest background ones close. `profile?`: the login profile (`""`: the shared data; default: the asking pane's, `PaneInfo.profile`) | `PaneInfo` |
| `browser.profile` | `pane?` (a browser or local terminal pane), `profile?` (a name of at most 64 characters, created when first used; `""`: the shared data; absent: just reads), `openedBy?` (a terminal pane: only itself or a pane opened from it, else invalid params; `cmds mcp` browser_profile) | `{"pane", "profile"?, "profiles"}`: a browser pane moved to another profile loads its page again there; a terminal's is the profile of the pages opened from it. [Guide](../guide/workspaces-and-panes.md#login-profiles). Not from SSH panes' sockets |
| `browser.profile_remove` | `profile` | `{"profiles"}`: deletes the profile's cookies and storage; refused (invalid params) while a pane uses it. Not from SSH panes' sockets |
| `browser.navigate` | `pane`, `url` (as typed into the address bar: scheme optional, file paths, `mailto:`/`tel:` go to their app, other text is searched) | `{loaded, url, title}` once the page has loaded or failed, at most 20 s (`loaded` false: `problem` says why, still loading or the load failure shown; a `mailto:`/`tel:` link answers at once; before 0.81 it answered at once with nothing, #743); nothing to load (empty, a URL that does not parse): invalid params. Load failures come later, in `browser.get_url` |
| `browser.eval` | `pane`, `script`, `timeout?` (seconds, default 30, more than 0 and at most 300) | `{"value": ...}` (JSON-serializable result); error 408 when the script has not finished by the timeout. A page that then does not answer at all (a script that never yields, `while (true) {}`) is loaded again in a new web view (back/forward history starts over), and the message says so: `the script did not finish in 30 s; the page stopped responding and was reloaded`. Click, fill and the page tree get the same 30 s deadline |
| `browser.get_url` | `pane` | `{"url", "title", "error"?, "warning"?}`; `warning`: the page uses the shared sign-ins and its site (X, Amazon…) is signed in there for every workspace ([Login profiles](../guide/workspaces-and-panes.md#login-profiles)); page actions (`browser.snapshot_tree`, `click`, `fill`, `upload`, `wait_for`) return it too; `error` (English, e.g. `could not connect to the server (NSURLErrorDomain -1004)`, `the server's certificate is not trusted (NSURLErrorDomain -1202)`, `too many redirects (…)`, `the page's web content process ended unexpectedly`) while the pane shows that the page did not load; `url` is then the page that failed, `title` empty |
| `browser.find` | `pane`, `text`, `backwards?`, `caseSensitive?` | `{"matchFound"}`: WebKit's find from the current match or selection, wrapping; the match is selected and scrolled to (`cmds browser find`) |
| `browser.snapshot` | `pane`, `fullPage?` (the whole page, up to 16384 CSS px tall; taller is an invalid-params error), `selector?` (the first matching element; no match: 404), and one of `device?` (a preset or `WIDTHxHEIGHT`), `devices?` (up to 4, a list or `"a,b"`) or `width?` (+ `height?`, default 900): capture at that size in an off-screen web view that loads the pane's URL again. Other params are refused (invalid params, "unsupported") | `{"png_base64", "images"}`: `png_base64` is the image when there is one (what clients before #169 read; since 0.81 absent with several images, which come only in `images`, #745), `images` = `[{device, width, height, png_base64}]` (`device` null for the pane itself; sizes in CSS px; images are 2× CSS px, 1× above 4096 px tall). With a device size set on the pane the visible page comes at that size, not scaled to the pane. An app before #169 ignores the new params and returns only `png_base64`: clients check for `images` |
| `browser.set_viewport` | `pane`, `device?` (a preset id, `WIDTHxHEIGHT` or `off`) or `width?` + `height?` (CSS pixels, 100–4096), `rotate?` (swap width and height), `userAgent?` (`""` = WebKit's own; without it a new size brings the preset's user agent, custom sizes and `off` WebKit's own), `colorScheme?` (`system` / `light` / `dark`) | `BrowserEmulation`; only what is given changes, no params just reads (`cmds browser device`; [guide](../guide/workspaces-and-panes.md#device-sizes-and-color-scheme)) |
| `browser.set_responsive` | `pane`, `on?` (false: show the page once again), `devices?` (2–4 presets or `WIDTHxHEIGHT`, a list or `"a,b,c"`; default `iphone`, `ipad`, `desktop-1440`), `syncScroll?` (default true). Devices or `syncScroll` alone turn the view on; no params just reads | `{"on", "devices", "syncScroll"}` (`cmds browser responsive`; [guide](../guide/workspaces-and-panes.md#responsive-view)). While it is on, a plain `browser.snapshot` returns one image per frame |
| `browser.watch` | `pane`, `on?` (true: turn on with the default folder), `dir?` (absolute folder; turns on), `remote?` (reload non-local pages too; turns on), `off?` (or `on: false`). No params just reads | `{"on", "folder"?, "remote", "active"?, "error"?}` (`active`: watching now, false while the pane is off screen or its page does not reload, or with `error`: why the pane on screen is not watching, `the folder was removed or moved` (watching resumes when it is back) or `cannot watch the folder`). Default folder: the one watched before, else the workspace's local folder, else a `file://` page's folder; not a folder: invalid params. `cmds browser watch`; [guide](../guide/workspaces-and-panes.md#reload-on-file-changes) |
| `browser.source` | `pane?`, `rendered?` (the DOM now instead of the HTML the server sent), `fetch?` (when the HTML is not in the cache, ask the server again: a GET with the page's cookies; default: answer the DOM with `notCached: true`), `open?` (also show it in a source tab beside the pane) | `{url, source, rendered, notCached?, truncated, length, status?}`; at most 5 MB (`truncated`) |
| `browser.seo` | `pane?`, `open?` (also show the Markdown report in a preview tab), `crawl?` (0–50: linked pages of the same site to check too; `pages` in the result) | `{url, score, checks: [{id, status (fail/warn/info/pass), message}], facts, text}`: checks worst first (JSON-LD items with findings: id `json-ld`, Google's documented rules), `score` = 100 − 15 per fail − 5 per warn, `facts` what the page declares (title, description, canonical, robots, lang, viewport, headings, openGraph, images, links, structured data, robots.txt…), `text` the CLI's lines (with JSON-LD, the last one points to Google's Rich Results Test) |
| `browser.console` | `pane`, `level?` (`debug`/`log`/`info`/`warn`/`error`: that and more severe), `since?` (entries with a larger `seq`), `limit?` (the newest that many), `clear?` (empty after answering), `show?` (open (true) or close (false) the pane's console drawer) | `{"entries": [ConsoleEntry], "dropped", "last"}`: `ConsoleEntry` = `seq`, `level`, `source` (`console`/`error`/`rejection`), `text`, `time`, `url?`, `location?` (`file:line:col` of an error); `dropped` older entries over the cap of 1000; `last` the newest `seq` (pass it as `since` to follow) |
| `browser.network` | `pane`, `failed?`, `resources?`, `since?`, `limit?`, `clear?` | `{"entries": [{seq, kind, method, url, status, error, duration, size, initiator, time, page}], "dropped", "last"}`: fetch and XHR as the page made them (status 0 with `error` when no answer came), plus with `resources` what Resource Timing saw. The last 500 per pane, from the start of each page |
| `browser.snapshot_tree` | `pane`, `selector?` (start there), `maxNodes?` (≤ 2000) | `{"nodes": [{ref, role, name?, value?, level?, checked?, disabled?, url?, children?}], "text", "title", "url", "truncated", "count"}`; `text` is the compact form (`- button "Go" [ref=e3]`). Refs stay valid until the page navigates |
| `browser.click` | `pane`, `ref` or `selector` | `{"ref", "tag", "fileDialog"?}`; `fileDialog: true`: the click opened a file dialog, which cmds closed (use `browser.upload`); 404 when nothing matches or the ref is gone, -32602 for a disabled element or an invalid selector |
| `browser.upload` | `pane`, `ref` or `selector`, `files` (`[{name, type?, data}]`, data in base64; at most 10, 20 MB together), `via` (`auto` default, `chooser`, `drop`), `openedBy` (required: the terminal pane that opened `pane`, else 403) | `{"ref", "mode": "chooser"\|"input"\|"drop", "files"}`; `chooser`: cmds clicked the element and answered the page's file dialog with copies of the files (`<support dir>/upload-staging`, removed with the pane); `input`: no dialog opened and the field was set directly; 409 when `via: chooser` opened no dialog within 3 s. The caller reads the files (the CLI and `cmds mcp` refuse secret paths); each upload goes to `uploads.log` and the sidebar text |
| `browser.sign_in` | `pane`, `openedBy` (the terminal pane that opened it; required) | `{site, submitted}` after the user allowed it in a sheet, picked the account and confirmed with Touch ID: the saved password is filled and the form sent, never returned. 403 when the pane was not opened from `openedBy` or the user denied it (or did not answer within two minutes), 404 without a saved password for the site, 409 when the pane is not on screen, the page is not https (or http on localhost) or has no sign-in form. Noted in `<support dir>/signins.log`. Refused (403) on SSH panes' sockets. [Passwords](../guide/workspaces-and-panes.md#passwords) (#510) |
| `browser.fill` | `pane`, `ref` or `selector`, `value` | `{"ref", "value"}` (checkboxes: `checked`); sends `input` and `change` |
| `browser.point` | `pane`, `prompt?` (what to click, shown to the user; cut to 300 characters), `timeout?` (seconds, default 120, 1–600) | `{"element", "url", "title", "text"}` once the user clicks an element (`element`: tag, selector, html, text, label, rect, viewport, styles, framework, components, source, frame). Shows the pane without moving the keyboard and lights its ring. Error 409 when the user cancels (Cancel, another page, a new pick), 408 after the timeout |
| `browser.wait_for` | `pane`, `selector` or `text`, `timeout?` (seconds, default 5, 0–60; 0 checks once) | `{"found": true, "ref", "elapsed"}` (ms); error 408 after the timeout. When the page navigates meanwhile, it keeps waiting on the new page |
| `events.subscribe` | – | `{"subscribed": true}`, then events (below) on the same connection |
| `debug.preview_snapshot` | `pane` (a preview pane) | `{"png_base64", "loads"}` (loads of the file so far); DEBUG builds only, for tests ([testing.md](../internals/testing.md#isolated-instances)) |
| `debug.show_settings` | `tab?` (`general`, `browser`, `sidebar`, `agents`, `menuBar`, `assistant`, `updates`) | `{"window"}` (window number); opens cmds › Settings… (on that tab); DEBUG builds only, for tests |
| `debug.assistant` | `action?` (`state` default, `on` with `mute?` / `style?` (`jarvis`/`quiet`) / `offscreen?` (the HUD and idle orb are never put on screen), `off`, `pause`, `resume`, `hotkey`, `hear` with `text`, `key` / `click` with `key` or `button` `confirm`/`cancel`), `snapshot?` | `{"on", "unlock", "phase", "transcript", "answer", "spoken", "pending": {"kind", "workspace", "pane", "text", "confirmation", "reasons"}?, "hud": {…texts}, "hudVisible", "microphone", "confirmationKeys", "window", "frame", "png_base64"?}`: the voice assistant (#243, macOS 26) with text instead of the microphone (`on` never starts it); `hear` goes through the same addressing as speech; DEBUG builds only, for tests ([testing.md](../internals/testing.md#isolated-instances)) |
| `debug.point` | `pane` (a browser pane), `action` (`start` / `cancel` / `send`), `text` | `{"pointing", "composer", "element", "notice"}`: Point at Element without the mouse (the pick is made with page events from `browser.eval`); DEBUG builds only, for tests |
| `debug.sidebar_row` | `workspace` | `{"branch", "branchToolTip", "notification", "png_base64"}`: a workspace's sidebar row (its branch line with the change, overlap and pull request badges, the line's tooltip, the notification text as shown, the row drawn); DEBUG builds only, for tests |
| `debug.pull_requests` | – | `{"<worktree>|<branch>": {"badge", "running", "resting"}}`: what the sidebar's pull request monitor last got; DEBUG builds only, for tests |
| `debug.page_snapshot` | `pane`, `size?` | `{png_base64}`: the picture a phone gets for `requestFile` with `snapshot` (`pane`, the default, or `iphone` / `ipad` / `desktop-1440`), taken off screen; DEBUG builds only, for tests |
| `debug.sidebar_width` | `width`? | `{width, fitting, minimum, maximum}`: the sidebar's width after moving its edge to `width` (omitted: as it is), the narrowest its content allows and its limits; DEBUG builds only, for tests |
| `debug.open_link` | `pane`, `link` | `{handled}`: a ⌘-click on `link` in a terminal pane as libghostty reports it (no click, nothing brought forward); DEBUG builds only, for tests |
| `debug.key_equivalent` | `keys` | `{handled, item}`: a synthesized key event handed to the main menu (no window brought forward) and the item that fired (arrow keys with their key codes and function flag, as from a keyboard); DEBUG builds only, for tests |
| `debug.divider` | `direction`, `press`? | `{enabled, ratio}`: whether Pane › Move Divider for `direction` (left/right/up/down) is available and the divider's share; `press: true` runs it first (#919). DEBUG builds only, for tests |
| `debug.workspace_env` | `workspace`, `text` | Sets the workspace's variables from `NAME=value` lines as Save in Workspace › Environment Variables… would; returns what `workspace.env` does. DEBUG builds only, for tests |
| `debug.project_confirm` | `workspace` | `{"path"}`: confirms the workspace's `.cmds.json` as Run in Workspace › Run Project Commands would; DEBUG builds only, for tests |
| `debug.browser` | `pane` (a browser pane) | `{"indicator", "indicatorToolTip", "webViewFrame", "webViewSize", "scale", "pageZoom", "appearance", "menu", "png_base64"}`: the toolbar's width and breakpoint text, the web view's frame, the device menu's items and the pane drawn without its page; DEBUG builds only, for tests |
| `debug.close_alert` | `id?` | `{"worktree": null}` when closing the workspace from the sidebar does not ask about a worktree, else `{"worktree", "text", "buttons"}` (the alert, not shown); DEBUG builds only, for tests |
| `debug.pane_drag` | `pane`, and `target` (a pane on screen) with `zone?` (`left`/`right`/`top`/`bottom`/`center`), or `row` (a workspace id: its sidebar row), or `outside: true` | `{"state": {"workspace", "inWindow", "focused", "frame"?, "grip", "grid"?, "firstResponder"?}, "dropTarget"?, "side"?, "highlight"?}`: drops the pane as a drag of its grip would (#218); without a target only reports; DEBUG builds only, for tests ([testing.md](../internals/testing.md#isolated-instances)) |
| `debug.schedule_clock` | `offset` (seconds), `wake?`, `capture?` | `{"now", "notifications"}`: moves the schedule runner's clock by `offset` (a simulated sleep) and checks what fell due; `wake: true` also notes a wake at that time (missed runs then say "the Mac was asleep"); `capture: true` keeps schedule and pane (`cmds notify`) notifications in `notifications` instead of showing them. DEBUG builds only, for tests |
| `debug.keep_awake` | `prevent_idle?` | `{"prevent_idle", "schedule_assertion", "summary"}`: sets cmds › Prevent Idle Sleep (kept in memory by an isolated instance) and says which idle-sleep assertion the schedules hold (#498), or null. DEBUG builds only, for tests |
| `debug.shared_signin_site` | `name`, `domain`, `cookie` | A local site treated as signed in when it has `cookie` in the shared data (like X's `auth_token`); DEBUG builds only, for tests |
| `debug.browser_notice` | `pane`, `move?` | `{notice, profile}`: the browser pane's notice text; `move: true` presses its **Use This Workspace's Profile**; DEBUG builds only, for tests |
| `agent.resume_notes` | `pane?` | `{sessions: [{pane, sessionID, cutOff, jobs, note}]}`: per remembered local Claude Code session, what it would be told if cmds restarted now with Resume Always (`note` null: nothing), from its transcript; read only |
| `debug.account_switch_finish` | `pane`, `to`, `from?` | `{account}`: the last step of an account switch for `pane` once Claude Code has quit (resume its session under `to`, then tell it to go on), as after a real limit; DEBUG builds only, for tests |
| `debug.block_main` | `seconds` (1–120) | Replies, then holds the main thread that long, as a hang would (`HangWatchdog`); DEBUG builds only, for tests |
| `debug.drop_agent_usage` | `pane` | `{session}`: drops the pane's agent usage as an old report without a pid does (the pane keeps its remembered session); DEBUG builds only, for tests |
| `debug.schedule_run_now_notice` | `id` | Runs the schedule as **Run Now** on its missed notification does; DEBUG builds only, for tests |

## Events

After `events.subscribe` the server pushes one object per line, `{"event": <name>, "params": {…}}`, until the
connection closes:

| Event | Params |
|---|---|
| `workspaces.changed` | `workspaces`: `[WorkspaceInfo]` (workspaces added, removed or reordered, selection changed, a pane moved between workspaces) |
| `workspace.changed` | `workspace` (id), `info`: `WorkspaceInfo` |
| `pane.changed` | `workspace`, `pane` (ids), `info`: `PaneInfo` |
| `notification` | `workspace`, `pane`, `title` (or `null`), `body` |
| `schedule.changed` | `id?` (one schedule added, changed or removed; absent: several). Re-read with `schedule.list` |
| `schedule.run` | `run`: `ScheduleRun` (started, moved to another state, or ended) |

CPU/memory and agent-usage updates do not produce events (they would fire every few seconds); poll `system.stats` /
`agent.list` instead. `cmds events` prints the stream.

## Types

The Swift definitions are in `Packages/CmdsCore/Sources/CmdsCore` (`Models.swift`, `AgentUsage.swift`,
`SystemStats.swift`, `KeepAwake.swift`). Unknown keys are ignored; optional fields are omitted when absent.

- `WorkspaceInfo` (also used by events and the sync protocol) = `id`, `title`, `selected`, `gitBranch?`, `gitSummary?`
  (`{changes, ahead?, behind?, upstream?}`: uncommitted paths and commits ahead / behind the upstream of a local
  repository, read every 15 s at most), `pullRequest?` (`{number, state (open/draft/merged/closed), url?, passed,
  failed, pending}`: the branch's pull request and its checks, from the GitHub CLI), `gitOverlaps?` (`[{workspaces,
  files, count}]`: other worktrees of the same repository that changed some of the same files, with their workspace ids;
  at most 20 files listed, `count` all), `workingDirectory?`, `ports`, `notificationText?`, `attention`, `panes`
  (`[PaneInfo]`), `layout?` (split tree), `group?` (its sidebar group, #525; a group's workspaces are next to each other in the list) and `groupCollapsed?` (true while that group is collapsed), and optional `cpuPercent` (100 = one core), `memoryBytes` (physical
  footprint), `remoteHost` (while the focused pane is an SSH pane), `worktree` = `{path, branch, base}` (the git
  worktree cmds created the workspace in; never for worktrees made otherwise).
- `PaneInfo` = `id`, `kind` (`terminal` / `browser` / `preview` / `files`), `title`, `focused`, `attention`,
  `workingDirectory?` (files: the listed folder), `url?` (browser), `file?` (preview: absolute path), `remote?` =
  `{host, connected, branch?}` (SSH panes; files panes on a host, `connected` false until it was listed, e.g. after a
  relaunch), `agent?` (`AgentUsage`), `account?` (the Claude account the pane's Claude Code runs under), `openedBy?`
  (panes split off a terminal pane named in the request, terminal panes too since #171: that terminal; kept across a
  relaunch), `tabs?` (the pane's tab group in tab order, itself included; absent when it is no tab), `background?` (true
  for a tab that is not shown; `layout` has only the shown tab of each group), `suspended?` (a browser tab whose page
  was unloaded to save memory), `progress?` = `{state (normal/error/indeterminate/paused), percent?}` (a terminal
  program's OSC 9;4 report; gone after 15 s without an update).
- `TransferInfo` = `id`, `mode` (`copy`/`move`, `save`: the upload of an edited file over the server's file, with
  `sources` the edited copy, or `sync`: `sources[0]` is the left folder, `destination` the right one, with
  `direction` and `trashed`, the extra items moved to the Trash), `state` (`queued`, `running`, `paused`, `waiting`, `done`,
  `failed`, `cancelled`), `sources` and `destination` (`HOST:PATH` on SSH hosts, else paths), `itemsDone`,
  `itemsTotal`, `bytesDone`, `bytesTotal`, `current?` (the file being written), `error?` (why the whole transfer
  stopped, e.g. the connection), `asking?` (a name conflict waiting for an answer in the app), `copied`, `moved`,
  `skipped`, `failed` (counts of the log) and `failures` (`[{path, message}]`, the first 50).
- `FolderCompareInfo` = `left`, `right` (as compared; remote folders absolute), `direction`, `truncated` (the
  comparison stopped at 50 000 items and cannot be synced), `itemsRead`, `entries`, `summary` (`toRight`, `toLeft`,
  `trashLeft`, `trashRight`, `unsettled` conflicts) and `transfer?`. Each entry: `path` (relative), `status`
  (`leftOnly`, `rightOnly`, `modified`, `same`, `skipped` (a symbolic link or special file, never synced),
  `unreadable` (with `error`)), `left?` / `right?` (`kind` `file`/`folder`/`symlink`/`other`, `size?`, `modified?`
  in seconds since 1970), `newer?` (`left`/`right`), `action?` (`toRight`, `toLeft`, `trashLeft`, `trashRight`) and
  `conflict` (two-way: modified on a side, which one is not known).
- `SystemStats` = `cpuPercent` (0–100, all cores), `memoryUsedBytes`, `memoryTotalBytes`, `memoryPressure` (1 normal,
  2 warning, 4 critical; optional), `swapUsedBytes`, `swapTotalBytes` (optional; omitted by apps before #193).
- `ProcessEntry` = `pid`, `name`, `command?` (executable and arguments, cut at 300 characters), `pane?`, `workspace`,
  `memoryBytes` (physical footprint), `cpuPercent?` (100 = one core), `started` (seconds since 1970, µs precision),
  `leftover?` (`true` when its pane or workspace no longer exists, or it is older than the app; omitted otherwise).
- `AgentUsage` = `agent` (`claude`/`codex`/`other`), `updatedAt`, `limits` and optional `model`, `effort`,
  `sessionID`, `contextUsedPercent`, `contextTokens`, `contextWindow`, `contextOver200k`, `costUSD`,
  `sessionDurationMs`, `apiDurationMs`, `linesAdded`, `linesRemoved`, `cacheHitRatio` (0–1), `cacheWarm`,
  `inputTokens`, `cachedInputTokens`, `outputTokens`, `reasoningTokens`, `plan`, `stale` (only when true).
- `UsageLimit` = `id` (`five_hour`, `seven_day`, `spend`, …), `usedPercent`, optional `resetsAt`, `windowMinutes`,
  `usedUSD`, `limitUSD`, `period`. `AgentLimits` = `agent`, `limits`, `plan?`, `updatedAt`.
- `Schedule` = `id` (`s` + 8 hex digits), `name`, `enabled`, `trigger`, `action`, `late`, `notify`, `warn` (the
  "starts in 1 minute" notice; absent = true), `until?` (the end date of a repeating schedule, #750: the exclusive end
  instant, the start of the day after the last day it runs; epoch seconds when stored, an ISO 8601 date-time or epoch
  seconds as input; no firing at or after it, and the schedule then turns off and is kept; `untilInPast` /
  `untilOnOneShot` when it has passed or the trigger fires once; older builds ignore it), `origin`, `createdAt`, `nextFireAt?`, `lastDueAt?` (the last firing
  handled; a repeating limit trigger never fires the same reset twice). `trigger`: `{"type": "once", "at"}`,
  `{"type": "weekly", "weekdays": ["mon"…"sun"], "times": ["09:00"], "timeZone"?}` (no zone: the Mac's),
  `{"type": "limitReset", "account", "delay", "repeats"?}` (seconds, 0–3600; `repeats`: every time a limit of the
  account resets, else once), `{"type": "codexLimitReset", "delay", "repeats"?}` (Codex's limit: the latest reset of
  a window at 100 % in its session files), `{"type": "interval", "every", "from"}` (seconds, 300–604800; fires at
  `from + k × every`; files with one are version 3). `action`: `{"type": "startWorkspace", "cwd", "title"?, "account"?` (name or
  `auto`), `"command"?, "prompt"?, "group"?}` (`group`: the sidebar group the new workspace joins); `{"type": "continueSession", "agent": "claude"|"codex", "sessionID", "cwd"?,
  "account"?, "prompt", "pane"?, "paneTag"?}` (`pane`, input only: the pane to use when several hold the session,
  stored as that pane's tag `paneTag`; without it, or when that pane no longer holds the session, such a run is skipped
  with `ambiguousSession`; no `account` for Codex); or `{"type": "sendText",
  "target": {"tag"} | {"workspace"}, "text", "to": "shell"|"agent"}` (`tag`: `t` + 8 hex digits, a pane's tag kept in
  `session.json`; `workspace`: the only terminal pane of the workspace with that title). `late`:
  `{"type": "skip"}` or `{"type": "runIfWithin", "seconds"}` (default 21600 for `once`/`limitReset`, 900 for
  `weekly`). `notify`: `failures` (default), `always`, `never`. `origin`: `{"type": "app"}` or
  `{"type": "api", "pane"?}`. The same format is stored in `schedules.json`, whose `version` is 1 while it holds
  only schedules that cmds 0.6 can run, else 2 (`sendText`, Codex, `codexLimitReset`, `repeats`): a cmds that knows
  an older version opens it read only.
- `ScheduleRun` = `id` (`r` + 8 hex digits), `scheduleID`, `scheduleName`, `cause` (`scheduled`/`catchUp`/`manual`),
  `dueAt`, `startedAt`, `endedAt?`, `state` (active: `waitingForAccount`, `waitingForPane`, `typing`,
  `waitingForAgent`, `confirming`; ended: `succeeded`, `failed`, `skipped`, `missed`, `cancelled`), `reason?` (a code
  such as `confirmed`, `unconfirmed`, `commandTyped`, `otherProgram`, `agentBusy`, `inputBoxNotFound`,
  `paneNotFound`, `ambiguousTarget`, `notCodex`, `skippedByUser`, `missed`; `cmds schedule history` prints its
  English text), `workspace?`, `pane?`, `account?`.
- `BrowserEmulation` (result of `browser.set_viewport`) = `device` (preset id, kept after rotating; `null` for a
  custom size or none), `width`, `height` (CSS pixels; `null` when the page fills the pane), `userAgent` (`null` =
  WebKit's own), `colorScheme` (`system` / `light` / `dark`), `scale` (what the page is shown at, 1 when it fits).
  Presets: `iphone-se` 375×667, `iphone` 393×852, `iphone-pro-max` 440×956, `pixel` 412×915, `ipad` 820×1180,
  `ipad-landscape` 1180×820, `desktop-1280` 1280×800, `desktop-1440` 1440×900, `desktop-1920` 1920×1080
  (`cmds --json browser device --list` adds their pixel ratio and user agent; `DevicePreset` in CmdsCore).
- Dates are Unix epoch seconds (decoding also takes milliseconds and ISO 8601); unknown agent names decode as
  `other`, malformed fields are dropped instead of failing.
