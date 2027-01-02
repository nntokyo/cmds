# Testing

> How to test cmds without disturbing the instance and phone in use: unit tests, isolated Mac instances, sync tests,
> device and UI tests, and the limits for heavy jobs.

## Ground rules

- **Never test against the cmds instance you work in, or the phone you use.** Start an isolated instance
  ([below](#isolated-instances)) and use a test device or the simulator.
- Never type into (`cmds send`) or close panes and workspaces your test did not create: someone may be working in
  them, also from the iPhone. Create a dedicated workspace with `cmds new` and use the ids it returns.
- Stop what the test started (instances, servers, sshd, simulators) when done.

## Mail

`scripts/mail-test-server.py FOLDER` is a mail server in memory on 127.0.0.1 (IMAP over TLS, SMTP over TLS and with STARTTLS; user and
password `test`). It sends nothing anywhere. An isolated Debug build talks to it with `debug.mail`: `add` an account (`imap`
`localhost:14993`, `smtp` `localhost:14587`, `starttls` `true`), then `check`, `read`, `send`, each with `certificate`, the path of
FOLDER's `certificate.der`. Without it the Mac refuses the server's certificate, which is worth a test of its own.

The pane (#1444): start the instance with `CMDS_TEST_MAIL_CERTIFICATE=` that file. `debug.mail_pane` gives what `pane` shows and does one
thing a person can do. The server's `--mails FOLDER` puts `*.eml` files into the INBOX, for example hostile ones whose addresses lead to a
listener of yours: nothing may reach it before "Load Pictures", and then only pictures. `--count 50000` fills a large folder.

## Machine load

Builds and test runs are heavy (Swift compiler, Xcode, the iOS simulator). On a shared Mac:

- Run at most two heavy jobs (build, test, simulator) at the same time; queue the rest.
- Check `sysctl kern.memorystatus_vm_pressure_level` first (1 = normal). At 4 (critical) start nothing new and wait;
  at 2 (warning) too, unless `memory_pressure -Q` shows at least 40% free (macOS can stay at warning for hours after
  memory was freed; `scripts/ci/run-local.sh` applies the same rule). `cmds stats` shows the same pressure.
- Prefer targeted runs (`swift test --filter …`, `-only-testing:`) over full suites.

## Unit tests

GitHub Actions runs the package tests and String Catalog checks on every pull request; `scripts/ci/run-local.sh` runs
the same jobs here ([ci.md](ci.md)).

| Package | Command | Covers |
|---|---|---|
| `Packages/CmdsCore` | `swift test` (in that directory) | RPC and client, models, agent usage and Claude/Codex parsing, the menu bar lists (`MenuBarSummaryTests`), agents' numbered choices for the menu bar's reply panel (`AgentPromptOptionsTests`), cells per character for the phone's grid (`TerminalCellsTests`), a style's text and background colours as the phone and the reply panel draw them (`TerminalStyleColorsTests`), the widget's file (`WidgetSnapshotTests`), session resume, keep-awake, previews, resource sampling, workspace export bundles, the remote-access policy and helper script (also: `schedule.*` refused on remote sockets), schedules (`ScheduleCalendarTests`: weekly in Tokyo and New York, the DST gap and repeat, a leap day, `limitReset` following a limit, catch-up; `ScheduleRunTimingTests`: every run state, busy / asking / subagent / switch / queued resume, another session or program in the pane, a question before the session starts, runs for one pane taking turns; `PaneReadinessTests`: the one readiness check shared with resuming and account switching; `ScheduleCodableTests` / `ScheduleValidationTests`: file format, lenient decoding, newer versions read only, moving a damaged file aside, history retention, limits), when a failed update check is tried again (`UpdateCheckRetryTests`), from Claude Code's hooks to the decision to type for agents idle for minutes or hours (`IdleAgentDeliveryTests`), when agents are told about the battery (`PowerNoticeTests`: the switch and the level each once, the line, the settings file), the whole sync protocol (codec, pairing, TLS pinning, screens, relays, remote access, status), a Claude Code transcript and a Codex rollout file read as chat items and followed as they grow (`ChatTranscriptTests`, `CodexChatLinesTests`, #593), when the chat may type into Claude Code or Codex (`ChatSendGateTests`), which keys pressed in the chat's conversation go to its message box (`ChatTypeAheadTests`) |
| `Packages/CmdsCore` | `swift test --filter 'SFTP\|FileLocation\|SSHFileCommand\|RemoteEdit\|FolderSync'` | the SFTP codec and client, ssh arguments and failure classification, `HOST:PATH`, the server Trash, the transfer job and queue, editing a server's file (download, save, the conflict answers, upload timing), and comparing and syncing folders (plans, one-way and two-way runs, the Trash, items changed since the comparison, retry) (in-process server, no network) |
| `Packages/CmdsCore` | `swift test --filter 'Assistant\|PaidFeatures'` | the voice assistant (#243): addressing by name and the follow-up window (`AssistantAddressingTests`), Japanese and English commands (`AssistantIntentTests`), which actions a spoken yes may confirm (`AssistantSafetyTests`), finding the workspace and pane, asking back, the status text (`AssistantPlannerTests`), the HUD's state machine (`AssistantMachineTests`), which questions go to Claude with web search, the on-device model's `[[NEEDS_WEB]]` answer and Claude's answer made speakable (`AssistantWebTests`), commands for several sessions, the interpreter's JSON, what goes to it and that its result is only a proposal (`AssistantManySessionsTests`), the voice list and the Personal Voice fallback and notes without its permission (`AssistantVoicesTests`), the paid-feature gate and its free beta (`PaidFeaturesTests`) |
| `Packages/CmdsCore` | `swift test --filter CmdsCLITests` | the CLI's English output, `cmds schedule` argument mapping (`ScheduleCLITests`), the `cmds mcp` server with the app API stubbed (`MCPServerTests`) |
| `Packages/CmdsCore` | `swift test --filter CmdsPasteboardTests` | what a pasteboard offers for Paste in the menus, without asking for its contents (`PasteboardOfferTests`, on private pasteboards) |
| `Packages/CmdsCore` | `swift test --filter CmdsAppKitTests` | which field of a pane gets the keyboard back when the layout is built again (`EditedFieldTests`, in a window that is never shown) |
| `Packages/CmdsSSH` | `swift test` (in that directory; fetches swift-nio-ssh and friends on first run) | the SSH tunnel; the end-to-end part needs a throwaway sshd ([below](#remote-access-via-ssh)) |

The app targets have no unit test target; logic that needs tests lives in CmdsCore.

## Isolated instances

Start a second instance from your build:

```sh
open -g -n --env CMDS_SUPPORT_DIR=/tmp/cmds-test --env CMDS_SYNC_DISABLED=1 build/dd/Build/Products/Debug/cmds.app
cmds --socket /tmp/cmds-test/cmds.sock ls
```

- `CMDS_SUPPORT_DIR` replaces `~/Library/Application Support/cmds` (session.json, sync-devices.json, cmds.sock) and
  wins over an inherited `CMDS_SOCKET_PATH`, so neither the instance nor a CLI given the variable can reach the
  live app. Such an instance neither restores nor saves window frames, the sidebar split or table columns (main
  window, Dashboard, Agent Turns, Schedules, Transfers; #1163): AppKit keeps them in the app's shared defaults domain,
  so its windows open centred. It also does not activate itself on launch (it never takes keyboard focus from the app
  in use). Its terminals get the resolved absolute path.
- Before a release, start it with an empty environment (`env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin open …`):
  `open` hands on the variables of the terminal it runs in, and `GHOSTTY_RESOURCES_DIR` of the cmds in use hid that 0.172.0
  had no terminal resources of its own (#1315).
- Start it with `open -g -n` as above, not by running the binary from a terminal: a binary started that way still
  came to the front once, in front of the app in use. `scripts/upgrade-rehearsal.sh` starts its instance the same way.
- Debug builds are a separate app to macOS (#236): bundle identifier `tokyo.n-n.cmds.dev` (widget
  `tokyo.n-n.cmds.dev.widget`), named "cmds Dev", URL scheme `cmds-dev://`, defaults domain `tokyo.n-n.cmds.dev`.
  So they need their own privacy grants (Screen Recording, Accessibility, Full Disk Access, …: grant them to the
  Debug build when a test needs them) and can never take over the grants, `cmds://` handler, default-browser choice
  or widget of the installed release (`tokyo.n-n.cmds`). Without `CMDS_SUPPORT_DIR` a Debug build uses its own
  support folder, `~/Library/Application Support/cmds-dev` (#247: Info.plist key `CMDSSupportFolderName`, set from
  `CMDS_SUPPORT_FOLDER` in `project.yml` for the app, the widget and the bundled CLI): its own `session.json`,
  `cmds.sock`, `widget.json` (the Debug widget reads that one), sync identity (keychain suffix `cmds-dev`) and paired
  devices. It never listens on an inherited `CMDS_SOCKET_PATH`, and its bundled CLI talks to
  `…/cmds-dev/cmds.sock` by default (in a terminal, to the pane's app via `CMDS_SOCKET_PATH`, as always). So a Debug
  build reopened without its environment no longer restores the release's workspaces or resumes its agent sessions;
  Debug builds and isolated instances also tell macOS not to reopen them at login (`disableRelaunchOnLogin`). Still
  start test instances isolated, so each test has its own throwaway folder; remove `cmds-dev` when you launched a
  Debug build without it. When done with a build you launched, `pluginkit -r …/cmds.app/Contents/PlugIns/CmdsWidget.appex` and
  `lsregister -u …/cmds.app` (`/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister`)
  forget it again.
- `CMDS_SYNC_DISABLED=1` skips the iOS sync server (no Bonjour advert, no port). To test sync instead, see
  [below](#sync-against-an-isolated-instance).
- Settings that live in `UserDefaults` (language, keep-awake, resume mode, compact sidebar, sync and Bluetooth switches) are kept in memory only;
  `CMDS_AGENT_RESUME` and `CMDS_SIDEBAR_COMPACT` set their initial values. The lid-close item is disabled.
- cmds › Settings… (terminal font, sidebar text size, zoom) uses its own `UserDefaults` suite
  `tokyo.n-n.cmds.isolated.<first 16 hex digits of SHA-256 of the support directory path>`, read live, so a test can
  change it from outside: `defaults write tokyo.n-n.cmds.isolated.<hash> TerminalFontSize -float 20` (keys:
  `TerminalFontFamily`, `TerminalFontSize`, `SidebarTextSize` small/medium/large, `BrowserPageZoom`,
  `PreviewPageZoom`). `defaults delete` the suite afterwards; an instance whose suite is empty removes it at quit (#1016), so write settings for its next launch only once it has exited. The suite also holds the close confirmation, the workspaces' CPU and memory, the last SSH host, recent shares, MCP registration and silenced status lines (#1298). Workspace and pane numbers are in `next-numbers.json` in the support folder. What macOS itself notes for the bundle identifier (the last folder of an open panel) is still shared. DEBUG builds open the window with
  `cmds rpc debug.show_settings` (→ `{"window"}`, its window number for `screencapture -l`). To check a layout without
  anything on the screen changing, prefer `cmds rpc debug.offscreen_snapshot '{"what": "settings", "tab": "agents"}'`
  or `{"what": "schedule_editor", "schedule": {…a Schedule…}}` (none: a new schedule), or `{"what": "passwords" |
  "profiles", "dark": true}` (the password and login profile managers, in either appearance), or `{"what":
  "menubar_reply", "workspace": "w…", "dark": true, "screenHeight": 770}` (the menu bar's reply panel for that
  workspace, its question's options included, #985; `screenHeight`: as on a screen that tall, #990; `debug.menubar_reply` `open` shows it on screen instead): the window is built and drawn
  off screen in the light appearance, never shown; `png_base64` is the picture and `windowsShown` the number of this
  instance's windows on screen besides the main one (stays 0). `{"tab": "assistant"}`
  picks a tab; the Assistant tab scrolls (at most 540 pt, less on a small screen, #264): `scroll: "top"|"bottom"` or a fraction such as `"0.3"`
  shows its first or last rows, and `snapshot: true` adds `png_base64`, the tab drawn off screen without the toolbar
  (also with the screen locked; transparent background, so composite it on a dark or light colour to view it).
  `debug.window_png {png, background?, look?, frame?, pages?}` (#1129) draws the main window as it is into the file `png` (an absolute path;
  nothing on the screen changes; terminals and the sidebar's material may come out empty, so `background`, a hex
  colour such as `1e1e1e`, `#1E1E1E` or `0x1e1e1e`, default `1e1e1e`, goes under it) and gives `{width, height}`
  (points), `{pixels_wide, pixels_high}` (the PNG) and `app_dark` (the app's own appearance). `look` (`light`, `dark`,
  `system`) chooses that in Settings › General (#1106); the window follows a moment later, so its picture takes a second
  call. `frame: true` adds the title bar with its buttons, `pages: true` the web pages, each from its own snapshot and over
  anything that lies on it (#1410); a page that gives none makes the whole call fail, and the wait for it has no limit. An instance
  started with `CMDS_TERMINAL_MEASURE=1` draws its terminals also while its window is covered, so they are in the picture.
  Check the whole window
  in both appearances with two instances: one started with `--args -NSRequiresAquaSystemAppearance YES` (the app in
  Light; the window itself stays dark, so a colour fixed for the app's appearance shows up there) and one without,
  which is Dark only while macOS is in Dark mode (`app_dark` says which you got).
  `debug.settings_resize {size?: [width, height]}` resizes the hidden Settings window to that content size and
  remembers it like the end of a drag (`SettingsWindowContentSize` in the instance's defaults; delete the suite
  afterwards), selects every tab and returns `{"tabs": [{tab, width, height, scrolls, ambiguous}]}` with the sizes as
  clamped (rows' width, 200 pt, the screen), nothing shown (#597). Once a size is remembered the Assistant tab is that
  tall, not at most 540 pt. Whether the edges resize the window cannot be read from code (AppKit decides from the
  constraints when the pointer reaches an edge; 0.62.0 passed every check above and still did not resize, #600):
  drag an edge of the shown window, with the test instance in front.
  `debug.map_action {pane, index?}` (#852) returns a preview pane's map actions (`text`, `tag`, `line`) and, with `index`,
  sends a DOM click to that `cmds-map-action` link in the page (the path a mouse click takes); read and answer the
  sheet it opens with `debug.close_confirm` (`answer`, `button` 0 = Cancel, 1 = Send). With `order` instead, it clicks that team
  map order link (`orders` lists the page's order ids); its read-only record sheet has one button (0).
  `debug.terminal_key {pane, key?, mods?, release?, reconnect?}` (#919) presses `return`, `tab` or one character in a terminal pane
  through its view's `keyDown`, and with `reconnect` presses the SSH no-answer bar's Reconnect; returns `noAnswerBar`,
  `watching` and `composing`; `compose` holds text as an input method does ("" ends it) and `commit` inserts it (#1305: no real
  input method can be driven like this). A fake `ssh` first in the test instance's `PATH` (a small program in raw mode that echoes until a
  flag file exists) stands for a host that stops answering.
  `debug.paste_check {paste?}` asks the view that has the keyboard whether Paste is possible, as macOS does for its menus and
  shortcuts, and returns the answer and how many milliseconds it took; `paste` pastes there. It needs an instance started with
  `CMDS_TEST_PASTEBOARD=<name>`, a private pasteboard that Paste reads instead of the clipboard (DEBUG, isolated instances only).
  `debug.vt_replay {parts, sizes}` (#1047) writes raw output files into an off-screen libghostty surface (no pane,
  no window shown), each part at its size (`sizes`: columns and rows per part), and returns the screen as the terminal
  corpus's `libghostty.json` holds it (rows and history as `StyledRow`s, the cursor);
  `scripts/vt/read-libghostty-screens.py APP` runs it for every corpus case in an isolated instance.
  `debug.device_pointer {pane, x?, y?, x2?, y2?}` (#861) presses a device live view's picture at pixel (x, y) and
  releases at (x2, y2), as window events through the picture's own mouse handling; returns `takesPointer` and the
  `lastGesture` decided (check the emulator with `adb exec-out screencap -p`).
  `debug.limit_warning` returns the title and body of the last early limit warning (#1434); an isolated instance posts none.
  `debug.title_buttons {width?, press?}` returns the focused pane's title bar buttons as they are now
  (`{"shown": [{title, enabled, on}], "overflow": [titles moved to the … menu], "more": [the … menu's titles, "—" for
  separators], "png_base64", "window_title", "menu_title"}`, the row drawn off screen, #953, and the name in the title bar and in the
  Window menu, #1432); `width` lays them out as if the window left them that
  many points beside the title, without resizing it; `press` clicks the shown button with that title first
  (`performClick`, the button's own action). It refreshes the row itself, so it does not show whether the coalesced
  refresh after an event (a selection change in a files pane) ran: click in the shown window for that.
- Launch the binary directly; `open` does not pass the environment reliably.
- `debug.close_confirm {action?, button?}` (DEBUG builds, #919) runs ⌘W (`pane`) or ⇧⌘W (`workspace`) through the
  menu commands, or answers the question they show (`answer`, `button` 0 = Close, 1 = Cancel); returns the question's
  texts (`sheet`), each pane's `busy` (what makes ⌘W ask) and the lines the quit question would list (`quit`).
- `debug.tab_bar {pane, action?, index?, choose?, width?}` (DEBUG builds) drives the tab bar of `pane`'s group with
  synthesized mouse events through its own handlers: `state` (default), `click`, `middleClick`, `close` (the ×),
  `menu` (the context menu's titles; `choose` runs one — Close Other Tabs over terminals opens a modal alert), `overflow`
  (the ⌄ menu; `choose` shows a tab), `resize {width}`, `suspension {run?}` (each browser tab's hidden / unused
  seconds, `canSuspend`, `fromForm`, `suspended`; `run: true` checks and suspends now), `axPress {index}` /
  `axClose {index}` (VoiceOver's press, or a tab's Close Tab action, on the bar's accessibility child at `index`;
  not ⌄, whose menu would pop up: read it with `overflow`; #919). Returns the tabs, titles, shown and visible range, which have an icon, the focused pane and `accessibility`
  (each child's role, subrole, label, value, help, actions and whether it is on screen). Dragging still needs a real mouse.
- Tab suspension: `defaults write <suite> BrowserSuspendTabsMinutes -int 1`, open two browser tabs, wait two minutes:
  the background one reports `suspended` (in `workspace.list` once suspended; `debug.tab_bar … suspension` shows why
  not) and
  loads again when focused with a fresh history; a page with a changed field, a code editor or a form's answer stays.
- Tabs and Chrome bookmarks: `CMDS_CHROME_FOLDER=/tmp/x/chrome` points the bookmarks bar at a fake Chrome folder
  (`Local State` with `profile.last_used` / `info_cache`, `<profile>/Bookmarks` and/or `AccountBookmarks` with `roots.bookmark_bar` / `other` /
  `synced`). Build groups with `cmds tab`, `cmds browser open` and `cmds pane move --beside P --tab`, check
  `cmds ls` / `PaneInfo.tabs` / `background` after closing, swapping and moving tabs (the focused pane is never a
  background tab), and `tabGroups` in session.json across a relaunch. Without the variable, a Debug build is usually
  refused Chrome's real folder by macOS: Settings › Browser then shows the Full Disk Access note.
- A window that is not on screen (another Space, hidden) is not drawn, so `screencapture` shows nothing. DEBUG
  builds answer `debug.preview_snapshot {pane}` → `{"png_base64", "loads"}` with a picture of a preview pane drawn off
  screen (web content via WKWebView's snapshot; Quick Look's out-of-process view stays blank) and how often it has
  loaded its file (`cmds open page.html`: `loads` must stay put while nothing changes, and go up by one for an append,
  a `touch` and an atomic save, not for a `cat`; Quick Look reading the file used to reload it in a loop; with
  `imageZoom` `bigger` / `smaller` / `actual` / `double` it zooms a picture first, as the View menu or a double-click,
  and adds `magnification` and `fits`, #919; with `pressNotice` it presses the button of the line under the header,
  and the reply adds that line's `notice` text, such as a stopped device live view's, #919; `find` opens the find bar as ⌘F and types the text, `next` `true` / `false`
  goes on or back, `closeFind` is Esc, and the reply adds `find` with `text`, `status` and `keyboard`, #1367), and
  `debug.files_snapshot {pane}` the same for a files pane. DEBUG builds started with `CMDS_DEBUG_DOWNLOADS_DIR=<folder>` save browser downloads there instead of
  `~/Downloads` (#919). `debug.preview_er {pane, …}` drives a Markdown preview's ER diagrams (#878):
  `js` runs in the diagram script's world and returns its result as JSON text; `x`, `y` (page coordinates) with an
  optional `path` [x1, y1, x2, y2, …] (`alt`, `meta`) sends real mouse events to the web view (a click, or a drag);
  `wheel` scrolls there; `undo: true` sends `undo:` up the responder chain as ⌘Z does; `sheet` gives the table
  editor's state (`"state"`), a picture of it (`{"png": "light"|"dark"}`), or types changes (`name`, `comment0`,
  `addAttribute`, `removeRelationship0`) and presses Save. `debug.files {pane, action?, …}` drives a files pane
  without UI scripting and returns its folder, rows, selection, Git states and status line: `select {names}`,
  `copyToOther`, `moveToOther`, `newFolder`, `rename {name, newName}`, `paste {paths, move?}`, `hidden {on?}`,
  `follow {on?}`, `preview`, `open` (as Return), `terminal`, `back`, `forward`, `up`; `conflict` (`keepBoth`/`replace`/`skip`/`stop`)
  answers name conflicts instead of the alert. The folder tree (#484): `tree {on?}`, `treeClick {path}` (as a click:
  the list follows), `treeExpand {path}` / `treeCollapse {path}`, `treeDoubleClick {path}` (a file opens as from
  the list); the answer's `tree` is the root and `treeRows` the rows as shown (two spaces per level, `▸`/`▾` for closed
  and open folders, `*` after the selected row; children appear once read, so wait a moment after opening a folder).
  Point it only at folders the test created.
- Browser DevTools (#167): a local page that logs at every level, throws an uncaught error and leaves a promise
  rejection unhandled on load, with a form (text field, select, checkbox, button) whose `input` / `change` / `click`
  handlers write what they saw into `document.title` (read with `cmds browser url`); the same page served with a
  strict CSP (`default-src 'self'; script-src 'self'`, e.g. a tiny local server or `<meta http-equiv>`): console,
  tree, fill and click by ref and by selector, wait-for that finds text and one that times out, and `--follow`.
- Responsive view (#170): `debug.browser {pane}` also returns `responsive` = each frame's device, URL, title and
  frame. With a local page that writes its width and scroll fraction into `document.title`, and query-string hooks
  that scroll the phone frame or navigate the desktop frame after 3 s (page scripts, no input injection): navigation
  from the first frame and from another one reaches all frames, the scroll fraction matches with Sync Scrolling and
  stays per frame without it, saving the file reloads every frame, relaunch restores the frames, and the number of
  `com.apple.WebKit.WebContent` processes drops by the extra frames when the view is turned off.
- Browser pop-ups, dialogs and downloads (#235): `debug.browser {pane, answer?, text?}` also returns `popups` (title,
  subtitle = host, URL, size, key), the `sheet` the page waits for (an alert's title, message, buttons and prompt
  field, or `openPanel`) and the `download` notice's text; `answer` `ok` / `cancel` answers that sheet as its buttons
  do, with `text` typed into a prompt or, for the open panel, the path of the file chosen. A local page (served on
  127.0.0.1) with `window.open('/popup.html', 'x', 'width=480,height=520')` whose pop-up `postMessage`s its opener and
  then calls `window.close()`, a `target="_blank"` link, alert / confirm / prompt (triggered from `setTimeout` in
  `cmds browser eval`: a dialog blocks the page, so a synchronous eval or `cmds browser url` waits until it is
  answered), a file input and links to a `download` file, a `Content-Disposition: attachment` response and an
  `application/octet-stream` file: the opener sees the message and `closed`, the link opens a split, answers reach the
  page, the file names are numbered, and in a workspace that is not shown (and during `cmds browser snapshot` of it)
  no pop-up or sheet appears. Downloads land in the real ~/Downloads: delete the test files afterwards. Close a pane
  with a pop-up and an open alert (no exception, the pop-up goes).
- Browser login profiles: serve on 127.0.0.1 a page that sets a cookie from `?set=NAME` and prints `document.cookie`;
  open it with `cmds browser open --profile A` / `--profile B` / none and check each sees only its own cookie, the
  same profile in another pane shares it, a terminal's `cmds browser profile` applies to its `cmds browser open`, and
  after a relaunch panes and cookies come back. `debug.browser {pane}` also returns `profile`, the toolbar button
  (`profileButton`, `profileButtonFrame`, `profileToolTip`) and `profileMenu`. `cmds mcp` with `CMDS_PANE_ID` set
  checks `browser_profile` refuses panes not opened from that terminal.
- Temporary browser data (#1331): with the same page, two `cmds browser open --temporary` see nothing of each other; passing the
  returned `temporary:…` name as `--profile` shares the data; a background tab suspended and shown again still sends its
  cookie; after the last pane closed the name starts empty; after a relaunch the first request has no cookie. `cmds
  browser profile` and `browser-profile-stores.json` never list the name.
- Browser load failures, sign-in, crashes and find (#338): serve on 127.0.0.1 a page, a `302` loop to itself, a `401`
  with `WWW-Authenticate: Basic realm="…"` and the same page over TLS with a self-signed certificate (`openssl req
  -x509 …`); navigate to those and to a port nothing listens on. `debug.browser {pane, loadErrorAction?, findAction?,
  findText?}` also returns `loadError` (the notice's URL, English reason, title, message, buttons, `crashed`; null
  when none), `find` (the find bar's text, status and whether it has the keyboard) and `webProcessID` (the pid of the
  pane's WebContent process); `loadErrorAction` `reload` / `continue` presses the notice's button, `findAction`
  `open` (typing `findText`) / `next` / `previous` / `close` drives the find bar. The sign-in sheet comes in `sheet`
  (`fields`: the user name, the password left out) and `answer: ok` with `text: "user:password"` fills it.
  `cmds browser url` reports the failed URL and the reason; Continue Anyway loads the TLS page. Killing the pane's
  `webProcessID` (check with `ps` that it is a `com.apple.WebKit.WebContent`) reloads the page; a second kill within
  a minute leaves the notice.
- `debug.find {pane, action?, …}` (DEBUG builds) drives a terminal pane's find bar (#173) and returns its state
  (open, text, count, engine = libghostty's search, hits, the selected hit's row/column/width and marker frame for
  Match Case / regex, scrollbar, which of field and terminal has the keyboard): `open {text?, caseSensitive?,
  regex?}` / `set {…}` search and wait for the result, `next`, `previous`, `close`, `key {chars}` sends key presses
  to the window as typed (they must land in the field, never in the terminal), `menuKey {chars, shift?}` a ⌘-key
  through the main menu (⌘F, ⌘G, ⇧⌘G); `snapshot: true` adds `png_base64` (the bar and marker; the terminal's Metal
  layer is not in it). Generate the scrollback in a pane the test created.
- `debug.palette {action?, query?, move?, index?}` (DEBUG builds): `open` (default) opens the command palette as ⇧⌘P
  does, `query` filters, `run {index?}` runs a result as Return does, `close`; returns the results (kind, title,
  detail, shortcut, score), the selected row, the selected workspace and focused pane. Menu commands are collected
  when it opens; in an instance that is not the active app, those that need a key window are missing.
  `terminals {query, run?}` runs Find in All Terminals (⇧⌘F) without showing the panel: its hits (title, detail,
  positions) for `query`, and with `run` (an index) that hit's action (the pane is focused, its find bar opens).
  `open` with `project: true` opens Find in Project (#1368) instead; its results come later, so ask again with `state`.
- `debug.chat {pane, show?, click_tool?, earlier?, later?, type?, send?, pick?, stop?, snapshot?, dark?, width?, top?, show_all?, copy?, text_size?, find?, find_next?, keys?, copy_buttons?, hover?, export?, context_menu?, context_pick?}` (DEBUG builds, #593): a
  Claude Code, Codex or Antigravity pane's chat view: `show` true/false (as View › Show as Chat / Show CLI), `paste_files` (paths) or `paste_png` (base64) pasted as ⌘V does but from a private pasteboard (the clipboard is never touched), `click_tool` opens or closes a
  tool call by id as a click does (`thinking`: the first thinking shown; the state's `kinds` has `images N` and
  `thinking`), `earlier` as Show Earlier, `later` as Show Later (#1280), `type` sets the message box's text, `send` presses Return
  in it (`sent`), `pick` clicks an option of the agent's question, `stop` clicks Stop; returns `composer` (`blocked`,
  `question`, `working`, `draft`, `focused`, `cursor` (the box's insertion point), `responder` (the window's first
  responder's class), `conversationHasKeys` (a text of the conversation has the keys), `movedKeys` (each key moved
  from the conversation to the box as the box's text check saw it: `same` / `other` object)) and, after the transcript was read, `items`, `kinds` (of the shown ones),
  `firstShown`, `views`, `openTools`, `links` (what the shown text would open: http, https and mailto only), `path`,
  `format` (`claude` / `codex`); it also runs the view's session check, which its timer skips while the window is not
  on screen; `snapshot` adds `png_base64`, a copy drawn in a window never shown (`width` in points, default 700; `top`
  scrolled to the top; `show_all` presses every output's Show All (without `snapshot`: in the live view, listed in
  `expandedTools`); `copy` adds `copied`, each text as ⌘C copies it
  through the chat's field editor, from a private pasteboard; the find bar and its tints are drawn when open);
  `text_size` `bigger` / `smaller` / `actual` as ⌘+ / ⌘− / ⌘0 (returns `text_zoom` and `font_sizes`, the live view's
  first text and message box); `find` types into the chat's find bar (opened as ⌘F), `find_next` presses ⌘G that many
  times (negative: ⇧⌘G), returning `find` (`count` as shown, `selected` hit); `keys` (space-separated `esc`, `up`,
  `down`, `left`, `right`, `tab`, `space`, `shift-space`, `pageup`, `pagedown`, `home`, `end`, `cmd-a`, letters `a`…`z`, digits `1`…`9`;
  `select` selects the last text's first 4 characters in its field editor as a drag does, #1028: the app has no UI
  test target, so the chat's key monitor and the key it queues again for the message box are checked by hand this
  way, e.g. `select a b` → `draft` "ab", `select space` → `scrollY` grows, a question shown + `select 1` → no pick;
  an input method cannot be driven like this); `top` scrolls the live view to the top, `jump` presses the jump-to-newest arrow) queues key events in the chat's window as the keyboard does (local
  monitors and the first responder see them), returning `shown: false` when Esc showed the CLI; the state has
  `scrollY`, `atBottom`, `composer.stopShown`, `composer.details` (what a permission asks to do, as the box shows it; `composer.detailsBox` its `height`, its
  `text`'s height and whether its `scroller` shows)
  and `composer.commands` (the slash command list, `> ` before the
  selected one), `jump` (`hidden`, `shown`, `new`); `copy_buttons` presses every copy button (messages and open outputs in order, each
  reply followed by its code blocks) into a private pasteboard and returns what each copied as `copy_buttons`; `hover` draws the
  snapshot with every message's copy buttons shown; `export` writes the conversation's Markdown to that path as Export Chat does;
  `context_menu` (an index of the shown messages) right-clicks that message as `menu(for:)` gets it and returns
  `context_menu.titles`, with `context_pick` (a title) also `context_menu.copied` from a private pasteboard
  (700×900, `dark`). Fake session: an account whose `configDir` holds `projects/<any>/<id>.jsonl`, a workspace created
  with that account, a stub `claude` in the pane, and `agent.claude_status` with that `session_id`; lines appended to
  the file show within a second; `agent.claude_status` with another `session_id` whose file exists switches the chat to it. To see what
  the message box types, run as `claude` a small program that logs the bytes it reads in raw mode with bracketed paste on.
  Codex: a stub named `codex` that holds a `rollout-*.jsonl` file open (matched to its pane at once), draws Codex's
  `› ` input row (a faint placeholder when empty) and appends `event_msg` / `item_completed` lines to that file.
- `debug.codex_hooks` (DEBUG builds, #1162): the number of Codex hook events waiting for their pane (`parked`) and
  the panes the last scan saw running Codex (`panes`: `pane`, `cwd`, `started` in seconds since 1970) and the panes
  Codex services were started from (`servicePanes`). Check without
  a Codex account: start a stub in a pane (`bash -c 'exec -a codex /bin/sleep 900'`), send `agent.codex_hook` with
  that folder as `cwd` within a second (parked 1, then delivered at the next scan; `debug.schedule_clock {offset: 0,
  capture: true}` keeps the notifications instead of showing them); a hook sent before the stub starts stays parked
  and is dropped after 10 s; with a daemon stand-in started in a pane (`bash -c "exec -a codex node -e 'setInterval(()=>{},1e9)' app-server"`;
  not an Apple binary, whose environment macOS hides) a hook naming that pane as `pane` with two new panes in a folder
  stays parked and is dropped after 10 s (two candidates, also for the last try); `debug.terminal_key {key: "j"}` into the pane
  after a parked `PermissionRequest` keeps it from notifying; a stream of hooks for a folder with no Codex pane keeps `parked` ≤ 32 and
  `debug.perf`'s `metadata.agentScan` count at one per 2 s.
- `debug.mac_appearance {look?, contrast?}`: cmds as with the Mac in `light` or `dark` (omitted: as the Mac has it). `contrast` (DEBUG
  builds, #1498): cmds' own colours as if Increase Contrast were switched on or off while it runs, with the notification macOS would
  send, to this app only. The system's own controls do not follow it; start the app with the argument `-increaseContrast 1` for those.
- `debug.menubar_animation {action?, dir?}` (DEBUG builds, #638): whether the menu bar item's spinner and the
  assistant's pulse run (`spinner`, `pulse`, `unseen`, `item`), the timer's frame time (`interval`:
  0.15 s with the menu open; while the assistant's dot pulses 0.15 s with cmds in front and 0.3 s behind other apps, #1157;
  0 when stopped, as with the menu closed and no pulse, #1236), the arc's step (`step`; `spinner` is true only
  with an agent working and the menu open, by `open` or `menu`; `front` and `back` count as closed until `auto`), the counts (`working`, `needingUser`) and
  the red dot (`warning`), the button's frame images
  (`frames`, at most one per spinner and pulse step) and the bitmaps drawn for them (`bitmaps`, one per frame and
  destination look, scale and colour space). `action` `sleep` / `wake` / `resign` / `activate` / `lock` / `unlock` /
  `saver` / `saverStop` hands the item that notification, as macOS would (to this app only); `front` / `back` / `menu` sets
  the pace as with cmds in front, behind, or the menu open, `auto` follows the app again; `open` / `close` make the
  menu's own delegate calls without showing it; `compare` with `dir`
  writes a test picture's frames as the item draws them (`new-light-2x-0.png` …) and as drawn before the cache
  (`old-…`), in Light and Dark at 1× and 2×, and the live button (`button.png`), and returns per look and scale how
  many pixels differ. The item must be shown (`ShowInMenuBar`; isolated
  instances leave it off) and an agent working (a stub `claude` with `agent.claude_hook UserPromptSubmit`).
- `debug.menubar_reply {action?, workspace?, number?, text?, key?, snapshot?}` (DEBUG builds, #213): `open`
  (default; `workspace`) opens the menu bar's reply panel as choosing the workspace in the menu does, but without
  taking the keyboard; `state`, `pick {number}` (an option, as its button or 1–9), `reply {text}` (as Return in the
  field: paste, then Return), `key {key}` (`escape`, `up`, `down`, `enter`, `interrupt`: the key bar), `next` /
  `previous` (⌘↓ / ⌘↑), `openInCmds` (⌘↩), `close`. Returns the workspace and pane, the header lines, a note when the
  pane or workspace closed, the mirror's text, the parsed question and options, the window number and frame;
  `snapshot: true` adds `png_base64` (without the window's translucency). Isolated instances leave the menu bar item
  off: `defaults write tokyo.n-n.cmds.isolated.<hash> ShowInMenuBar -bool true` puts it under the icon. Drive only a
  pane the test created (e.g. a script that prints a `❯ 1. Yes` / `  2. No` prompt and reads a line).
- Scrollback export (#253): in a pane the test created, a script prints 30,000 numbered lines (every 1000th longer
  than the pane is wide, every 500th in colour) and writes the same text to a file; `cmds pane export --pane P
  out.txt` must give mode 0600 and that text (wrapped lines joined), again refused without `--force`, `--force` over
  a 0644 file leaves 0600, `--ansi` with the escape codes stripped equals the plain file. Then export a second pane
  while it prints 1.5 million lines (rows pruned meanwhile are reported as lost, the app keeps answering), and once
  more after it finished (no gaps in the numbering).
- Browser screenshots (#169): a local page several screens tall with coloured bands and an element below the fold
  (`--full` is one image of the whole page; `--selector` the element, also after navigating to `page.html#element`,
  which scrolls the pane; the pane's scroll position written to `document.title` stays), a page over 16384 px tall
  (refused), `--device iphone,ipad,desktop-1440 -o shot.png` (three files), a pane of a workspace that is not shown,
  and `cmds mcp` with `browser_snapshot` `devices` (text + image per size).
- Browser device sizes (#168): open a local test page that writes `innerWidth`, `devicePixelRatio`,
  `matchMedia('(prefers-color-scheme: dark)').matches` and `navigator.userAgent` into `document.title` on load and
  resize, set sizes and schemes with `cmds browser device --pane P …`, and read them back with `cmds browser url
  --pane P` (or `cmds browser eval`). `debug.browser {pane}` (DEBUG builds) returns the toolbar's width and
  breakpoint text, the web view's frame and size, the scale, the device menu's items and the pane drawn without its
  page; `cmds browser snapshot` has the page at the device size. Relaunch to check the setting is restored.
- Reload on file changes (#252): a temporary folder with `index.html` (a script that writes `Date.now()` into
  `document.title` on load), `node_modules/` and `.git/`, opened as `file://` in a browser pane of a workspace whose
  folder it is; `cmds browser watch --pane P`, then edit `index.html` (title changes; `debug.browser` `watchReloads`
  counts reloads), touch files in `node_modules`/`.git` and a dot file (no reload), write several files at once (one
  reload). Select another workspace, edit, come back: one reload. `--off`, and a remote URL (`active: false`). Move the
  folder away: `--status` says `not watching: the folder was removed or moved` (`error`; the eye turns red); move it
  back and edit: one reload (#259).
- `debug.pane_drag {pane, target?, zone?, row?, outside?}` (DEBUG builds, #218) drops a pane as a drag of its grip
  would: on `target`'s `zone` (`left`/`right`/`top`/`bottom`/`center`, the middle of that band as laid out now, through
  the content area's hit test), on the sidebar `row` of a workspace, or `outside` the window; without one it reports.
  Returns the pane's workspace, frame, grip frame, terminal grid and whether its terminal has the keyboard (and what
  the hit test found); also `firstResponder` (the keyboard is in this pane) with `responder`, `scrolled` and `topLine`.
  `scroll` scrolls it to a point, and `script` runs JavaScript in its web view: the next call returns the value (#1480).
  What each kind of pane must keep: [pane-arrangement.md](pane-arrangement.md). With a loop (`while true; do date; sleep 1; done`) and a shell in panes the test created, check after each
  move that the loop's output goes on (`cmds read`), the shell takes input (`cmds send`, then `tput cols; tput lines`
  matches the new grid), a browser pane keeps its page state (`cmds browser eval`), `cmds top --workspace` lists the
  loop under its new workspace, and session.json after a relaunch has the new layout. The grip's hover and a real
  mouse drag (Esc cancels) need a person.
- `debug.assistant {action?, …}` (DEBUG builds, macOS 26, #243) drives the voice assistant without a microphone or
  speech: `on {mute: true}` turns it on text-only (the microphone is never started from here and the choice is not
  remembered, so a relaunch starts nothing; keep it muted). Its parameters (`mute`, `style`, `web`, `interpreter`,
  `reportTasks`, `announceWaiting`, `announceDone`, `announceLimits`, `morningSummary`/`eveningSummary` ("HH:MM", "" off), `projectFolders`, `showWhileWaiting`, `orbSize`, `listening`) are runtime overrides until `off` or a relaunch and
  never written to the settings: `state` has the values in effect (`muted`, `web`, …, `orb.size`) and the settings
  (`mutedSetting`, `settings`); `defaults read <suite>` is the same before and after, `hear {text}` injects a recognised utterance (an
  unaddressed one is dropped as from speech; after an answer wait 1 s, the echo guard), `speak {text}` makes it
  "say" a text without a voice and stay speaking until `spoken` (its own voice heard back, barge-in by name; `state`
  has `request`, `voiceActive`, `followUpSeconds`, `claudeWorking`; `card: true` reads out the card that waits, so a
  plain "はい" / "no" answers it while it speaks and a card that says "yes" ignores a "yes"), `problem {text?}` shows a problem as if the
  microphone had failed (none clears it; Settings › Assistant's orange row comes and goes while Settings is open, the
  window growing and shrinking with it; `debug.show_settings` returns the window's `frame`; its `nvidia: type:KEY|open|close|ask|confirm`
  types a key, opens or closes the Voice list, clicks Remove Key… or answers it, and `nvidia` in the reply has `note`, `removable` and
  `voices`; use a made-up key, `log stream --level info` shows "request to HOST" for each request, #1413), `key {key: confirm|cancel}`
  / `click {button: …}` answer the card, `state` returns the phase, transcript, answer, pending action and the HUD's
  texts, `snapshot: true` the HUD drawn off screen (or `screencapture -l <window>`). The waiting orb: `state.orb`
  (`visible`, `look` standingBy / hearing / attention / paused, `frame`, `window`, `size`, `saved`, `hearing`;
  `orb.png_base64` with `snapshot` while it shows; wait 0.5 s after it comes back from the HUD, it fades in),
  `level {value}` as the microphone's level (≥ 0.15: hearing), `state.nvidia` (`voice`: the NVIDIA voice answers go to
  now, empty when none; `keySet`; `lastError`: the last failure, cleared once a part played) with `settings.voice` (an
  NVIDIA voice is `nvidia:Magpie-Multilingual.JA-JP.Ray`; `defaults write <suite> AssistantVoice …`), `click {button: orb}` (the HUD with the last answer),
  `move_orb {x, y}` (dropped with its centre there; stored as `AssistantOrbCenter` in the instance's defaults suite).
  Check: visible after `on`, hidden while the HUD shows after `hear`, back after the HUD hides, `paused` after `pause`,
  hidden after `defaults write <suite> AssistantShowWhileWaiting -bool false`, `AssistantOrbSize medium` 72 pt. Isolated instances register no
  global keys (⌥⌘J, Return / Esc while a card shows), so `confirmationKeys` stays false there. Fake agents for it:
  `agent.claude_status` for a pane, `agent.claude_hook` `UserPromptSubmit` (working) / `Notification` (needs you), and
  a script in a pane the test created that prints `❯ 1. Yes` / `  2. No` and reads a line (one that mentions
  `rm -rf` above the question for the Return-or-click rule). Check: status, "what is X doing" (with Apple Intelligence
  on: the model's summary, else the rule text), a reply cancelled by "no" and sent by "yes", an ambiguous name asking
  back and the answer retargeting it, a dangerous text where "yes" is refused and a click sends it, Japanese with
  `-AppleLanguages '(ja)'`, the quiet style, `debug.show_settings {tab: assistant}`, a web question ("what's the weather in Tokyo tomorrow": `hud.source` "Asking Claude…" while it runs, then the answer with "Claude"; `on {web: false}` sends it to the on-device model instead; it runs the real `claude -p` and uses Claude Code usage). Several sessions: "check all sessions" (`answer` has one line per session), "approve all" with two fake agents waiting (`pending.also` holds the second, `hud.target` "2 sessions", one with `rm -rf` above its question makes `confirmation` keyOrClick), a free instruction ("tell the api agent to fix the failing test": the card shows the phrased text; `on {interpreter: false}` answers it as a question instead). Latency (#248): `state.timing` (the current request) and `timings` (the last 10) have `route` and `ms` per stage from the transcript (`speechEnd` negative, `routed`, `interpreterStart`/`Done`, `modelStart`/`Done`, `claudeSpawn`, `claudeFirstByte`, `claudeFirstText`, `claudeDone`, `ack`, `speechStart`, `voiceStart` when not muted) and `firstSound`; a web question has `ack` near 800 and the same question again `route` `web-cache`. `hear_audio {path, tail?, endpoint?}` feeds an audio file (e.g. `say -v Kyoko -o x.aiff 'ジャービス、状況は？'`) through the same speech recognition instead of the microphone (never started; no permission prompt), in real time with `tail` seconds (default 10) of faint noise after it: `timing.ms.speechEnd` is about -900 with the end of utterance, several seconds with `endpoint: false` (the recogniser alone). The microphone, speech
  permission prompts, the hotkey, Return / Esc and real speech need a person on a Debug build outside isolation.
  Loud places (#270): `scripts/assistant-noise-fixtures.py <dir> --lang ja|en` makes noisy test audio on this Mac (`say`
  speech over pink noise, babble of other `say` voices, clatter; 20/10/5/0 dB and `quiet`; no recordings of people, no
  downloads) and `manifest.json` with each file's expected text and `speechEnd`. Feed each with `hear_audio {path,
  tail: 0.5}` (the noise goes on after the speech) after `on {mute: true, web: false, interpreter: false}`, then read
  `heardAudio` in the state when `done`: `finals` (`text`, `at` seconds from the file's start, `noisy`, `confidences`),
  `finalizes` (early ends) and `floor`; the end of utterance is the first final's `at` minus `speechEnd`. Push to talk:
  `hear_audio {release: speechEnd + 0.1}`; `hear {text, noisy?, pushed?}` for the rules alone; `state.inputs` /
  `chosenInput` list the microphones Settings offers (nothing is opened). Voice processing (Automatic with noise
  reduction) works only on the real microphone's engine, so it, the Microphone menu with a headset, device switching
  while listening, and holding the real shortcut need a person on a Debug build outside isolation.
  Calls (#278): `recorders {apps}` takes the bundle IDs given as apps recording instead of Core Audio's (no `apps`:
  Core Audio again; text-only mode reads Core Audio only through it): `state` has `pausedFor` (the app it paused for)
  and `shareOverridden`; the phase is `paused` at once and `idle` again 2 s after `apps: []`, a `resume` during the
  "call" keeps it `idle` until `apps: []`, a `pause` stays after it. A real call (Core Audio) needs a person.
  The pretended apps go through the same rules (#295): on a Debug build `apps: ["tokyo.n-n.cmds"]` pauses it with
  `pausedFor` "cmds" and `ignoreOffer` null; for another app `pausedForBundleID` and `ignoreOffer` (the menu's "Don't
  Pause for …" name) are set, `ignore_recorder` adds it to `ignoredRecorders` and the phase is `idle` at once (it
  stays so while the app "records"), `clear_ignored` empties the list, `unignore {app}` takes one off (#305). `dictate {text}` (#607) is the dictation shortcut held while `text` was said: it is pasted into the focused terminal pane without Return (check with `pane.read_text`: the text at the prompt, nothing run). Run it
  in an isolated instance (the list is a setting; it persists per support folder in
  `tokyo.n-n.cmds.isolated.<hash>`, so delete that defaults domain afterwards). `live_recorders` returns who records
  now by Core Audio after the same rules (`[{pid, id}]`; a command-line tool's `id` is its path), without starting
  the microphone or pausing: with `ffmpeg -f avfoundation -i ":0" -t 5 -f null -` running it lists ffmpeg (#310). `quiet`
  (`camera` true / false, `clock` "HH:MM"; null: the real camera and clock) pretends a video call or a time of day for
  the quiet times (#243 P2); `state` has `quiet` (`camera`, `hours` or null), `cameraInUse`, `silent` (the next answer
  would not be spoken) and the `quiet*` settings.
- `debug.console {show?, png?, window_width?, console_width?}` (DEBUG builds) sets the main window's width (within its
  smallest size and the screen), shows or hides the console as View › Toggle Console does, drags its edge to
  `console_width` and lets go (saved as a drag of the edge is), and gives `shown`, `width`, `window_width`,
  `workspace_width`, `content_minimum`, `reading` (its 3-second timer runs: whenever it is shown; each tick reads only
  while the window is in view), `visible` (the window is in view: a test window behind others is not, so it does not
  read), `saved_shown` and `saved_width` (kept in the instance's own defaults suite, so a relaunch of the same test
  folder shows it again; only the menu and a drag of the edge save them) and, with `png`, the console drawn (read
  first). Its chat (#1118): `tab` (`overview`/`chat`/`timeline`; `workspaces` selects the overview), `pane` (a click
  on an agent in the overview), `choose` (an agent picked in the chat's menu), `show_pane` (its Show Pane), `escape` (Esc through the event
  queue, where the chat's key monitor sees it; to the window itself while the console holds the keys on a note or in the
  Timeline tab, as the background test window is not the key window), `type`, `send` (Return in its message box), `pick`
  (an option's button) and, in `chat`, what it shows: `agents` (the menu), `selected` (the menu's choice),
  `items`/`kinds` (the conversation as read), `question`/`options`, `draft`, `working`, `focused` (its message box has
  the keys), `holds_keys` (the console keeps them while it shows a note), `waits_for_choice` (the chosen agent ended
  while you typed to it: no other is picked for you) and `carried` (what was typed for it, put into the next message box
  shown), `find_open`; with `focused_pane`, `selected_workspace`, `keys_in_console` and `keys_in_pane` (where the
  window's keys are) beside. Close a pane with `pane.close` while `keys_in_console` is true: the keys must stay in the
  console (a pane of the selected workspace, the selected workspace itself, an agent's pane exiting). The test window is
  not in view, so the console's timer does not read: `tab: "chat"` reads the agents again, as a tick would. To see a
  chat that cannot be shown, take an agent's pane in an SSH workspace (`Pane.chatSource` is nil
  there). `dark: false` draws `png` in the Light appearance. Its own timer reads only in view, so the call
  reads the transcript first. Delete the isolated suite afterwards (`defaults delete tokyo.n-n.cmds.isolated.<hash>`).
  Its overview's workspaces (#1152): `tab: "overview"` gives `workspaces` (each workspace's group, panes by kind,
  agents, programs, last command), and `ws_do` runs what a card's menu items and buttons do (docs/reference/api.md).
  To see the whole dashboard, `debug.offscreen_snapshot {what: "dashboard", width?, height?, compact?}` draws it at
  that size (`compact`: as the console lays it out); draw the window at 1000 pt with groups, ungrouped workspaces and
  a long name, and the console at 300 and 640 pt, in both appearances. An agent without a real
  CLI: `(exec -a claude sleep 900)` in a test terminal reads as Claude Code (idle). Start with a harmless `ws_command`
  (`echo ok`): typed in a new background tab beside the focused pane (`pane.list` shows it; the zoom stays; your
  terminals are never typed into), and the console's chat waits for it (`chat.awaiting`, its note says it is starting); 15 seconds after it is typed with no agent in the tab
  (`echo ok` ends at once), the chat stops waiting and says the agent is not running, with Show Pane; `cmds read --pane
  <started_in>` shows it ran; a second Start while one waits gives `error` ("already starting"). To keep a Start
  waiting, make the new shell slow to get ready (a login shell that sleeps), or watch `starting` for the 30 seconds
  after which it is dropped (`not_started` on its workspace and in the chat's note, a beep, the tab closed when nothing
  ran in it; the queue checks the deadline by the clock). Do not leave a real `claude` waiting: it would start once the
  prompt is ready. `rename`, `new_group` and a `close` with something running open a sheet (`sheet: true`;
  `dismiss_sheet: true` cancels it). `png` draws the overview from its model first: a background window gets no display
  cycles, so a plain picture would show the state before the last change.
- Console Timeline tab: `tl_add` and `tl_open` write to the test instance's own turn log; ids for `tl_select` come from
  `timeline.lanes[].bars[].id`. A turn of `tl_open` is `working` only while its pane's agent works; with no agent
  working it ends at its last report (an interrupted turn, which Claude Code ends with no `Stop`). For a turn under way,
  send `agent.claude_hook` with `{"hook_event_name": "UserPromptSubmit"}` to the pane instead (the real path: it begins
  a new turn, closing any open one, so read the new bar's id from `timeline`), check `working`, then send `Stop` to end
  it. After `tl_select`, `escape` closes the details (`selected` null) and keeps the keys (`keys_in_console`); a second
  `escape` (not a held key's repeat) gives them back to the pane (`keys_in_pane`), as does unselecting any other way
  (`tl_select: "none"`). Draw both appearances (`dark: false`) and the console at its 300 pt minimum (`console_width`),
  where the three tabs must fit.
- Local models in the dashboard (#1121): never point a test instance at the Ollama you use. Run a stand-in that
  answers `/api/version`, `/api/ps` and `/api/tags` (and `POST /api/generate` with `keep_alive: 0` for Unload) on a
  spare port, and start the instance with `--env OLLAMA_HOST=127.0.0.1:<port>`; `debug.console` with `tab:
  "overview"` and `png` draws the section. `--env CMDS_DEBUG_EXPAND_MODELS=1` opens the installed models' list. The
  setting is `LocalModelServer` in the instance's suite (`tokyo.n-n.cmds.isolated.<hash>`, the hash taken from the
  support folder's standardized path: `/tmp/…`, also when `/private/tmp/…` was passed); a name under `.invalid`
  checks the plain HTTP refusal without any request leaving the Mac.
- Agents on a local model (#1121): never run a real `ollama launch` in a test (it may change the agent's own settings).
  Use the stand-in server for the model list and a fake `ollama` script (it records its arguments and environment and
  sleeps), named with `--env CMDS_DEBUG_OLLAMA=<its absolute path>` (DEBUG builds type that path instead of `ollama`;
  a path that is not plain is refused). Drive the sheet with `debug.local_agent` (`open`, then `agent`/`model`/`folder`
  and `answer: 0`). Its `local_panes` and `queue` show the mark and the typed launch; `agent.report` on that pane with a
  cost, limits and a session id shows them dropped and the session kept out of `agent.sessions`. Ending the fake (or a
  command finishing in the pane) ends the mark.
- Chat with a local model (#1121): the stand-in also answers `POST /api/show` (details without `remote_host`) and
  streams `POST /api/chat` as NDJSON (a slow one, about a word every half second, for Stop). `debug.console` with
  `tab: "chat"`, then `llm_pick` (a second later: entering the tab starts the read of the server's lists), `llm_send`,
  `llm_stop`, `llm_new`, `llm_draft` with `llm_key` (`return`, `option-return`) and `escape`; check the stand-in's log
  for what was sent (no system prompt, the conversation so far) and the support folder's `local-chats` for what is
  kept. A cloud model in `/api/tags` (`remote_host`) must not be listed. Never `defaults write` a setting into a
  running instance's suite: its Settings refresh then reads a Keychain item, which hung the app and put up a
  SecurityAgent dialog; set it before launch.
- `debug.sidebar_width {width?}` (DEBUG builds) moves the sidebar's edge to `width` (omitted: only reads) and gives
  `{width, fitting, minimum, maximum}`: the width then, the narrowest its content allows and the limits. With a
  schedule whose name is 64 characters long, `fitting` must stay below `minimum` and every width from 180 to 420
  must be taken (a footer line that would not be cut once held the sidebar at 420).
- `debug.sidebar_port {workspace?, index?}` (DEBUG builds) clicks port `index` (default 0) in the workspace's sidebar
  row, at the middle of its text as the mouse would, and returns the port opened (in a browser split, #171).
- `debug.sidebar_account {workspace, pane?, choose?, cancel?}` (DEBUG builds, #284, #296) returns the row's account
  button title (null while hidden: no accounts, not Claude Code, an SSH pane; in the compact sidebar — `compact: true`,
  launch with `CMDS_SIDEBAR_COMPACT=1` — the account the compact row's icon stands for) and its menu's items (`✓` the
  current one; with several Claude panes a header per pane and its items indented by two spaces; `Cancel Switch` while
  one waits). With `choose` it asks for that switch for `pane` (default: the row's) as a click would, returning the
  alert's text as `problem` instead of showing it; `cancel: true` is Cancel Switch. Title and items are read after. Give the pane an
  account with `workspace.create {account}` and a session with `agent.claude_status`; for a switch that goes through,
  put the `<session id>.jsonl` under the other account's temporary `projects/<dir>/` and use a stub `claude` on `PATH`
  (as in Schedules end to end): the switch runs `claude --resume` in the pane.
- `debug.memory {workspace?}` (DEBUG builds, #193) returns the "memory is short" notification's title and body as
  they would be posted now (without waiting for the pressure), the sidebar footer's leftover row (null when there is
  none) and, with `workspace`, the top-process lines of its usage tooltip. Leftover processes in an isolated instance:
  split a pane, `cmds send --pane P --enter 'nohup sleep 9999 >/dev/null 2>&1 &'` (and e.g. a Homebrew
  `python3 -m http.server`), close the pane, then `cmds top --leftover` lists them as leftover and `cmds kill PID` stops
  them; `cmds kill` of a `sleep` started outside cmds, of pid 1 or of the app's pid is refused. `cmds mcp` with that
  instance's `CMDS_PANE_ID` answers `system_stats` and `list_processes`.
- `cmds mcp` terminal tools (#171), in an isolated instance: run `cmds mcp` with `CMDS_PANE_ID` / `CMDS_WORKSPACE_ID`
  of a terminal pane the test created and `CMDS_SUPPORT_DIR` set, write JSON-RPC lines to it (`initialize`, then
  `tools/call` terminal_split with a command, terminal_read, terminal_send, list_panes, list_ports), and check that
  terminal_read / terminal_send refuse the caller's own pane and a pane split from another terminal.
- `debug.recent_sessions {open?, snapshot?}` (DEBUG builds) returns the items of File › Recent Agent Sessions
  (title, checked, enabled, tooltip); `open` (index of a session item) does what choosing it does and returns the
  `problem` the alert would show; `snapshot: true` adds `png_base64`, the window drawn off screen. Seed
  `agent-history.json` in the support directory with sessions in folders the test created.

### Worktree workspaces end to end

Unit tests: `swift test --filter 'WorktreeTests|WorktreeCLITests'` (in `Packages/CmdsCore`) create temporary
repositories with a local bare remote (hooks off with `core.hooksPath=/dev/null`, no network).

In an isolated instance, with the CLI called as above (`env -u CMDS_PANE_ID … CMDS_SUPPORT_DIR=…`), only on a
temporary repository with a local bare remote (`git init --bare`, `core.hooksPath` set to `/dev/null` in both), never
on a real repository:

- `cmds new --worktree feat/a` in the repository: the folder `<repo>-worktrees/feat-a`, `worktree` in `cmds ls --json`,
  `worktrees.json` in the support directory; the same branch, an existing path, a path inside the repository and an
  unknown `--base` are errors and create nothing.
- Commit, change and add files in the worktree from your own shell (never typed into a pane), `cmds changes <ws>`, then
  the file it names and `debug.preview_snapshot`; a second `cmds changes` reuses the pane.
- `cmds rpc debug.close_alert '{"id": …}'` (DEBUG builds) shows the close alert's text and buttons;
  `cmds close <ws> --remove-worktree` is refused while there are changes, untracked files or unpushed commits; after a
  commit and `git push -u origin feat/a` to the bare remote it removes the folder (the branch stays).
- A worktree made with `git worktree add` and opened with `cmds new --cwd`: no `worktree`, `debug.close_alert` gives
  `null`, `--remove-worktree` is refused. A second workspace in a worktree cmds created: neither is offered.
- Quit and relaunch: the worktree workspace keeps its `worktree`.

### Schedules end to end

In an isolated instance (`CMDS_SUPPORT_DIR`, `CMDS_SYNC_DISABLED=1`), with the CLI called as
`env -u CMDS_PANE_ID -u CMDS_WORKSPACE_ID -u CMDS_SOCKET_PATH CMDS_SUPPORT_DIR=… <app>/Contents/Resources/bin/cmds`:

- `cmds schedule add --name t --in 5s --start <tmp dir> -- echo scheduled-ok`, then `cmds read` on the new pane and
  `cmds schedule history` (succeeded; the selected workspace stays selected).
- A pane of a workspace the test created, with a session reported through `cmds rpc agent.claude_status` and
  `sleep 60` running: a `--continue --pane` schedule is skipped (`otherProgram`) and nothing is typed.
- Catch-up: schedules `--in 1h` (default late policy) and `--in 1h --late skip`, then
  `cmds rpc debug.schedule_clock '{"offset": 3720}'` (DEBUG builds): one catch-up run and one missed entry.
- Power notice (`cmds power`): in an isolated instance with Claude Code running in one pane and a shell in another,
  `cmds power notice on`, then `cmds rpc debug.power '{"on_battery": false, "percent": 60}'` and
  `'{"on_battery": true, "percent": 59}'` (DEBUG builds; `{"clear": true}` reads the Mac's power source again): one
  line is kept for the agent's pane only (`cmds queue list`) and typed in; `percent` 24 keeps the low line once, 23
  nothing more. With the notice off nothing is kept.
- Stall notice (`cmds stall`): in an isolated instance with Claude Code in three panes (one started with
  `--permission-mode default`) and a shell in a fourth, `cmds stall notice on --to <first> --input-minutes 2
  --queue-minutes 2`; ask the second for a shell command (its permission question stays), type words into the third's
  input box and `cmds queue add` an instruction for it and for the shell pane. After three minutes `cmds stall`
  lists the three (`permission-or-question`, `typed-input`, `no-agent`), the first pane got three lines
  (`cmds queue list`: delivered), the question is still there and nothing was typed into the other panes.
  `cmds rpc debug.stall` (DEBUG builds) checks now instead of at the next minute. While the notice is on,
  `stalls.txt` in the support folder has the time, the number of stalls and the same lines; `cmds stall notice off`
  removes it. An agent that answered once and is left alone is listed as `idle` after `--idle-minutes` (default 10)
  and told in one line; a shell pane never is.
- `continueSession` with a stub `claude` script first on `PATH` (start the instance with `ZDOTDIR` pointing at a
  temporary `.zshrc` that puts it there, so the real `claude` is never run) that reports a session with
  `cmds hook claude-status` / `cmds hook claude`, and accounts whose `CLAUDE_CONFIG_DIR`s are temporary folders
  (never `~/.claude`): a running session (also waiting while the stub reports busy, and `--after-limit` with a
  status-line window at 100 %), an offered session after a relaunch (resumed, then the prompt), and a session no pane
  holds (resumed in a new workspace under the schedule's account).

- Phase 2 (#45), with a stub `codex` script first on `PATH` (via the `ZDOTDIR` `.zshrc`, with `CODEX_HOME` a
  temporary folder) that opens `$CODEX_HOME/sessions/…/rollout-…-<uuid>.jsonl` like Codex, writes `session_meta`
  and `token_count` lines, shows `• Working (Ns • esc to interrupt)` for a while, then logs what it reads:
  - `--send "echo …" --to shell --pane P` types at the empty prompt; into a pane running `sleep 60` the run is
    skipped (`otherProgram`) and nothing is typed; `--workspace TITLE` types into a one-pane workspace, and is skipped
    with `ambiguousTarget` / `paneNotFound` for a two-pane or missing one.
  - `--send … --to agent` into the stub while it shows its working line: the run waits and pastes once, 5 s after
    the line is gone.
  - `token_count` lines appended to the rollout file with `used_percent` 100 and a `resets_at` a few seconds ahead:
    `--after-codex-limit --delay 0 --continue --pane P` continues the Codex session after the reset;
    `--after-codex-limit --repeat --send …` runs once per new reset and not again for the same reset.
  - `cmds schedule skip ID`; a schedule `--in 70s` logs its notice after 10 s (`log show --info` for the instance's
    pid, category `schedule`).
  - Quit and relaunch: the tag still names the same pane (`schedule show` prints `(now pN)`); check the command ran
    on that pane's tty (`tty > file`), because `cmds read` of a restored pane currently returns the focused pane's
    screen (also on master).

- Codex limits (#227): cmds follows recent session files under `$CODEX_HOME/sessions` of its own environment, so
  launch the instance with `CODEX_HOME` set to a temporary folder (without it, it reads the user's
  `~/.codex/sessions`, read only). Never run the real `codex` for this; write a fabricated
  `sessions/<yyyy>/<MM>/<dd>/rollout-<date>-<uuid>.jsonl` (today's local date) with a `token_count` line with
  windows, one with `primary`/`secondary` null and a `task_complete` line with `codex_error_info`
  `usage_limit_exceeded` and "try again at <Mon> <d>th, <yyyy> <h:mm> <AM/PM>." Within 15 s `cmds agents` shows Codex
  with `limit 100%` and that reset; `codex-limits.json` appears in `CMDS_SUPPORT_DIR`; after a relaunch with the
  file removed from the sessions folder the limits are still shown.

Quit the instance (`cmds quit`) and delete the temporary folders afterwards.

All switches: [reference/environment.md](../reference/environment.md#app-switches-isolated-and-test-instances).

## Performance

Main-thread and periodic work under many agent panes (#689). DEBUG builds time named sections with `PerfProbe`
(`App/Sources/App/PerfProbe.swift`: the metadata tick's parts, sidebar reload and pane render, session save, every API
method) and the main run loop's busy time; `debug.perf {reset?}` returns them since the last reset. Release builds do
not measure.

```sh
xcodebuild -scheme CmdsApp -derivedDataPath build/perf SWIFT_OPTIMIZATION_LEVEL=-O build   # one copy per variant
scripts/perf/bench.sh before /path/to/before/cmds.app "10 20 30" 3
scripts/perf/bench.sh after  /path/to/after/cmds.app  "10 20 30" 3
python3 scripts/perf/compare.py before after
```

Each run starts an isolated instance with N workspaces running `scripts/perf/agent-stub.sh` as `claude` (a spinner
and Update lines), reported as working Claude Code sessions (a status every second), warms up 20 s and measures 60 s.
Check `system_stats` first, keep the Mac otherwise quiet, and alternate the variants in the same time window.
Baseline on an M-series Mac, 30 panes (0.75.0 + PerfProbe): about 6.7 % CPU, main thread busy 3.5 %, of which the
Claude usage-limit screen scan was 14 ms/s before #689's quick check (2.5 ms/s after).

Background instances (#1158): an instance started with `open -g` sits behind other windows, often fully covered. Then
its sidebar rows and footer skip usage samples and state changes until the window shows (the selection still follows;
`debug.sidebar_row`, `debug.sidebar_port`, `debug.sidebar_account` and `debug.offscreen_snapshot {what: "sidebar",
as_is: true}` bring them up to date first; without `as_is` the sidebar snapshot reloads every row before drawing),
endless animations rest (the progress strip shows a dimmed full-width bar, a working row the accent dot instead of the
spinner), and the metadata scan runs every 6 s instead of 2 when nothing else keeps its pace. Any socket request keeps
the full pace for 30 s, so a test that talks to the instance (agent reports, `debug.*`) sees the 2 s pace; to measure
the quiet pace, stop sending requests for over 30 s with no agent working. `debug.console` reports the main window's
`visible`.

## Day run

Before a release that touches schedules, kept instructions, agent state or resuming, run a day of cmds in small:

```sh
xcodebuild -scheme CmdsApp -derivedDataPath build/dd build
scripts/day-run.sh            # about 80 minutes; --quick: about 25 (idle times of 2, 3 and 4 minutes)
```

`scripts/day-run.sh` starts an isolated instance of the Debug build with four panes of the **real** Claude Code (a
stub does not send Claude Code's hooks, and the hooks are what went wrong: 0.35.0 and 0.36.0 typed nothing into an
agent that had been idle for a minute, because every check until then typed right after the agent had answered) and
prints one PASS or FAIL line per check:

- a schedule and a kept instruction for agents that have been idle for 5, 30 and 60 minutes;
- three schedules for one pane due in the same minute (all run, in order);
- text a person typed in the input box: a schedule and a kept instruction wait, go in once it is cleared, and the
  text is never sent;
- an account switch (the trust question of the other account is left alone, then answered as a person would), then
  a schedule made before it and an instruction kept after it;
- a restart of the instance with a schedule's time passing meanwhile: the four sessions are resumed, the time runs
  once (`--late skip`: only noted), an instruction kept before the restart is typed after it;
- a sleep, as a moved schedule clock (`debug.schedule_clock` with `wake`): the Mac itself is never put to sleep.
- keeping the Mac awake for runs: `debug.keep_awake '{"prevent_idle": false}'`, then a schedule 5 minutes ahead shows
  `schedule_assertion` (and `pmset -g assertions`), a moved clock fires it, and the assertion goes when the run ends.

Every check that types into an agent comes at least 130 s after the agent last answered. The agents answer one-word
prompts under the Claude account `--account` (default: the first one without a limit; `--to-account` for the switch).
Only `claude-accounts.json` is copied from the running cmds; nothing else of it is read or touched. Results and a log
stay in the run's folder (`cmds-day.*` under `$CMDS_DAY_RUN_DIR`, default `$TMPDIR`); the instance's own folder and
the agents' folder are removed. What it cannot show: a real sleep, a real power cut, Codex.

The same chain without a Mac to wait for, from a hook's JSON to the decision to type, is `IdleAgentDeliveryTests`
(idle for 1.5 minutes to a day; a real permission prompt is never typed into).

## Upgrade rehearsal

Before a release, check what the running cmds' own session becomes with the new build, without touching it:

```sh
xcodebuild -scheme CmdsApp -derivedDataPath build/dd build
scripts/upgrade-rehearsal.sh            # --keep leaves the copy; --app for another build
```

The script copies `session.json`, `schedules.json`, `claude-accounts.json` and `browser-profiles.json` (no keys, no sync
identity) to a temporary folder and restores them in an isolated instance of the Debug build. Agent sessions are only
offered, never typed (`CMDS_AGENT_RESUME=ask`), and sync is off. It prints each workspace with its panes and their login profiles,
for the running app (read only, through its socket) and for the copy, then the agent sessions the copy offers to resume
(those marked "cut off while working" would be told to continue with Resume Always; the copy only offers, in Ask mode),
what each would be told after the restart (`cmds sessions --notes`: continue, and the scheduled jobs to create again),
and its schedules. The two lists should
match: a workspace, pane or profile that differs means the update would change what people work in, for example
sign-ins that would have to be entered again (CHANGELOG #438). The instance stops and the copy is deleted at the end.

## Sync against an isolated instance

In addition to `CMDS_SUPPORT_DIR`, which also selects separate keychain items for the sync identity:

- `CMDS_SYNC_PORT=<port>`: listen on this port; unlike the default port it never falls back to another.
- `CMDS_SYNC_NO_BONJOUR=1`: do not advertise, so no phone discovers the instance.
- `CMDS_SYNC_NO_BLUETOOTH=1`: no Bluetooth peripheral (no advertising, no L2CAP channel). Use it for every test
  instance that does not test Bluetooth.
- `CMDS_SYNC_TEST_PAIRING=1` (DEBUG builds with `CMDS_SUPPORT_DIR` only): listen on 127.0.0.1 only, keep pairing open
  without the window and write the current QR payload (host 127.0.0.1) to `$CMDS_SUPPORT_DIR/sync-test-pairing.txt`
  (0600), so a local client can pair like the scanner does.
- Relay test against an isolated instance: `CMDS_RELAY_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt
  swift test --filter SyncRelayTests` (in `Packages/CmdsCore`) pins the instance's certificate and pairs through two
  relays and a simulated L2CAP channel.
- Unpairing one device against an isolated instance: `CMDS_REVOKE_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt
  swift test --filter SyncRevokeTests` (in `Packages/CmdsCore`) pairs two phones, revokes one through `sync.revoke`
  and checks that only that one is disconnected and refused (#114). The phones' helpers are in `SyncE2ESupport.swift`.
- Scrollback test against an isolated instance: `CMDS_SCROLLBACK_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt
  swift test --filter SyncScrollbackTests` (in `Packages/CmdsCore`). Each test creates its own workspace through the
  instance's socket (next to that file), prints numbered rows there, pairs and checks:
  - `requestScrollback` for a phone without the stream: `welcome.features`, the full `screen` and `scrollback` under
    one `seq`, consecutive rows ending right above the screen, the 1000-row limit, a request within 0.5 s of an answer
    answered once 0.5 s have passed, the errors, and no `scrolledOff` / `historyReset`;
  - the stream (`scrollbackStream`): a script in a temporary directory prints in steps the test releases. The answer
    and every `scrolledOff` after it must form one consecutive sequence that ends right above each screen that carries
    rows (never overlapping it otherwise), through bursts of 100 rows and of 4000 rows (which may reset);
    `historyReset` after `printf '\033[3J'` while the screen's text stays the same, and no rows after it until the
    next answer; a second phone without the feature gets neither field;
  - the stream across pruning: 120 000 rows fill the scrollback (skipped when Ghostty keeps them all, e.g. with a
    raised `scrollback-limit`), then bursts of 100 and of 800 rows keep it pruning: no `historyReset`, one consecutive
    sequence; a request sent during heavy output (3.9 million rows) is answered once the rows can be read.

  It closes the workspaces when done.
- Styles test against an isolated instance: `CMDS_STYLES_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt
  swift test --filter SyncStylesE2ETests` (in `Packages/CmdsCore`) prints coloured rows (palette, 256-colour and RGB
  colours, every attribute, wide characters, a background erased to the right edge) in a workspace it creates and checks
  the runs a phone with `styles` gets, that the text matches `cmds read`, and that a phone without the feature gets the
  same text and no styles. A second test checks the runs of the rows above the screen, in the `scrollback` answer and
  in `scrolledOff` rows, and that a phone without the feature gets those rows plain.

- Schedules test against an isolated instance: `CMDS_SCHEDULES_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt
  swift test --filter SyncSchedulesE2ETests` (in `Packages/CmdsCore`) pairs a phone with `schedules`, adds a schedule
  three hours ahead through the socket (as `cmds schedule add`; it does not fire during the test) whose prompt, command
  and folder carry markers, and checks the summary (no marker in the frame), that a burst of changes arrives at most
  once a second ending with the last state, that a phone without the feature gets no `schedules`, and the removal.
  It removes the schedule at the end. `testPhoneRunsAndSwitchesSchedules` (same variable, #497) turns a schedule off
  and on and runs it now from a phone with `scheduleActions` (Run Now opens a workspace in the instance running `echo`),
  and checks the refusals. On the phone side, `-mock` sends demo schedules and acts on them (`-mockNoSchedules`: none;
  `-mockScheduleActionFails`: every action refused; `-mockShowSchedules YES` opens ⋯ › Schedules at launch, for
  screenshots); `swipeLeft:<text>` of the device driver opens a row's swipe actions.

- A phone answering the Antigravity CLI's question (#1018), by hand with a real agy: start it in a folder agy already
  trusts with `cmds new --cwd DIR -- agy` (never answer its folder-trust dialog), queue a prompt asking for a choice
  between two options with its question tool, then `CMDS_AGY_QUESTION_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt
  CMDS_AGY_QUESTION_E2E_PANE=<pane> swift test --filter SyncAgyQuestionE2ETests` (in `Packages/CmdsCore`) follows the
  chat, picks option 2 and checks that agy's selector is gone.
- A phone answering Claude Code's questions in its own words (#1282), with a stand-in: link `claude` to
  `scripts/perf/question-stub.py`, run it with an output file in a pane of the instance, report a session for the pane
  (`agent.report`), then `CMDS_OWN_ANSWER_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt CMDS_OWN_ANSWER_E2E_PANE=<pane>
  CMDS_OWN_ANSWER_E2E_FILE=<file> swift test --filter SyncOwnAnswerE2ETests` (in `Packages/CmdsCore`) answers two
  questions in a row, the second with 500 Japanese characters, and compares what arrived.
- Asking the assistant from a phone (#243 phases 3a to 3c): `SyncAssistantTests` (CmdsCore) covers the messages, the text
  checks and what a spoken answer to a card means. On macOS 26 or later, `CMDS_ASSISTANT_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt swift test --filter
  SyncAssistantE2ETests` (in `Packages/CmdsCore`) drives the instance's assistant with `debug.assistant` (`on` with
  `offscreen: true`, so its HUD never appears on screen, and without a microphone) and checks: off → refused; on → an
  answer, not spoken on the Mac and shown in the HUD with the phone's name; paused → answered and paused again; empty →
  invalid; cards (in a workspace it creates): Cancel on the phone drops one that needs a click (`rm -rf`, nothing runs),
  Confirm types `echo marker` and it runs, Return on the Mac answers the phone's card, and a card made on the Mac gets
  `onMac` with a "yes" from the phone leaving it waiting; a spoken yes from the phone (P3c) leaves the `rm -rf` card
  waiting and confirms an `echo` card. It is skipped on a Mac without the assistant. On the phone
  side, `-mock` answers requests (`MockAssistant`; "start …" makes a card, "delete …" one with a caution,
  `-mockAssistantOff` refuses them all), `-mockShowAssistant YES` opens the sheet at launch and `-mockAssistantAsk
  <text>` sends a request there (screenshots; `-mockAssistantSpoken YES` as said, and `-mockAssistantSpokenAnswer
  <text>` stands for what the microphone heard after the card); `AssistantTests` (UI tests) check the answer, Confirm
  and Cancel on cards, a spoken yes (it confirms only the card without a caution) and the refusal.

- The password manager and the login profile manager: `PasswordTransferTests` (CmdsCore) covers the CSV import and
  export (Chrome, Safari, Bitwarden headers, quoting, skipped rows, the later duplicate winning) and the password
  generator; `BrowserProfileCatalogTests` renaming (the store stays; a profile made with the old name gets a new one);
  `BrowserProfileFilesTests` a damaged list (kept aside) and one that cannot be read (not written over, #1306).
  Against an isolated instance, `CMDS_MANAGERS_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt swift test --filter
  BrowserManagersE2ETests` (in `Packages/CmdsCore`) drives `debug.passwords` (`add`, `edit`, `search`, `import`,
  `export`: never a password over the socket, the 0600 export file is checked instead; DEBUG builds only, without
  Touch ID, in the instance's own Keychain namespace, everything deleted at the end) and `debug.profiles` (`create`,
  `rename`, `choose`, `sites`, `clearSites`, `remove`: a workspace's chosen profile opens its new browser pane, a
  profile in use is not removed, a rename follows the pane). `CMDS_SIGNINS_E2E_PAIRING` (same file) with `--filter
  SyncSignInsE2ETests` checks ⋯ › Sign-ins on the phone (`SyncFeature.signIns`): the list carries no password (a
  marker password never appears in the frame), `deletePassword` removes exactly one item, a profile made from the
  phone can be chosen for a workspace (shared and automatic too), and any other action is refused.
  `SignInsTests` (UI tests, `-mock`) check the list, search, Remove with its confirmation, a new profile, a refused
  name and the workspace picker; `-mockNoSignIns` the empty state. Touch ID prompts, the clipboard and the sheets are checked
  by hand. These debug methods let anything on a Debug build's socket add, overwrite and export that build's
  passwords without Touch ID: never save real passwords in cmds Dev.
- A page an agent works on while its workspace is not shown (#1270): against an isolated instance,
  `CMDS_BROWSER_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt swift test --filter BrowserAgentRenderingE2ETests`
  (in `Packages/CmdsCore`) runs a script on the hidden page, shows its workspace, leaves it and checks that the next
  script finds the page visible and drawing; and that a page an agent starts on while the phone's picture of it is taken
  is not hidden when the picture is done. A third test shows and leaves the workspace while a script runs, and after a
  script, and checks that the page goes on drawing without another call (#1273).
- What a new terminal is given (#1288): `CMDS_TERMINAL_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt swift test
  --filter TerminalLaunchE2ETests` (in `Packages/CmdsCore`) opens a pane with a command and one with a shell and checks that
  the command ran and the shell has the pane's variables. Start the instance with `--env XDG_CONFIG_HOME=…` of a folder whose
  `ghostty/config` has `theme = light:NAME,dark:NAME`. The test cannot see a wrong setup: with one theme, a `theme` in
  `~/Library/Application Support/com.mitchellh.ghostty/config` (read after it) or after the terminal font was changed in the
  instance the fault does not show, so see it fail once on a build without the fix.

- Browsing files panes (#26 phase 4): `SyncListingTests` (CmdsCore) covers the messages, paths, the listing (order,
  cap, hidden items, links, pipes, permissions) and the files sent, on a temporary folder. On the phone side, `-mock`
  has a files pane in the report workspace with a small demo tree (`MockFiles`); `-mockWorkspace w-report -mockPane
  p-files` opens it at launch, `-mockShowHiddenFiles` lists hidden items, `-mockNoFilesBrowse` answers like a Mac
  without the feature.
  Against an isolated instance: `CMDS_FILES_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt swift test --filter
  SyncFilesBrowseE2ETests` (in `Packages/CmdsCore`) opens a temporary folder in a files pane, lists it and a subfolder,
  fetches a file, checks the errors and that the Mac pane did not move, and that a phone without the feature is
  refused; `testClosingThePaneStopsItsFile` closes the pane while a 10 MB file backs up on the Mac (the
  phone not reading) and expects the rest to stop with `notFound` for `requestFile` and the pane (#1010); `testARequestWaitsForTheFileOnItsWay`
  asks for a 10 MB file and two small ones in one burst: the second replaces the first while the big one is on its
  way and comes after it, with no error (#1013). It closes the workspace and removes the folder.

### Files panes on SSH hosts

The same throwaway sshd serves SFTP, starting in `<dir>/sftp-home` (so the "home" and the server Trash of the test
stay inside `<dir>`). Never point a test at your own hosts, keys or `localhost` through `~/.ssh`.

1. `Packages/CmdsSSH/Scripts/test-relay-sshd.sh start <dir> <port>`.
2. Real ssh, no app: in `Packages/CmdsCore`, `CMDS_FILES_E2E_DIR=<dir> swift test --filter SFTPEndToEndTests`
   (connect, upload and download a folder, edit a file (download, save over it with `posix-rename@openssh.com`, a
   change on the server asked), and the refusals: `cmds-test-unknown` with `accept-new` in its config stays
   out of its empty `known_hosts`, `cmds-test-changed` has another key pinned, `cmds-test-nokey` offers a key the server
   does not accept).
3. The app: an isolated instance started with `CMDS_FILES_SSH_CONFIG=<dir>/ssh_config`; `cmds files cmds-test-relay:`
   and `cmds files <local tmp dir>` in a workspace the test created, then `debug.files` (`select`, `copyToOther`,
   `moveToOther` from the remote pane only (a local move would put the originals in your Trash), `rename`,
   `newFolder`, `trash`, `paste {paths}`, `preview`, `reload`, `conflict`, `edit` (no app is opened unless
   `open: true`) and `editing`, then write the copy and check the server's file, `stopEditing`, `compare`, then
   `debug.compare` (`direction`, `delete`, `conflicts`, `path` + `choice`/`exclude`, `action`: `state`, `compare`,
   `hidden`, `sync` (no confirmation), `snapshot` (`appearance`: `light`/`dark`; take a second one after switching),
   `close`)), `cmds files compare` / `cmds files sync` between the
   remote folder and the local one, `cmds transfers` (`pause`, `cancel`,
   `retry` on a large file), the refusals in the pane's status, and a relaunch (remote panes wait for Connect).
4. `test-relay-sshd.sh stop <dir>` and delete `<dir>`.

The rules themselves (conflicts, cancel, retry, Trash, pipelining, drops) are unit-tested without a network against
an in-process SFTP server on a temporary folder (`SFTPTransferTests`).

### Remote access via SSH

`CMDS_SYNC_REMOTE_SSH_CONFIG=<file>` (isolated instances only) makes remote access run `ssh -F <file>`, so a test never
reads `~/.ssh`.

1. `Packages/CmdsSSH/Scripts/test-relay-sshd.sh start <dir> <port>` starts a throwaway sshd as the current user on
   127.0.0.1 (temp host keys, `authorized_keys`, client config with Host `cmds-test-relay` and its own known_hosts).
2. Put `{"enabled":true,"host":"cmds-test-relay","relayPort":<relay port>}` in `$CMDS_SUPPORT_DIR/sync-remote.json`
   and start the instance with `CMDS_SYNC_REMOTE_SSH_CONFIG=<dir>/ssh_config` and the switches above.
3. In `Packages/CmdsSSH`: `CMDS_SSH_E2E_DIR=<dir> CMDS_SSH_E2E_PORT=<port>
   CMDS_SSH_E2E_PAIRING=$CMDS_SUPPORT_DIR/sync-test-pairing.txt CMDS_SSH_E2E_RELAY_PORT=<relay port> swift test`
   (host key TOFU/mismatch, unauthorized key, restricted key, pairing refused over SSH, token → welcome/state, wrong
   certificate, phone-side and Mac-side tunnel drops).
4. `test-relay-sshd.sh stop <dir>` afterwards.

## Testing sync on a device

The sync paths can be checked end to end on a real iPhone without touching it: `xcrun devicectl` installs,
launches and screenshots the app over Wi‑Fi, the `CmdsDeviceDriver` UI test target taps and reads it, and
`cmds sync` shows the Mac's side. Wi‑Fi has to stay on for `devicectl`, so a debug build of the companion can
be told to use only one path. Use a device and Mac instance meant for testing, never the ones in use.

**Forcing a path (debug builds only).** Launch argument `-cmdsTransport <auto|network|bluetooth|ssh>`:
`bluetooth` connects only through `BluetoothTransport` (no LAN/AWDL attempt even though Wi‑Fi works), `ssh`
only through `SSHTransport` (remote access must be set up for that Mac), `network` never falls back. The same
choice is in the ⋯ menu (`moreMenu`) › "Transport (Debug)" (`debugTransport`) › "Transport: bluetooth"
(`transport.bluetooth`, …; the driver's `tap:` also matches the labels); it reconnects at once, wins over the launch
argument for that run and is remembered for later launches without the argument. Every mode keeps the pinned TLS
check; a path that cannot be used fails with a reason instead of falling back. Release builds ignore the argument and
hide the menu.

**Reading the phone's state.** The status badge (`connectionStatus`) carries, in debug builds, an
accessibility value like
`mode=bluetooth path=bluetooth | bluetooth: welcome` or
`mode=bluetooth path=none | bluetooth: error: Bluetooth is off. | lastError: bluetooth: Bluetooth is off.`
(release builds: the path, or the last error). Stages per path: network `connecting`; Bluetooth
`waiting for Bluetooth`, `scanning`, `found peripheral, connecting`, `connected peripheral, reading service info`,
`opening L2CAP (PSM n)`, `L2CAP open, TLS handshake`; SSH `connecting to the relay host`,
`relay login ok, opening the forward`, `forward open, TLS handshake`; then `TLS ok, hello sent` and `welcome`,
or `error: <reason>`. Debug builds also show it as a row at the bottom of the workspace list
(`syncDiagnostics`). No tokens, keys or codes appear in it.

**Mac side.** `cmds sync` (`--json` for everything; socket API `sync.status`, refused on SSH-pane sockets):

```
sync       enabled · Listening on port 47961 · identity 41F2-E114-519A · 1 paired
bonjour    on · "Mac"
bluetooth  allowed · authorization allowedAlways · manager poweredOn · advertising on · PSM 193 · 1 channel · Advertising (PSM 193)
ssh relay  off · forwarding off · Off
  ✓ iPhone  bluetooth:1a2b3c4d  bluetooth  2 panes  sent 1.2 MB  received 3.4 KB  for 1m05s
```

`authorization` is the Mac app's Bluetooth permission (`allowedAlways`, `denied`, `restricted`,
`notDetermined`); `manager` is `off` while the peripheral is not running (sync off, "Allow Bluetooth Sync"
off, `CMDS_SYNC_NO_BLUETOOTH`). A connection is `…` until its `hello` authenticated.

**Commands** (`UDID` = the test device, `$SOCK` = the Mac instance's socket):

```sh
# Build and install the debug companion and the driver once.
xcodebuild -scheme CmdsCompanion -destination id=$UDID -derivedDataPath build/dd-ios -allowProvisioningUpdates build
xcrun devicectl device install app --device $UDID build/dd-ios/Build/Products/Debug-iphoneos/CmdsCompanion.app
xcodebuild -scheme CmdsDeviceDriver -destination id=$UDID -derivedDataPath build/dd-driver -allowProvisioningUpdates build-for-testing

# Launch forced to Bluetooth (the app reconnects to its most recent Mac).
xcrun devicectl device process launch --device $UDID --terminate-existing tokyo.n-n.cmds.companion -cmdsTransport bluetooth

# Wait until it is connected over Bluetooth, then print the diagnostics.
TEST_RUNNER_CMDS_UI_SCRIPT='waitValue:connectionStatus~path=bluetooth~45;;value:syncDiagnostics' \
  xcodebuild test-without-building -xctestrun build/dd-driver/Build/Products/CmdsDeviceDriver_*.xctestrun \
  -destination id=$UDID | grep CMDS_UI_VALUE

# Or switch the running app without relaunching it.
TEST_RUNNER_CMDS_UI_SCRIPT='tap:moreMenu;;tap:debugTransport;;tap:transport.ssh;;waitValue:connectionStatus~path=ssh~45' \
  xcodebuild test-without-building -xctestrun build/dd-driver/Build/Products/CmdsDeviceDriver_*.xctestrun -destination id=$UDID

# The Mac's view of the same connection.
cmds --socket $SOCK sync --json | jq '.bluetooth, [.clients[] | {deviceName, authenticated, peer, path}]'

# Back to normal.
xcrun devicectl device process launch --device $UDID --terminate-existing tokyo.n-n.cmds.companion -cmdsTransport auto
```

Screenshots: `xcrun devicectl device capture screenshot --device $UDID --destination shot.png`.

The phone must already be paired with the Mac instance under test (pairing over Bluetooth works with a
scanned QR code; pairing codes are refused over SSH). For Bluetooth the instance must run without
`CMDS_SYNC_NO_BLUETOOTH`, and `cmds sync` should show `authorization allowedAlways` and `advertising on`.

## Testing on a device with an isolated instance

A real iPhone can be checked against a DEBUG isolated instance instead of the Mac in use (#500): start it with
`CMDS_SYNC_TEST_PAIRING=lan CMDS_SYNC_NO_BONJOUR=1 CMDS_SYNC_NO_BLUETOOTH=1` and its own `CMDS_SUPPORT_DIR`. It listens
on the network and writes `sync-test-pairing.txt` with this Mac's LAN address. The firewall allowed the Apple Development
signed Debug app without asking ("automatically allow downloaded signed software"). Set
`debug.schedule_clock '{"offset": 0, "capture": true}'` first so `cmds notify` adds no macOS notifications.

On the phone, with the device driver (below): ⋯ › Switch Mac… › manual host `<LAN address>:<port>` › Connect › Pair
Without Camera, compare `pairingFingerprint` with `fp` (first 6 bytes in hex), It Matches, `tap:pairingCode;;type:<code>`.
Screenshots: `xcrun devicectl device capture screenshot`. Afterwards: ⋯ › Unpair This Mac, cancel the pairing sheet,
choose the Mac in use under "On This Network" and wait for `connectionStatus` to say `welcome`; uninstall
`tokyo.n-n.cmds.devicedriver.xctrunner` if it was not there before.

## The device driver

`iOS/UITests/DeviceDriverTests.swift` drives the already-installed, already-running companion (device or simulator)
without reinstalling or relaunching it. Steps come from `CMDS_UI_SCRIPT` (passed as `TEST_RUNNER_CMDS_UI_SCRIPT`),
separated by `;;`:

| Step | Effect |
|---|---|
| `tap:<label or identifier>` | Tap the first element with that label/identifier |
| `tapContains:<text>` | Tap the first element whose label contains the text |
| `tapText:<text>` | Tap the first static text containing the text |
| `type:<text>` | Type into the focused element (`\n` = return) |
| `wait:<seconds>` | Wait |
| `pinch:<scale>` | Pinch the terminal screen (>1 zooms in) |
| `swipe:<down\|up>[~count]` | Swipe the terminal screen (down scrolls back into earlier output); without one, the window (scrolls a list) |
| `value:<identifier>` | Print `CMDS_UI_VALUE <identifier> <accessibility value>` |
| `waitValue:<id>~<text>[~secs]` | Wait (default 30 s) until that value contains the text, else fail |
| `back` | Navigation bar back button |
| `dump` | Print the accessibility tree between `CMDS_UI_DUMP_BEGIN` / `CMDS_UI_DUMP_END` |

Elements are found by accessibility identifier (e.g. `terminalScreen`, `connectionStatus`, key bar keys such as
`left`, `esc`, `ctrlc`), never by localized text.

## The simulator companion against an isolated instance

The simulator shares the Mac's loopback, so the companion can pair with an instance started with
`CMDS_SYNC_TEST_PAIRING=1 CMDS_SYNC_NO_BONJOUR=1 CMDS_SYNC_NO_BLUETOOTH=1` (DEBUG build, own `CMDS_SUPPORT_DIR`) and
show real panes, e.g. a workspace made with `cmds new` that ran `seq 1 1500` (earlier output, #19).
`sync-test-pairing.txt` is a `cmds-pair://v2?host=…&port=…&fp=…&code=…` URI. Launch the companion with
`-noNotify -AppleLanguages '(en)' -AppleLocale en_US` (the steps below use English labels), then drive it:

1. `tap:manualHost;;type:127.0.0.1:<port>;;tap:Connect;;wait:3;;tap:Pair Without Camera;;wait:3;;dump`
2. Check the label of `pairingFingerprint` in the dump against `fp` (base64url; its first 6 bytes in hex read
   `XXXX-XXXX-XXXX`).
3. `tap:It Matches;;wait:2;;tap:pairingCode;;type:<code>` pairs at the sixth digit.

Never pick a Mac under "On This Network": that is the instance someone works in.

## UI tests in the simulator

`TerminalScreenTests` (same target) launches the companion with `-mock -noNotify` and the demo flags it needs
(`-mockFullScreenTUI`, `-mockStreamOutput`, `-mockJapanese`, `-mockNoHistoryStream`, `-uiTestProbes`;
[reference/environment.md](../reference/environment.md#ios-companion-launch-arguments)) and checks rendering against the
demo data: the zoomed TUI, earlier output, and earlier output that keeps up while it is read (#22: the rows on screen
must not change, compared as text and as screenshots, and the rows above the screen must have no gap). It skips itself
on a real device. Run it with `-only-testing:CmdsDeviceDriver/TerminalScreenTests` and the companion installed on the
simulator. `-mock` alone (or "Try with demo data" on the connect screen) runs the app without a Mac.

## Terminal engine harness

`GhosttyHarness.swift` builds a one-window libghostty test app when compiled with
`SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG CMDS_GHOSTTY_HARNESS'`; its `CMDS_HARNESS_*` variables are listed in
[reference/environment.md](../reference/environment.md#libghostty-harness).
