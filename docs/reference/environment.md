# Environment variables and launch arguments

> Every `CMDS_*` variable cmds sets or reads, plus the test switches and launch arguments of both apps.

Names are defined in `CmdsEnv` (`Packages/CmdsCore/Sources/CmdsCore/RPC.swift`) unless noted.

## Set by cmds in every terminal

| Variable | Value |
|---|---|
| `CMDS_SOCKET_PATH` | Absolute path of the app's API socket ([api.md](api.md#socket)). |
| `CMDS_WORKSPACE_ID` | Id of the workspace the pane was opened in (`w1`, …). A pane [moved](../guide/workspaces-and-panes.md#moving-panes) to another workspace keeps it, so the CLI and `cmds mcp` look up the workspace their `CMDS_PANE_ID` is in now and use this only when the app cannot tell. |
| `CMDS_PANE_ID` | Id of the pane itself (`p1`, …). The CLI sends it so commands act on *this* pane even when another one is focused. Ids are reassigned when cmds restarts. |
| `CMDS_SUPPORT_DIR` | Only in terminals of an isolated instance: the resolved absolute support directory, so the CLI there talks to that instance. |
| `PATH` | The bundled CLI's directory (`cmds.app/Contents/Resources/bin`) comes first, so `cmds` is on `PATH`. Login shells run `path_helper`, which puts the system paths (with `/usr/local/bin`, where Install Command Line Tool links `cmds`) ahead of it. |
| `CMDS_CLI_PATH` | The bundled CLI of the app that opened the terminal. Another `cmds` started there (the installed one, a link into `/Applications/cmds.app`) runs this one instead, so the CLI, hooks and `cmds mcp` always match the app that opened the terminal, also for a second copy of the app or a Debug build. `CMDS_CLI_HANDOFF=1` marks the CLI it ran, so a handoff never repeats. |
| `CLAUDE_CONFIG_DIR` | Only in panes opened with a Claude account (`cmds new --account`, [Several Claude accounts](../guide/ai-agents.md#several-claude-accounts)): the account's config directory, absolute. |
| `TERM`, `TERM_PROGRAM` | `xterm-ghostty`, `ghostty` (set by libghostty): programs treat the pane like Ghostty. |

## Set on the server in SSH panes

Exported by the bootstrap command of an SSH pane ([internals/ssh.md](../internals/ssh.md#how-it-works)).

| Variable | Value |
|---|---|
| `CMDS_SOCKET_PATH` | The forwarded socket on the server (`/tmp/cmds-<random>.sock`). Unset, with a warning, when the server refused the forward. |
| `CMDS_PANE_ID`, `CMDS_WORKSPACE_ID` | Ids of the SSH pane and its workspace. |
| `CMDS_REMOTE_CWD` | Directory to start in; consumed and unset by the bootstrap. |
| `TERM` | `xterm-256color` when the server has no `xterm-ghostty` terminfo. |

`cmds-remote.sh` also reads `CMDS_TRANSPORT` (`python3`, `socat` or `nc`) to force how it talks to the socket;
by default it uses the first of those that exists.

## Read by the `cmds` CLI

Socket resolution, first match wins: `--socket PATH`, then `$CMDS_SUPPORT_DIR/cmds.sock`, then `$CMDS_SOCKET_PATH`,
then `~/Library/Application Support/cmds/cmds.sock` (`…/cmds-dev/cmds.sock` for the CLI bundled in a Debug build,
#247). `CMDS_PANE_ID` / `CMDS_WORKSPACE_ID` are the default targets
([cli.md](cli.md#targeting)).

## App switches (isolated and test instances)

Launch the binary directly (`build/dd/Build/Products/Debug/cmds.app/Contents/MacOS/cmds`); `open` does not pass the
environment reliably. How to use them together: [internals/testing.md](../internals/testing.md#isolated-instances).

| Variable | Effect |
|---|---|
| `CMDS_SUPPORT_DIR=<dir>` | Replaces `~/Library/Application Support/cmds` (`session.json`, `agent-history.json`, `sync-devices.json`, `claude-accounts.json`, `cmds.sock`, sync settings) and wins over an inherited `CMDS_SOCKET_PATH`. The instance also uses its own keychain items for the sync identity, keeps settings (language, keep-awake, resume mode, compact sidebar, sync switches) in memory and others in a suite of its own, counts its workspaces and panes for itself (#1298), leaves the saved window frames alone, never activates itself on launch and never runs `pmset` with privileges. |
| `CMDS_SYNC_DISABLED=1` | Do not start the iOS sync server (no Bonjour advert, no port, no Bluetooth). |
| `CMDS_SYNC_PORT=<port>` | Sync listen port instead of `47823`; unlike the default it never falls back to another port when taken. |
| `CMDS_SYNC_NO_BONJOUR=1` | Run the sync server without the Bonjour advert, so no phone discovers the instance. |
| `CMDS_SYNC_NO_BLUETOOTH=1` | No Bluetooth peripheral (no advertising, no L2CAP channel). Use it for every test instance that does not test Bluetooth. |
| `CMDS_SYNC_REMOTE_SSH_CONFIG=<file>` | Isolated instances only: remote access via SSH runs `ssh -F <file>`, so a test never reads `~/.ssh`. |
| `CMDS_FILES_SSH_CONFIG=<file>` | Isolated instances only: files panes on SSH hosts run `ssh -F <file>` (and New Remote Files Pane… offers no hosts from `~/.ssh/config`), so a test never reads `~/.ssh`. |
| `CMDS_DEBUG_SLOW_ARGUMENTS=NAME:SECONDS` | DEBUG builds only: macOS seems to take that long to tell the start arguments of every program of that name, e.g. `bash:20` (#1291). |
| `CMDS_DEBUG_SLOW_RECORDS=FILE` | DEBUG builds only: while FILE holds a number, macOS seems to take that many seconds for every process record (#1301). |
| `CMDS_SYNC_TEST_PAIRING=1` | DEBUG builds with `CMDS_SUPPORT_DIR` only: listen on 127.0.0.1 only, keep pairing open without the window and write the pairing QR payload to `$CMDS_SUPPORT_DIR/sync-test-pairing.txt` (0600). |
| `CMDS_SYNC_TEST_PAIRING=lan` | The same, but listening on the network and with this Mac's LAN address in the payload, so a real iPhone can pair with the isolated instance (#500). The firewall may ask about the Debug app once. |
| `CMDS_SIDEBAR_COMPACT=1` | Isolated instances only (they never read the saved `UserDefaults` key `SidebarCompact`): start with the compact sidebar. |
| `CMDS_AGENT_RESUME=ask\|always\|never` | Isolated instances only: initial "Resume Agent Sessions on Launch" mode (default `ask`). |

Mac launch argument: `-AppleLanguages '(ja)'` or `'(en)'` starts the app in that language
([internals/localization.md](../internals/localization.md#choosing-the-language)).

## Test suites

| Variable | Used by |
|---|---|
| `CMDS_ASSISTANT_E2E_PAIRING=<file>` | `SyncAssistantE2ETests` (CmdsCore): asking the assistant from a phone against an isolated instance started with `CMDS_SYNC_TEST_PAIRING=1` on macOS 26 or later (driven with `debug.assistant`, muted and off screen). |
| `CMDS_RELAY_E2E_PAIRING=<file>` | `SyncRelayTests` (CmdsCore): pairs through the Bluetooth relay against an isolated instance started with `CMDS_SYNC_TEST_PAIRING=1`. |
| `CMDS_SCROLLBACK_E2E_PAIRING=<file>` | `SyncScrollbackTests` (CmdsCore): `requestScrollback` and the history stream (`scrollbackStream`) against an isolated instance started with `CMDS_SYNC_TEST_PAIRING=1`, in workspaces the tests create through that instance's socket. |
| `CMDS_SSH_E2E_DIR`, `CMDS_SSH_E2E_PORT`, `CMDS_SSH_E2E_PAIRING`, `CMDS_SSH_E2E_RELAY_PORT` | `SSHTunnelTests` (CmdsSSH): end-to-end remote access through a throwaway sshd. |
| `CMDS_UI_SCRIPT` | `DeviceDriverTests` (iOS UI test target `CmdsDeviceDriver`); pass it to `xcodebuild` as `TEST_RUNNER_CMDS_UI_SCRIPT=…`. Output lines start with `CMDS_UI_STEP`, `CMDS_UI_VALUE`, `CMDS_UI_DUMP_BEGIN` / `CMDS_UI_DUMP_END`. |

Details: [internals/testing.md](../internals/testing.md).

## libghostty harness

`App/Sources/Terminal/Ghostty/GhosttyHarness.swift` is compiled only with
`SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG CMDS_GHOSTTY_HARNESS'`: one window with one terminal surface for testing
the engine. `CMDS_HARNESS_SEND` (or `CMDS_HARNESS_SEND_FILE`) sends text after 1.5 s, `CMDS_HARNESS_TYPE_FILE` types
a file's text after 2.5 s (`\e \n \r \t \xNN` decoded), `CMDS_HARNESS_ACTION` (e.g. `scroll_page_lines:-2`) runs a
libghostty binding action after 3 s, `CMDS_HARNESS_DUMP=<path>` writes the cursor position and visible lines after
3.5 s.

## iOS companion launch arguments

| Argument | Effect |
|---|---|
| `-mock` | Run against built-in demo data (no Mac needed; also "Try with demo data" on the connect screen). |
| `-mockFullScreenTUI` | With `-mock`: the Claude pane shows a large full-screen TUI (used by `TerminalScreenTests`). |
| `-mockStreamOutput` | With `-mock`: the dotfiles pane prints a numbered line five times a second into a full scrollback (every 30 lines it drops its oldest rows and resets the stream, more often than a Mac, which follows a pruned scrollback; used by `TerminalScreenTests`). |
| `-mockJapanese` | With `-mock`: the dotfiles pane shows rows with Japanese (wide) characters, a small table and the cursor after Japanese text, to check the layout on the cell grid (#115). |
| `-mockLongChat` | With `-mock`: the Claude pane's chat is longer than one page, so Show Earlier loads pages (used by `ChatTests`, #997). |
| `-mockSilentChat` | With `-mock`: the Mac answers a chat message only after 20 s, and the phone waits 2 s instead of 30 (used by `ChatTests`, #1281). |
| `-mockToolStates` | With `-mock`: the chat has a tool that runs, one that failed and one with a shortened result, with times (used by `ChatTests`, #1283). |
| `-mockOwnAnswer` | With `-mock`: a chat message is answered with a question that also takes an own answer (used by `ChatTests`, #1282). |
| `-mockSlowFiles` | With `-mock`: preview panes' files take 2.5 s to arrive (the demo Mac, like a Mac, sends one file at a time; used by `PreviewFileTests`, #1007). |
| `-mockAccounts` | With `-mock`: the agent pane runs under the Claude account "work", which is at a limit for 2 h 10 min (the workspace row shows `@work` and when it resets, #112). |
| `-mockNoHistoryStream` | With `-mock`: the demo Mac answers like cmds 0.3.0, without streaming the rows that scroll off a screen (`scrollbackStream`). |
| `-mockNoSchedules` | With `-mock`: the demo Mac sends an empty schedules list (the empty state of ⋯ › Schedules). |
| `-mockScheduleActionFails` | With `-mock`: the demo Mac refuses every Run Now and on/off (the error alert, #497). |
| `-mockShowSchedules YES` | Opens ⋯ › Schedules at launch (screenshots; with `-mock` it shows the demo schedules, #45). |
| `-mockPane <id>` | Selects that pane of the workspace opened at launch (with `-mockWorkspace`; e.g. `-mockWorkspace w-report -mockPane p-files` for the demo files pane). |
| `-mockNoFilesBrowse` | With `-mock`: the demo Mac does not list folders of files panes (`filesBrowse`); the files pane shows its path only. |
| `-mockShowHiddenFiles` | With `-mock`: the demo files pane lists hidden items. |
| `-uiTestProbes` | Adds the accessibility elements `terminalRows` (all rows of the open terminal, earlier output first) and `terminalViewport` (the rows on screen), for UI tests. |
| `-noNotify` | Do not post local notifications. |
| `-cmdsTransport auto\|network\|bluetooth\|ssh` | Debug builds only: force one connection path ([internals/testing.md](../internals/testing.md#testing-sync-on-a-device)). |
