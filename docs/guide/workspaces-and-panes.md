# Workspaces and panes

> Everyday use of the Mac app: workspaces and the sidebar, splits, the tiled view, browser and preview panes, SSH workspaces,
> worktree workspaces, session restore, keeping the Mac awake, settings (text size) and the app's language.

All key equivalents: [reference/shortcuts.md](../reference/shortcuts.md). Everything here can also be scripted with
the [`cmds` CLI](../reference/cli.md).

## Workspaces and the sidebar

A **workspace** is one vertical tab in the sidebar. It holds a tree of split panes and has a primary working
directory. **File › New Workspace** (⌘N) opens one with a terminal in your home directory; `cmds new [--cwd DIR]`
uses the current (or given) directory. Switch with ⌘1…⌘9, ⇧⌘] / ⇧⌘[ or ⌃Tab / ⌃⇧Tab; drag rows up or down to
reorder (also in the compact rail; ⌘1…⌘9 follow the new order); double-click (or ⇧⌘R, or the row's context menu) to
rename.

Each row shows:

- the title with a state dot (or a small spinner while an agent works) and the ⌘N hint; hovering shows a × that
  closes the workspace (it asks first while an agent is running there);
- the [agent state](#agent-state) and the agent's task — Claude Code's terminal title without its spinner glyph, e.g.
  `Working  自走型売上基盤の対応` — or else the working directory. Long paths keep their last components
  (`…/projects/my-app`); the full directory is in the tooltip;
- a thin bar along the row's bottom while a program reports its progress (OSC 9;4, as builds, package managers and
  installers send it to Windows Terminal or Ghostty): blue for the percent done, red for a failure, a
  sliding segment while how far is unknown, dimmed while paused; a failing pane's report first, else the newest. It goes
  when the program removes it or after 15 s without an update;
- the git branch and listening ports of the workspace's processes; after a local branch, `±3 ↑1 ↓2`: uncommitted
  paths (changed, staged, untracked) and commits ahead / behind the upstream, from `git status` read at most
  every 15 s per folder in the background (without git's optional locks, so it never holds the index lock against
  your own git commands; a repository that takes over 2 s is left alone for 5 minutes); `⚠︎1` (red) when another
  worktree of the same repository changed some of the same files, which will conflict when the branches meet (the
  tooltip names the other workspaces and the files; workspaces in the same worktree never warn each other); and the
  branch's pull request from your GitHub CLI: `#405 ✓` (checks passed, green), `✗` (one failed, red), `●` (running,
  grey), `merged`, `closed`, with the counts in the tooltip. Asked with `gh pr view` only in repositories with a
  GitHub remote, not for main, master, develop or trunk, at most every 2 minutes per branch (10 minutes after a failure
  such as not being signed in); nothing without `gh` (Settings › Sidebar › Pull request and checks);
- the coding agent of its focused pane: model, context and cost of that session
  ([ai-agents.md](ai-agents.md#usage-and-limits)); the account limits are the same for every row and live in the footer;
- optionally (View › Show CPU and Memory per Workspace, off by default) CPU and memory of its processes (100 % CPU =
  one core, like Activity Monitor), with its three heaviest processes in the tooltip; never shown for SSH workspaces,
  whose processes run on the server;
- the latest notification text.

**Short rows** (View › Short Rows in the Sidebar, or Settings › Sidebar) fit about 13 workspaces in a window 800 points high at the
usual text size: each row has the workspace's name, its state's mark (none for a stopped agent) and its branch (without one, the agent's task or the folder). The selected workspace keeps its
full row; point at another one to see the rest. A question, a failure, a lost connection and files that another worktree changed too are never
left out, unless you turned that part off in Settings › Sidebar. New installations start with short rows. After an update the rows stay as they were; when they do not fit, a line at the bottom
of the sidebar offers short ones until you choose.

The footer shows each agent's account limits (Claude's 5-hour / 7-day windows and spend limit, Codex's windows, as
far as they are known), Mac-wide CPU and memory meters (with memory pressure) and, when there are any, a
"3 leftover processes · 1.2 GB" row ([Memory and leftover processes](#memory-and-leftover-processes)). ⌘B hides the sidebar (⌥⌘0 shows the [console](team.md#console) at the right); ⌃⌘S (or the
button at the top) switches to a compact 52 pt rail with workspace numbers, state dots in the same colours (working
pulses), a status colour and tiny meters. The sidebar width and the compact state are kept across launches.

With many workspaces:

- **View › Filter Workspaces** (⌥⌘F, or ⌘F while the sidebar has the keyboard) shows a filter field above the rows. It
  matches titles, tasks, directories, branches, notification text and state names; Return goes to the first match,
  Esc closes the filter and shows all rows again.
- **Groups** (#525): named, collapsible groups of workspaces. Right-click a row › **Move to Group** › **New Group…** (or
  an existing group), or select several rows and use **Workspace › New Group from Selection…**. A group's workspaces
  stay together and are indented under its header; the header's triangle (or **Workspace › Collapse Group**)
  collapses it. A collapsed header still shows how many of its workspaces need you (orange) and a dot while one works;
  choosing a hidden workspace (⌘1…9, next/previous, a notification) opens its group. Drag a row onto a header to join
  that group, between a group's rows to join it there, or to a group's edge to take it out; drag a header to move the
  whole group. **Click a header** (not its triangle) to show the group: its workspaces side by side in the
  [tiled view](#tiled-view) (the first nine; a group of one shows just that workspace), with the header in blue
  while it is shown; Esc in the sidebar or ⌃⌘T shows one workspace again (#543). The header's context menu has
  Show Group, Rename Group…, Move Group Up / Down and Ungroup (its workspaces stay
  where they are). Groups are kept with the session and in exports (`cmds export`); which are collapsed, with the
  session only.
- **Reordering**: drag rows, or **Workspace › Move Workspace Up / Down** (⌃⌥⌘↑ / ⌃⌥⌘↓, also in the row's context menu
  as Move Up / Move Down). Inside a group a workspace swaps with its neighbour and leaves the group past its edge; one
  without a group steps over a whole group. ⌘1…9 and `cmds select N` follow the sidebar's order.
- **View › Group Workspaces by Project** (also in the sidebar's context menu) puts rows under a header per project:
  the git repository (a linked worktree counts as its main repository), else the directory; SSH workspaces by host and
  directory. Once named groups exist it is replaced by **Make Groups from Projects**, which turns each project with two
  or more ungrouped workspaces into a named group. Rows cannot be reordered while filtered or grouped by project
  (dragging one says so at the bottom of the sidebar); they can still be dragged onto the content area to
  [tile](#tiled-view) them. The compact rail shows every workspace without group headers.
- **A pane that asks something**: a click on another workspace goes to its pane whose agent asks you something (a permission, a
  choice). If the pane used last asks, it stays there; of several others, it goes to the one that has waited longest without being
  seen. A click on a workspace that is shown already does not go to the question: the keyboard stays where it is or, in the tiled
  view, goes to the pane used last in that tile. ⇧⌘U goes to the question that has waited longest, in any workspace. ⌘1…9
  shows the pane used last, so that a key typed right after it does not go to a question in another pane; press it again to go to
  the pane that asks (#1355).
- The Dock icon shows the number of panes with unseen attention.

The row's context menu also has **Clear Notification** (drops the text and the attention of all its panes).

### Agent state

Rows show one state, the most pressing one of the workspace's panes, in this order. Marks and words are the same in the tabs, the
tiles, the menu bar, the widget, the dashboard and on the phone; **Help › What the Marks Mean** shows them in cmds.

| State | Mark | Means |
| --- | --- | --- |
| **Needs Input** (入力待ち) | orange question mark | an agent asks for a permission or an answer and waits (Claude Code's `Notification` hook; not its "waiting for your input" notice at an empty prompt, which is Idle). **Among these marks, orange means this only** |
| **Failed** (失敗) | red cross | a long command or a scheduled run failed, an agent could not be resumed, or a program reported an error (`cmds notify --level error`), until you have seen the pane. Also, until an answer comes, a Claude Code agent on this Mac that only repeats a request that fails (no network, no answer from the API), while its pane is not scrolled back. The dashboard also shows an agent whose last turn ended in an error as Failed |
| **Done** (完了) | green tick | the turn ended (`Stop`) or a long command finished, until you have seen the pane |
| **Notice** (お知らせ) | violet-blue bell (blue in the widget and on the phone) | a bell or a program's notification, until you have seen the pane |
| **Working** (作業中) | spinner (pulsing dot in the rail) | the agent is busy |
| **Idle** (待機) | grey dot | the agent waits for the next prompt |
| **Stopped** (停止) | no mark, grey text | the agent that ran here exited |

What cmds draws itself (the chosen workspace and tab, the pane with the keyboard, work in progress, frames and marks) has
fixed colours, one set for Dark and one for Light, stronger with **Increase Contrast** on (the selected workspace then also has a frame). Buttons, switches and selected
text are the system's: they follow your accent colour.

The state comes from, newest first: the [Claude Code hooks](ai-agents.md#notifications-hooks) (`Notification`, `Stop`,
`UserPromptSubmit`, optionally `PreToolUse`/`PostToolUse`/`SessionEnd`), the spinner glyph agents put in front of the
terminal title (Claude Code: `✳ task` when idle, an animated glyph while working), and status-line reports whose
figures (cost, tokens, context) moved. Working without any new sign for 10 minutes (90 seconds when only status-line
reports said so) falls back to Idle, since an interrupted turn sends no `Stop`. Plain shells get no state
of their own, only the marks of what you have not seen.

## Splitting and focusing panes

- **Pane › Split Right** (⌘D) / **Split Down** (⇧⌘D) opens a terminal next to the focused pane, in that pane's
  directory. Drag the divider to resize (a double-click evens it), or use **Pane › Move Divider Left / Right / Up /
  Down** (⌃⌘ + arrow keys, as Ghostty's): the nearest divider across that direction from the focused pane moves 40 pt a
  press, each side keeping at least 60 pt or 8% (whichever is larger); VoiceOver says where it is now. Not while a pane is zoomed.
- ⌥⌘ + arrow keys move the focus; **View › Zoom Pane** (⇧⌘↩) shows one pane alone until toggled back.
- ⌘W closes the focused pane, ⇧⌘W the workspace. When a coding agent, another program (a build, a dev server) or an
  SSH session still runs there, they ask first, naming the panes (so do a tab's ×, a middle click, **Close Other Tabs**
  and **Close Tabs to the Right**; an idle shell, tmux, screen or zellij never asks, and logging out or restarting the
  Mac asks only about agents); **Don't ask again** turns that off, and
  **Settings › General › Ask before closing panes that are still running something** turns it back on. Agents and
  scripts that close panes (`cmds close`, `close_pane`) are never asked.
- **File › Reopen Closed Workspace** (⌥⇧⌘T) opens the workspace closed last again as it was: its panes and their layout,
  folders, pages and files, its group, accounts and agent sessions. Its agents are offered with **Resume** (never
  resumed on their own, even with Resume Always: you may have closed it to stop one; none with Resume Never), except a
  session already open in another pane. Programs that ran in its terminals do not run again. A workspace closed with its
  last pane counts too; one whose worktree was removed (on closing or later) does not, nor are workspaces replaced by
  importing a state. The last 10 closed are kept until cmds quits; the console's **Workspaces** tab lists them under
  **Recently Closed**, each with **Reopen**.

### Buttons in the title bar

The right of the window's title bar has buttons for the focused pane, so no pane command needs a shortcut. Hover one to
see its name and shortcut (your own, if you changed it with `cmds shortcuts set`). In full screen they show with the
title bar when the pointer is at the top of the screen.

- Always there, at the right: **Split Right**, **Split Down**, **New Tab**, **Open Browser Split** and **New Files
  Pane**, then **…**.
- To their left, the commands of the focused pane's kind, in fixed places (dimmed while they cannot be used, so no
  button moves when the selection changes): **Export Scrollback**, **Show Changes**, **Find** and **Zoom Pane** for a terminal (its icon
  turns and it is blue while zoomed); **Find** and **Zoom Pane** for a browser; for a files pane **Show in Preview
  Pane**, **Edit**, **Rename**, **New Folder**, **Copy / Move to Other Pane** (with a second files pane in the
  workspace), **Compare and Sync**, **Go to Folder**, **Connect to Server**, **Reload Folder**, **Move to Trash** and
  **Zoom Pane**. In the tiled view **Zoom Pane** is **Zoom Tile**.
- Leftmost, only while they apply: **Show Single Workspace** (tiled view), **Resume All Agent Sessions**, **Resume
  Agent Session**, **Jump to Next Attention**, **Install Remote Helper** (connected SSH pane), **Show as Chat** /
  **Show CLI** (Claude Code) and **Stop Editing** (files pane).
- What a pane shows in its own bar is not repeated: a browser's back, forward, reload, developer tools, reload on file
  changes and point-at-element buttons, a files pane's back, forward, up, folder tree, hidden files, follow and terminal
  buttons, a preview's reload and a disconnected SSH pane's **Reconnect**.
- A window title that is too long for the room before the buttons ends in "…": the running command is shortened first, and left
  out when nothing of it fits, then the workspace's name. Buttons that do not fit beside the title are listed first in **…**,
  followed by the whole **Pane** menu and **Close Pane**.

### Tabs

Several panes can share one place of the layout as tabs; a tab bar above them shows each tab's icon (terminal,
browser, preview, files), title and, when it calls, the mark of its [state](#agent-state).

- **Pane › New Tab** (⌘T) adds a tab beside the focused pane: a browser tab (start page, address bar focused) in a
  browser pane, else a terminal in the pane's directory. The **+** at the end of the tab bar does the same, as does a
  double-click on its empty part.
- Click a tab to show it; **Pane › Next Tab / Previous Tab** (⌥⌘] / ⌥⌘[) go round the tabs of the focused pane;
  **Move Tab Left / Right** (⌃⇧⌘[ / ⌃⇧⌘]) move it along the bar. A tab's tooltip names its page address, file, folder or
  directory. Tabs are at least 40 pt wide: those that do not fit go into the **⌄** menu next to +, with the shown tab
  always in view.
- ⌘W closes the focused tab (**File › Close Tab**), as do the × on a tab and a middle click; the next tab is shown.
  The last tab left is a plain pane again (no tab bar).
- **Drag a tab** like a pane's grip ([Moving panes](#moving-panes)): onto a pane's edge, a sidebar row or out of the
  window. Dropped on a tab bar it joins that group at the mark (or moves within its own); dropped on the strip along
  the top of a pane without tabs, the two become a tab group.
- Tabs that are not shown keep running: a terminal's programs, a browser's page. Focusing such a pane (`cmds focus`,
  the command palette, Next Attention) shows its tab. After a relaunch, browser tabs that are not shown load their
  page only when first shown (or when a command needs it: `cmds browser eval` and the like wait for it to load), so
  many tabs do not slow the start.
- Browser tabs show the page's icon (its `<link rel="icon">`, else `/favicon.ico`; cmds downloads it without cookies,
  at most 1 MB, an icon on another site only from the usual web ports; a plain-`http` site's icon on its own site is
  fetched by the page).
- **VoiceOver** reads the tab bar as tabs: each one's title (with what it calls for: “Needs Input”, “Failed”, “Done” or “Notice”), whether it is shown, and its
  folder or address as help; VO-Space shows a tab (VoiceOver stays on the tab bar), the Actions menu (VO-⌘-Space) has Close Tab, VO-Shift-M
  opens the tab's right-click menu, and **⌄** (All Tabs)
  and **+** (New Tab) are buttons.
- **Right-click a tab** for Close Tab, Close Other Tabs, Close Tabs to the Right (both ask first when they would end
  several terminals), Duplicate Tab (the same page with its device size, responsive view and file watch; the same
  file; the same folder with its hidden-files and Follow Terminal settings; a terminal in the same directory with the
  same Claude account; not for a mail pane: a workspace opens one), Reload Page and Move to New Workspace.
- **Suspended tabs** (Settings › Browser › Suspend background tabs; after 30 minutes by default, or never): a browser
  tab not shown and not used for that long is unloaded to save memory (its web view and process are replaced) and
  loads again when shown or used (back / forward history is lost). Never a page with changed form fields (also in
  same-site frames and shadow DOM), focused editable text, a code or rich-text editor (Monaco, CodeMirror, Jupyter…)
  or playing media, nor one that is the answer to a form, still loading or showing a load error, has a pop-up open, or
  has the responsive view, file watch or console open; tabs of a workspace that is not shown are left alone.
  `PaneInfo.suspended` tells.
- **Browser pages open in tabs** (on by default; Settings › Browser › Open new pages in tabs): a link that opens a new
  window (`target="_blank"`) becomes a tab of its browser pane, and `cmds browser open` or an agent's `browser_open`
  becomes a tab of the workspace's browser pane (the one on screen first) instead of a new split. Without a browser
  pane they still split. Turned off, every new page gets a split, as before. An agent's `browser_open` (or
  `cmds browser open --reuse`) opening a page it already has open gets that tab again (reloaded), and keeps at most 10
  tabs opened that way: beyond, the oldest that are not shown close. Tabs you open, and agent tabs where you typed an
  address, never close by themselves. This bookkeeping is kept across a relaunch.
- From scripts: `cmds tab [--pane P] [--browser URL] [--cwd DIR] [--no-focus]` opens a tab, `cmds pane move <pane>
  --beside P --tab` makes a pane a tab of P's group ([CLI](../reference/cli.md)). `cmds ls` lists every tab of a
  group; in `--json`, a tab's pane has `tabs` (the group in order) and `background: true` when it is not shown.

Tabs are restored with the session. An older cmds version opening the same session, and export bundles (File ›
Export Workspaces…), show a group's panes side by side instead. The iPhone shows the tab that is shown on the Mac.

### Moving panes

A pane can move within its workspace, to another workspace or into a new one. It stays the same pane: its id,
the processes in a terminal (dev servers, agent sessions) and its scrollback, a browser's page, a preview or files
pane's place, a playing video, an unsent mail, its agent state and attention ring all go with it. A workspace left without panes closes, as when its
last pane is closed.

- **Drag**: move the mouse to the top edge of a pane; a small grip appears in the middle. Drag it
  - onto another pane's edge: the pane goes to that side of it (left, right, top or bottom, half of its space),
  - onto another pane's centre: the two swap places,
  - onto a workspace row in the sidebar: into that workspace, beside its focused pane,
  - out of the window: into a new workspace after its own.

  A translucent area shows where it will go. In the tiled view it works between tiles too. Esc, or dropping anywhere
  else, leaves the pane where it was.
- **Pane › Swap with Pane Left / Right / Up / Down** (⌥⇧⌘ + arrow keys) swaps the focused pane with its neighbour on
  screen (in the tiled view also one in the next tile); the pane keeps the keyboard.
- **Pane › Move to Workspace…** lists the other workspaces in the command palette's panel (type to filter, Return
  moves the pane there); **Move to New Workspace** opens a new workspace with the focused pane.
- From scripts: `cmds pane move <pane> --beside P [--side left|right|top|bottom]`, `--to WS`, `--new-workspace`, and
  `cmds pane swap <a> <b>` ([CLI](../reference/cli.md)).

The moved pane takes the keyboard and its workspace is shown (`--no-focus` keeps them where they are); zoom is cleared
in the workspaces involved. Programs in a moved terminal keep the `CMDS_WORKSPACE_ID` they started with; `cmds` and
`cmds mcp` there use the workspace the pane is in now, and their ports, CPU and memory count for that workspace.

## Project commands (.cmds.json)

A `.cmds.json` in a project lists what starting work on it takes. It goes in the folder or a parent, up to the
repository's top level:

```json
{
  "commands": [
    {"title": "Dev server", "run": "npm run dev"},
    {"title": "Tests", "run": "npm test -- --watch", "split": "down"}
  ],
  "open": ["http://localhost:5173"]
}
```

**Workspace › Run Project Commands** opens a terminal per command in the project folder: `split` is `right`
(default), `down` or `tab`, each beside the one before. The shell stays when a command ends. The pages (http or https)
then open in a browser beside them. At most 8 commands and 4 pages.

- **Asked first**: the first time, and whenever the file changes, cmds shows everything it would run and runs it only
  after **Run**. What you confirmed is remembered by the file's path and contents.
- From scripts and agents, `cmds project show` prints the file and whether it is confirmed, and `cmds project run` runs
  it only once you have confirmed it in the app, so nothing runs that nobody saw.

## Run the tests again

**Workspace › Run Check** (⌃⌘R) runs one command of the workspace, such as `npm test`, without looking for its terminal (#1369):

- The first time it asks for the command; **Workspace › Check Command…** changes it. Only you can set it, in the app: cmds never reads it
  from the repository, and no `cmds` command, API method or MCP tool sets or starts it.
- It runs in a tab of its own, opened beside the pane you are in and used again the next time; the keyboard stays where it is. A `cd` you
  type there holds for the next run.
- cmds types it only at an empty prompt. While the last run goes on, the menu item is off. When something else runs in the tab, or
  you have typed half a line there, cmds waits 20 seconds and then says **Check not run**.
- The tab shows a mark for running, passed and failed. The sidebar keeps the result under the workspace until the next run, or until
  something newer happens there; a question of an agent always goes first. Closing the tab clears the result.
- Not in a workspace whose terminal is on an SSH host. It needs the shell integration (zsh, bash, fish), as `cmds queue add --shell` does.

## Workspace environment variables

**Workspace › Environment Variables…** sets variables for the terminals opened in the workspace from then on (already
open ones keep theirs), one `NAME=value` per line. They are saved with the session; cmds' own `CMDS_*` variables
cannot be changed. SSH panes do not get them.

Keep secrets out of that list. In a terminal of the workspace run:

```sh
cmds env secret OPENAI_API_KEY      # type the value (not shown); or: pass it on standard input
```

cmds keeps the value as its own item in your login Keychain (service `cmds.env`, one item per name) and adds
`OPENAI_API_KEY=keychain:cmds.env/OPENAI_API_KEY` to the workspace; each new terminal reads it then. The value is
never written to a file. `cmds env secret --delete NAME` removes the item and the variable; `cmds env` lists the names.

You can also name an item you already have, as `NAME=keychain:service` or `NAME=keychain:service/account`
(a generic password). cmds never shows a Keychain dialog while opening a terminal: an item it may not read (one
another app made, unless you add cmds to its access list in Keychain Access) is left out, and the sidebar says
"Not in the Keychain: NAME".

## Finding text in a terminal

**Edit › Find › Find…** (⌘F) in a terminal pane opens a find bar in its top-right corner. Type to search the
scrollback and the screen; the count shows the selected hit and the total (`3/12`, counted from the bottom).

- Return or ⌘G goes to the next hit (up, towards older output), ⇧Return or ⇧⌘G to the previous one; the chevrons do
  the same. Esc or the close button closes the bar and gives the keyboard back to the terminal.
- By default the search ignores case (ASCII letters) and runs in libghostty itself: every hit is highlighted, the
  selected one stands out, and the terminal scrolls to it. It keeps up with new output while the bar is open.
- **Aa** (Match Case) and **.\*** (Regular Expression, ICU syntax) search the rows in cmds instead: the selected hit
  is scrolled into view and outlined, the others are not highlighted. Text that wraps onto the next row is not found
  in this mode, and only the newest 200,000 rows are searched. An invalid expression shows "Invalid".
- While the bar is open, keys never reach the program in the terminal: clicking the terminal still selects text but
  leaves the keyboard in the bar.
- A Ghostty keybinding for `start_search` or `search_selection` in your Ghostty config opens the same bar.

**Edit › Find › Find in All Terminals…** (⇧⌘F) searches every terminal at once:
- It reads the newest 5000 lines of each terminal's scrollback when it opens.
- It lists the lines that contain what you type (case and accents ignored, newest first per terminal, at most 300),
  with their workspace and pane, in the command palette's panel.
- Return (or a double click) shows that pane and opens its find bar with the text.
- Only from the menu: no API, CLI or MCP tool reads other panes this way.

**Edit › Find › Find in Project…** (⌥⇧⌘F) finds a file whose path is not on the screen (#1368), in the git repository of the folder the
pane is in:
- Files by name come first. As in the [command palette](#command-palette), the letters need not be adjacent (`cmdpal` finds
  `CommandPalette.swift`). A path in the project (`App/main.swift`) works too.
- Then the lines that contain the text, from two letters on. It is text, not a pattern; capital letters count only when you type one.
- New files are included, files that git ignores are not. At most 50 files, 200 lines and 10 lines of each file are listed.
- Return (or a double click) shows the file in the workspace's preview pane, at the line.
- Not in a folder without a git repository, nor for a pane on an SSH host.

## Exporting the scrollback

**Pane › Export Scrollback…** writes the focused terminal's whole scrollback and screen to a file you pick, as plain
text (lines that wrapped are joined), or with **Keep colors** the colours and attributes as ANSI escape codes (view
them with `less -R` or `cat`). From a terminal:

```sh
cmds pane export ~/logs/build.txt                # this pane; prints the file and the number of rows
cmds pane export --pane p3 --ansi /tmp/p3.ansi   # another pane, with colours
cmds pane export --force ~/logs/build.txt        # replace an existing file
```

- The file is created readable only by you (mode 0600): a scrollback can hold passwords, tokens and keys that were
  printed. It is written next to the target under a temporary name and moved into place when complete, so a failed
  export leaves no partial file. The CLI refuses an existing file without `--force` (the save panel asks first).
- A long history is read in chunks while the pane keeps running. Rows that the scrollback limit drops while a busy
  pane is being exported are left out and counted ("… older rows were dropped").
- A full-screen program (vim, less, htop) shows its own screen, not the history: the export has that screen only.
- Not available from SSH panes' sockets (it writes a file on this Mac).

## Command palette

**View › Command Palette…** (⇧⌘P) opens a search over:

- workspaces and their panes (select / focus them),
- menu commands that are enabled right now, with their shortcuts (run them as the menu would),
- recent agent sessions (as File › Recent Agent Sessions: show the pane that has it, or resume it in a new workspace),
- listening ports of the workspaces (`localhost:3000`: opens it in a browser split in that workspace).

Typing filters by fuzzy match: the letters in order, not necessarily adjacent (`nwk` finds New Workspace), words in
any order; case, full/half width and hiragana/katakana do not matter. ↑/↓ (or ⌃P/⌃N) choose, Return runs, Esc or
clicking elsewhere closes. Menu commands appear under their names in the app's language; when that is not English,
their English names (and English pane kinds and default titles) match too, so `split` finds 右に分割 and `browser`
finds browser panes. Only the shown name is highlighted.

## Tiled view

Shows several workspaces side by side, each as a live tile you can type in — e.g. five Claude Code sessions at once.

- **Select several workspaces in the sidebar**: ⌘-click adds or removes one, ⇧-click a range. The content area
  tiles them right away; selecting a single workspace again goes back to the normal view.
- **View › Tile All Workspaces** (⌃⌘T) tiles every workspace the sidebar shows (a filter applies; new workspaces join)
  and the one you are in, and ⌃⌘T again shows one workspace. **View › Tile Selected Workspaces** brings back the last
  ⌘-click selection; **View › Show Single Workspace** (or Esc while the sidebar has the keyboard) leaves the tiled view.
- With all workspaces tiled, the text you type into the sidebar's filter decides which are shown: when yours no longer
  matches, the first match becomes the active tile. The keyboard stays in the filter field while you type; Return goes
  to the first match, Esc closes the filter and goes to the active tile. Any other change (a rename, a move, a collapsed
  group; by you, the CLI or an agent) leaves you where you are: your workspace keeps its tile, even without a row in the
  sidebar, until you go to another one. When the filter leaves one row and you go to a workspace it hides (`cmds focus`,
  a notification), that one is shown alone. Closing one of two tiled workspaces shows the other
  (#1385).
- Layout follows the count and the window shape: 2 side by side (stacked in a tall window), 3 in a row when the
  window is wide, else 2 + 1, 4 as 2 × 2, 5 as 3 + 2, 6 as 3 × 2, up to 9 in three rows. More than 9 are not shown
  (a note says how many; the workspace you select always gets a tile). Drag the gaps between tiles to resize, double-click a gap to even it out; positions are
  remembered per set of workspaces and kept in the session.
- **Drag a sidebar row onto the content area** to tile it, like window snapping: a translucent area shows where it
  goes. Near the left or right edge of a tile (or of the single workspace shown) it goes beside that tile in its row;
  near the top or bottom edge it gets a row of its own above or below that row (spanning the width); in the middle it
  takes that tile's place (the tile leaves the tiled view; over the single workspace it simply shows the dragged
  one). Dragging onto the single workspace makes a 2-tile view.
- **Drag a tile's header** the same way to move it, or onto the middle of another tile to swap the two. Drop a
  header on the sidebar (or drag it out of the window with ⌥ held) to take that workspace out of the tiled view; with
  one left, the normal view returns. **View › Move Tile Left / Right / Up / Down** (⌃⇧⌘ + arrow) moves the active
  tile from the keyboard: left/right swap it with its neighbour, up/down move it into the row above or below (or into
  a row of its own from the top or bottom row).
- After a drag or a move the grid keeps your rows instead of the automatic layout, also when you ⌘-click
  workspaces in or out (new ones join the last row). It is saved in the session; ⌃⌘T, `cmds tile <ws>…` or leaving
  the tiled view go back to the automatic layout.
- Each tile keeps its own splits and has a header: state mark, title, agent state (Working, Needs Input, Done…) and
  the agent's task. A tile that calls gets the ring in the colour of its state.
- **Subagents**: under its terminal a tile shows one card per Claude Code subagent (Task / Agent tool) of its panes:
  type and description, current action (`Read Sources/main.swift`, `Bash: swift test`), elapsed time, tokens and a spinner.
  A finished one is dimmed with a check mark and fades out after 20 seconds. The sidebar row shows **Sub 3** while
  three run. Settings › Agents › **Show subagents** (also View › Show Subagents): *Off*, *In Tiled View Only*
  (default) or *Everywhere* (also a strip under the single workspace). Needs the subagent hooks
  ([ai-agents.md](ai-agents.md#subagents)).
- The tile with the keyboard has a blue header and is the selected workspace (window title, ⌘W, ⌘D… act on it).
  Click into a tile, its header or its sidebar row to switch; ⌥⌘ + arrow keys move across tiles too.
- **⇧⌘↩** (View › Zoom Tile), the header's button or a double-click on the header shows the active tile alone, and
  back.
- Terminals keep running: tiling moves the existing views, nothing restarts. Scripts can do the same with
  [`cmds tile`](../reference/cli.md).

### The attention ring

A pane lights up with a ring when its program sends a desktop notification (OSC 9 / OSC 777), rings the bell,
or `cmds notify` targets it — unless it is the pane you are looking at. The sidebar row shows the mark of its state and the
notification text; a macOS notification appears when cmds is in the background, and a connected iPhone gets one too.
The ring has the colour of the pane's [state](#agent-state): orange and pulsing for a question, else still: red for a failure,
green for finished work, violet-blue for a notice. Focusing the pane clears the ring; typing in the pane, or its agent working again (see [Agent state](#agent-state)),
also clears the notification text. An agent's **question** (a permission, a choice) is different: its ring stays, also on the
pane you are looking at, until you answer it, the agent goes on or ends, or you choose **Clear Notification** in the sidebar.
**Pane › Jump to Next Attention** (⇧⌘U) goes to the questions first, the oldest one first, then to failures, finished work and
other notices; each press goes on to the next, and after the last it begins again. Setting this up
for coding agents: [ai-agents.md](ai-agents.md#attention-how-a-pane-lights-up). When cmds's notifications are turned
off in System Settings › Notifications, Settings › General says so under **Notify when a command finishes** and opens
that setting; the ring and the sidebar work either way.

Notification text has a level that shows at a glance which workspace needs you:

| Level | Sidebar text | Set by |
|---|---|---|
| info | grey (brighter while the ring is lit) | default: bells, programs' notifications, agents |
| success | green, `✓` | a long command that ended with exit 0, a schedule run with "always" |
| warning | `⚠︎` | a Claude account limit, a skipped or missed schedule run, an unreadable Keychain secret |
| error | red, `✗` | a long command that failed, a failed schedule run |

Scripts and agents choose one with `cmds notify --level error …` or `cmds status --level success …` (MCP `set_status`
takes `level` too); the API reports it as `notificationLevel` of a workspace.

## Browser panes

Browser panes load web pages over https and plain http (WebKit's content is exempt from App Transport Security; the
app's own connections stay https-only); a yellow open lock before the address marks a plain-http page on the internet
(not this Mac or the local network), where what you type is not encrypted. Tab icons of internet pages are never
fetched from this Mac or the local network, also not through a redirect. **File › Open Browser Split** (⇧⌘B) opens a WebKit browser to the right of the focused pane with the address bar
focused. ⌘L focuses the address bar, ⌘R reloads, ⌘[ / ⌘] go back / forward. From a terminal:

```sh
cmds browser open --no-focus http://localhost:3000   # prints the pane id
cmds browser eval 'document.title'                   # run JavaScript, print the JSON result
cmds browser snapshot -o /tmp/page.png               # PNG of the visible page
cmds browser find 'Sign in'                          # select the next match on the page
```

### The address bar

- A web address loads as typed; without a scheme, `localhost`, `*.localhost`, IP addresses and `name:port` get
  `http://` and other names with a dot and a real-looking top-level domain get `https://` (`example.com`,
  `localhostfoo.com`).
- `/path/page.html` and `~/page.html` open the file.
- `mailto:`, `tel:`, `sms:` and `facetime:` go to the app that handles them (Mail, FaceTime, Messages); links to them
  in pages do the same.
- Anything else is a web search: words, numbers such as `1.5`, and file names such as `README.md` or `main.rs` (type
  `https://` to open a site under such a domain).
- An address that cannot be loaded (`http://exa mple.com`) is refused with a beep; `cmds browser navigate` and
  `browser open` fail with an error.

### Chrome bookmarks

A bar under the address bar shows your browser's bookmarks bar (**Settings › Browser › Bookmarks from**: Google Chrome
by default; Microsoft Edge, Brave, Vivaldi and Arc read the same way from their folders, Safari its
`~/Library/Safari/Bookmarks.plist` with the Favorites bar as the bar and the Bookmarks menu as Other Bookmarks). For
Chrome: a click loads the bookmark
in the pane, ⌘-click opens it in a new tab in the background, folders open a menu (with **Open All in Tabs**). What
does not fit is in the » menu; Chrome's Other and Mobile bookmarks are in **Other Bookmarks** at the right. cmds only
reads Chrome's bookmark files (`~/Library/Application Support/Google/Chrome/<profile>/AccountBookmarks`, the bookmarks
saved in your Google Account, then `Bookmarks`, those on this Mac), again whenever you
come back to cmds after changing them in Chrome; it never writes there, and Chrome's sign-ins, cookies and passwords
are not shared (sign in to sites in the pane itself). `javascript:` bookmarklets and `chrome://` pages are left out.
Bookmarks show their icons from Chrome's own icon database (`<profile>/Favicons`, copied and read read-only) or, for
sites visited in a browser pane, the icon found there.

- **Settings › Browser › Show a bookmarks bar** turns the bar off; **Profile** picks a profile (default: the
  one Chrome used last).
- When Chrome keeps a profile's bookmarks only encrypted (it can, for bookmarks saved in the Google Account), cmds
  cannot read them; Settings says so, also when it shows the bookmarks on this Mac but not the account's.
- macOS keeps apps from reading other apps' data: when it refuses, Settings says so and **Open Privacy Settings…**
  leads to Privacy & Security › Full Disk Access, where turning cmds on lets it read the bookmarks (come back to cmds
  afterwards). Full Disk Access is for the whole app: the programs you run in its terminals get it too, so turn it on
  only if that is fine with you (or keep the bar off).

### Login profiles

Each **login profile** keeps its own cookies, storage and sign-ins, so two panes can be signed in to the same site as
different users, and panes with the same profile share their sign-ins.

**A workspace created from now on has its own profile** (Settings › Browser › Separate sign-ins per
workspace, on): a browser pane opened in it, by you or by an agent, uses that workspace's profile, named after its
project folder (`notes · 3fa2`), unless a profile was chosen. One workspace's sign-ins (X, Amazon…) are then never
another's, so an agent never posts or buys as another workspace's account. Sign in once in such a workspace.

**Workspaces that already existed keep their sign-ins**: they go on with the profile they used (the shared data unless
one was chosen), so nothing has to be signed in again after an update. One switches to its own profile only when you
say so (**Use This Workspace's Profile** on the notice below); a pane moved to a new workspace takes its workspace's
choice along. Tabs opened from a browser pane keep that pane's profile, and **Shared (Default)** in the person menu
(or `--shared`) still uses the shared data.

A browser pane opened without a profile (File › New Browser, a link, an agent that set none) takes the one the
workspace already uses: that of its browser panes (the one focused last), else the one a terminal of it was set to
(`browser_profile`, `cmds browser profile`). Only a workspace with neither gets its own profile, so a new page is
signed in like the pages beside it.

When a page in the **shared** data is on a site signed in there (X, Amazon, GitHub, Google, Facebook, Instagram,
LinkedIn, told by their sign-in cookies), the pane says "Shared sign-ins: X is signed in here for every workspace,
maybe as another workspace's account" with **Use This Workspace's Profile**, and agents get the same warning with
`browser_url` and every page action. When such a site is signed **out** in the pane's profile but signed in in another
profile used since cmds started, the pane names that profile and offers **Switch Profile**. Agents are not told which: they
get a warning to ask you, and not to switch by themselves. For any other site cmds says nothing: check the account
yourself. Profiles and their sign-ins are kept across relaunches
([short ones](#sign-ins-that-end-when-cmds-quits) with limits), and Export / Import Workspaces
keep each pane's profile name (the sign-ins themselves stay on the Mac).

- The person button left of the address bar shows the pane's profile (just the icon for the shared data, and in a
  narrow pane; hover over it for the name). Its menu
  moves the pane to **Shared (Default)**, **Temporary** (below), another profile or a **New Profile…**; the page loads again in that profile
  (Back / Forward start over). Pop-ups, the responsive view and screenshots use the pane's profile.
- New tabs and pages opened from a browser pane keep its profile. A terminal pane has a profile too: the one of the
  pages opened from it by command (`cmds browser open`, an agent's `browser_open`); until one is set (also `--shared`)
  they use the workspace's profile when it has one, else the shared data. Links from other apps, port clicks in the
  sidebar and a new browser split (⌘⇧B) next to a terminal do the same, never using one an agent chose for its
  terminal. With the setting off, all of these use the shared data.
- **Temporary data** is for a look at a page as a first-time or signed-out visitor: signed in nowhere, not listed as a
  profile, and gone when its last pane closes. Tabs opened from such a pane share it; pages you open yourself elsewhere in
  the workspace do not. A tab suspended in the background keeps it. After a relaunch the pane is still there, with empty data. Choose **Temporary** in the person
  menu, or use `cmds browser open --temporary <url>` or `cmds browser profile --temporary`.
- `cmds browser profile [--pane P] [NAME | --shared | --temporary]` shows or sets the profile of a browser pane or of the pages a
  terminal opens; `cmds browser open --profile NAME <url>` opens one page in a profile; `cmds browser profile --remove
  NAME` deletes a profile's cookies and storage (refused while a pane uses it). A name is at most 64 characters; `""`
  (or `--shared`) means the shared data, and a name of spaces alone is refused. A name no profile has makes a new one,
  and the command says so.
- Agents set it with the MCP tool `browser_profile` ([AI agents](ai-agents.md#mcp-server)): naming the same profile as
  another session shares its sign-ins. A name no profile has is refused unless the agent asks for a new profile
  (`newProfile`), so agents do not leave one behind for every check; for those they have `temporary`.
- **Settings › Browser › Login Profiles…** (also **Manage Login Profiles…** in the person menu) lists the profiles with
  the panes that use each, and has **New…**, **Rename…** (the sign-ins stay, and the panes, workspaces and terminals
  using it follow without reloading), **Remove…** (deletes its cookies and storage for good; it first names the websites with data in it and the
  workspaces that use it, and is refused while a pane uses it) and
  **Website Data…**: the sites with cookies or storage in the profile (names only), with **Remove** and **Remove All**
  to sign out of them there. Below, each workspace's **New Browser Panes Use**: **Automatic** (as above), **Shared
  (Default)** or a profile; panes already open keep theirs. A profile made with an old name after a rename starts
  empty: it never gets the renamed profile's sign-ins. Renaming and the workspace choice are only in this window, not
  in the CLI, the API or MCP.

### Sign-ins that end when cmds quits

Some sites give their sign-in no date, which means "until the browser quits". WebKit forgets these when cmds ends, so you
had to sign in again after each restart. **Settings › Browser › Keep short sign-ins** says when cmds carries them over:

| Choice | What happens |
|---|---|
| **After an update of cmds** (at first) | kept over the restart in which cmds installs its own update, if the new version starts within 1 hour |
| **Whenever cmds quits or the Mac restarts** | kept over every normal quit, if cmds starts again within 3 days. This is less safe: whoever opens cmds in that time, an agent too, is still signed in. Choosing it needs Touch ID or your password |
| **Never** | they end with cmds |

- On a very busy Mac, cmds can take up to 20 seconds to keep them when it installs an update. Let it finish: after a Force Quit you sign
  in again.
- If you use **Keep Awake With Lid Closed**, macOS asks for the administrator password at the end of a quit. cmds keeps the sign-ins
  after that, so one that a site renews meanwhile is kept too. At a logout or shutdown it keeps them before that, and
  once more after it (#1463).
- The copy is encrypted, readable only by your Mac user, left out of backups, and used once: it is deleted before a sign-in
  is put back, or when it is too old at the next launch. A site you signed out of before cmds quit stays signed out.
- A short cookie is carried on for 7 days at most with the same value, counted from the first restart it was kept over. When the
  site gives it another value, its 7 days start anew: usually when you sign in again, but some sites also do it while you use them, and
  such a sign-in can last longer than 7 days. A site ends with its oldest short cookie: one that keeps its value, for example an
  id that tells visitors apart, can still end the sign-in early.
- After a crash, Force Quit or a power cut you sign in again.
- A site's short sign-ins come back together, each as it was, or not at all. When one of them cannot be kept, or its 7 days are
  over, you sign in to that site again. If a site takes you for signed in but does not work, sign out there and sign in again;
  we expect that to fix it.
- This includes sign-ins that a site also sends without https. On a plain http page, others on the network can read or replace
  such a sign-in for as long as cmds carries it over, instead of until cmds quits. Choose **Never** if you do not want that.
- The choice is made in this window only: cmds has no command, socket method or MCP tool for it. A program that
  runs as you can still delete or damage the choice; then nothing is kept until you choose again.
  If cmds only beeps when you choose, another program has put its own entry there: delete the entry that begins with
  "cmds keeps browser sign-ins after quitting" in the app Keychain Access, then choose again.

### Pages that do not load, sign-in and crashes

- When a page cannot be loaded (the server refuses the connection or is not found, too many redirects, an untrusted
  certificate…) a notice covers the page with the address, the reason and **Reload**. The address bar keeps the
  address that failed; Back shows the page before it. `cmds browser url` prints the address and `the page did not
  load: <reason>` on stderr (`--json`: `error`).
- **Untrusted certificates** (self-signed, expired, unknown authority) are refused. **Continue Anyway** on the notice
  trusts that server (host and port) until cmds quits; nothing is saved, and there is no command for it.
- **HTTP sign-in** (Basic and Digest): a sheet asks for the user name and password. They are kept until cmds quits;
  the Keychain keeps them only with **Save in Keychain** ticked ([Passwords](#passwords)). Cancel shows the server's
  own answer (401).
- If a page's web content process ends (it crashed or was killed), the page reloads by itself; when that happens
  again within a minute, or a fourth time in a row (less than an hour apart), a notice with **Reload** stays instead (in the other frames of a responsive view, their label
  says so; Reload loads them again). The address stays in the address bar and
  `cmds browser url` meanwhile.
- A page an agent works on is drawn for 20 seconds after each call that loads it or looks into it, also in a workspace that is not shown. A script that waits
  for another address or title can ask with `cmds browser url`, which does not make cmds draw the page; for anything else, look only every few minutes: in our test
  a page with an animation, read every 3 seconds, cost about 5 % of a processor core all the time.

### Passwords

Browser panes keep the passwords you submit in your **login Keychain** (#503), one item per site and user name,
shown in Keychain Access as “<site> (cmds)”. They are cmds' own: the passwords Safari or the Passwords app saved
(iCloud Keychain) cannot be read by another app, and are not used.

- **Saving**: after you sign in on a page (you pressed the button or Return in its form), a notice asks **Save
  Password**, **Never for This Site** or **Not Now**; a changed password offers **Update Password**. It waits two
  minutes, then the password is dropped. A user name typed on its own page (two-step sign-ins) is kept for the
  password page that follows.
- **Filling**: on a site with a saved password, the **key** button appears beside the address bar (blue when the page
  has a sign-in form). Choose the account; after Touch ID or your Mac's password (on by default), its user name and
  password are filled into the page's sign-in form. Nothing is ever filled by itself.
- **Sign-in pop-ups** (“Sign in with …” windows a page opens): a sign-in there is offered for saving in the pane's
  notice (it stays when the pop-up closes), and the pop-up's title bar has the key button for a site with a saved
  password.
- **HTTP sign-in sheets** (Basic and Digest): **Fill Saved Password** fills the sheet's fields (after Touch ID or your
  password), and **Save in Keychain** (off until you tick it) keeps what you log in with.
- **Settings › Browser › Passwords**: Offer to save passwords, Ask for Touch ID or your password before filling, and
  **Saved Passwords…**, the password manager (also in the key button's menu): the sites, user names and when each
  last changed, with search and sorting by column, and
  - **Add…** and **Edit…** (double-click): the site's address, the user name and the password, with **Generate** for
    a strong one (three groups of six letters and digits, like Safari's); another site or user name moves the item.
  - **Show…** shows a password for 30 seconds; **Copy Password** copies it for this Mac only (not to your other
    devices by Universal Clipboard), marked as concealed (clipboard history apps skip it), and clears the clipboard
    after a minute, or when cmds quits, unless you copied something else. While it is on the clipboard, any app (also
    an agent's `pbpaste`) can read it.
  - **Import / Export**: **Import from CSV…** reads the passwords file Chrome, Edge, Safari, Firefox, Bitwarden or
    1Password exports (up to 10,000 rows; rows that are not https, or have no password, are skipped). Before anything
    is saved it names the sites it would add, and when a saved password differs you choose **Replace** or **Keep
    Saved**; then it offers to move the file to the Trash. Import only a file you exported yourself: a file made by a
    page or an agent could add their accounts for real sites. **Export to CSV…** writes Chrome's format after a
    warning, readable by you alone from the start (do not open it in a spreadsheet app).
  - Showing, copying, editing, importing and exporting ask for Touch ID or your Mac's password every time, whatever
    the fill setting. The window and its sheets are left out of screenshots and screen recordings, so an agent's
    screenshot never shows a password. None of it is in the CLI, the API or MCP.
- **Where**: https sites only, plus http on this Mac's own loopback names (`localhost`, `127.0.0.1`); a site is its
  exact origin (scheme, host, port), so `www.example.com` and `example.com:8443` are other sites. Only the page
  itself and its pop-ups, never a frame of another site inside it.
- **Agents**: a password is never offered for saving after an agent's clicks or typing (only your own events count),
  and never offered or filled while an agent works on the pane (from the start of a tool that reads the
  page or acts on it until 20 seconds after it is done). No API, CLI
  command, MCP tool or iPhone message reads or lists one. The scripts that watch the form and fill it run apart from
  the page's own scripts and the agent tools, so a page cannot call them.
- **Agents signing in** (#510): the MCP tool `browser_sign_in` lets an agent sign in with a saved password, in a
  browser pane its terminal opened and that is on screen. A sheet over the pane names the agent, the site, the page's
  title and the button that cmds will press (or that the form has none); you pick the account and choose **Sign In** or
  **Deny** (no answer in two minutes: denied), then confirm with Touch ID or your Mac's password every time, whatever
  the fill setting. cmds fills the form and sends it; the agent never gets the password, only whether the form was
  sent and, if not, why.
  - cmds sends nothing, and says why, when the page has no clear sign-in form or button, has more than one field that may be for the
    user name and none for a password, asks for a new password, or has a form that names another site as its destination or would
    put the password in an address. Sign in there yourself. cmds cannot stop a page's own script from sending the
    password to another site, nor a site from passing it on.
  - A button may say something other than "Sign in", such as "Confirm" or "Sign in to continue", or the form may have no
    button. cmds then also reads the page's title, its headings and the text around the form, and refuses when it
    recognizes that they are about deleting, paying or changing something. That can also stop a usual sign-in with such
    words beside it: sign in there yourself.
  - The check knows words in English and Japanese only, can miss an unusual wording and does not read every part of a
    page. So read the title and the button in the sheet before you allow a sign-in. The page chooses both, so they do not
    prove what it does: look at the page itself too, and choose **Deny** if you are not sure. With such a button, or
    none, cmds also sends nothing when the page's address, the address its form sends to or the button's text has changed
    since you were asked.
  - If the page has not moved on 10 seconds after the form was sent, cmds takes the password out of its field. Until then it
    refuses commands and agents' tools that read the pane or act in it. A script that an agent put into the page earlier can
    still read the field during that time, so allow a sign-in only for an agent you trust with that account.
  - Every request is noted in `<support dir>/signins.log` (time, site, outcome, panes; 0600) and in the workspace's
    sidebar text.
- <a id="use-without-asking"></a>**Confirm the password without asking** (#1342): some sites ask for the password again after you have signed in ("Confirm your
  password"), and an agent then waits for you each time. For such a page you can allow cmds once to answer it by itself with a password saved in cmds. It is off until you do
  this, and only you can: while the site asks, open the page in a browser pane with a [login profile](#login-profiles), choose **Confirm Password
  Without Asking…** from the key button's menu, read the page, its button, the address, the workspaces and the profile, and confirm with Touch ID or your
  Mac's password. cmds first opens the page once by itself; when the site does not ask there, it says so and allows nothing.
  - When the site asks at one address and goes on to another page afterwards, open the page that it protects, not the address of the question, before you allow it:
    cmds then sees that the site has stopped asking.
  - **What it means**: every agent of these workspaces gets past the page without you, and so does any program that runs as your Mac user and controls cmds, to whatever the site keeps behind it, such as
    payments or account settings. Allow it only where you accept that. cmds never gives an agent the password. The site's own scripts can read it, as when you
    type it. That includes anything on the site that somebody else, or an agent, was able to put there. Check yourself whether the site's terms allow this.
  - It works only for a page that asks for the password alone and sends it to its own site, over https. When the login itself has ended, a person
    signs in as before. Amazon and Google are left out.
  - A permission is for one address, one account, one login profile and the workspaces named in the question. **Also for programs outside cmds' terminals**
    is off; with it, any program that runs on this Mac can get this site's confirmation through, but does not get the password. It is no wall: with the
    box off, a program that can control cmds can still ask from a terminal it opens in one of these workspaces.
  - An agent calls `browser_sign_in`, a script `cmds browser sign-in`; any program in a terminal of an allowed workspace can do so, from any page of the site. cmds opens the allowed address on a page of its own, which no command or tool can
    read or act on. That page gets the site's cookies only, nothing else that is stored for the site. Then cmds opens the address again, to see that the site has stopped asking. Cookies that
    changed go back to the login profile, and the agent loads its page again.
  - When the site does not ask, nothing is filled in. Another title, button or heading than the ones you allowed, a page at another address of the site or with a form that goes to another one, a page that seems to be
    about deleting, paying or changing something, a code, a picture test, a locked Keychain: nothing is filled in, and a person is needed. cmds tells by the words what a page is about only in Japanese and English; when its headings change, it does not answer in any language. Of the address the page is at, cmds compares the path, and of the one the password is sent to, the path and the names of the items after `?`, not their values. So it does not work for a site whose address for the question has a
    number in it that changes each time.
  - When the allowed address leads to another page after the password was sent, also one that differs only after the `?`, cmds cannot see whether it got through. It says so, to the agent and in the list.
  - One try that does not get through stops it until you resume it. Until then, cmds uses no other permission for the same account on that site either. cmds confirms at most once in 10 minutes per account, and at most once an hour while it is not known whether the last try got through. In that case it sends the password again the next time it is asked; after three such tries in a row it stops until you resume it. It helps with sites that do not ask again for a while after a confirmation; for a page that asks at every visit it stops.
  - cmds notifies you the first time, when a try did not get through, and when it stopped after three tries of which it could not tell. When cmds itself ended during a try, only the list says that the permission has stopped. Every use is in `signins.log`; **Settings › Browser › Password Confirmations Without Asking…** lists the
    permissions with the last use. **Remove** ends the permission at once, but what the site has already let through stays open until the site asks again; **Resume…** asks for Touch ID, and a permission ends when the password saved in cmds changes. Removing a
    login profile removes its permissions. If you go back to an earlier version of cmds and update again, allow the page once more.
- Passwords belong to your Mac user: every [login profile](#login-profiles) uses the same ones, as in Safari. An
  isolated test instance (`CMDS_SUPPORT_DIR`) keeps its own.

### Finding text in a page

**Edit › Find › Find…** (⌘F) in a browser pane opens the find bar of [terminal panes](#finding-text-in-a-terminal)
over the page. Typing selects the first match and scrolls to it; Return or ⌘G goes to the next match (down the page),
⇧Return or ⇧⌘G to the previous one, wrapping at the ends. **Aa** matches case; "Not found" shows when there is no
match. Esc closes the bar. `cmds browser find [--backwards] [--case-sensitive] TEXT` does the same from a terminal
(exit 1 when nothing matches).

⌘F works the same in a [preview pane](#preview-panes) that shows Markdown, a diff, text or a repository's issues (#1367), not
in what Quick Look shows, such as pictures, PDFs and some source files.

### Pop-ups, dialogs and downloads

- **Pop-ups** (`window.open`, e.g. Sign in with Google or Apple, OAuth and payment pop-ups) open in a small window over
  cmds, titled with the page's title and its host. The page that opened it can talk to it as in Safari, so the sign-in
  finishes in the pane. ⌘W or the page itself closes it; closing the pane closes its pop-ups. Panes in a workspace that
  is not shown open no pop-ups.
- **Links that open a new window** (`target="_blank"`) open in a new tab of the pane ([Tabs](#tabs)), or a new
  browser split beside it when Settings › Browser › Open new pages in tabs is off.
- A page that opens windows by itself gets 10 in a row, counted with those they open; then cmds opens no more and says so
  in the pane. Click or type in the page to allow them again.
- **`alert`, `confirm` and `prompt`** appear as sheets on the window, headed with the page's host.
- **File fields** (`<input type="file">`) open the usual file panel.
- **Downloads** (a `download` link, or a file the browser cannot show) go to the Downloads folder, numbered when the
  name is taken (`report 2.pdf`); a notice at the bottom of the pane shows progress (Cancel), the result (Show in
  Finder) or the error. A download goes on when its pane is closed.

### Responsive view

**Responsive View** in the device menu (the button at the right end of the browser toolbar) shows the page at
phone, tablet and desktop size side by side in one pane (iPhone 16, iPad Air, 1440×900), each frame at its own
width and user agent, all scaled by the same factor to fit the pane:

```sh
cmds browser responsive http://localhost:3000               # opens it in a new browser split
cmds browser responsive --devices iphone-se,pixel,ipad,desktop-1920   # 2–4 sizes, left to right
cmds browser responsive --no-sync-scroll                    # keep scrolling per frame
cmds browser responsive --off                               # show the page once again
```

- **Navigation** follows you: following a link, submitting, going back or typing an address in any frame loads the
  new address in the others. A frame that cmds sent to an address ignores its own address changes until a second
  after that page loaded, so a site that redirects phones elsewhere (`m.` sites) does not bounce the frames around.
  When pages redirect each other by size later than that, the frames stop following each other after three turns
  (their labels say so). They follow again from the first page change after you click, scroll or type in the pane, or when
  you open an address.
- **Scrolling** (Sync Scrolling, on by default) moves the other frames to the same *proportion* of their page: half
  way down the phone page is half way down the desktop page, as the same content is taller at narrower widths.
  The position is the share of the scrollable height (`scrollY / (scrollHeight − innerHeight)`), so sections line
  up only roughly where layouts differ a lot.
- **Reload** (⌘R) reloads every frame; a `file://` page reloads by itself when the file is saved.
- The address bar, `cmds browser eval` / `url` / `navigate` and the iPhone use the first frame. `cmds browser
  snapshot` (and the MCP `browser_snapshot`) returns one image per frame (`-o shot.png` writes `shot-<device>.png`).
- Each frame is its own WebKit process (memory): at most four, freed when you turn the view off or close the pane.
  The view and its sizes are kept across relaunches and in exported workspaces; the pane's own device size and user
  agent apply again when the view is off. Older cmds versions show the page once.

### Reload on file changes

For a page without hot reload (a `file://` page, a static or server-rendered dev server), the eye button in the
browser toolbar, or **View › Reload on File Changes**, reloads the page whenever files in a folder change:

```sh
cmds browser watch                      # on, for the workspace's folder
cmds browser watch --dir site/public    # another folder (relative to the current directory)
cmds browser watch --status             # print the state
cmds browser watch --off
```

- **Folder**: the workspace's folder by default (else the folder of a `file://` page); **Choose Folder…** in the
  eye button's menu or `--dir` changes it. Subfolders count.
- **Ignored**: `.git`, `node_modules`, build folders (`build`, `DerivedData`, `Pods`, `target`, `__pycache__`), dot
  folders and dot files, and editor backups (`name~`), which tools rewrite on their own. A page served from such a
  folder (`file:///…/build/index.html`) still reloads for the files in its own folder.
- **Debounced**: a save that writes several files reloads once, 0.3 s after the last change (at least every 2 s
  while a folder keeps changing).
- **Reloads that cause themselves end**: when the server writes a file into the folder with each request (a log, a
  database), every reload would cause the next. The page is held (the button turns red, its tooltip and menu say so)
  after 5 reloads in a row, each less than 2 s after the one before; after 30 in 10 minutes; and after 100 while nobody
  used the Mac's keyboard or pointer and no agent the pane. It still reloads when the files have been quiet for 10 s, twice at most, so the end of
  a long build is shown. It goes on with a later change, when the 10 minutes have room again, or with the first change after
  somebody is back at the Mac. Turning the watch on again ends the hold. Better: watch a folder the server does not
  write to.
- **Local pages only**: `file://`, `localhost` (and `*.localhost`), `127.0.0.1` and `::1`. A page on the web does not
  reload, so a link away from your dev server stops the reloads, until you turn on **Also Reload Remote Pages**
  (`--remote`).
- **Only on screen**: the folder is watched while the pane is shown; changes made while its workspace was hidden
  reload the page once when you come back. The button is filled while it is on; its tooltip says when it is paused. It turns red when the folder is removed or moved (watching resumes when it
  is back) or cannot be watched; the tooltip and the menu say why.
- Per pane, not kept across relaunches. AI agents can turn it on with the MCP tool `browser_watch`.

### Developer tools

The **</>** button in a browser pane's toolbar and **View › Developer** have three tools for web development:

- **View Page Source** (⌥⌘U): the HTML the server sent for the page, from the browser's cache (decoded with the page's
  encoding; the first line names the address, HTTP status, content type and encoding), in a new tab beside the pane,
  with line numbers and coloured tags, attributes, strings and comments. A
  page that is not in the cache shows its DOM after scripts ran, with a note in the first line: cmds does not ask the
  server again by itself, since that would repeat what the URL does (one-time links); `cmds browser source --fetch`
  does. A local page (`file://`) shows its file. `--rendered` always gives the DOM.
- **Console** (⌥⌘C): a drawer at the bottom of the pane (drag its top edge to resize; the height is remembered) with
  the page's console messages, uncaught errors and unhandled promise rejections, coloured by level (the same record as
  `cmds browser console`, from the start of each page), a level filter, a text filter, Copy and Clear. The line at the bottom runs JavaScript in the page (Return; ↑ / ↓ go through
  earlier lines) and prints the result.
- **SEO Report**: checks what the page declares for search engines and link previews and shows a report (score,
  problems, warnings, notes, what passed, the page's title, description, Open Graph, headings…) in a tab:
  title and description length (wide characters such as Japanese count twice, as in search results), one h1 and
  heading levels in order, canonical, robots meta tag (noindex) and robots.txt (the whole site disallowed, sitemaps),
  `lang`, viewport, Open Graph (og:title / description / image) and Twitter card, image alt, links without text,
  JSON-LD structured data (below), https and mixed content, thin content, favicon, charset and the HTTP status,
  hreflang alternates that leave this page out, whether the sitemap robots.txt names lists the page, and loading: Largest Contentful Paint, Cumulative Layout Shift, time to first byte, the bytes transferred and the number
  of elements. `cmds browser seo --crawl N` (MCP `crawl`, at most 50) also fetches up to N linked pages of the same site
  — without cookies, skipping what robots.txt disallows, 8 s and 2 MB each — and reports duplicate titles and
  descriptions, pages without a title, description or h1, noindex pages and errors. The score is 100 less 15 per
  problem and 5 per warning.

  JSON-LD is checked the way Google Search documents it (one `json-ld` line per item with findings, at most 8):
  blocks that are not JSON, a `@context` that is not schema.org (http or https), items without `@type`, and for
  Article, Breadcrumb, Product (product snippets; what merchant listings add is a note), Software app, Event, Local
  business, Organization (logo), Video, Recipe, Review snippet, Job posting, Dataset and Site name (WebSite) the
  properties Google requires (a problem) and recommends (a warning), relative URLs in `url`, `image`, `logo`,
  `thumbnailUrl`, `contentUrl`, `embedUrl`, `sameAs` and breadcrumb `item`, dates and durations that are not ISO 8601,
  date-times without a time zone where Google recommends one, a `priceValidUntil` in the past, and features Google no
  longer shows (FAQ, How-to, the sitelinks search box, special announcements: warnings). Types without a Google rich
  result (WebPage, Person…) and online-only events are a note, fine to keep. Items are found in arrays, `@graph` and
  under `mainEntity`, `hasPart`, `subjectOf`, `video`, `breadcrumb` or `workExample` of other items (a Recipe as a
  WebPage's `mainEntity`); nodes with the same `@id`, also in different blocks, are one item, and references
  (`{"@id": …}`) are looked up. The report ends with a link to Google's
  [Rich Results Test](https://search.google.com/test/rich-results), which has the final word. Blocks over 200,000
  characters or nested deeper than 32 levels are not checked, and the check looks at no more than 20 blocks, 100 items
  and 200 values per property (a note says when it stopped early). Page text in the findings is cut and kept on one
  line.

  The report tab is in the app's language;
  `cmds browser seo` and MCP answer in English. It checks the page as loaded in the pane; it
  does not crawl the site or measure speed.

The source and report files are kept in the support folder (`Developer/`, one per page, replaced when opened again).
From scripts and agents: `cmds browser source`, `cmds browser seo`, `cmds browser console --show`, and the MCP tools
`browser_source`, `browser_seo` and `browser_console` ([ai-agents.md](ai-agents.md#browser-devtools)).

### Point at an element

Tell the coding agent what is wrong with something on the page by pointing at it, instead of describing where it is
(the idea comes from [FixKit](https://github.com/ostiums/fixkit), which does this for iOS, React Native and Flutter
apps in the simulator):

1. Click the **scope** button in the browser toolbar, or **View › Developer › Point at Element** (⇧⌘C). The element
   under the pointer is outlined in red with its name and size.
2. Click the element. The click is not passed to the page (a button does not fire, a link does not open). Esc, the
   button again or another page gives up.
3. Write what is wrong in the field at the bottom of the pane and press Return.

The agent gets your words first, then the page's address, the element (its name, a CSS selector, its box, a few
computed styles and its opening tag), the components around it and the file and line of its code when the page tells
them, and a screenshot with the element outlined. The source comes from what dev builds keep: React's records (the
file and line up to React 18; in React 19 the line that created the element, mapped back to the source file with the
module's source map, as Vite serves it, else the served module's line, marked as approximate), Vue's component file
(no line), Svelte's metadata, Angular's dev API, and the attributes of react-dev-inspector, Vue's inspector and
Astro's dev toolbar. Production builds usually name nothing; the selector,
text and screenshot still find the element.

- **Which terminal**: the one that opened the browser pane (`cmds browser open`, MCP `browser_open`) while an agent
  runs there, else the workspace's agent terminal you used last. The prompt is pasted and Return pressed, as a
  schedule's prompt; an agent at work queues it. A terminal without an agent never gets it (it would run as shell
  commands), nor one whose agent is asking a question: the prompt goes to the clipboard instead, and the notice says
  why. The field's placeholder names the terminal before you send.
- **Progress**: the notice at the bottom of the browser pane follows the report: "working on it" while the agent
  works, "asks you something" when it waits for an answer, then "finished" with the first line of its reply (that
  one stays until you dismiss it). **Show Terminal** goes to the agent. A report sent while the agent is busy waits in
  its queue; the end of the earlier task does not count as the report's. A report the agent does not start on within
  2 minutes is no longer followed.
- **Screenshots** go to `.cmds/reports/` in that terminal's folder, where the agent can read them without asking;
  `.cmds/` holds a `.gitignore` that ignores it. Otherwise (no folder, not writable) to the support folder's
  `Reports/`. The newest 30 are kept. An agent on an SSH server gets the prompt without a screenshot.
- **Asked by an agent**: an agent that needs to know which element you mean calls `browser_point` (MCP) or
  `cmds browser point --prompt "…"`. The pane comes forward (the keyboard stays where it is), its ring lights, and
  the notice shows what the agent asks for; your click goes back to the agent with the same facts instead of
  opening the composer. Cancel in the notice, another page or the timeout (2 minutes by default) gives up.
- **Frames**: inside same-origin iframes (Storybook's preview, an embedded app, nested ones too) the element itself is
  picked; the report adds a `Frame:` line with the iframe's selector and address, and its box is in the page's
  viewport (where the screenshot outlines it). An iframe from another origin is reported as itself.
- **Responsive view**: the pick runs in every frame, and the frame you click in is the one reported. A `Device:` line
  names it (`iPhone 16 393×852`), and its screenshot is taken at that device's size. Esc in any frame gives up.

### Screenshots

`cmds browser snapshot` captures what the pane shows; it can also capture more without scrolling or resizing the
pane:

```sh
cmds browser snapshot --full -o /tmp/page.png                  # the whole page as one image
cmds browser snapshot --selector '#pricing' -o /tmp/pricing.png  # one element
cmds browser snapshot --full --device iphone,ipad,desktop-1440 -o /tmp/shot.png
# → /tmp/shot-iphone.png, /tmp/shot-ipad.png, /tmp/shot-desktop-1440.png
```

- A full page may be up to 16384 CSS pixels tall; a taller one is refused (capture an element instead). Images are
  at 2× (1× above 4096 CSS pixels tall).
- `--device` takes the presets of [Device sizes](#device-sizes-and-color-scheme) or `WIDTHxHEIGHT`, up to four. Each
  size loads the pane's URL again in a web view outside the screen, one after another: the same cookies and storage,
  but not what you did on the page (form input, opened menus, client-side state). The pane's own device size and
  color scheme apply to the pane only; the other sizes use their preset's user agent and the pane's color scheme.
- Full-page and element captures come from WebKit's PDF of the page: fixed headers appear once, at the top, and
  a page that sets no background of its own comes out on white.
- Agents get the same through the MCP tool `browser_snapshot` (`fullPage`, `selector`, `device`, `devices`, `fullResolution`, `pathOnly`).

cmds can be chosen as the default web browser (**System Settings › Desktop & Dock › Default web browser**): links
opened from other apps then open in a browser split beside the focused pane. Passkeys and security keys don't work in
browser panes yet; they need an entitlement from Apple ([#162](https://github.com/nntokyo/cmds/issues/162)). When a
page asks for one (signing in or registering with a passkey or security key), a notice at the bottom of the pane says
so, with **Open in Safari** to finish there. Sign-in pages that only offer passkeys in the autofill list on load do
not show it.

Because agents drive browser panes too, cmds refuses a passkey or security-key request (the page gets
`NotAllowedError`, as if you had cancelled) when:

- an agent works on the pane, or did in the last 20 seconds (any agent page action: script, click, fill, navigate,
  snapshot), or
- the pane is not in front of you: its workspace or tab is hidden, its window is not the key window, or cmds is not
  the active app, or
- you did not click or press a key in that page in the last 10 seconds (after the agent's last action): a page
  asking on load, or after an agent's click, is refused. Agents never send real clicks or keys to a page.

Responsive mode's extra frames never get passkeys. The notice says why; use the site's passkey button yourself. Each request is noted, with the site, get or create, the outcome and
the pane, in `passkeys.log` in cmds' support folder (readable only by you; at most 20 lines a minute per pane).
Passkeys are not kept in cmds' login profiles: they live in iCloud Keychain or on the security key, so every profile
can use them.

### Device sizes and color scheme

To check a responsive layout, click the device button at the right end of the browser toolbar:

- **Fill Pane** (default): the page is as wide as the pane.
- **Phones / Tablets / Desktops**: iPhone SE (375×667), iPhone 16 (393×852), iPhone 16 Pro Max (440×956), Pixel 7
  (412×915), iPad Air portrait (820×1180) and landscape (1180×820), 1280×800, 1440×900, 1920×1080. **Custom Size…**
  takes any width and height from 100 to 4096; **Rotate** swaps them. The page gets exactly that size in CSS pixels
  (`innerWidth`, media queries) and is scaled down to fit the pane when the pane is smaller. Phone and tablet sizes
  also send that device's user agent (iPhone Safari, Android Chrome; iPadOS Safari presents itself as Mac Safari).
- **Color Scheme**: Follow the Mac (default), Light or Dark, as `prefers-color-scheme` for the page.
- **User Agent**: WebKit's own, one of the device ones, or a custom string. Changing it reloads the page so the server
  sees it too.

The button is tinted while anything differs from the default. Next to it the toolbar shows the page's CSS width, the
media-query breakpoint range it is in (`768–1023`, `<640`, `≥1280`; the width thresholds come from the page's
readable style sheets, `min-width` / `max-width` and `width >= …` ranges), and the scale when the page is scaled down.
Hover over it for the list of breakpoints. In a narrow pane this text is left out to leave room for the address.
View › Bigger / Smaller apply once the page fills the pane again. The setting is kept per pane across relaunches and in
exported workspaces.

From a terminal or an agent:

```sh
cmds browser device iphone-se            # preset (see cmds browser device --list)
cmds browser device 1024x768 --rotate    # custom size, rotated
cmds browser device --scheme dark        # only the color scheme
cmds browser device off                  # fill the pane again
```

What WebKit on the Mac does **not** emulate: the device pixel ratio (`devicePixelRatio` stays the Mac's), touch
events, `pointer: coarse` / `hover: none`, `<meta name="viewport">` scaling (the page is laid out at the device width
whatever its viewport tag says) and `prefers-reduced-motion` (WKWebView has no public setting for it). This is a layout-width, user-agent and color-scheme check; check real mobile behaviour on a device.

## Preview panes

A preview pane shows a local file next to your terminals and reloads it whenever the file changes (also on atomic
saves; a deleted file shows a placeholder until it is back).

- Images in an image view; PDF, video, Office documents and text/code via Quick Look. TypeScript (`.ts`, `.mts`), which macOS
  takes for a video, as source with line numbers.
- Images open fitted to the pane (never enlarged past their pixels). Pinch, **View › Bigger / Smaller** (⌘+ / ⌘-) or
  a double-click (or a two-finger double-tap) zoom them (up to 800%, scrolling when larger than the pane): **Actual
  Size** (⌘0) and the double-click show one point per pixel, and fit the picture again when it is already at that
  size. Saving the same file again keeps the zoom; another file opens fitted.
- Markdown rendered GitHub style (light/dark, local images from the file's folder; scripts are disabled).
- Unified diffs (`.diff`, `.patch`, or `cmds open --diff`) coloured with line numbers.
- Text that is not UTF-8 is read as Shift_JIS, EUC-JP, ISO-2022-JP or UTF-16 (with its byte order mark) when it is one
  of them, and the pane says which; a file cmds may not read says why instead of showing a blank page.

Open one with **File › Open in Preview…** (⇧⌘O), by ⌘-clicking a file path printed in a terminal (`path:line[:col]`,
as compilers print it, opens the file as text at that line, marked; URLs and folders open in their default app instead, a file that would run something, such as an app, a
script or a Finder alias, is only shown in Finder, and a link a program gave other text, an OSC 8 link, opens only
with a web, mail, file or similar address, never `ssh:`, `tel:` or an app's own scheme), or with `cmds open`:

```sh
cmds open --no-focus out/report.md
git diff | cmds open --no-focus --diff -
```

The header shows the file name and folder (click to reveal in Finder), **Open in Default App** and **Reload** (⌘R).
For texts you can choose an editor instead (Settings › General › **Open texts in**: Visual Studio Code, Cursor, VSCodium, Zed, Sublime
Text, Xcode, TextMate or BBEdit, those on this Mac); it opens the file at the marked line.
Preview only reaches files on this Mac, so it is not available from SSH panes. Rendering details:
[internals/architecture.md](../internals/architecture.md#key-concepts).

### GitHub issues

**File › New Issues Pane** shows the issues of the GitHub repository the focused pane is in (a terminal's folder, a
files pane's, a preview's file's, else the workspace's), in a pane split to the right (in an issues pane, it reads
that pane's issues again); `cmds issues [folder]` does the same from a terminal:

```sh
cmds issues            # the repository of the current folder
cmds issues --down ~/src/tool
```

The repository is the folder's `origin` on github.com. The list shows the open issues, newest updated first (up to
100), with their labels, author, assignees and last update; **Open**, **Closed** and **All** switch the list,
**Refresh** (or **Reload**, ⌘R) reads it again, and **GitHub** opens the repository's issues in your browser. Click an
issue to read it with its comments, drawn as Markdown with the pictures attached on GitHub (other HTML written in an
issue shows as text); **← Issues** goes back to the list where you left it. A very long issue shows its first comments,
the rest on GitHub. The pictures of a private repository do not show: GitHub gives them only to a signed-in browser,
and the pane keeps no sign-in. Web links in an issue open in your browser, never in the pane. Pictures load only from GitHub's storage of attachments, not from
other addresses written in an issue (nor through GitHub's image proxy), so their owners cannot see when the issue is
read. The header's **Open on GitHub** opens the list, or the issue shown, on GitHub. A file you open from a terminal
(⌘-click) or a files pane (Space) shows in another preview pane, never in place of the issues.

The issues are read with the GitHub CLI (`gh`), which must be installed (`brew install gh`) and signed in (`gh auth
login`); cmds keeps no token. When it is missing, not signed in, or GitHub cannot be reached, the pane says so; once
`gh` is installed, **Refresh** finds it. Issues panes stay open across restarts, like other preview panes. The paired
iPhone shows one as the repository's issues on github.com, loaded by the phone itself. A workspace exported to a file
(File › Export Workspaces…) carries an issues pane as a files pane on its folder.

## Files panes

A files pane lists a local folder (name, size, date modified, kind, Git state) with back/forward, the path, hidden
files and type-to-select. Two of them side by side copy and move between each other (F5/F6, drag and drop) with
progress and a choice for names that are taken; rename, new folder and Move to Trash are there too, and a pane can
follow a terminal's `cd`. Open one with **File › New Files Pane** (⇧⌘E) or `cmds files [PATH]`. Everything about them:
[files.md](files.md).

## SSH workspaces

An SSH pane runs your own `ssh` (so `~/.ssh/config`, keys, agents, jump hosts and `ControlMaster` apply) and gives
programs on the server a restricted way back to cmds: notifications, sidebar status, Claude Code usage, the pane's
cwd and branch. Nothing is installed on the server unless you ask for it. How it works and what the server can and
cannot do: [internals/ssh.md](../internals/ssh.md).

### Opening one

- **File › New SSH Workspace…** (⇧⌘N): host (completes from the `Host` lines of `~/.ssh/config` and its
  `Include`s, read only; patterns are skipped), optional remote directory and title.
- `cmds new --ssh HOST [--remote-cwd DIR] [--title T]`, `cmds split [right|down] --ssh HOST [--remote-cwd DIR]`.
- Splitting an SSH pane (⌘D, ⇧⌘D, `cmds split` without `--cwd`/command) opens another connection to the same host in
  the pane's remote directory. Local terminals split from it (`--cwd`, a command) start in a local directory.

`HOST` is a host, `user@host`, a config alias or an `ssh://user@host:port` URI; it may not start with `-`. The remote
directory is absolute or `~/…`, without quotes, backslashes or control characters. The server needs nothing special
with default OpenSSH settings ([server requirements](../internals/ssh.md#server-requirements)).

### Disconnects and restore

- The sidebar row shows `ssh HOST` (`+N` for more hosts, red "disconnected" while the shown pane is down);
  cwd/branch come from the focused SSH pane's reports. CPU/memory count local processes only: for an SSH pane that is
  the `ssh` client; ports are local listeners (e.g. `ssh -L`).
- When `ssh` exits the pane stays with its last screen under an overlay "Disconnected — ssh HOST" with
  **Reconnect (⌘R)** (also Return or `cmds reconnect [pane]`) and **Close Pane**. Reconnecting runs the same command
  with a new remote socket path.
- A connection that died without `ssh` noticing (the Mac slept, the network changed) still looks live, as cmds adds
  no keepalive options to your `ssh` (so it still rides out short outages as before). Instead, when you press Return
  and nothing on the screen changes for 10 seconds, the pane says "No answer from HOST for 10 s. The connection may be
  lost." with **Reconnect** (ends that `ssh` and starts it again) and **Dismiss**. Only Return counts: other keys can
  rightly change nothing (Tab with no completion, an input method composing text). The bar goes when the host
  answers. With `ControlMaster`, Reconnect may reuse the same dead master connection until it times out.
- Session restore keeps SSH panes (host + last remote cwd). On launch they show "Not connected — ssh HOST" with
  **Connect (⌘R)** and never connect by themselves.

### Remote helper

**Pane › Install Remote Helper…** (focused SSH pane, after a confirmation) types one line into the remote shell that
writes `~/.local/bin/cmds-remote.sh` and, if the server has no `cmds`, a `~/.local/bin/cmds` link to it. Then
`cmds notify`, `cmds status` and the Claude Code hooks work on the server unchanged
([ai-agents.md](ai-agents.md#agents-on-a-server-ssh-panes)). Make sure a shell prompt is showing first; it is never
done automatically. `cmds remote-helper` prints the script if you prefer to install it yourself.

### Remote cwd and branch

libghostty ignores OSC 7 whose host is not this Mac (Ghostty's own shell integration on the server sends the server's
hostname, so it does not reach cmds). Report the cwd as `localhost` instead; in an SSH pane the path is shown as a
remote path. Add to the server's `~/.bashrc` / `~/.zshrc`:

```sh
# bash
[ -n "$CMDS_PANE_ID" ] && PROMPT_COMMAND='printf "\033]7;file://localhost%s\007" "$PWD"; cmds-remote.sh prompt 2>/dev/null'"${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
# zsh
_cmds_location() { printf '\033]7;file://localhost%s\007' "$PWD"; cmds-remote.sh prompt 2>/dev/null; }
[ -n "$CMDS_PANE_ID" ] && precmd_functions+=(_cmds_location)
```

The `printf` alone gives the cwd (no process, no helper needed); `cmds-remote.sh prompt` adds the git branch (one
`git` + one socket call per prompt; drop it if that is too slow). Local git is never consulted for remote paths.

### Dev servers on the server

A dev server on the server prints its own address, `http://localhost:5173`. ⌘-click on such an address (`localhost`,
`127.0.0.1`, `[::1]`) in an SSH pane opens it in a browser pane beside it **through a port forward you started**,
never this Mac's own `localhost` (another page):

```sh
ssh -N -L 15173:localhost:5173 HOST    # in any terminal on this Mac; or LocalForward in ~/.ssh/config
```

cmds looks at the `ssh` processes running on this Mac whose destination is the pane's host and whose local port is
listening, reads their `-L` forwards (and the host's `LocalForward` lines through `ssh -G`), and opens
`http://localhost:15173/…` with the same path. Without a forward to that port nothing opens; the sidebar shows the
`ssh -L` command that would make one. cmds never starts a forward itself, and the server cannot open pages here.

## Worktree workspaces

Agents working side by side in one checkout get in each other's way. A worktree workspace gives each its own branch
and folder (a [git worktree](https://git-scm.com/docs/git-worktree)) that shares the repository's history.

### Creating one

- **File › New Worktree Workspace…** (⌥⌘N), or **New Worktree Workspace…** in a workspace's sidebar menu: the
  repository (prefilled with the selected workspace's), the new branch, optionally the base, the location and a command
  to start (e.g. `claude`).
- `cmds new --worktree BRANCH [--base REF] [--path DIR] [--cwd DIR] [-- cmd…]`, e.g.
  `cmds new --worktree fix-login -- claude`.

cmds runs `git fetch` (a failure, e.g. offline, is only a warning: the branch then starts from what was fetched
before), then `git worktree add --no-track -b BRANCH PATH BASE`, and opens the workspace in the new folder.

- **Base**: default is the repository's default branch, the remote's when there is one (`origin/HEAD`, e.g.
  `origin/main`; else `main` or `master`). A name you give is taken as the remote's branch when it has one, else as a
  local branch, tag or commit. The new branch has no upstream, so a plain `git push` never goes to the base; push it
  with `git push -u origin BRANCH`.
- **Location**: default `<repo>-worktrees/<branch>` next to the repository (`~/src/app` → `~/src/app-worktrees/fix-login`;
  `/` in the branch becomes `-`). It is outside the repository's working tree, so its build tools, searches, file
  watchers and `git status` never see the other worktrees, and on the same volume. A location inside the repository is
  refused.
- An existing branch name (local, or on the remote after the fetch) and an existing folder are errors; nothing is
  created then.

cmds remembers the worktrees it created in `worktrees.json` in its support folder; only those are ever offered for
removal. `cmds ls --json` shows them as `worktree` of their workspace. Session restore keeps the workspace in its
worktree.

### Show Changes

**Show Changes** opens a diff preview of what the branch did since it left its base: the commits, then one diff from the merge base
to the working tree (commits, staged and unstaged changes together, untracked files included). The base is the worktree's for one cmds
created, else the repository's default branch. Nothing is fetched. Choosing it again refreshes the same preview.
The diff is a file in the temporary folder, deleted when the workspace closes.
It is in a workspace's sidebar menu, the Workspace menu, the command palette and, for a terminal pane, the title bar (any local git
repository; `cmds changes [ws]`).

In the sidebar, a click on the number of changes (`±3`) opens only what is not committed yet, staged or not, with the untracked
files: the same files the number counts (a new folder counts as one). A workspace that is not on screen is shown first. A preview
that is behind another tab comes to the front, and a zoomed pane is unzoomed; when the preview is a tab behind the pane you type
in, a new one opens beside it instead. It uses the same preview as Show Changes.

When more than one file changed, the preview starts with a list of them and their added and removed lines (#1367). A click, or Tab and
Return, goes to the file; the arrow beside the number of files closes the list. When a diff is so long that it is cut, only the files up to there are listed.
⌘F searches the diff.

**Workspace › Show Changes Since the Last Prompt** (also in the command palette) opens only what changed since you last sent a prompt to
Claude Code (#1366): the last prompt in the pane you type in, or, when that pane has none, the latest one in the workspace. It compares the
project's files now with the [checkpoint](ai-agents.md#checkpoints) saved at that prompt. Commits made since are included, and so is what
you or another agent changed in the same project. A worktree that the agent made for itself is not looked at. A file that git ignores since
then, or that is now in a repository of its own, is only named.

When it cannot compare, it says why and what to do: no prompt since cmds started, checkpoints turned off, a project that has none
(submodules, a sparse checkout, Git LFS), too many new files, or a checkpoint that git has deleted. **Show Changes** works without
checkpoints.

A click on the pull request opens its page in your default browser (#1356).

### Removing the worktree

Closing a workspace whose worktree cmds created (×, its sidebar menu, ⇧⌘W) asks: **Close Workspace** keeps the
worktree, **Close and Remove Worktree** also removes it with `git worktree remove` (never `rm -rf`, never `--force`).
Removing is refused, and the workspace stays open, while the worktree has

- uncommitted changes (also staged ones) or untracked files,
- commits that are on no remote branch and not on its base (push them, or merge them into the base),
- or a `git worktree lock`.

Files git ignores (build output, `node_modules`, `.env` files listed in `.gitignore`) go with the folder; the branch
stays (delete it with `git branch -d` once merged). Worktrees created with `git worktree add` or another tool, and a
worktree another open workspace is in, are never offered. `cmds close [ws] --remove-worktree` does the same from a
script.

## Session restore

When cmds quits and starts again, it restores the workspaces, their split layout, tabs and titles, and per pane the
working directory, browser URL (with its device size and color scheme), previewed file, files pane folder (with its hidden-files and Follow Terminal
settings) or SSH host. Terminals start fresh shells in their directories
(screen contents and running programs are not restored); SSH panes wait for you to connect. Coding-agent sessions that
ran in a pane are offered for resuming: [ai-agents.md](ai-agents.md#resuming-sessions). To move workspaces to another
instance or Mac, use File › Export Workspaces… / Import Workspaces… ([ai-agents.md](ai-agents.md#moving-to-a-new-version)).

## Menu bar

While you work in other apps, the cmds icon in the menu bar shows at a glance what needs you, without text:

- **Orange badge** with a number: workspaces where an agent asks for a permission or an answer (Needs Input). What failed,
  finished or rang has its mark in the menu, without a number on the icon.
- **Blue badge** with a number, circled by an arc: workspaces whose state is Working (one that also has something
  you have not seen shows that instead, and is not counted). The arc
  turns while the menu is open and stands still while it is closed; the badge goes away when no workspace is shown as Working.
- **Red dot** on the icon: an account limit is at 95 % or more, or memory pressure is critical (the tooltip says
  which).
- Only the icon: no agent asks, and no workspace is shown as Working. Something may still have failed or finished: see the menu.

Its menu starts with ring charts: CPU and memory (coloured by memory pressure), then per agent the Claude Code /
Codex account limits (5-hour, 7-day, …) with the time to their reset (`in 2h10m`, or the day and time when it is more
than a day away) — blue, yellow from 80 %, red from 95 %. Below them it lists every workspace where an agent ran,
with a mark for its state (the marks of [Agent state](#agent-state), a turning arc while working) and, in small
type, the agent and what it is doing or asking — for those that need you, since when (`3 min ago`). Those that need
you come first; choosing one (or ⌘1…⌘9 while the menu is open) opens the reply panel on it (below); hold ⌥ to bring
cmds forward on it instead, at the pane that waits. **Menu Bar Settings…** at the bottom opens Settings.

The **reply panel** opens under the icon and lets you answer an agent without leaving the app you are in (cmds' window
stays where it is):

- At the top: the workspace, the agent's state and since when, and the pane your reply goes to (the pane that waits,
  else the agent's).
- The last lines of that pane's screen, in colour and updated live (read only; scroll up for the rest of the screen).
- When the agent shows a numbered choice — Claude Code's permission prompts and questions, Codex's approvals — its
  options as buttons; **1**–**9** pick one while the reply field is empty. cmds only shows options that sit at the
  bottom of the screen with the agent's cursor (`❯`, `›`) on one of them, so a numbered list in the agent's answer is
  not mistaken for a choice.
- A reply field: Return pastes the text into the pane and presses Return; with the field empty, Return just presses
  Return (the option the agent's cursor is on). The keys next to it send **esc**, **↑**, **↓**, **⏎** and **^C**.
- **Open in cmds** (⌘↩) brings cmds forward at that pane. ⌘↑ / ⌘↓ go to the previous / next workspace of the menu.
  Esc or a click outside closes the panel. If the pane or workspace closes meanwhile, the panel says so.

Settings › **Menu Bar** (also **Menu Bar Settings…** in the menu) lets you keep only what you want to see. **Show in
menu bar** turns the item off. For the icon: **Number of agents working** (the blue badge), **Red dot when a limit or
memory runs short**, **Animate while agents work** (the arc turns only while the menu is
open; with this off, or System Settings › Accessibility › Display › Reduce motion on, it stands still there too, and the
assistant's dot does not pulse; nothing moves while the displays sleep, the screen is locked, the screen saver runs or
another user is in front). For the menu: **CPU and memory**, **AI limits (Claude Code, Codex)**, **Context of each
agent (ctx)**, **Workspaces with agents**, **Reply from the menu bar** (off: choosing a workspace brings cmds forward on
it, as ⌥ does). All are on by default; the orange badge always shows. Isolated test instances (`CMDS_SUPPORT_DIR`) leave the
item off unless their own setting turns it on.

### Widget

The same at a glance on the desktop or in Notification Center: right-click the desktop › **Edit Widgets…** and add
**cmds** (small or medium).

- **Small**: the badges (orange needs you, blue working, red dot), the workspace that needs you (and since when, else
  the one working), and the most used account limit.
- **Medium**: up to four workspaces with their state mark and what the agent does or asks, and three rings (account
  limits first, then CPU and memory) with the time to their reset.

Clicking the widget, or a workspace in it, brings cmds forward on that workspace. The widget shows what cmds wrote last
(`~/Library/Application Support/cmds/widget.json`, refreshed within seconds of a change and at least every minute);
when that is older than five minutes it says "cmds isn't running". Isolated test instances (`CMDS_SUPPORT_DIR`) write
their own file and never change your widget.

## Memory and leftover processes

Several agents, dev servers and builds at once can run a 16 GB Mac short of memory. cmds shows where it goes:

- **`cmds stats`**: memory used / installed, swap used (swap in use means the Mac is short) and the memory pressure
  (normal, warning, critical), plus CPU and memory per workspace. The sidebar's memory meter turns yellow at warning
  and red at critical.
- **`cmds top`**: the heaviest processes started from cmds terminals — memory (physical footprint), CPU, pane,
  workspace, start time and command. `--workspace W` / `--pane P` narrow it down; the workspace's usage tooltip in the
  sidebar lists its three heaviest.
- **Leftover processes**: a dev server started with `&` or `nohup`, a test runner, a browser driver or a build daemon
  keeps running after you close its pane or workspace. cmds still knows it came from its terminal and marks it
  *leftover*: `cmds top --leftover` lists them, and the sidebar footer shows "N leftover processes · X GB"; click it for
  the list with a **Stop** button each (SIGTERM; **Force Stop** sends SIGKILL if one keeps running, a few seconds later).
  While the list is open its rows keep their places: a process that ended is marked **Ended**,
  and new ones are shown when you open it again. `cmds kill PID`
  (`--force` for SIGKILL) does the same from the command line. Both stop only processes cmds lists (checked by pid and
  start time in the app), never other processes, pid 1 or cmds itself. Processes left from before cmds started (after
  a crash, a quit or an update) count as leftovers too when macOS shows their environment (node, python and other
  programs you installed); Apple's own tools such as `sleep` or `make` are recognised only while cmds runs.
- **Warning**: when the memory pressure stays at warning or worse for a minute, cmds posts a notification with the
  swap in use and the heaviest process (at most every 30 minutes). Turn it off in Settings › General › Memory.

Agents can ask too: the `cmds mcp` tools `system_stats` (with advice `ok` or `wait` before a heavy job) and
`list_processes` ([ai-agents.md](ai-agents.md#memory-before-heavy-jobs)). Processes not started from cmds terminals
(other apps) are not listed; use Activity Monitor for those.

## Keeping the Mac awake

While cmds runs, the Mac does not go to sleep when idle (**cmds › Prevent Idle Sleep**, on by default, no password).
**cmds › Keep Display Awake** (off by default) keeps the screen on too. Both end when cmds quits. With Prevent Idle
Sleep off, the Mac is still kept from idle sleep around [scheduled runs](schedules.md#when-the-mac-sleeps-or-cmds-is-not-running)
(Settings › Agents › Keep the Mac awake for scheduled runs).

Closing the lid still sleeps the Mac. To keep agents running with the lid closed, choose **cmds › Keep Awake With Lid
Closed…**: after a warning, macOS asks for your administrator password and cmds runs `pmset -a disablesleep 1`; it
runs `pmset -a disablesleep 0` when you turn it off or quit cmds. While it is on, the sidebar footer shows
"Awake (lid closed OK)"; on battery, cmds offers to turn it off.

> [!WARNING]
> If cmds crashes, sleep stays disabled until cmds starts again (it offers to restore it) or you run
> `sudo pmset -a disablesleep 0`. Don't put a closed Mac that never sleeps in a bag: it can overheat and drain the
> battery.

`cmds stats` shows the state on its `awake` line. Details: [internals/architecture.md](../internals/architecture.md#keeping-the-mac-awake).

## Settings

**cmds › Settings…** (⌘,) has a tab per area — General, Browser, Sidebar, Agents, Menu Bar, Assistant (macOS 26 and later), Updates — and
applies every change at once to all open panes and remembers it. The window can be resized, also with zoom (#597):
until you do, each tab is as tall as its rows (up to 540 pt, less on a small screen); afterwards the size you gave it
is kept for every tab and the next time Settings opens, never narrower than the rows, at least 200 pt tall and at
most the screen, with the settings centred in a wider window. No full screen. A tab taller than the window scrolls:

- **Main window**: **System**, **Light** or **Dark** (the default). The sidebar, the panes' frames, files and chats follow it;
  a terminal's colors come from your Ghostty config, and web pages and other windows follow the system.
- **Terminal font and size**: a font family (installed monospaced fonts) and a custom size in points. Both are
  layered over your Ghostty config (`~/.config/ghostty/config`): left at **Ghostty Default** / unchecked, the config
  (or Ghostty's default) decides. Changing them also re-reads that config. Of `theme = light:NAME,dark:NAME` in it,
  terminals take the one for the main window's look.
- **Bigger / Smaller / Actual Size** (View menu, ⌘+ / ⌘− / ⌘0) change only the focused pane: a terminal's font size
  (Ghostty's own font-size keys), a browser or preview pane's page zoom; in a pane shown as a chat, the text size of
  all chats (kept across launches). A terminal zoomed this way keeps its size
  when you change the setting; ⌘0 returns it to the Settings size.
- **Sidebar text size**: Small, Medium (default) or Large. Rows, footer and the compact rail scale together.
- **Show in each workspace** (Sidebar): Git branch, directory, listening ports, the agent's model, context and cost,
  the latest notification — turn off what you don't need for shorter rows. The workspace name and the agent's state
  always show, its task too, except in [short rows](#workspaces-and-the-sidebar). **Footer**: AI limits (Claude Code, Codex), CPU and memory. All on by default.
- **Browser page zoom** (Browser) and **Preview zoom** (General): the starting zoom of browser panes and of
  rendered previews (Markdown, diffs, text).
- **Open new pages in tabs** (Browser): links that open a new window, `cmds browser open` and agents' pages become
  tabs of a browser pane instead of splits ([Tabs](#tabs)). On by default.
- **Show a bookmarks bar**, **Bookmarks from** and **Profile** (Browser): the bar of your browser's bookmarks in
  browser panes ([Chrome bookmarks](#chrome-bookmarks)). On by default when the bookmarks can be read.
- **Separate sign-ins per workspace** (Browser): each new workspace's own login profile
  ([Login profiles](#login-profiles)); **Suspend background tabs** and **Allow Safari's Web Inspector** are in the
  same tab.
- **Show subagents** (Agents): where Claude Code subagent cards appear — Off, In Tiled View Only (default),
  Everywhere ([Tiled view](#tiled-view)).
- **Menu Bar**: show the item, and what its icon and menu show ([Menu bar](#menu-bar)). All on by default.
- **Warn when memory is short** (General › Memory): a notification when the memory pressure stays at warning or worse
  for a minute ([Memory and leftover processes](#memory-and-leftover-processes)). On by default.

Isolated test instances (`CMDS_SUPPORT_DIR`) keep their own settings
([internals/testing.md](../internals/testing.md#isolated-instances)). The iPhone companion has its own text size
setting ([iphone.md](iphone.md#what-the-companion-shows)).

## Language

The app follows the system language (English or Japanese; System Settings › General › Language & Region also has
per-app languages). **cmds › Language** switches between System, 日本語 and English and offers to relaunch. The `cmds`
CLI, the socket API and logs always stay English. More: [internals/localization.md](../internals/localization.md).
