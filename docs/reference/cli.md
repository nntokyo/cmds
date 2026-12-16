# `cmds` command line tool

> Reference for every `cmds` command, its targeting rules, output and exit codes.

`cmds` controls the running app over its Unix socket ([api.md](api.md)). Output and error messages are always
English, whatever the app's language: scripts and agents parse them
([internals/localization.md](../internals/localization.md#what-stays-english)).

## Getting it

- Every terminal opened by cmds has the bundled CLI (`cmds.app/Contents/Resources/bin/cmds`) first on its `PATH`.
- For other terminals: **cmds › Install Command Line Tool…** symlinks `/usr/local/bin/cmds` to the bundled binary
  (asks for an administrator password if `/usr/local/bin` is not writable).
- From source: `swift build --package-path Packages/CmdsCore --product cmds`.

## Targeting

Inside a cmds terminal the CLI sends `CMDS_PANE_ID` / `CMDS_WORKSPACE_ID` as explicit params, so commands act on
*that* pane/workspace even when another one is focused. The workspace is the one the pane is in now: a
[moved](../guide/workspaces-and-panes.md#moving-panes) pane keeps the `CMDS_WORKSPACE_ID` it started with, so the CLI
looks its pane up (`workspace.list`) first. `--pane P` / `--workspace W` override this. Outside cmds,
the focused pane of the selected workspace is used. Browser commands without `--pane` use the focused browser pane of
the current workspace, else its first browser pane.

The socket is `$CMDS_SUPPORT_DIR/cmds.sock` (isolated test instances, see [internals/testing.md](../internals/testing.md#isolated-instances)),
else `$CMDS_SOCKET_PATH`, else `~/Library/Application Support/cmds/cmds.sock` (`…/cmds-dev/cmds.sock` for the CLI
bundled in a Debug build, #247); `--socket PATH` overrides all of them.

## Commands

| Command | What it does |
|---|---|
| `cmds ping` / `cmds identify` | Check the app is up / show version, pid, socket path. `ping` exits 1 with "cmds is running but not responding (main thread blocked for N s; sample: …)" while the app hangs |
| `cmds quit` | Quit the app without the "agents are running" confirmation (scripted updates: `cmds export` → `cmds quit` → start the new build → `cmds import`) |
| `cmds ls` | Workspaces (branch, cwd, ports, `CPU 12% · 1.2 GB`, `!` attention, sidebar text) with a tree of panes (`>` focused; `(t…)` a pane's tag) |
| `cmds tag [--pane P]` | A terminal pane's tag (`t1a2b3c4d`, made on first use): its name across cmds restarts, when the `p…` id changes. Every `--pane` takes it (`cmds send --pane t1a2b3c4d --enter …`) |
| `cmds ports [--workspace W]` | TCP ports the workspaces' processes listen on: `http://localhost:PORT`, workspace id and title (`*` = the current workspace). `--json`: `[{port, url, workspace, title}]`. In the sidebar, clicking a port opens it in a browser split |
| `cmds stats [--watch [seconds]]` | CPU and memory: the Mac (CPU of all cores, memory used / installed, swap used / swap files, memory pressure) and each workspace's processes (CPU like Activity Monitor: 100% = one core), plus an `awake` line (idle-sleep assertion, whether closing the lid sleeps the Mac; JSON `keepAwake`, see [Keeping the Mac awake](../guide/workspaces-and-panes.md#keeping-the-mac-awake)). `--watch`/`-w` refreshes every 2 s or the given seconds; with `--json` one JSON object per line |
| `cmds top [--leftover] [--limit N] [--workspace W] [--pane P]` | The heaviest processes started from cmds terminals: pid, memory (physical footprint), CPU, pane, workspace (`(leftover)` when its pane or workspace was closed), start time, command; then the count and their memory. `--leftover` only leftovers, `--limit` 1–500 (default 20). `--json`: `{processes: [ProcessEntry], total, totalMemoryBytes}`. Not from SSH panes. See [Memory and leftover processes](../guide/workspaces-and-panes.md#memory-and-leftover-processes) |
| `cmds kill <pid> [--force]` | Stop a process `cmds top` lists (SIGTERM; SIGKILL with `--force`/`-f`). Any other pid, pid 1 and cmds itself are refused by the app (it checks pid and start time). Not from SSH panes |
| `cmds sync` | iOS sync status (read-only): listener port, Bonjour, Bluetooth (permission `authorization`, peripheral state, advertising, PSM, failures in a row and since when), SSH remote access, and each connection (device, authenticated, peer `ip` / `bluetooth:…` / `ssh:…`, panes, bytes, connected for). `--json` for the full report; see [Testing sync on a device](../internals/testing.md#testing-sync-on-a-device) |
| `cmds sync devices` | Paired iPhones and iPads: id, name, connected from / last seen (local time), paired date. `--json` |
| `cmds sync revoke <id\|name>` | Unpair one device (disconnected at once; must pair again). Takes an id, an id prefix of 4+ characters or the name, when exactly one device matches; the others stay paired |
| `cmds new [--title T] [--cwd DIR \| DIR] [--account NAME\|auto] [-- cmd…]` | New workspace (default cwd: current directory; a bare `DIR` is the same as `--cwd DIR`, must be an existing directory and cannot be combined with `--cwd`); prints its id. `--account`: the shell gets that Claude account's `CLAUDE_CONFIG_DIR` (`auto` = the first account without a limit), e.g. `cmds new --account work -- claude` ([Several Claude accounts](../guide/ai-agents.md#several-claude-accounts)) |
| `cmds new --ssh HOST [--remote-cwd DIR] [--title T]` | New SSH workspace ([SSH workspaces](../guide/workspaces-and-panes.md#ssh-workspaces)) |
| `cmds new --worktree BRANCH [--base REF] [--path DIR] [--cwd DIR \| DIR] [--title T] [--account …] [-- cmd…]` | New workspace in a new git worktree of the repository of `--cwd` (default: current directory): fetches, creates branch `BRANCH` from `--base` (default: the repository's default branch, the remote's when there is one, e.g. `origin/main`) without an upstream, and the worktree in `--path` (default `<repo>-worktrees/<branch>` next to the repository, `/` → `-`). An existing branch (also on the remote), an existing path or a path inside the repository is an error. A failed fetch is a warning on stderr. Prints the workspace id ([Worktree workspaces](../guide/workspaces-and-panes.md#worktree-workspaces)) |
| `cmds changes [ws]` | Show Changes: the commits since the base and one diff from the merge base to the working tree (with untracked files) in the workspace's diff preview; base = the worktree's for one cmds created, else the default branch. Prints the preview pane id |
| `cmds reconnect [pane]` | Reconnect an SSH pane whose `ssh` exited |
| `cmds remote-helper` | Print `cmds-remote.sh`, the sh client for servers reached through an SSH pane |
| `cmds select <id\|index\|title>` | Select a workspace (index is 1-based like ⌘1…⌘9) |
| `cmds tile [--all \| --off \| <ws>…]` | Tiled view: show the given workspaces (ids, indexes or titles; at least two) side by side, `--all` every workspace the sidebar shows (up to 9), `--off` one workspace again; without arguments prints what is tiled (`tiled (selected): *w2 w3`, `*` = active; rows of a dragged arrangement are separated by ` / `, e.g. `w1 / *w2 w3`). Workspaces given here get the automatic layout. See [Tiled view](../guide/workspaces-and-panes.md#tiled-view) |
| `cmds close [ws]` / `cmds rename [ws] <title>` | Close / rename a workspace (default: current) |
| `cmds move [ws] up\|down\|<position>` / `cmds move --group G up\|down` | Reorder: one step in the sidebar (as ⌃⌥⌘↑/↓: leaves a group past its edge, steps over a group) or to a position (1 = top, as `cmds ls` numbers; keeps the group); `--group` moves a whole group (#525) |
| `cmds group ls` | Workspace groups and their workspaces (▸ collapsed); `cmds ls` shows each workspace's `{group}` |
| `cmds group set <group> [ws…]` / `cmds group unset [ws…]` | Put workspaces (default: current) in a group (made when new; they move next to its other workspaces) / take them out |
| `cmds group rename <group> <name>` / `cmds group rm <group>` | Rename a group / ungroup (its workspaces stay where they are) |
| `cmds group collapse <group>` / `cmds group expand <group>` | Collapse / expand a group in the sidebar |
| `cmds group show <group>` | Show the group's workspaces side by side (tiled view), as clicking its header does |
| `cmds close [ws] --remove-worktree` | Close the workspace and remove its worktree with `git worktree remove`, only one cmds created that no other workspace is in. Refused, with the workspace left open, while the worktree has uncommitted changes, untracked files or commits on no remote branch and not on its base; prints `removed worktree PATH` |
| `cmds split [right\|down] [--pane P] [--browser URL \| --ssh HOST [--remote-cwd DIR]] [--cwd DIR] [--account NAME\|auto] [--no-focus] [-- cmd…]` | Split a pane; prints the new pane id (`--no-focus` keeps the keyboard where it is). The new pane remembers the terminal it was split from, so an agent there may close it, and read and type into a terminal one, with `cmds mcp` (#165, #171). Splitting an SSH pane without `--cwd`/command connects to the same host again. `--account` as for `cmds new` (local terminals only); without it the new pane does not take the split pane's account |
| `cmds panes [--workspace W]` | List panes |
| `cmds focus <pane>` / `cmds close-pane [pane]` | Focus / close a pane |
| `cmds tab [--pane P] [--browser URL] [--cwd DIR] [--no-focus]` | Open a tab beside a pane (default: the current one): a browser tab in a browser pane or with `--browser`, else a terminal (in `--cwd`, default the pane's directory). Prints the new pane id. See [Tabs](../guide/workspaces-and-panes.md#tabs) |
| `cmds pane move <pane> [--to WS] [--beside P [--tab]] [--side left\|right\|top\|bottom] [--new-workspace] [--no-focus]` | Move a pane: `--beside P` on `--side` (default right) of pane P (in P's workspace, also within its own), with `--tab` into P's tab group instead, `--to WS` (id, 1-based index or title) into that workspace beside its focused pane, `--new-workspace` into a new workspace after its own (a pane alone in its workspace stays). What runs in it keeps running (same pane id, processes, scrollback, page); a workspace left without panes closes. `--no-focus` keeps the keyboard and the shown workspace. Prints the workspace the pane is in now (`--json`: `{pane, workspace}`). See [Moving panes](../guide/workspaces-and-panes.md#moving-panes) |
| `cmds pane swap <a> <b>` | Swap the places of two panes, in one workspace or across two |
| `cmds send [--pane P] [--enter] <text…\|->` | Type text into a terminal (`-` reads stdin; `--enter`/`-e` appends Return). `--json`: `{"commandSeq"}` for `cmds wait --after` |
| `cmds wait [--pane P] [--after N] [--timeout S] [--lines N]` | Wait until a command finishes in a terminal pane (shell integration): prints `exit 1 after 12.3 s` and exits with that code; `--after N` waits for one after the pane's N-th finished command (`commandSeq` of `cmds send --json`), so one that already ended is not missed; after `--timeout` (default 600 s) exits 124; when the shell itself ends (`exit`) it says so and exits 1; `--lines N` then prints the pane's last N lines, as `terminal_wait` does |
| `cmds read [--pane P] [--scrollback N \| --lines N \| -n N]` | Print the screen, or the last N lines including scrollback |
| `cmds pane export [--pane P] [--ansi] [--force] <file>` | Write a terminal pane's whole scrollback and screen to a file (#253): plain text with wrapped lines joined, or with `--ansi` the colours as ANSI escape codes. Mode 0600; an existing file only with `--force`; relative paths resolved against the current directory. Read in chunks while the pane runs; prints `wrote N rows to FILE (B bytes)` and how many rows the scrollback limit dropped meanwhile, if any ([guide](../guide/workspaces-and-panes.md#exporting-the-scrollback)) |
| `cmds notify [--title T] [--pane P] [--level L] <body…>` | Light the attention ring + sidebar text (+ macOS notification when cmds is in the background). `--level` `info` (default), `success`, `warning` or `error` colours the text and adds `✓` `⚠︎` `✗`; `error` lights the ring red |
| `cmds status [--workspace W] [--level L] <text…>` | Set the sidebar text without ringing (`""` clears); `--level` as for `notify` |
| `cmds doctor [--json]` | What is degraded in the running cmds, one line per check (`ok` / `note` / `warn`, then `→` what to do): version and an update waiting for a restart, Resume Agent Sessions and Open at login, schedules (read only, set aside, cannot run, dropped in 7 days), Claude Code sessions whose CronCreate jobs are not moved to schedules yet (`cmds schedule from-session`), local panes whose interactive agy does not report to cmds (their session would not resume), hangs in 24 h, memory pressure, Bluetooth sync failing. Exits 1 when a check warns. Read only |
| `cmds launch-at-login [on\|off]` | Show or set Open cmds at login (off by default): `on`, `off`, `needs approval: …` (switched off in System Settings › General › Login Items) or `unavailable: …` (not in an Applications folder) ([Resuming sessions](../guide/ai-agents.md#resuming-sessions)) |
| `cmds shortcuts [--all]` | The menu shortcuts: key, id and menu of each item (`*` changed); `--all` also items without a key ([Changing shortcuts](shortcuts.md#changing-shortcuts)) |
| `cmds shortcuts set <ID> <KEYS>` / `reset [<ID>]` | Changes one item's key (`cmd+shift+d`, `""` for none; refused when another item has it), or brings back one default or all |
| `cmds env [--workspace W]` | The workspace's environment variables ([Workspace environment variables](../guide/workspaces-and-panes.md#workspace-environment-variables)): names only, and where each secret is kept. `--json`: the API's answer |
| `cmds env secret [--delete] <NAME>` | Reads the value from standard input (without echo in a terminal), keeps it as cmds' own Keychain item and sets `NAME` in the workspace to it; `--delete` removes both |
| `cmds project [show\|run] [--workspace W]` | The workspace's `.cmds.json` ([Project commands](../guide/workspaces-and-panes.md#project-commands-cmdsjson)): `show` (default) prints its path, what it runs and whether it was confirmed; `run` opens a terminal per command and the pages, only for a file confirmed in the app (Workspace › Run Project Commands), else exit 1. `--json`: the API's answer |
| `cmds open [--pane P] [--down] [--no-focus] [--diff] <file\|->` | Show a local file in a preview pane split to the right (`--down`: below); prints the pane id. Images in an image view; PDF, video, Office, text/code in Quick Look; Markdown rendered (GitHub style, dark mode, local images); unified diffs (`.diff`/`.patch`, or any file with `--diff`) coloured with line numbers. Reloads when the file changes (atomic saves too); a deleted file shows a placeholder until it is back. Relative paths are resolved against the current directory; `-` saves stdin to a temporary file (`git diff \| cmds open --diff -`). `--pane` naming a preview pane replaces its file. Refused in SSH panes (the file is on the server). In the app: File › Open in Preview… (⇧⌘O), or ⌘-click a file path in a terminal |
| `cmds files [--pane P] [--down] [--no-focus] [--tree] [PATH \| HOST:PATH \| SHARE-URL]` | List a folder in a files pane split to the right (`--down`: below); prints the pane id. `s3://[profile@]bucket[/folder]` lists an S3-compatible bucket with that AWS CLI profile's keys (#499). `SHARE-URL` (`smb://server/share[/folder]`, `https://…` for WebDAV, `afp://…`) mounts the network share after you agree in cmds and lists it (macOS asks for the password; never put it in the URL; #499). `--tree` shows the folder tree beside the list. `PATH` defaults to the current directory; a file's folder opens with the file selected. `HOST:PATH` lists a folder on an SSH host over SFTP with your ssh (never a password; host keys checked): `PATH` absolute, `~/…`, relative to the remote home or empty; a colon before any `/` makes it remote, as with scp (`./a:b` for a local name with a colon); connection errors show in the pane. `--pane` naming a files pane (of the same host) shows the folder there instead. Refused in SSH panes. In the app: File › New Files Pane (⇧⌘E), New Remote Files Pane… (⌥⇧⌘E). See [Files panes](../guide/files.md) |
| `cmds files compare [--to-right\|--to-left\|--both] [--delete] [--conflicts RULE] [--hidden] [--same] LEFT RIGHT` | Compare two folders (paths or `HOST:PATH`) recursively by name, size and date, and show the plan of a sync: one line per difference with its action (`→` copy to the right, `←` to the left, `✕L`/`✕R` to that side's Trash, `?` an unsettled conflict), status and path, then the counts. Default `--both`. `--json`: `FolderCompareInfo` ([API](api.md#types)). See [Comparing and syncing](../guide/files.md#comparing-and-syncing-folders) |
| `cmds files sync (--to-right\|--to-left\|--both) [--delete] [--conflicts RULE] [--hidden] LEFT RIGHT` | Compare again and queue the plan as one transfer (`cmds transfers`); prints its id or `nothing to sync`. One-way copies new and modified items (`--delete`: extra items on the target go to its Trash); `--both` copies missing items both ways and settles items that differ with `--conflicts` (`newer` default, `left`, `right`, `skip`) |
| `cmds transfers [list]` | The transfer queue (copies and moves to and from SSH hosts, uploads of edited files): id, state (`queued`, `running`, `paused`, `waiting` for an answer in the app, `done`, `failed`, `cancelled`), what goes where, bytes, counts, then one line per failed item. `--json`: `[TransferInfo]` ([API](api.md#types)). See [Transfers](../guide/files.md#transfers) |
| `cmds transfers pause\|resume\|cancel\|retry ID`, `cmds transfers clear` | Control a transfer; `retry` runs the items of a failed or cancelled transfer that did not finish; `clear` removes finished transfers |
| `cmds browser open [--pane P] [--no-focus] [--reuse] [--profile NAME] <url>` | Open a page: a new tab of the workspace's browser pane, else a browser split to the right (Settings › General › Open new pages in tabs; off: always a split); prints the pane id. `--reuse` (agents): a page this terminal opened before is loaded again in its tab, and beyond 10 such tabs the oldest in the background close. `--profile`: the login profile (`""`: shared; default: the pane's) |
| `cmds browser profile [--pane P] [NAME \| --shared] \| --remove NAME` | Show or set the [login profile](../guide/workspaces-and-panes.md#login-profiles) of a browser pane (its page loads again there) or of the pages a terminal opens; `--remove` deletes a profile's cookies and storage (refused while a pane uses it) |
| `cmds browser navigate [--pane P] <url>` | Load a URL: an address (scheme optional), a file path (`/…`, `~/…`), `mailto:`/`tel:` (handed to their app) or search words ([guide](../guide/workspaces-and-panes.md#the-address-bar)). Input with nothing to load (empty, `http://exa mple.com`) fails (exit 1) |
| `cmds browser url [--pane P]` | Print URL and title. When the page did not load (connection refused, untrusted certificate, too many redirects…) or its web content process ended, the URL is the one that failed and `the page did not load: <reason>` goes to stderr (`--json`: `error`) |
| `cmds browser find [--pane P] [--backwards] [--case-sensitive] <text>` | Find text in the page as ⌘G in its find bar does: select and scroll to the next match from the current one (`--backwards`: the previous), wrapping. Prints `found`; no match: `not found`, exit 1 |
| `cmds browser eval [--pane P] [--timeout SEC] <script\|->` | Run JavaScript and print the JSON result. Promises are awaited; an expression may use `await`; statements with top-level `await` must `return` their value. Also works on pages whose Content Security Policy forbids `unsafe-eval`; there, statements must always `return` their value. Fails when the script has not finished after `--timeout` seconds (default 30, at most 300); a page that stopped responding (a script that never yields) is then reloaded, and the error says so |
| `cmds browser snapshot [--pane P] [--full] [--selector S] [--device D[,D…]] [-o file.png]` | PNG of the visible page (to stdout when piped, also with `-o -`); with a device size set on the pane, the page at that size. `--full`: the whole page (up to 16384 CSS px tall); `--selector`: the first matching element; `--device`: a preset or `WIDTHxHEIGHT` instead of the pane's size, up to 4 comma-separated, each loaded again off screen (same cookies, not the pane's in-page state); several need `-o shot.png` (not `-o -`) and are written as `shot-<device>.png`. The pane is not scrolled or resized. Against an app older than these options: an error saying to update cmds |
| `cmds browser device [--pane P] [--rotate] [--ua UA] [--scheme light\|dark\|system] [--list] [<device\|WxH\|off>]` | Show the page at a device size: a preset (`--list`: `iphone-se`, `iphone`, `iphone-pro-max`, `pixel`, `ipad`, `ipad-landscape`, `desktop-1280`, `desktop-1440`, `desktop-1920`), `WIDTHxHEIGHT` in CSS pixels (100–4096) or `off` (fill the pane). A preset also sets its user agent; `--ua` another one (`""` = WebKit's own); `--rotate` swaps width and height; `--scheme` sets `prefers-color-scheme`. Only what is given changes; without arguments prints the current settings (`--json`: `BrowserEmulation`, [API](api.md#types)). Kept per pane. Not emulated: pixel ratio, touch, `<meta viewport>`, reduced motion ([guide](../guide/workspaces-and-panes.md#device-sizes-and-color-scheme)) |
| `cmds browser responsive [--pane P] [--devices D,D[,D…]] [--no-sync-scroll \| --sync-scroll] [--off] [--no-focus] [<url>]` | The responsive view: the page at 2–4 sizes side by side in one pane (default `iphone,ipad,desktop-1440`), navigation and (proportional) scrolling in step, reload all, `file://` pages reloaded on save. With a URL opens a new browser split and prints its id; otherwise acts on a browser pane and prints the state. `--off` shows the page once again (frees the frames' processes). Kept per pane ([guide](../guide/workspaces-and-panes.md#responsive-view)) |
| `cmds browser watch [--pane P] [--dir DIR \| --off \| --status] [--remote \| --no-remote]` | Reload the page when files in a folder change (#252): `--dir` (relative to the current directory), else the folder watched before, else the workspace's folder (or a `file://` page's). Ignores `.git`, `node_modules`, build folders, dot files and `name~` backups; debounced 0.3 s; only local pages (`file://`, `localhost`, `127.0.0.1`, `::1`) unless `--remote`; watched only while the pane is on screen. `--status` prints the state (`not watching: …` when the folder is gone or cannot be watched), `--off` stops. Not kept across relaunches ([guide](../guide/workspaces-and-panes.md#reload-on-file-changes)) |
| `cmds harness report\|suggest\|skill\|review [options]` | Grow the Claude Code setup from `~/.claude`: an overview, an improved CLAUDE.md (`suggest [--project DIR\|--global] [--days N] [--instruction TEXT]`), a skill from memory (`skill [--project DIR] [--files …]`), a day's review (`review [--date YYYY-MM-DD] [--language L]`); `--model M`, `--open`, `--yes`. Applies only after asking, with a backup. See [Growing the harness](../guide/ai-agents.md#growing-the-harness) |
| `cmds browser source [--pane P] [--rendered] [--fetch] [--open] [-o FILE]` | The page's HTML as the server sent it, from the cache (not cached: the DOM, noted on stderr; `--fetch` asks the server again instead; `--rendered`: the DOM now), at most 5 MB; `--open` also shows it in a source tab. See [Developer tools](../guide/workspaces-and-panes.md#developer-tools) |
| `cmds browser seo [--pane P] [--crawl N] [--open]` | SEO check of the page (`--crawl N`: also up to 50 linked pages of the site, see [Developer tools](../guide/workspaces-and-panes.md#developer-tools)): `SEO 72/100  URL`, then `✗` problems, `!` warnings, `i` notes, `✓` passed; exit 1 when a check failed; `--open` shows the report in a tab; `--json` the checks and the page facts |
| `cmds browser console [--pane P] [--level L] [--limit N] [--clear] [--follow] [--show\|--hide]` | The page's console messages, uncaught errors and unhandled promise rejections, recorded from the start of each page (the last 1000; main frame only): `HH:MM:SS level  text (file:line:col)`. `--level debug\|log\|info\|warn\|error` that level and more severe; `--clear` empties the record after printing; `--follow` keeps printing new ones; `--show` / `--hide` open or close the console drawer. `--json`: `{entries: [{seq, level, source (console/error/rejection), text, time, url, location?}], dropped, last}` ([guide](../guide/ai-agents.md#browser-devtools)) |
| `cmds browser network [--pane P] [--failed] [--resources] [--since N] [--limit N] [--clear]` | The page's fetch and XHR requests, recorded from the start of each page (the last 500; main frame only): `HH:MM:SS METHOD STATUS duration kind URL size (error)`. `--failed` only those without an answer (status 0) or with 4xx/5xx; `--resources` adds scripts, styles, images and the document from Resource Timing (no method or status); `--since N` after seq N; `--clear` empties the record after printing. `--json`: `{entries: [{seq, kind (fetch/xhr/resource), method, url, status, error, duration, size, initiator, time, page}], dropped, last}` |
| `cmds browser tree [--pane P] [--selector S] [--max N]` | The page as a tree of roles and names with refs: `- textbox "Email" value="…" [ref=e4]` (links, buttons, fields, headings, images, landmarks, lists; hidden elements left out; at most 2000 nodes). `--json`: `{nodes, text, title, url, truncated, count}` |
| `cmds browser click [--pane P] <ref\|selector>` | Click an element by ref (`e12`, from `cmds browser tree`) or CSS selector: scrolled into view, pointer and mouse events, then a click |
| `cmds browser upload [--pane P] [--via auto\|chooser\|drop] <ref\|selector> <file…>` | Give files to a file field or its label through the page's file dialog (cmds clicks it and answers the dialog; set directly when none opens), or drop them on any other element; `--via chooser` for a button that opens the dialog itself, `--via drop` to drop; read by the CLI (at most 10, 20 MB together). Only into a browser pane opened from the calling terminal (others are refused, 403); files where secrets are kept are never read: `~/.ssh`, `~/.aws`, `~/.config/gcloud`, `~/.gemini`, `~/.claude*`, `~/Library/Keychains`, inside `.git`, `.env` / `.env.*`, `*credentials*`, `*.pem`, `*.key`, `id_*` (symbolic links judged by their target). Every upload is noted in `<support dir>/uploads.log` (time, page origin, file, bytes, panes; 0600) and shown in the workspace's sidebar text |
| `cmds browser fill [--pane P] <ref\|selector> <value\|->` | Fill a text field, textarea, contenteditable, select (option value or text) or checkbox / radio (`true`/`false`) and send `input` and `change` |
| `cmds browser point [--pane P] [--prompt TEXT] [--timeout SEC]` | Ask the user to click an element of the page (shows the pane, lights its ring, shows the prompt; the keyboard stays where it is) and print its facts: page, element, selector, source, components, box, styles, HTML (`--json`: `{element, url, title, text}`). Fails when the user cancels (exit 1) or after the timeout (default 120 s, at most 600) |
| `cmds browser wait-for [--pane P] (--selector S \| --text T) [--timeout SEC]` | Wait for a visible element or text (default 5 s, at most 60; 0 checks once); prints its ref, or fails with a timeout error. Keeps waiting when the page navigates meanwhile |
| `cmds events` | Stream `notification`, `workspace.changed`, `pane.changed`, `workspaces.changed`, `schedule.changed`, `schedule.run` events as JSON lines |
| `cmds rpc <method> [json-params\|-]` | Raw API call, e.g. `cmds rpc pane.split '{"direction":"down"}'` |
| `cmds agents` | Coding agents in cmds panes: per pane the figures of Claude Code's status line (`ctx 53% 527k/1M │ $117.99 ($34.53/h) │ ⏱ 3h25m api 3h40m(107%) │ +17642 -330 │ cache ●98%`) or Codex context/tokens, then account limits per agent (5h / 7d / spend, reset times). `cmds ls` shows a short agent summary per pane, `cmds stats` the limits |
| `cmds agents --subagents [--pane P]` | Claude Code subagents (running and just finished): pane, state, elapsed time, type · description, current action, tokens ([ai-agents.md](../guide/ai-agents.md#subagents)) |
| `cmds sessions --notes [--pane P]` | Per local Claude Code session, what it would be told if cmds restarted now with Resume Always: continue when it was cut off while working, and the scheduled jobs (`CronCreate`, `/loop`) to create again, from its transcript; nothing is typed |
| `cmds sessions [--pane P]` | Agent sessions remembered per pane (state `offered` / `waiting` / `running` / `resumed` / `remembered`, id, directory, host, the resume command) and the launch setting ([Resuming sessions](../guide/ai-agents.md#resuming-sessions)) |
| `cmds sessions --recent` | The recent agent sessions of all panes, newest first, also of agents that exited or panes that closed (File › Recent Agent Sessions): the pane holding each and its state, or `-` and the resume command ([Recent sessions](../guide/ai-agents.md#recent-sessions)) |
| `cmds accounts` | Your Claude accounts in switching order: name, config directory, `available` or `limit, resets 15:00 (in 2h10m)` (`about` when estimated), whether sessions are shared, the panes using it, and `switch at the limit: ask\|automatic` ([Several Claude accounts](../guide/ai-agents.md#several-claude-accounts)) |
| `cmds accounts add <name> <config-dir>` / `remove <name>` / `move <name> <position>` | Add (absolute or `~/…`; only which Claude account it is signed in to is read from it), remove (the folder stays; panes using it no longer show it) or reorder an account (position 1 to the number of accounts; others are refused) |
| `cmds accounts share [--yes]` | Show, and with `--yes` do, what sharing session transcripts takes: every account's `projects` becomes a symlink to the first account's (an own `projects` folder is renamed to `projects.before-cmds-<date>`, never deleted, and its sessions the shared folder lacks are copied there) |
| `cmds accounts login <name>` | Open a workspace under the account and run `claude auth login` there: sign in, or sign in as another Claude account (`cmds accounts` shows `missing directory` or `same sign-in as NAME` for accounts that need it). Prints the workspace |
| `cmds accounts setup <name>` | Add what cmds needs to the account's `settings.json` when missing: the status line (`cmds hook claude-status`; only when there is none) and the hooks (`cmds hook claude`). Other settings stay; the previous file is copied to `settings.json.cmds-backup-<time>`. `cmds accounts` shows `not set up` for accounts that need it |
| `cmds accounts chrome` | Put back Claude in Chrome's host script (`<config-dir>/chrome/chrome-native-host`) when the browser's manifest names one that is missing, e.g. after a config folder was made again: a copy of another account's script, else `exec claude --chrome-native-host`. Nothing is overwritten; the manifest is not changed. `cmds accounts` says `Claude in Chrome cannot connect` when it is needed ([Claude in Chrome with several accounts](../guide/ai-agents.md#claude-in-chrome-with-several-accounts)) |
| `cmds accounts clear <name>` | Forget an account's recorded limit |
| `cmds accounts switch [--pane P] [--to NAME]` | Continue the pane's Claude Code session under another account (default: the next without a limit): waits for the idle prompt, quits Claude Code with Ctrl-C, types `env CLAUDE_CONFIG_DIR='<dir>' claude --resume <id>` (`env -u CLAUDE_CONFIG_DIR` for `~/.claude`); prints the account |
| `cmds accounts auto [on\|off]` | Show or set automatic switching at the limit (default off: ask in the pane and a notification) |
| `cmds resume [--pane P \| --all]` | Resume the session offered in a pane after a restart (default: the current pane) or in all panes: types `claude --resume <id>` / `codex resume <id>` / `agy --resume <id>` into the pane's shell once its prompt is ready |
| `cmds schedule [list]` | Schedules, one per line: id, `on`/`off`, name, trigger (`weekdays 09:00 (Asia/Tokyo)`, `once 2026-11-04 02:00`, `when work resets + 1m`, `every time Codex resets`), action, the next run (or the active run's state) and the last result; `! …` when it cannot run as it is (e.g. its account was removed) ([Schedules](../guide/schedules.md)) |
| `cmds schedule add --name NAME TRIGGER ACTION [--until YYYY-MM-DD] [--late skip\|next\|MINUTES] [--notify failures\|always\|never] [--no-warn] [--disabled]` | Add a schedule; prints its id and next run. TRIGGER: `--at "YYYY-MM-DD HH:MM"`, `--at HH:MM` (the next such time), `--in 90m` (`45s`, `2h`, `1h30m`); `--every weekdays\|daily\|weekends\|mon,wed,fri --time 09:00[,13:30] [--tz Asia/Tokyo]`; `--every 5m` (`30m`, `2h`, `1h30m`; 5 minutes to 7 days: an interval, from midnight when it divides a day, that outlives restarts); `--after-limit ACCOUNT` (when the Claude account's current limit resets) or `--after-codex-limit` (when Codex's resets), with `[--delay 2m]` (`0` for none) and `[--repeat]` (every time a limit resets, not once). ACTION: `--start DIR [--account NAME\|auto] [--title T] [--group G] [--prompt TEXT\|-] [-- command…]` (a new background workspace, in sidebar group `G` with `--group`; the command is typed at its prompt, the prompt pasted into the Claude Code it starts); `--continue [--pane P \| --session ID] [--account NAME] [--prompt TEXT\|-]` (default: this pane's Claude Code or Codex session, prompt `continue`; no `--account` for Codex); or `--send TEXT\|- --to shell\|agent [--pane P \| --workspace TITLE]` (type into an existing pane, default this pane: `shell` types a one-line command at an empty prompt, `agent` pastes a prompt into idle Claude Code or Codex; `--pane` gives the pane a tag that survives a relaunch, `--workspace` names the only terminal pane of the workspace with that title). `--until YYYY-MM-DD`: the last day a repeating schedule runs, in `--tz` or the local zone; it then turns off (not for one-time triggers). `--no-warn`: no "starts in 1 minute" notice. `--late next`: when the time passed while the Mac slept or cmds was not running, run once on wake, as long as the schedule's next time has not come ([Schedules](../guide/schedules.md)). Times are local and sent as epoch seconds |
| `cmds schedule edit <id> [add options]` | Change a schedule: `--name`, `--late`, `--notify`, `--disabled`/`--enabled`, `--no-warn`/`--warn`, `--until YYYY-MM-DD`/`--until none` (set or remove the end date); any trigger option replaces the trigger, any action option the whole action; `--pane P` or `--workspace TITLE` alone points a `--send` schedule at another pane and keeps its text (#717) |
| `cmds schedule show <id>` | A schedule's details, next run and last five runs |
| `cmds schedule enable\|disable\|remove\|run <id>` | Turn on / off; remove (an active run is cancelled, the history kept; `cmds schedule restore` brings it back for 30 days); run now (also when off; prints the run) |
| `cmds schedule skip <id>` | Skip the next run, as the notice's Skip does: a `skipped` run is noted and the schedule moves on (a one-time schedule is turned off); prints the run |
| `cmds schedule from-session [--pane P] [--apply] [--json]` | The recurring session-only `CronCreate` jobs of the pane's Claude Code session (default: this pane) and what each becomes (every N minutes/hours, or weekly), or why it cannot move; `--apply` adds a schedule per job that pastes its prompt into the pane (`--send … --to agent --late next`), not twice; then `CronDelete` them in the session ([Moving a session's CronCreate jobs](../guide/schedules.md#moving-a-sessions-croncreate-jobs)) |
| `cmds queue add (--pane P \| --workspace TITLE) <text…\|->` | Keep an instruction for a pane whose agent is working: pasted into Claude Code or Codex with Return once it is free (not working, no question, choice or dialog, input box empty: text a person typed there is never joined or sent), one at a time per pane, oldest first, also after a restart of cmds. Prints its id and place ([Kept instructions](../guide/queue.md)) |
| `cmds queue list` | The waiting instructions (id, pane, workspace, place, why the next one waits, start of the text) and the last ones that left the queue (`delivered`, `unconfirmed`, `failed`, `cancelled`); `--json` for the full texts |
| `cmds queue cancel <id>` | Take a waiting instruction out (not one that is being typed) |
| `cmds video info <file…>` | A video's length, size as shown, frame rate, codecs, sound and file size ([Video editing](../guide/video.md)) |
| `cmds video frames <file> [--count N \| --at times] [--open]` | A contact sheet JPEG: frames taken evenly through a video (default 9, at most 24) or at given times (`--at 1.5,4.2`), with their times; prints its path |
| `cmds video render <edit.json\|-> [--no-wait] [--open]` | Render a [video edit](../guide/video.md#the-edit) (paths may be relative to the current directory): checks it, then waits showing the progress (`--no-wait`: prints the render's id), `--open` shows the result in a preview pane. Exit 1 when it fails or is cancelled |
| `cmds video status [id] [--wait seconds]` / `cmds video cancel <id>` | A render's progress (waiting up to 300 s) or every render of the last hour / stop a render (nothing is written) |
| `cmds power` | The Mac's power source (adapter or battery, charge), whether agents are told when it goes on battery, the line they get and the last one sent ([queue.md](../guide/queue.md#on-battery)) |
| `cmds power notice [on\|off] [--below N] [--request TEXT \| --default-request]` | Tell every pane that runs Claude Code or Codex to wrap up when the Mac switches to its battery and when the charge falls below N percent (default 25) while not charging; the line is kept like `cmds queue add`'s. Off by default |
| `cmds stall` | Whether a pane is told about stuck panes, and the panes stuck now: an agent asking for input or permission, a kept instruction not typed in, an agent with nothing in progress, with the minutes and the kind of reason ([queue.md](../guide/queue.md#stalled-panes)) |
| `cmds stall notice [on\|off] [--to PANE] [--input-minutes N] [--queue-minutes N] [--idle-minutes N] [--idle-repeat on\|off]` | Keep one line for PANE, like `cmds queue add`'s, when an agent has asked for input for N minutes (default 10) or a kept instruction has not been typed in for N minutes (default 15), or an agent has waited at its prompt with nothing in progress for N minutes (default 10; 0: not told; once each time it becomes idle, every hour with `--idle-repeat on`): pane, state, minutes, kind of reason, nothing from the screen. Never answers the question. While on, the stalls are also written to `stalls.txt` in the support folder every minute. Off by default |
| `cmds team send (--pane P \| --workspace TITLE) [--check MINUTES] <text…\|->` | `cmds queue add` with a record: typed into the agent only when it is free; with `--check`, the sending pane is told then whether it went in, whether the pane worked on it and how it stands (no pane text) ([Team board](../guide/team.md)) |
| `cmds team orders` | The records of `cmds team send`, newest first: to whom, how they ended, their checks |
| `cmds team [--all] [--group G]` | The team board: one line per agent pane (Claude Code, Codex, Antigravity, Gemini CLI and other agent CLIs) with its state (`working`, `background`, `asks/permission`, `asks/unknown`, `error/<kind>`, `idle`, `stopped`, `self`) and for how long, context, cost, limits, kept instructions and the start of its last reply; `--all` adds terminal panes (`working` while a program runs, `error/exit N` after a failed command). Read only ([Team board](../guide/team.md)) |
| `cmds idle [--minutes N]` | Panes whose agent has had nothing in progress for N minutes (default 30): pane, workspace, agent, `idle` or `asks for input`, how long and since when (`≥`: not seen working since cmds started watching), kept instructions waiting. Read only ([Panes with nothing in progress](../guide/queue.md#panes-with-nothing-in-progress)) |
| `cmds schedule deleted [--json]` | Recently deleted schedules (30 days): removed ones (when, by which pane or the window) and ones dropped while `schedules.json` was read (why); `--json` gives each as it was stored ([Schedules](../guide/schedules.md#recently-deleted)) |
| `cmds schedule restore <id>` | Put a deleted schedule back (a new id if its id is taken); prints its id and next run |
| `cmds schedule cancel <run>` | Cancel an active run: nothing more is typed |
| `cmds schedule history [id] [--limit N]` | Past runs, newest first (default 20, at most 300): time, `catch-up`/`manual`, result and reason, workspace and pane, account |
| `cmds export [-o file] [--legacy]` | Workspaces and their agent sessions as a JSON bundle (stdout, or `-o` file created mode 600); for `cmds import` in another (newer) cmds. Falls back to a legacy export from `workspace.list` / `agent.list` when the app has no `state.export` ([below](#moving-workspaces-to-another-cmds)) |
| `cmds import <file\|-> [--append \| --replace] [--resume ask\|always\|never]` | Recreate a bundle's workspaces (after the open ones, or replacing them) and offer each pane's agent session for resuming (default: the app's resume setting) |
| `cmds mcp` | MCP server on stdin/stdout for agents: browser panes, previews, sidebar status ([setup](../guide/ai-agents.md#mcp-server)) |
| `cmds hook claude` | Claude Code `Notification` / `Stop` / `UserPromptSubmit` hook ([setup](../guide/ai-agents.md#claude-code)) |
| `cmds hook claude-status` | Claude Code status-line reporter ([setup](../guide/ai-agents.md#claude-code)) |
| `cmds hook agy-status` | Antigravity (`agy`) status-line reporter ([setup](../guide/ai-agents.md#antigravity-cli)) |
| `cmds hook codex` | Codex `PermissionRequest` / `Stop` / `UserPromptSubmit` / tool / `Interrupt` hook ([setup](../guide/ai-agents.md#hooks)) |

Every command accepts `--json` (print the raw result) and `--help` (also `cmds help <command>`); `cmds --version`
prints the version of the cmds the CLI came with (`dev` when built with SwiftPM). Exit codes: `0` ok, `1` the request failed
(e.g. unknown pane), `2` usage error, `3` the app is not reachable. A bare argument a command does not take (e.g.
`cmds ls x`, a pane id without `--pane`) is a usage error, never ignored; only the `cmds hook …` commands, which
always exit 0, ignore them.

Examples:

```sh
cmds split down -- npm run dev          # dev server below this pane
cmds browser open http://localhost:3000
cmds open --no-focus out/report.md       # show a generated report next to this pane
cmds files --no-focus out               # list the output folder next to this pane
git diff | cmds open --no-focus --diff -
cmds browser eval 'document.title'
cmds browser snapshot -o /tmp/page.png
cmds send --pane p2 --enter 'make test'
cmds read --pane p2 --scrollback 200 | tail -20
n=$(cmds send --pane p2 --enter --json 'make test' | jq .commandSeq); cmds wait --pane p2 --after "$n" && echo passed
long-task; cmds notify --title "long-task" "finished with $?"
cmds schedule add --name "Continue after reset" --after-limit work --continue
cmds schedule add --name "Morning tests" --every weekdays --time 09:00 \
  --start ~/src/app --account auto --prompt "Run the tests and summarise failures" -- claude
cmds stats --json | jq '.system.memoryPressure'   # 1 normal, 2 warning, 4 critical
cmds stats --watch 5
cmds top --leftover                               # dev servers etc. whose pane was closed
cmds kill 4321                                    # stop one of them (SIGTERM)
```

## Moving workspaces to another cmds

`cmds export` writes a bundle; `cmds import` recreates it in the running instance (steps for an update:
[guide/ai-agents.md](../guide/ai-agents.md#moving-to-a-new-version)).

```sh
cmds export -o ~/cmds-workspaces.json        # in the old instance
cmds import ~/cmds-workspaces.json           # in the new one (--replace closes the open workspaces)
cmds resume --all                            # with --resume ask (default): resume the offered sessions
```

Bundle (`state.export` result, JSON):

```json
{"format": "cmds.workspaces", "version": 1, "exportedAt": 1793343607.5,
 "source": {"version": "0.1.0", "build": "1", "legacy": true?}, "selectedIndex": 1,
 "workspaces": [{"title": "Main"?, "workingDirectory": "/Users/me/app"?, "focusedPaneIndex": 0?,
   "layout": {"split": {"axis": "horizontal", "ratio": 0.5,
     "first":  {"pane": {"kind": "terminal", "cwd": "/Users/me/app",
                         "agentSession": {"agent": "claude", "sessionID": "…", "cwd": "/Users/me/app",
                                          "host"?, "title"?, "model"?, "lastSeen": 1793343603.1}}},
     "second": {"pane": {"kind": "terminal", "host": "home", "remoteCwd": "~/srv"}}}}}]}
```

Pane kinds: `terminal` (`cwd`, or `host` + `remoteCwd` for an SSH pane), `browser` (`url`, `emulation`? =
`{device?, size?: {width, height}, userAgent?, colorScheme?}`, the device size and color scheme; older cmds ignore
it), `preview` (`path`, `format`?). `focusedPaneIndex` and the agent sessions count panes in reading order. Import checks everything
before creating anything: format and version (a newer version is refused), at most 4 MB, 100 workspaces, 500 panes
and 24 split levels, absolute (or `~/`) paths without control characters, SSH hosts and remote directories as for
`cmds new --ssh`, browser URLs http/https/file only, session ids of the plain form `cmds resume` types, sessions
only on terminal panes and for the pane's own host. Directories missing on this Mac open the home directory;
SSH panes stay disconnected until connected or resumed. `state.export` / `state.import` are local-socket only
(refused from SSH panes).

`--legacy` (automatic when the app answers `state.export` with "method not found") builds the bundle in the CLI
from `workspace.list`, `agent.list` and, where the app has it, `agent.sessions`. It only knows the sessions of
agents that are running (or remembered by `agent.sessions`), keeps a workspace title only when it differs from
its directory name, and has no preview format. So a new `cmds` CLI can export from an old running app.

## Hooks for coding agents

`cmds hook claude` and `cmds hook claude-status` are meant to be called by Claude Code; the `settings.json` and
status-line snippets are in [guide/ai-agents.md](../guide/ai-agents.md#claude-code). Both always exit 0, print nothing
and do nothing outside cmds, so they never block the agent. `cmds hook codex` is the same for Codex
(`~/.codex/hooks.json`, [guide](../guide/ai-agents.md#hooks)), except that it prints `{}` for `Stop`, as Codex expects.

## Raw calls

`cmds rpc <method> [json-params|-]` sends any API method and prints the result; see [api.md](api.md) for the wire
format, methods and events.
