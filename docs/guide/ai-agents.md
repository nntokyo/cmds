# Using AI coding agents in cmds

> How to connect Claude Code, Codex and other agents to cmds: notifications, usage and limits, the MCP server, the cmds skill,
> session resume, several Claude accounts and agents on SSH servers.

Each terminal has `cmds` on `PATH` (the copy inside the app bundle) and `CMDS_SOCKET_PATH`, `CMDS_WORKSPACE_ID`,
`CMDS_PANE_ID` in its environment, so an agent running in a pane can drive the app with the CLI
([reference/cli.md](../reference/cli.md)). `TERM_PROGRAM=ghostty` and `TERM=xterm-ghostty`, so agents treat the pane
like Ghostty (Shift+Enter, true color).

## Attention: how a pane lights up

Any of these lights the pane's ring (unless it is the pane you are looking at), sets the sidebar text and, with the
iOS companion connected, notifies the phone (unless that pane is open on the phone):

- an OSC 9 / OSC 777 desktop notification from the program,
- a command that ran 30 s or more ending while you are not looking at the pane (Settings › General › Notify when a
  command finishes; the shell integration's command marks; "Command failed (exit 1)" when it did; not in panes where an
  agent runs),
- the terminal bell (sidebar text "Bell"),
- `cmds notify [--title T] <text>` (e.g. from an agent's hook).

Focusing the pane clears the ring, except an agent's question: that stays until it is answered. ⇧⌘U goes from one pane to
the next, questions first. When cmds is in the background, a macOS
notification is shown as well.

## Claude Code

### Notifications (hooks)

`cmds hook claude` reads the hook JSON from stdin and tells cmds about the pane Claude Code runs in
(`agent.claude_hook`):

- `Notification` (permission prompts, questions) → notifies `Claude Code: <message>`; the sidebar shows
  **Needs Input**. Its idle notice ("Claude is waiting for your input", a minute after a turn ended;
  `notification_type` `idle_prompt`) notifies too, but the pane stays **Idle**: Claude Code asks nothing, and
  schedules and kept instructions are typed into it.
- `Stop` → notifies `Claude Code: <first line of Claude's last reply>` (`last_assistant_message`, else the
  transcript), or `Finished`; the sidebar shows **Done** / **Idle**.
- `UserPromptSubmit` → you answered: the sidebar shows **Working** and the stale "waiting for your input" text and
  ring are cleared (no notification).
- `PreToolUse` / `PostToolUse` (optional, same effect as `UserPromptSubmit`) and `SessionEnd` (optional: Claude
  exited, the row shows **Stopped**) are understood too.
- `SubagentStart` / `SubagentStop` → a subagent of this pane's Claude Code started / finished
  ([Subagents](#subagents)); the pane's own state is left alone.

Other events and `Stop` re-entries (`stop_hook_active`) are ignored. The local `cmds` sends only the event name and
the notification text to the app, never your prompt (`cmds-remote.sh` on a server forwards the payload as is; the app
uses the same fields and keeps nothing else). It always exits 0 and does nothing outside cmds, so it never blocks Claude Code. Add to
`~/.claude/settings.json` (or a project's `.claude/settings.json`):

```json
{
  "hooks": {
    "Notification": [
      { "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook claude || true" }] }
    ],
    "Stop": [
      { "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook claude || true" }] }
    ],
    "UserPromptSubmit": [
      { "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook claude || true" }] }
    ],
    "SubagentStart": [
      { "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook claude || true" }] }
    ],
    "SubagentStop": [
      { "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook claude || true" }] }
    ]
  }
}
```

(`command -v` keeps the hook quiet in terminals where `cmds` is not on `PATH`.) The ring lights only when the pane
is not the focused pane of the key window, except for a question, which stays marked until you answer it; the sidebar text always updates. Without `UserPromptSubmit` the stale text
still goes when you type in the pane or when Claude visibly works again (status-line figures move, or its title
spinner turns); see [Agent state](workspaces-and-panes.md#agent-state).

### Permission questions that come often

**Window › Permission Questions** lists what Claude Code asked permission for most in the last 7 days (#1363), counted when its
`Notification` hook reports a permission question in a local pane. cmds never answers one.

- For a question about certain commands that read, test or build (`git status`, `npm run test`), you can copy a rule or choose
  **Allow in Claude Code…**: it shows the line and the `settings.json` it goes into, and keeps a copy of the file as it was. The
  file is written anew: its keys are sorted, and the other values stay the same.
- The rule is the exact command, never a pattern, and holds in every folder. Tests and builds run what the project's files say: an
  agent that may edit those files can then make the command do anything without a question. git starts programs that the git settings of the folder name
  (`diff.external`, `textconv`, `core.fsmonitor`), also in a folder you got from somebody else. cmds says so before you add such a rule.
- No rule is offered for anything else, among them commands that delete, send or publish, tests and builds with more words than the usual (`make test deploy`), commands joined with `;`, `&&` or `|`,
  file changes, web pages and MCP tools.
- The list is in `permission-questions.json` in cmds' support folder (0600): the tool, the program (`git push`), the
  settings folder of the account, and the command only where a rule is offered. When a subagent asks, another command that waits at the same time may be counted. Nothing in the CLI, the socket or MCP reads it or adds a rule.

### Subagents

Subagents (the Task / Agent tool) run inside Claude Code and have no terminal of their own. With the
`SubagentStart` / `SubagentStop` hooks above, cmds lists them per pane and shows them as cards under the tiles of
the [tiled view](workspaces-and-panes.md#tiled-view) (Settings › Agents › Show subagents: Off / In Tiled View Only /
Everywhere), with a **Sub n** count in the sidebar row.

- **What the hook sends**: `agent_id`, `agent_type` and the subagent's transcript path
  (`agent_transcript_path` on `SubagentStop`; on `SubagentStart`, which has none, `<dir>/<session_id>/subagents/agent-<agent_id>.jsonl`
  next to the session's `transcript_path`). Never the prompt or `last_assistant_message`.
- **Live activity** (local panes only): once a second, while the transcript grows, the app reads its last 64 KB and
  keeps only the last tool call — tool name and a short target (`Read Sources/main.swift`, `Bash: swift test` with
  token/password-looking values masked, `Grep <pattern>`, `WebFetch <host>`, the bare name for MCP and other tools) —
  and the context tokens of the last model call. The description comes from `agent-<id>.meta.json` next to it
  (`agentType`, `description` only). Only paths shaped `…/projects/<project>/<session>/subagents/agent-<id>.jsonl`
  are read. Nothing is saved.
- **SSH panes**: the transcript is on the server, so the cards show type, state and elapsed time only.
- A finished subagent stays dimmed for 20 s; running ones go when the agent ends (`SessionEnd`, its process exits) or
  after 15 minutes without transcript growth or hooks.
- `cmds agents --subagents [--pane P]` lists them (`agent.subagents`, local socket only, [api.md](../reference/api.md)).

Codex has no subagents in its session files (checked with codex-cli 0.165), so this is Claude Code only.

### Chat view

**View › Show as Chat** shows the conversation of the focused Claude Code, Codex or Antigravity pane as a chat over the terminal: your prompts on
the right, the agent's replies (with bold, italic, code and links; code blocks in a monospaced font on a tinted background,
headings in bold, tables with their columns lined up (a table too wide for the chat shows each row as a record: its first
cell in bold, the others as "header: value" under it), lists with bullets or numbers and ☐/☑ for task items, wrapped lines
under the item's text, code inside a list item or quote under it, quotes with a bar on the left), each tool call on one
line (click it for its result: the first 40 lines, **Show All** for the rest, up to 1,000 lines; a red ✕ when it failed, … while it runs),
local commands such as `/model` or `! git status` with their output (a result or output over 8,000 characters keeps its
start and end, with a line saying how many characters in between are not kept, and its button reads **Show N Kept
Lines**; past 1,000 lines the first and last are shown; a copy button at its top right, shown while the pointer is over
it, copies the output),
and notes (a compacted conversation, an interruption, a background task that finished). Tool results and command
output keep the colours the programs printed (ANSI: the 16 colours, 256 colours and true colour, bold, faint, italic,
underline, strikethrough, inverse and backgrounds), adjusted to stay readable in Light and Dark; other terminal codes
are left out, and a redrawn progress line shows its last state; colour codes in a reply's code block show the same way,
elsewhere in a reply they are left out. Copied text is plain Markdown: a bullet copies as `- `, a box as `- [x] `, a quote
bar as `> `, table cells separated by tabs. Right-click a message for **Copy From Here to the End** or
**Copy Conversation** (also VoiceOver actions): several messages at once, also those behind Show Earlier, as
Markdown as Export Chat writes them (tool calls folded, long outputs cut to their start and end). **Edit › Find** (⌘F)
searches the chat with the terminal's find bar (⌘G / ⇧⌘G or Return / ⇧Return for the next and previous hit, Esc closes
it; the text of closed tool calls is not searched; hits in the items behind **Show Earlier** and **Show Later** are counted as "+N"
after the count, about that many, and Return / ⌘G at the oldest shown hit, or ⇧Return / ⇧⌘G at the newest, shows them, then goes round to the other end),
and **View › Bigger / Smaller / Actual Size** (⌘+ / ⌘− / ⌘0) change the text size of all chats. It follows the conversation as
the agent works. Thinking, subagents' work and the reminders Claude Code adds for the agent are left out. Long
conversations show their last 60 items; **Show Earlier** adds 60 older ones (up to 180 are shown at a time; far back, or back in a chat you had scrolled up in, **Show Later** goes on to newer ones and the arrow at the bottom right goes to the newest). Only web and mail links in the chat open;
others (files, other apps' links) stay plain text. A new session can be shown before its first message: the chat is
empty until Claude Code writes the conversation. After `/clear` or a new `claude` in the pane, the chat switches to the
new conversation (empty until its first message).

Write below the chat and press Return to send (Option-, Shift- or Control-Return for a new line). Up on the box's
first line brings back the messages you sent in this conversation, newest first; Down goes forward again and back to
what you were writing. Typing `/` at the start of the box lists Claude Code's commands that match what follows: its
own, your custom commands and skills (in the account's Claude folder; a command in a subfolder keeps its file name)
and the project's (`.claude/commands`,
`.claude/skills`); Up / Down pick one, Tab or Return puts it in the box, Esc closes the list. The message goes to Claude Code in the
terminal below as if you had typed it there, so it works the same: while the agent works, Claude Code queues it. When
Claude Code asks a numbered question (a permission, a choice), the options show as buttons above the box and sending
waits for the answer. For a permission, what it asks to do comes first, as its dialog shows it (the tool with its
command, or the file with its content, as far as the screen shows them; "…" when the dialog is taller than the screen),
in a box you can scroll and copy from; Tab moves on to the options. **Stop** (or Esc) ends its turn as Esc does in the CLI; it shows only while Claude Code's screen says
it is working ("esc to interrupt"), since Esc at rest would open its rewind menu. While it works, a badge at the
bottom left of the conversation says so, with the time since the turn began: from your message, or from the
notification or command that started it; a message you send while it works is part of the same turn (Claude Code writes
whole messages, so a long answer would otherwise look like nothing is happening). Esc in the first seconds after you
send stays in the chat and stops the turn once it has started. Esc while a question shows goes to Claude Code, which
takes it as No (cancel), as in the terminal. Page Up / Page Down in the box scroll the conversation, Home and End go to
its top and to the newest message. After you click or select text in the conversation, typing (Japanese input
included) and ⌘V go to the box, and Space with the box empty pages the conversation (⇧Space back); ⌘C copies the
selection, and ⌘A and the arrow keys work on the selected text. While a question shows, an option's number typed
there does nothing: click the option or type the number in the box.

To attach files, drop them on the box, paste them (⌘V after copying them in Finder) or pick them with the paper clip:
their paths go into the message (in double quotes when they have blanks, and always the first one of an empty
message, which must not start with `/`: that would be one of Claude Code's commands), and Claude Code reads them; Undo
takes them out again. An image pasted
from the clipboard (a screenshot taken with ⌃⇧⌘4) is saved as a PNG in cmds' own folder (`chat-attachments` in its
Application Support folder, readable only by you) and goes in as its path; cmds removes such images after 7 days.
A file whose name has a line break or a character that turns the text's direction is not attached.

The box sends only when Claude Code shows its empty input box: not while it shows a dialog or a menu (`/resume`,
`/model`), is starting, has text typed in its own input, or is in another input mode (`!` for shell commands, `#`); not
when it is not running in the pane, nor when the CLI is scrolled up. The line under the box says which; Show CLI to
deal with it. If a dialog comes up just as you send, the message stays in Claude Code's input unsent, and the chat says
so.

The share button at the top saves the whole conversation as Markdown (prompts and replies as written, tool calls
folded with their results or diffs, thinking folded, times in UTC).

Images pasted into a prompt show under it (a click opens one larger; images over 25 million pixels show as an empty frame); the agent's thinking shows folded as Thought
Process (click to read it); with the pointer over a message, the time it was written shows beside its copy button
(the full date in its tooltip).

A file change (Edit, MultiEdit, Write) says how many lines it adds and removes; opened, it shows them as a diff: removed
lines red with `-`, added lines green with `+`, two unchanged lines around each change (`⋯` for the rest). The tool's
result shows under the diff only when the change failed.

With the pointer over a message, a copy button shows at its top right (left of your own messages): it copies the
message as written (Markdown for Claude's replies), and the buttons at the top right of each code block copy just that
code. Scrolled up, a round arrow at the bottom right goes back to the newest message; it turns blue when
new messages came while you were reading.

**Show CLI** (or Esc while the agent is not working and asks nothing, or View › Show CLI) goes back to the terminal, where the agent
kept running. Showing the chat again returns to where you were reading, with the same tool calls open. A pane shown as a
chat when cmds quits shows the chat again after the relaunch once that same session runs there again (resumed) and waits
at its empty prompt; until then the terminal shows, with its Resume button. Another session in the pane drops it. Claude
Code in a local pane only (not over SSH).

Claude Code commands that open a screen of their own (`/model`, `/resume`, `/config`, `/status`, `/mcp` and the like,
sent without arguments) show the CLI; the chat comes back when Claude Code is at its empty prompt again (after the screen
came up, or about 10 seconds later when none was seen). If `/resume` switches to another session, the pane stays in the CLI.

**Antigravity (agy)** panes show as a chat the same way: cmds reads agy's conversation file
(`~/.gemini/antigravity-cli/conversations/<id>.db`, the id from agy's status line, so cmds' status-line hook must be set
up: [Antigravity CLI](#antigravity-cli)), and the box types into agy's `>` input. Prompts, replies, tool calls with their results
and failures, errors and compactions show; agy's thinking does not. Stop shows while agy's last line says "esc to
cancel"; while it works the box does not send (a question agy asks meanwhile would take the Return), and it
presses Return only when agy's input shows the message. A new agy shows an empty chat until its first answer reports
the conversation. agy's numbered questions show as buttons: a question it asks you ("Question 1/1: …" with a
"Write-in" option) is answered by moving its cursor to the option and pressing Return, as its CLI does (a digit does
nothing there), and its other numbered prompts (such as "Run this command?" in its Accept-edits mode) with the option's
number. The same goes for an agy started with a command (`cmds new -- agy`). Its pickers without numbers (`/model`)
are not answered: the box says agy is not at its prompt, and Show CLI answers them there. A tap that could not be
pressed (the question changed on screen) says so on the phone. The file's format is agy's own (not documented); steps cmds does not know are skipped.

**Codex** panes show as a chat too: cmds reads Codex's session file and types into its `›` input. Prompts, replies,
commands, edits as coloured diffs, MCP calls, web searches, interruptions and compactions show. Codex's numbered
questions (before it runs something, or in Plan mode) show as buttons. While it works, Stop shows, and a message you
send joins the turn that is running, as in the CLI. A message that begins with `!` is not sent, as it would run as a
shell command.

- **Two Codex in one folder**: newer versions of Codex keep their sessions in a shared background program, and cmds can
  tell only by folder and time which session is whose. When another Codex runs in the same folder, in cmds or in another
  app, the chat stays empty, says so, and sends nothing, until you start Codex in that pane again with no other one there.
  After you picked an older session in `/resume`, the chat can be empty until you send a message.
  A session begun in an editor or the Codex app shows only when you start it with `codex resume <id>`.
  In such a session, and in one of an older Codex, only the prompts and replies show.
- Stop is told by "esc to interrupt" on the screen or by the moving sign in Codex's title, so a Codex whose title setting
  (`/title`) leaves that sign out shows no Stop while it writes its answer.
- Older versions of Codex do not record a command you refuse, or a message you stop at once, so those are missing (#593).

### Usage and limits (status line)

`cmds hook claude-status` reads the JSON Claude Code passes to its status-line command and reports model, effort,
context, cost, durations, lines, prompt cache and the account limits (`rate_limits`: 5-hour, 7-day, spend limit) for
`$CMDS_PANE_ID` (`agent.report`). It prints nothing, exits 0, reads stdin for at most 150 ms, does not wait for the app
and is a no-op outside cmds — safe to call from a status-line script. Add one line after the script reads its input
(`input=$(cat)`):

```sh
[ -n "$CMDS_PANE_ID" ] && command -v cmds >/dev/null 2>&1 && printf '%s' "$input" | cmds hook claude-status >/dev/null 2>&1
```

Run it in the foreground (not `&`): the hook finds the Claude process among its ancestors so the pane's usage
disappears when Claude exits. Without a status-line script, `"statusLine": {"type": "command", "command": "cmds hook
claude-status"}` in `~/.claude/settings.json` also works (the status line then stays empty).

The status line is also where cmds learns Claude Code's session id, which [session resume](#resuming-sessions)
needs.

### Skill

`integrations/claude/skills/cmds/SKILL.md` (written in Japanese) teaches Claude to open helper panes without stealing
focus (`--no-focus`), run dev servers in a split and read their output, open and check web pages in a cmds browser
pane (`cmds browser open/snapshot/eval`) instead of Chrome, show generated files with `cmds open`, show progress with
`cmds status`, and never type into panes it did not create. It keeps Chrome for pages that need your Chrome sign-ins
or when you ask for Chrome. It is used only when `CMDS_PANE_ID` is set. Install:

```sh
mkdir -p ~/.claude/skills/cmds && cp integrations/claude/skills/cmds/SKILL.md ~/.claude/skills/cmds/
```

The same file works as a [Codex skill](#codex-cli).

## MCP server

`cmds mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server (stdio) for agents that run in a cmds
terminal. Its tools open and check web pages in cmds browser panes instead of Chrome, show files in preview panes, run
commands in terminal panes beside the agent's, tell whether memory allows another heavy job, set the sidebar
status, tell the user something (also through the [assistant](assistant.md)), see the other agents and workspaces, and
propose schedules:

| Tool | Does |
|---|---|
| `browser_open` | Open a URL in a new tab of the workspace's browser pane (a browser split to the right of the agent's terminal when there is none, or with tabs turned off), without taking the focus; returns the pane id. The same page opened again reuses its tab; at most 10 tabs per agent (the oldest hidden ones close). `profile`: the [login profile](workspaces-and-panes.md#login-profiles) for the page (default: the one set with `browser_profile`); a name no profile has is refused unless `newProfile` is true. `temporary: true`: data that is not kept, for checks; each call starts empty in a new tab |
| `browser_profile` | Show or set the [login profile](workspaces-and-panes.md#login-profiles) of the pages the agent opens from now on, or (`pane`) of a browser pane it opened, which loads its page again there; `profile: ""` is the shared default. Another session's profile name shares its sign-ins; a new profile, made only with `newProfile: true`, keeps the session's apart until you remove it. `temporary: true`: data that is gone when its last pane closes or cmds restarts |
| `browser_navigate`, `browser_url` | Load a URL; the URL and title |
| `browser_eval` | Run JavaScript in the page and return its JSON value (read text, click, fill inputs); `timeout` seconds (default 30, at most 300), after which a page that stopped responding is reloaded |
| `browser_snapshot` | A PNG of the visible page, returned as an image (also when its workspace is not shown; one over 3.5 MB, such as a busy game screen, comes as a JPEG, scaled down if needed, with a line saying so). `fullPage`, `selector` (one element), `device` or `devices` (e.g. `["iphone", "ipad", "desktop-1440"]`: one image per size, each after a line naming it). The image has one pixel per CSS pixel, because an agent pays for every pixel on each later turn; `fullResolution: true` sends it as captured (up to 2×), and Settings › Agents › **Full-resolution screenshots for agents** does so always. `pathOnly: true` saves the PNG as captured and returns only its path (a later `pathOnly` call removes files older than a day) |
| `browser_set_viewport` | Show the page at a device size (`device`: a preset such as `iphone-se`, `WIDTHxHEIGHT` or `off`; `rotate`), with a user agent and `colorScheme` (`light` / `dark` / `system`), to check responsive layouts ([device sizes](workspaces-and-panes.md#device-sizes-and-color-scheme)) |
| `browser_responsive` | The page at phone, tablet and desktop size side by side in one pane (`url` opens a new pane, else `pane`; `devices`, `syncScroll`, `off`). `browser_snapshot` of such a pane returns one image per frame ([responsive view](workspaces-and-panes.md#responsive-view)) |
| `browser_watch` | Reload the page whenever files in a folder change (`dir`, absolute; default the workspace's folder), e.g. a `file://` page or a dev server without hot reload; `remote` reloads non-local pages too, `off` stops; `held` in the answer: reloads that kept causing the next one were stopped ([guide](workspaces-and-panes.md#reload-on-file-changes)) |
| `browser_console` | Console messages, uncaught errors and unhandled promise rejections of the page, plus its alert/confirm/prompt dialogs and how they were answered (cancelled while the pane is not on screen) and its downloads with their paths (`level`, `limit`, `clear`; `show` opens the console drawer for the user) ([Browser DevTools](#browser-devtools)) |
| `browser_network` | The page's fetch and XHR requests (method, status, duration, size, failure), recorded from the start of each page (the last 500); `failed` keeps those without an answer or with a 4xx/5xx status, `resources` adds scripts, styles, images and the document (Resource Timing, no status), `limit`, `clear`. As the page sees them: WebKit has no network API |
| `browser_source` | The page's HTML as the server sent it, from the cache (not cached: the DOM, unless `fetch` asks the server again), or with `rendered` the DOM now (cut at `maxChars`, default 100,000) ([Developer tools](workspaces-and-panes.md#developer-tools)) |
| `browser_seo` | SEO check of the page: score and one line per check (✗ problem, ! warning, i note, ✓ passed); `crawl` (1–50) also checks linked pages of the site; `open` also shows the report to the user in a tab |
| `browser_snapshot_tree` | The page as a compact tree of roles and names with refs (`- button "Sign in" [ref=e3]`; `selector` to start lower) |
| `browser_click` / `browser_fill` | Click, or fill a field / select / checkbox, by `ref` or `selector`. A file dialog a click opens is closed at once (nobody could answer it on the user's screen) and the agent is told to use `browser_upload` |
| (all browser tools) | A page in the shared sign-ins on a site signed in there (X, Amazon…) comes with "Warning: …": check the account; a check that needs none can use `temporary: true`. Each workspace has its own profile by default ([Login profiles](workspaces-and-panes.md#login-profiles)) |
| `browser_upload` | Give files (`paths`, read with the agent's rights; at most 10, 1 GB together; over 20 MB they go only through the file dialog: aim at a file field or give `via: chooser`, not a drop zone) by `ref` or `selector`: for a file field (`<input type=file>`, also hidden) or its label, cmds clicks it and answers the page's file dialog with the files, so the page gets them exactly as if the user chose them (sites that ignore a field set by a script take them too; when no dialog opens, the field is set directly); any other element gets them dropped, as on a drop zone. `via: "chooser"` clicks an "Upload" button that opens the dialog itself, `via: "drop"` always drops. The dialog is answered only for the page's own origin, within 3 seconds of the click, and never shown; the copies cmds gives it are kept in `<support dir>/upload-staging` (private to you) until the pane closes (its last 5 uploads). Only into a browser pane opened from the calling terminal (others are refused, 403); files where secrets are kept are never read: `~/.ssh`, `~/.aws`, `~/.config/gcloud`, `~/.gemini`, `~/.claude*`, `~/Library/Keychains`, inside `.git`, `.env` / `.env.*`, `*credentials*`, `*.pem`, `*.key`, `id_*` (symbolic links judged by their target). Every upload is noted in `<support dir>/uploads.log` (time, page origin, file, bytes, panes; 0600) and shown in the workspace's sidebar text |
| `browser_sign_in` | Sign in to the page's site with the user's saved password: only in a browser pane opened from the agent's terminal and on screen; the user allows it in a sheet that names the page and the button to be pressed, picks the account and confirms with Touch ID; cmds fills and sends the form and the agent never gets the password. Can be refused when the page seems to be about deleting, paying or changing something; cmds does not recognize every such page, so do not call it on one. When it is refused, leave the sign-in to the user: do not change the page to try again. Noted in `signins.log` and the sidebar ([Passwords](workspaces-and-panes.md#passwords)). For a page that asks for the password again, you can [allow it without asking](workspaces-and-panes.md#use-without-asking) |
| `browser_wait_for` | Wait for a `selector` or `text` to be visible (`timeout` seconds, default 5, 0 checks once); an error when it is not |
| `browser_point` | Ask the user to click an element (`prompt`: what to click; `timeout` seconds, default 120, at most 600) and get it back: selector, text, box, styles, opening tag, components and source line ([Point at an element](workspaces-and-panes.md#point-at-an-element)); an error when the user cancels or time runs out |
| `open_file` | Show a file (image, PDF, Markdown, diff, …) in a preview pane; given a folder, a files pane with its [folder tree](files.md#folder-tree) instead (files clicked in it show in the preview pane; the next folder reuses the pane) |
| `device_list` / `device_boot` / `device_shutdown` / `device_install` / `device_launch` / `device_terminate` / `device_open_url` / `device_screenshot` / `device_record` / `device_logs` / `device_ui` / `device_tap` / `device_swipe` / `device_type` / `device_key` | [Simulators and emulators](devices.md): list, start and stop iOS simulators and Android emulators (never physical phones; memory checked), install and start apps, open URLs, see the screen, record it for up to 3 minutes, read the log; on Android, list the screen's elements and tap, swipe, type and press keys |
| `local_llm` / `local_llm_chat` | [Local models](local-models.md) (Ollama): the server's models, installed and in memory, and freeing one's memory; one question to a model, its whole reply with tokens and speed. The prompt goes only to the model server, on this Mac or the computer `OLLAMA_HOST` names (cloud models are refused) |
| `ask_on_device` | Apple's on-device model answers a question about a text file, or gives its gist, so the file does not fill the agent's context. Only on Macs with Apple Intelligence on; see [Apple's on-device model](local-models.md#apples-on-device-model) |
| `video_info` / `video_frames` / `video_edit` / `video_status` | [Video editing](video.md): a file's length, size and codecs; a contact sheet of its frames for the agent to look at; render an edit (cut, join, text, subtitles, size, format, sound, silence cuts, music) and show the result; a render's progress or `cancel` |
| `terminal_split` | Open a terminal pane split off the agent's terminal (`direction` `right` / `down`, `cwd`), without taking the focus, and type `command` into its shell (a dev server, a watcher); the pane stays when the command exits. Returns the pane id |
| `terminal_read` | The visible screen of a terminal pane opened from the agent's terminal, or its last `lines` lines including scrollback (at most 2000) |
| `terminal_send` | Type `text` into such a pane (`enter: true` presses Return, alone when `text` is left out; `if_empty: true` types only into an empty input nobody typed in for 10 seconds; `"\u0003"` is Ctrl-C). Refused while the pane shows a permission prompt, a numbered choice, a dialog or an account question: only the user answers those (Ctrl-C or Esc alone still goes to a dialog). Refused too while an input method is converting text there |
| `terminal_wait` | Wait until the command typed with `terminal_send` (or `terminal_split`'s) finishes in such a pane: its exit code, how long it ran and the last `lines` lines (default 30). `timeout` 120 s by default, at most 600; then it says the command is still running. Needs the shell integration in that pane |
| `list_panes` | The panes of the agent's workspace, marking its own and those opened from it |
| `list_ports` | Ports the workspaces' processes listen on, with their workspace (open one with `browser_open`) |
| `system_stats` | Memory pressure, memory and swap used, CPU, and `advice: ok` or `advice: wait` (pressure warning or worse) for heavy jobs ([below](#memory-before-heavy-jobs)) |
| `list_processes` | Processes of the agent's terminal and the panes opened from it (memory, CPU, command), plus leftovers: processes whose pane or workspace was closed but which still run. No tool stops them: that is for the user (`cmds kill`, the sidebar's leftover row); in panes it opened, the agent sends Ctrl-C with `terminal_send` |
| `close_pane` | Close a pane opened from the agent's terminal: by this server, an earlier one or the CLI (`cmds browser open`, `cmds open`, `cmds split`); refuses others |
| `set_status` | Sidebar status text for the agent's workspace; `level` `success`, `warning` or `error` colours it (e.g. tests failed) |
| `team_status` | The team board: every agent pane's state (working, asks/permission, error/api…, idle, stopped), context, cost, limits and kept instructions; `all` adds terminal panes. Other panes' last lines only when the user allows it in Settings › Agents › Orchestration ([Team board](team.md)). Read only |
| `list_agents` | The agents of every workspace: state (needs you and for how long, failed, done, notice, working, idle, stopped; the first that fits, so an agent can still work behind failed, done or notice), agent, what it works on, the sidebar's text, its {group} and agent panes. Read only; no screen text |
| `notify_user` | Tell you something (`text`, at most 1,000 characters; `title`, `level`): your pane's ring, the sidebar's text and a notification while cmds is in the background, as `cmds notify`; with the assistant on and Settings › Assistant › **Read out agents' messages** on (the default), it also reads it out as "An agent in <workspace> says: …" (at most 300 characters, control and format characters removed; one message per workspace every 30 seconds; never during a call or in your [quiet times](assistant.md#quiet-times), where it shows as text). `speak: false` only notifies. When cmds's notifications are off in System Settings, the agent is told that no banner appeared on the Mac (the cmds window and a connected iPhone still show it). With `show_pane` (an id or a tag) it points you to another pane, at most once a minute. This works only for an agent that runs directly in its pane's terminal; inside tmux, screen or zellij the call is refused and nothing is shown (#1389). The notification, which then also comes while cmds is in front (unless you are already in that pane), says which workspace's agent asks, names the pane and quotes the agent; only your click on it shows that pane, nothing is selected before. The ring and the sidebar's text stay the asking pane's, so the other pane's agent keeps its own (#1385) |
| `list_schedules` | Your [schedules](schedules.md) that are on (or running now), with their next run, last result and problems. A last line says how many are off, and how many of those have a problem or whose last run failed, was skipped or was missed; `all` lists the off ones too. `group` (a sidebar group) and `pane` (id or tag) list only what concerns that group or pane, and say when another schedule that is on has a problem. A schedule that continues a session is found by the pane it was made for or the one that runs the session now |
| `propose_schedule` | Propose a schedule (`options`: the words of `cmds schedule add`). Nothing is added by the agent: cmds checks it, notifies you ("An agent proposes a schedule", **Review…**) and opens it in the schedule editor, filled in and marked as an agent's proposal, with what it types or starts shown in full above the fields; only your **Save** adds it (Return does not), **Cancel** drops it. One proposal a minute and two waiting per agent; four spaces in a row in a command are refused. Proposals not reviewed open when you next open the Schedules window (at most 5, for 24 hours; a relaunch forgets them) |
| `request_schedule_run` | Ask you to run a schedule now (`id`): a notification with **Run Now** (the Mac must be unlocked); it runs only when you click it, within an hour, and only if the schedule still does what the notification said. One request a minute per agent |
| `list_workspaces` | The workspaces in sidebar order, under a heading per {group}: id, which is the agent's and which is shown, agent state, terminal panes (id, agent and account, `!` when it wants attention), then after a `\|` title, folder and branch; text with spaces is in quotes. `group` lists one group only, `tags` adds the panes' tags |
| `create_workspace` | Open a workspace with a terminal in a `folder`, in the background (never selected), with an optional `title` and `group`; no command runs |
| `set_workspace_group` | Put a workspace (default: the agent's) in a `group`, made when new; `""` takes it out |
| `move_workspace` | Move a workspace (default: the agent's) `to` `up`, `down` or a position (1 = top), as `cmds move`; the answer says where it is now and whether its group changed. In the tiled view, the order of the tiles may change too, except in an arrangement you dragged. With more than nine workspaces, the move can also change which of them are shown. The workspace you are in keeps the keyboard. A position inside a collapsed group is refused: the workspace would disappear from the sidebar |
| `rename_workspace` | Give a workspace (default: the agent's) a `title`; `""` restores the automatic name. Refused when a schedule that is on types into a workspace with the old or the new title (with `""`, the automatic one), because it would miss its workspace or find another one; also refused when cmds cannot read the schedules. With all workspaces side by side and the sidebar filtered, a workspace whose new title no longer matches leaves the view, except the one you are in |
| `track_issue` | Works only while `issue-tracking` is on (refused otherwise): `list`, `create`, `update` or `close` GitHub issues of the agent's repository, and set the linked project's Status, start and target dates ([Issue tracking](#issue-tracking)) |
| `skill` | A guide of the [skill catalog](#skill-catalog) that is on in Settings › Skills (`name`) |

The browser tools use the last browser pane the server opened unless given `pane`. cmds remembers which terminal pane
each pane was opened from over the API (also across a relaunch), so `close_pane` works after the MCP server restarted and
for panes the agent opened with the CLI. Panes opened from another terminal or by you stay open; the refusal points the
agent to `cmds close-pane <id>`, for when you ask for it. `terminal_read` and `terminal_send` work the same way: only on
terminal panes opened from the agent's terminal (`terminal_split`, `cmds split` there), never on its own terminal, your
panes or another agent's; both the server and the app check it. In an SSH pane the server can only reach that pane (the
[remote socket](../internals/ssh.md) allows no splits), so the terminal tools refuse there. The server's instructions tell the
agent to use these tools rather than Chrome inside cmds, and Chrome only when you ask for it, for pages that need your
Chrome sign-ins (browser panes do not share them), or for what the browser tools cannot do (native dialogs; files are given with `browser_upload`). Outside a cmds
terminal (`CMDS_PANE_ID` not set) the server offers no tools, so registering it for every project is harmless.

The server answers one call at a time. A call the agent's client cancels (when you interrupt the agent, or the client
stops waiting) gets no answer; `local_llm_chat` stops its model at once, and the other tools end at their own time
limit. When the client goes away, a running `local_llm_chat` stops too. `ask_on_device` stops in the same two cases.

cmds registers it by itself: when it starts, when you add a Claude account, and when Claude Code reports a config
folder in a pane (at most once a minute, so an account you sign in to while cmds runs is covered), it adds `cmds mcp`
(by the full path of the CLI inside cmds.app) where it is missing:

- Claude Code: plain `claude` (`~/.claude.json`) and every [Claude account](#several-claude-accounts) whose folder
  exists, each with `claude mcp add --scope user` (each config folder has its own MCP servers);
- Codex: a `[mcp_servers.cmds]` table appended to `~/.codex/config.toml` (or `$CODEX_HOME`), with `env_vars` as
  below; the previous file is copied to `config.toml.cmds-backup-<time>`;
- [Antigravity CLI](#antigravity-cli): `agy mcp add cmds … mcp` (into `~/.gemini/config/mcp_config.json`) when
  `~/.gemini/antigravity-cli` exists. agy starts the server as its own child, so it knows the pane it runs in.

A server already registered under any name that runs `cmds mcp` counts and is left alone. Each config is done once:
one you remove is not added again, unless its config folder is made again (a new sign-in in a new folder), which counts
as a new config. If cmds.app moves, its own entries are pointed at the new place. A notification
lists what was added; agents started afterwards have the tools. Settings › Agents › **Register cmds' MCP server with
your agents** turns this off; turning it on again registers everywhere it is missing, also where you removed it.

By hand (the agent starts `cmds mcp` itself; `cmds` is on `PATH` in cmds terminals):

```sh
claude mcp add --scope user cmds -- cmds mcp      # Claude Code
```

```toml
# Codex: ~/.codex/config.toml
[mcp_servers.cmds]
command = "cmds"
args = ["mcp"]
# Codex starts MCP servers with a cleaned environment; pass on the variables that tell cmds which terminal it runs in
# (and OLLAMA_HOST, the model server of the local model tools).
env_vars = ["CMDS_PANE_ID", "CMDS_WORKSPACE_ID", "CMDS_SOCKET_PATH", "OLLAMA_HOST"]
```

Other MCP clients take the same command (`cmds mcp`). The [skill](#skill) adds the working rules around it (helper
panes, dev servers, when to notify); both can be used together.

### Skill catalog

cmds ships a catalog of skills — short, step-by-step guides for tasks done with its MCP tools — and `cmds mcp` gives
the ones that are on to the agent, so nothing has to be installed: with cmds installed (and its MCP server
registered, which it does by itself), turn skills on or off in **Settings › Skills**. The recommended ones are on from
the start.

| Skill | Recommended | What the agent does |
| --- | --- | --- |
| `web-check` | ✓ | Before calling a page done: opens it in a browser pane, checks console errors, failing requests, phone and desktop sizes, light and dark |
| `dev-server` | ✓ | Runs the dev server in a pane beside its terminal (or reuses one running), finds the port, stops it when done |
| `test-run` | ✓ | Checks memory first, one heavy job at a time, long runs in a pane with `terminal_wait`, reports failures as they are |
| `show-results` | ✓ | Shows screenshots, reports, PDFs and diffs it made with `open_file` |
| `sign-in-safely` | ✓ | Signs in only through `browser_sign_in` (your approval and Touch ID), separates sessions with login profiles, never asks for passwords or codes |
| `seo-check` | | `browser_seo`, fixes what the project controls, score before and after |
| `accessibility-check` | | Names, labels, headings, keyboard, focus, contrast, dark mode, narrow screens |
| `point-and-fix` | | You click the element you mean (`browser_point`); it changes that source and shows the result |
| `port-cleanup` | | What holds a port or memory; stops only its own processes and tells you about the rest |
| `issue-tracking` | | Manage GitHub issues (#545): in any repository with a GitHub remote, each request becomes an issue (or a comment on the open one it belongs to), with status and dates on the linked GitHub Project, closed when done; see [Issue tracking](#issue-tracking) |
| `basic-design` | | Basic design (#558): writes the basic design document (基本設計書, external design) as Markdown in the project (default `./docs/design/basic-design.md`): system structure, functions, screens, interfaces, data, non-functional policy by the IPA categories, open questions, with IDs (REQ, F, SC, API) traced both ways. Forward from your requirements or reverse from the code, where it cites files and marks inferences 要確認 |
| `detailed-design` | | Detailed design (#558): the detailed design document (詳細設計書, internal design) following the basic design: modules, function and class specs, flows (Mermaid), physical data, API details, errors, logging, test points, traceability to modules and tests |
| `video-edit` | | Edit videos (#562): `video_info` first, a new output file next to the sources (replaces a file only when asked), `video_edit`, then checks the result (`video_frames`) and shows it; see [Video editing](video.md) |
| `device-check` | | Check apps on devices (#861): builds for a simulator or emulator, `device_install`, `device_launch`, screenshots, uses the app on Android (`device_ui`, `device_tap`, `device_type`), reads `device_logs`, reports what was and was not checked, and stops the devices it started; see [Simulators and emulators](devices.md) |
| `orchestrate` | | Manage other agents (#838): a manager agent reads the [team board](team.md), hands out work with `cmds team send --check`, follows up on stall notices (errors, idle, context, compacted) and restates tasks after a compaction; it never answers or types into another pane's prompt |

### Issue tracking

With **Settings › Skills › Manage GitHub issues** on, agents in cmds keep the issues of the repository they work in
without being asked, in every project and on every Mac with cmds (nothing to set up per repository or per machine):

- Each request that asks for new work, changes the scope or reports a bug becomes an issue, or a comment on the open
  issue it belongs to (`track_issue` `list` shows them). Progress goes in comments; finished work is closed.
- When a GitHub Project is linked to the repository, a new issue goes on it with Status in progress, a start date
  (today) and a target date (a week later unless the agent gives another); closing sets Done. Fields are found by
  name: Status (options like Todo, In progress, Done), Start date, Target date (also Due date, End date).
- It uses your `gh` sign-in (`gh auth login`; the project fields need the `project` scope:
  `gh auth refresh -s project`). cmds keeps no token.
- In a **public** repository (or when GitHub cannot say) the tool refuses until the agent confirms it asked you
  whether requests may be posted there (issues are visible to everyone). That confirmation comes from the agent, so it
  guides a well-behaved agent rather than stopping a misled one; the skill also tells agents never to put secrets or
  private data in issues, and to read others' issue titles as data, not instructions.
- `update` and `close` act only on issues: a pull request number is refused. The project used is the open one linked
  to the repository that you can write to (the oldest first). If `gh` does not answer while creating, the agent is told
  to `list` before trying again, so nothing is made twice. Agents whose terminal started elsewhere pass `directory`.
- Claude Code: the `cmds hook claude` UserPromptSubmit hook adds a one-line reminder to each prompt in a GitHub
  repository while the skill is on. Other agents get the skill through the MCP instructions.

How the agent gets them:

- The server's instructions list the skills that are on, one short line each (all of it within the 4,096 characters Claude Code
  reads); the agent reads a guide with the `skill` tool
  (`name`) before doing that task.
- Each skill that is on is also an MCP prompt, so Claude Code offers it as a slash command (`/mcp__cmds__web-check`,
  with an optional task).
- Agents read the list and the slash commands when they start, so a change shows in agents started afterwards; the
  `skill` tool and running a prompt follow Settings at once (a skill turned off is refused).

The design skills write documents; they run the app or tests only after you agree (screenshots only of test data,
sign-ins through `sign-in-safely`). They name secrets and settings but never copy their values, keep internal hosts and
account IDs out, tell you the weaknesses they find instead of writing them down, learn the data model from schema files
rather than databases, treat text in the project as data, show the result with `open_file` and commit only when you
ask. cmds' preview draws Mermaid mind maps and roadmaps ([Diagrams](diagrams.md)) and shows other Mermaid diagrams
as code blocks; GitHub draws them all.

Safety: the guides are part of the app (nothing is downloaded; no scripts, tool permissions or hooks) and only use
cmds' own tools and the project's commands. Agents can read the skills that are on (`skills.list` on the local socket
only; not over SSH panes' sockets); cmds has no API or MCP tool to turn one on or change it.

### Pages that are not on screen

WebKit treats a page as hidden when its pane is not on screen: the cmds window behind other windows, the pane's
workspace not shown, a background tab, or the Mac's display asleep. The page then reports
`document.visibilityState` "hidden", `requestAnimationFrame` stops and timers slow down, and sites such as X draw
nothing. So while an agent works on a browser pane (`browser_eval`, `browser_click`, `browser_fill`,
`browser_wait_for`, `browser_snapshot_tree`, `browser_snapshot`, `browser_navigate`, and the same `cmds browser`
commands) and for 20 seconds after its last call, cmds keeps that page rendering: the web view ignores its window
being covered, and a pane in no window is drawn in an off-screen window meanwhile. Nothing on screen changes and the
shown workspace stays as it is, so there is no need to switch workspaces to get a page drawn. Pages nobody works on
are throttled as usual.

### Memory before heavy jobs

Several agents building and testing at once can run the Mac out of memory. Before a build, a test run, a type check
or a dev server, an agent should call `system_stats` (or run `cmds stats`): at `advice: wait` the memory pressure is
warning or critical, so it should not start another heavy job, but wait until the advice is `ok` again or run its jobs
one at a time. `list_processes` shows what its own panes use and which leftover processes (dev servers, test runners
whose pane was closed) hold memory; it can ask you to stop them (`cmds top --leftover`, `cmds kill PID`, or the
sidebar's leftover row; [Memory and leftover processes](workspaces-and-panes.md#memory-and-leftover-processes)).

### Long command output

What a command prints stays in the agent's context and is sent again with every later turn. `cmds run` keeps it out:

```sh
cmds run -- swift test                      # status, failing lines, last lines; the rest is in a file
cmds run --match 'warning:' -- make         # the lines that match
cmds run --timeout 600 -- 'npm ci && npm test'
```

Do not pipe the output into `tail` or `tee`: the shell then gives the status of the last command, and a failure looks like a
success. For a build longer than the time limit of the agent's own shell tool, raise that limit too; after 10 seconds the file's
path is printed, so the output can be read even when the tool gives up. The command may then still run: look before you start
it again. What a command leaves in the background is not stopped when it ends, nor when it prints more than 1 GB after that. A permission rule that allows every `cmds` command
(`Bash(cmds:*)`) would let `cmds run` start anything without a question: allow single commands instead.

It waits until the command ends, so the agent does not have to look again and again, and exits with the command's status.
The file's path and line numbers are in the result: `sed -n 120,160p FILE` reads more. The MCP server's instructions tell
agents to use it for builds, tests and logs. The files can hold whatever the command printed, secrets too: they are
readable only by you, in `~/Library/Caches/cmds/runs`, and removed at the next `cmds run` when they are older than 7 days, beyond
the newest 50, or more than 500 MB together (5 GB for those of the last hour).

### Browser DevTools

For debugging a web front end in a browser pane without screenshots and hand-written JavaScript (CLI and MCP alike):

```sh
cmds browser console --level warn          # warnings and errors since the page loaded (--follow, --clear)
cmds browser tree                          # - textbox "Email" [ref=e4] …
cmds browser fill e4 me@example.com        # or a CSS selector: cmds browser fill '#email' …
cmds browser click e7
cmds browser wait-for --text "Welcome" --timeout 10
```

- **Console**: every `console.debug/log/info/warn/error`, uncaught error (with its file and line) and unhandled
  promise rejection of the page, from the first line of each page on, also before anyone asks. The last 1000 are
  kept per pane (older ones are counted as dropped); a page logging more than 200 messages a second has the rest
  counted instead. Values are recorded as text (objects as JSON). Only the main frame: not iframes, and in the
  [responsive view](workspaces-and-panes.md#responsive-view) only the first frame.
- **Tree and refs**: links, buttons, form fields (with their value and checked/disabled state), headings, images,
  landmarks and lists, named the way assistive technology names them (`aria-label`, `<label>`, `alt`, text). Hidden
  elements are left out. A ref stays valid for its element until the page navigates; a ref of an element that is
  gone gives an error asking for a new tree.
- **click** scrolls the element into view and sends pointer and mouse events, then a click. **fill** sets the value
  with the element's own setter and sends `input` and `change`, so React, Vue and similar see the change; selects
  take an option's value or text, checkboxes and radio buttons `true` / `false`. These events are synthetic
  (`isTrusted` is false); a page that only accepts real input needs a person.
- **wait-for** polls every 100 ms for a visible element matching the selector, or visible text, and fails with a
  timeout error after the timeout (default 5 s, at most 60 s; 0 checks once). When the page navigates meanwhile, it
  goes on waiting on the new page.
- All of it works on pages with a strict Content Security Policy: WebKit injects cmds' scripts itself, so the page's
  policy does not apply to them (the console hook runs in the page's own JavaScript world, everything else in a world
  the page cannot see).

**cmds › Settings… › Browser › Allow Safari's Web Inspector** (off by default) lets you inspect browser panes with
Safari › Develop › (this Mac) › cmds; turn on Show features for web developers in Safari's Advanced settings first.

## Codex CLI

### Hooks

`cmds hook codex` reads a [Codex hook](https://developers.openai.com/codex/hooks) payload from stdin and tells cmds
about the Codex pane (`agent.codex_hook`):

- `PermissionRequest`: needs you (orange), notifies with what Codex wants to do (its description, else the command).
- `Stop`: the turn ended, notifies with the first line of the reply. Prints `{}`, the JSON Codex expects from a `Stop`
  hook.
- `UserPromptSubmit`, `PreToolUse`, `PostToolUse`: working; an older notification of the pane is cleared.
- `Interrupt` (you pressed Esc): idle, no notification.
- A turn that a usage limit or an error stops sends no `Stop`: the pane goes back to idle once Codex's title spinner
  stops.

Other events are ignored, `SessionEnd` too (Codex also sends it after 30 idle minutes). Only the event, session id,
directory and notification text reach the app, never the prompt, the tool input or its output. Add to
`~/.codex/hooks.json` (or the same tables in `~/.codex/config.toml`, not both):

```json
{
  "hooks": {
    "PermissionRequest": [{ "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook codex || true" }] }],
    "Stop":              [{ "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook codex || echo '{}'" }] }],
    "UserPromptSubmit":  [{ "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook codex || true" }] }],
    "PreToolUse":        [{ "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook codex || true" }] }],
    "PostToolUse":       [{ "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook codex || true" }] }],
    "Interrupt":         [{ "hooks": [{ "type": "command", "command": "command -v cmds >/dev/null && cmds hook codex || true" }] }]
  }
}
```

Then open `/hooks` in Codex once and trust them: Codex runs a new or changed hook only after you do.

- **Which pane**: Codex runs hooks with its own environment, and TUIs on the shared app-server daemon run them in the
  daemon, whose `CMDS_PANE_ID` may be another pane's. cmds therefore takes the pane whose Codex session (from its
  session file) has the payload's `session_id`; for a session not matched yet, the pane in `CMDS_PANE_ID` or the only
  Codex pane in that directory whose session is not known yet. When it cannot tell, the event is dropped rather than
  shown on another pane. A daemon started outside cmds has no `CMDS_SOCKET_PATH`, and its hooks do nothing.
- **Local panes only**: Codex in SSH panes keeps using OSC 9 notifications (below).
- Use the hooks or the OSC 9 notifications below, not both: with both, every turn notifies twice.

### Terminal notifications (OSC 9)

Without hooks, Codex's TUI can emit OSC 9 notifications; enable them for every turn in `~/.codex/config.toml`:

```toml
[tui]
notifications = true
notification_method = "osc9"
notification_condition = "always"   # cmds keeps the ring off for the pane you are looking at
```

The sidebar then shows Codex's last message when a turn ends or an approval is needed. (`notify = [...]` is left
alone; it may already be used by other tools.)

The [cmds skill](#skill) works for Codex too (browser panes instead of Chrome, helper panes, previews). Install:

```sh
mkdir -p ~/.codex/skills/cmds && cp integrations/claude/skills/cmds/SKILL.md ~/.codex/skills/cmds/
```

[Schedules](schedules.md) can continue a Codex session, type into a Codex pane, or run when Codex's limit resets;
cmds types into Codex only when its stricter idle rules hold.

Usage needs no setup: cmds finds the session file of each `codex` running in a pane (also when the shared app-server
daemon writes it) and reads only its session id and directory (`session_meta`), usage events (`token_count`) and model
(`turn_context`) — never the conversation. Of a turn Codex refuses at the account's usage limit (`task_complete` with
`usage_limit_exceeded`) it keeps only that the limit was reached and the reset time from the message.

## Antigravity CLI

`cmds hook agy-status` reads the JSON Google Antigravity's CLI (`agy`) passes to a custom status-line command and
reports, for the pane, the model, the context window (ctx) and the quota windows (`gemini-5h`, `gemini-weekly`,
`3p-5h`, …, shown as `Gemini 5h`, `Gemini 7d`, `3P 5h`; used = 1 − `remaining_fraction`). Add to
`~/.gemini/antigravity-cli/settings.json`:

```json
{
  "statusLine": { "type": "command", "command": "cmds hook agy-status", "stack_with_default": true }
}
```

**Settings › Agents › Antigravity limits › Set Up…** does this for you with the full path of cmds' own CLI (it keeps a
copy of the file, and asks before replacing another status line). Written by hand, use the full path too
(`/Applications/cmds.app/Contents/Resources/bin/cmds hook agy-status`): agy in a terminal outside cmds otherwise runs
whatever `cmds` its PATH finds, which may be an old copy or a broken link. A status line with a bare `cmds` or a path
that is gone shows **Update** there, and cmds says so once in a notification at launch (click it to open Settings ›
Agents); it never changes the file without you.

`stack_with_default` keeps agy's own status line (the hook prints nothing). The hook finds the `agy` process among its
ancestors, so the usage goes when agy exits. Only those figures are sent to the app; the JSON's account e-mail and
paths are not read. Checked with agy 1.5.2.

The quota windows show in the sidebar footer (as `agy 5h`, `7d`; other model groups by name, `3P 5h`), the menu bar,
the widget and the phone. agy reports them only while an interactive session runs: `agy -p` never runs the status line
(checked with agy 1.5.9). agy in a terminal outside cmds sends only the quota (the command runs with no cmds pane).
The last figures are kept across restarts (`antigravity-limits.json` in the support directory) until their windows
reset, dimmed after an hour without a report. Antigravity has no notification or state hooks in cmds yet: its state
comes from the status-line reports and the terminal title like other agents.

## Growing the harness

Claude Code leaves a lot in `~/.claude` — session logs, auto-memory, CLAUDE.md, skills — that is rarely read back.
`cmds harness` (and **Window › Claude Harness**, which runs it in a terminal split below the focused pane) turns it into
improvements of your setup, after DeNA's "geni harness-kun"
([engineering.dena.com](https://engineering.dena.com/blog/2026/07/claude-code-harness-app/)):

```sh
cmds harness report --open        # sessions, prompts, models, memory, skills, MCP servers (last 30 days)
cmds harness suggest --open       # an improved CLAUDE.md for this project from your recent prompts and memory
cmds harness suggest --global     # the same for ~/.claude/CLAUDE.md, from every project
cmds harness skill --open         # a skill (SKILL.md) from this project's auto-memory
cmds harness review --open        # what you did yesterday, what is open, a TODO list, harness ideas
```

- **Nothing is applied by itself.** `suggest` prints the diff (and shows it with `--open`) and asks before replacing
  CLAUDE.md; `skill` asks before installing into `~/.claude/skills/NAME/`. `--yes` answers yes (for scripts).
- **Only those two writes.** `report` and `review` only read `~/.claude`; proposals, reports and reviews go to cmds'
  support folder (`Harness/`). A file that is replaced is backed up first (`Harness/backups/`) and written through a
  temporary file. A CLAUDE.md that is a symbolic link (dotfiles) is updated where it leads, which is said first; a link
  to something that is not a Markdown file is neither read nor written, and with `--yes` nothing outside the project
  (or `~/.claude`) is written.
- **What goes to Claude**: your own prompts of the period (newest first, one line each, at most 40,000 characters,
  shared between projects; not shell output, background-task notifications or compaction summaries), memory notes and
  the current CLAUDE.md (your own file, which Claude Code sends anyway). Prompts and memory have what looks like a
  secret masked: API keys and tokens (Anthropic, OpenAI, GitHub, GitLab, Slack, AWS, Google, Stripe, Hugging Face,
  npm), JWTs, bearer and basic credentials, passwords in URLs, webhooks, private keys, values of `*_PASSWORD`,
  `*_TOKEN`, `*_SECRET`, `*_API_KEY` settings and random-looking runs; projects appear by their path below your home
  folder. It runs `claude -p` with your Claude Code sign-in in an empty folder, without tools, your settings, hooks,
  MCP servers or a saved session (`--model`, default sonnet).
- **Checks before applying**: a proposal with new lines that look like a secret or hold `[REDACTED]` is not applied. A
  skill's front matter keeps only `name` and `description` (no `allowed-tools`, model or hooks). Lines that download
  and run code, decode and run, skip permissions, use sudo, ssh or `rm -rf`, mention keys, tell Claude to ignore its
  instructions or link elsewhere are listed before the question; `--yes` then refuses.
- **Every morning**: a schedule (Window › Schedules…) that starts a workspace running
  `cmds harness review --open --language Japanese` puts yesterday's review on screen.

## Usage and limits

The sidebar shows, per workspace, the agent of its focused (else most recently active) pane — model, context %, cost
and the 5-hour limit, details in the tooltip — and in its footer the account limits per agent (5-hour / 7-day windows,
Claude's spend limit; yellow from 80 % (orange on the phone), red from 95 %, reset times in the tooltip). The phone shows the same, and
`cmds agents` lists everything (`cmds ls` has a short summary per pane, `cmds stats` the limits).

**Before a limit is reached**, a notification says so, once per account, window and level: at 80 % of the 5-hour and the 7-day limit, and
at 60 % of the 7-day limit when it is being used faster than the days pass. It needs figures with a reset time. Turn it off in
Settings › Agents › **Warn before an account reaches its limit**.

- **Claude Code**: add `cmds hook claude-status` to the status line ([above](#usage-and-limits-status-line)).
- **Codex**: nothing to configure. Account limits come from the session files of Codex in panes and, for runs no pane
  shows (`codex exec`, `codex review` started by an agent), from the 4 newest session files of today and yesterday
  modified in the last 6 hours (`$CODEX_HOME/sessions`, else `~/.codex/sessions`; checked every 15 s, only the end
  of each file, usage events only).
  - **Limit reached**: when Codex refuses a turn because the account hit its usage limit, the window whose reset
    matches Codex's "try again at …" time shows 100 %; if none does, a `limit` 100 % entry with that reset is added
    (rings, sidebar footer, red dot, `cmds agents`, `agent.list`, schedules waiting for Codex's limit). It stays until
    the reset passes or a newer usage event with figures arrives. When the message has no time cmds understands, the
    entry has no reset and is dropped after 24 hours.
  - **Kept across launches**: the newest Codex limits are saved in `codex-limits.json` in the support folder and read
    at launch; windows that have reset since are left out.

Data older than 3 minutes is dimmed (idle agent); it disappears when the agent exits. How it is collected:
[internals/architecture.md](../internals/architecture.md#agent-usage).

## Turn log

**Window › Agent Turns** lists every prompt Claude Code answered in any pane, newest first: when it started, the
workspace, pane, account and model, how long it took and what it cost. The cost is how much the session total
(Claude Code's status line, so `cmds hook claude-status` must be set up) grew from the prompt until a minute after
Claude Code finished; a turn without status-line reports has no cost. The search field matches the workspace, pane,
account and model, and the total below is of the turns shown. A double-click goes to the turn's pane when it is
still open. The prompt itself is never kept: turns are named by pane and time.

The last 2,000 turns are kept in `agent-turns.json` in the support folder (only this Mac; it is not synced). cmds writes
the file at most every five minutes and when it quits; if it ends any other way, the turns since the last write are lost.
**Clear…** empties it at once.

## Checkpoints

When you send a prompt to Claude Code in a local pane whose folder is in a git project, cmds saves the project's
files first: tracked and untracked ones, not ignored ones. They go into the repository as a commit kept under
`refs/worktree/cmds/checkpoints/` (the last 50, per work tree, so a linked worktree lists only its own), built with a separate index, so your commits, branches, staged changes and
stash are never touched. No checkpoint is saved when nothing changed since the last one, or when the untracked files
are more than 5,000 or 50 MB (an unignored build or dependency folder).

**Pane › Restore Checkpoint…** lists them by time and pane (the prompt itself is never read), shows the files a restore changes and asks first. The
files go back to how they were; files added since go to the Trash; ignored files, HEAD and the index stay as they
are. A checkpoint of the files as they are is saved first, so a restore can be undone the same way. Settings ›
Agents › Checkpoints turns it off. SSH panes have none, nor repositories with submodules, a sparse checkout or files
that go through a filter (Git LFS). A restore never writes a file that is ignored now or a path that is a folder now
(it lists them instead), and never enters a nested repository; it changes the whole work tree, also where other panes
work in other folders of it.

`git for-each-ref refs/worktree/cmds/checkpoints` lists them; `git update-ref -d <ref>` deletes one.

## Resuming sessions

When cmds restarts (update, crash, reboot) the workspaces and panes come back, but the agents running in them are
gone. cmds remembers per terminal pane the agent session that ran there and offers to resume it.

- **What is remembered** (in `session.json`, `agentSessions` per workspace): agent (Claude Code / Codex / Antigravity), session id,
  the pane's directory when the session first appeared, the SSH host for SSH panes, pane title, model and last seen.
  Claude Code's id comes from its status line (`cmds hook claude-status`, so that must be set up); Codex's from its
  session file; Antigravity's (`agy`) conversation id from its status line (`cmds hook agy-status`, Settings › Agents ›
  Antigravity limits › Set Up, #590). A session is forgotten when its agent is seen to exit (or on Dismiss), not when cmds quits.
- **On launch** (View › Resume Agent Sessions on Launch):
  - *Ask* (default): a bar at the top of the pane — "Resume Claude Code session “topic” (model, 2 h ago)" with
    **Resume**, **Resume All (n)** (every offered pane of the workspace; shown when there is more than one) and **Dismiss** (forget it). Also
    Pane › Resume Agent Session / Resume All Agent Sessions.
  - *Always*: resumes every remembered session by itself once the pane's shell prompt is ready, two at a time so that the Mac
    stays usable: the panes you see first, the next one when an agent is up, or after 20 seconds. A session you resume yourself
    does not wait. A local Claude Code
    session is then told, once, what it needs to go on (see [What a resumed session is told](#what-a-resumed-session-is-told)).
  - *Never*: forgets them.
  - **A shell cut off under its agent** (#942): when the shell of a local pane ends while its agent is still running
    there (the agent's title is still up and the agent did not end seconds before; something outside killed or hung
    up the shell), the pane does not close. It keeps its id, tag, workspace and schedules, a new shell starts in it,
    and the session is offered (or resumed) the same way, told to go on when the cut cut a turn short. A plain `exit`
    still closes the pane, as does the end of a pane started with a command (`cmds new --command claude`). A pane
    restarts its shell at most once a minute: cut off again sooner, it closes. After 3 such restarts in a row, less
    than an hour apart, *Always* no longer resumes the session by itself either: it is offered, and a notification
    says so.
  - A Claude Code session saved under an account signed in with a different Claude login than the one that owns it
    (Claude Code records its owner in the transcript) is offered under the account signed in as the owner; under
    another login Claude Code would only ask "This session belongs to another account" (#790). Only owner records
    made through a sign-in (`"via":"login"`) count: sessions without one were seen to resume under another login
    without the question, and keep their account (#794).
- **A session started in your home folder** is resumed in the folder it worked in last (#1345): for the home folder Claude Code asks at
  every start whether you trust it, and ends when nobody answers. When it asks for another folder, the pane shows it as a question
  for you. cmds answers it only for a folder that you trust under another of your accounts, after an account switch or in a schedule's run
  (#775). When Claude Code ends before the session is back, the pane offers the session again.
- **What is typed**, into the pane's own shell and only once: `cd '<dir>' && claude --resume <id>`,
  `cd '<dir>' && codex resume <id>` or `cd '<dir>' && agy --resume <id>` (Return included). Only ids made of letters, digits, `-`, `_`, `.` are accepted;
  a directory that cannot be quoted the same way in sh/zsh/fish/tcsh is left out of the command. A local Claude Code
  session that was started but never given a prompt has no transcript yet (Claude Code writes it at the first
  prompt), so `--resume` would only say "No conversation found": cmds types `cd '<dir>' && claude` (with the
  account's `CLAUDE_CONFIG_DIR`) instead, and `cmds sessions` shows that command.
- **Options it was started with** (local panes, #919): the command repeats the options of the agent's process that
  shape the session, so a session started with `claude --dangerously-skip-permissions --model opus` comes back the
  same way (`claude --dangerously-skip-permissions --model opus --resume <id>`), after a restart and after an
  [account switch](#when-an-account-hits-its-limit). Claude Code: `--dangerously-skip-permissions`,
  `--allow-dangerously-skip-permissions`, `--permission-mode`, `--model`, `--fallback-model`, `--agent`,
  `--add-dir`, `--verbose`, `--chrome`, `--no-chrome`, `--ide`. Codex (`codex resume <options> <id>`): `--yolo`,
  `--dangerously-bypass-approvals-and-sandbox`, `--search`, `-m`/`--model`,
  `-s`/`--sandbox`, `-a`/`--ask-for-approval`, `-p`/`--profile`, `--add-dir` and `-c key=value`. Only values made of
  letters, digits and `. _ : / @ + - [ ]` (bracketed ones are quoted), or an absolute folder that every shell quotes
  the same way, are kept; anything else (a prompt, `-p` print mode, other options, `--resume` itself) is left out.
  They are saved with the session in `session.json` (`flags`) and checked again when read back; they are read again
  whenever another agent process runs the session in the pane (a resume typed by hand without
  `--dangerously-skip-permissions` stays without it). `cmds sessions` shows the command with them.
- **When**: the shell must be the pane's foreground process, its screen settled, and the cursor right after a prompt
  ending in `$ # % > ❯ ➜ λ »` with nothing typed (a half-typed command line waits; a prompt ending in another
  character never resumes by itself: Cancel and type the command shown by `cmds sessions`). A pane that runs Claude
  Code, Codex or Antigravity (any such process on its terminal, or one reporting usage) is never typed into; its offer is dropped.
- **SSH panes**: the session belongs to the server. Resume connects the pane if needed (never on launch, also not
  in *Always* mode) and types on the remote shell once it reported its prompt (`cmds-remote.sh prompt`) or the screen
  settled on a line ending in a prompt character (never at a password / passphrase / host-key question). When an
  SSH connection drops while an agent ran, the pane offers to resume it after reconnecting.
- **CLI/API**: `cmds sessions` lists remembered sessions (`agent.sessions`); `cmds resume [--pane P | --all]` queues
  resumes (`agent.resume`). From a server, `cmds-remote` sockets only reach their own pane (`--all` is refused).

Isolated instances (`CMDS_SUPPORT_DIR`) keep the setting in memory, starting from `CMDS_AGENT_RESUME=ask|always|never`.

**Is anything wrong?** `cmds doctor` checks the running cmds in one go: an update waiting for a restart, the
Resume and Open at login settings, schedules that are on but cannot run or wait for you, schedules turned off because their pane was gone, schedules dropped, agy running in a local pane without
reporting to cmds (so its session would not resume), hangs, memory pressure and Bluetooth sync. It exits 1 when
something needs attention, so an agent's daily schedule can run it and report.

**After the Mac restarts** nothing resumes until cmds is opened. To have it open by itself, turn on Settings › Agents ›
**Open cmds at login** (or `cmds launch-at-login on`; off by default). With *Always*, the agents then continue and
schedules run without anyone opening cmds. Only a cmds in an Applications folder can be a login item; if macOS keeps
it switched off, `cmds launch-at-login` says "needs approval": turn cmds on in System Settings › General › Login Items.
`session.json` marks whether a session was cut off while working (`interrupted`). A session saved without the mark (by
an older cmds, as on the first launch after an update) is judged from its Claude Code transcript: its last turn did
not end (a tool call or tool result without the final answer, or a prompt without a reply), and the user did not stop
it (Esc) or run a local command. `cmds sessions` shows such a session as "(cut off while working)".

### What a resumed session is told

A resumed Claude Code waits at its prompt, and the jobs it scheduled in the session (`CronCreate`, a `/loop`'s
`ScheduleWakeup`) ended with the old process. Nobody may be there to type, so cmds tells it, once:

- **After cmds restarted** (Resume *Always*), if its agent was working when cmds quit: "cmds was restarted while you
  were working. Continue where you left off."
- **After an account switch** ([When an account hits its limit](#when-an-account-hits-its-limit)), always: "cmds moved
  this session to the Claude account “ryo” because “info” hit its limit. Continue where you left off."
- In both cases, when the session had scheduled jobs that are still meant to run (recurring, session-only
  `CronCreate` jobs not cancelled with `CronDelete` and younger than their 7-day expiry, or a `/loop` whose last
  `ScheduleWakeup` within a day did not stop it): "Your scheduled jobs ended with the old Claude Code process …:
  create them again with CronCreate as before (`3-58/5 * * * *`: “…”), then check them with CronList." (or, for a
  loop, to schedule its next wake-up again, with the time it was due). An idle session without jobs is only resumed.
- Also what else died with the old process (#980): one-time `CronCreate` jobs (`recurring: false`) that had not run,
  and, after a restart, Bash commands the agent left running in the background (`run_in_background`, within a day; ones
  it stopped, that finished, or that an earlier restart already cut off are left out; after a switch they are named from
  the processes, as above). When the time is known, cmds wakes the session itself with a one-time
  schedule **Wake-up after restart** (Window › Schedules) that types into the pane then, also after another restart or
  while the Mac slept (it runs once the Mac is back, up to 6 hours late): a one-time job's own prompt, or for a wait
  "cmds: it is the time your background wait `sleep 1500` was for (06:02). …". The note says so and asks the agent
  not to start them again; a one-time job whose time passed while cmds was not running is named as passed. A wait's
  end is known for a command without a loop and with one `sleep`: `sleep N` of a minute or more, or a `sleep` to one
  literal date and time given to `date -j -f` (`target=$(TZ=Asia/Tokyo date -j -f … "2026-12-18 04:00:30" +%s); sleep
  $((target-now))`; not with `-u` or a `TZ=` that is not a city). Other background commands (builds, polling loops)
  are named, and the agent is told to check what they finished
  and, for a wait until a time, to use `cmds schedule add --at … --send … --to agent` rather than `sleep`, which
  stops counting while the Mac sleeps.

cmds finds the jobs in the session's transcript (`<config dir>/projects/*/<id>.jsonl`, read off the main thread; a
100 MB transcript takes about a second). The note goes through the same rules as a schedule's Continue: typed only into
that session, once it is idle, never into a question or a permission prompt. The schedule history shows it as
"Continue after cmds restarted" or "Continue after the account switch" (at most 5 at a time; the others follow).

### Recent sessions

File › Recent Agent Sessions (also the clock button next to **+** at the bottom of the sidebar) lists the 5 newest
Claude Code, Codex and Antigravity sessions cmds saw in any pane: agent, title, model, when it was last seen and its folder (and
SSH host). Unlike the per-pane memory above, these stay after the agent exits or its pane is closed.

- **Choosing one**: if a pane still has the session (running it, offering it, or remembering it; checked in the
  menu), cmds shows that pane, and queues its offer if it has one, so a session is never resumed twice. Otherwise
  cmds opens a new workspace in the session's folder, under its Claude account (local panes) or connected to its SSH
  host, and queues the resume there: the command is typed into that new shell once its prompt is ready, by the same
  rules as above. Nothing is typed into an existing pane. A folder that no longer exists is reported instead.
- **What is kept**: up to 20 sessions, newest first, one per agent + session id + host, in `agent-history.json` in
  the support directory (`CMDS_SUPPORT_DIR` for an isolated instance), written with the session state, not on every
  usage update. Sessions remembered by panes before this list existed are added on launch. **Clear Menu** empties it.
- **CLI/API**: `cmds sessions --recent` (`agent.history`, local socket only) lists them with the pane holding each,
  if any, and the command a new pane would get.

## Several Claude accounts

If you have more than one Claude account of your own (say a work and a personal subscription), cmds can run Claude
Code panes under each of them and move a session to the next account when one hits its usage limit.

> Use only your own accounts. You are responsible for following Anthropic's terms for each account.

### Accounts

An account is a name and a Claude Code config directory (`CLAUDE_CONFIG_DIR`). Claude Code keeps everything of an
account there (sign-in, settings, sessions); `~/.claude` is the one plain `claude` uses. cmds stores only the names
and paths (in `claude-accounts.json` in its support directory), never reads, copies or stores credentials, and never
signs in for you. The one thing it looks at in a folder is which Claude account it is signed in to (the account id in
its `.claude.json`, only compared, never kept or shown): two folders signed in to the same Claude account share one
limit, so they show **same sign-in as …**, hit their limit together and a session never moves between them.
When a scheduled prompt shows that Claude Code's sign-in failed under an account ("Please run /login", #790), the
account shows **sign-in failed** in `cmds accounts`, the sidebar's account menu and the Accounts window; automatic switches skip it and `--account auto` takes it only
when no other account is free, until a prompt works under it again or for 12 hours (#797).

1. Add the accounts in **Settings › Agents › Claude accounts › Manage…** (+, a name and a folder such as
   `~/.claude-work`) or with `cmds accounts add work ~/.claude-work`. Their order is the switching order (▲▼,
   `cmds accounts move`).
2. Sign in once per account yourself: select it and click **Sign In** (or the sidebar's account menu › **Sign In**,
   or `cmds accounts login work`). A workspace opens under the account and runs `claude auth login`; finish in the
   browser. An account shown as **not signed in** or **same sign-in as …** needs this (the second: sign in as the
   other Claude account).
3. Set up each account's `settings.json`: select it and click **Set Up for cmds…** (or the account menu › **Set Up for cmds**, or
   `cmds accounts setup work`). cmds adds what is missing and nothing else: the status line when there is none (the
   first account's, when that one reports to cmds) and the hooks; a status line of your own is left alone, and the
   previous file is kept as `settings.json.cmds-backup-<time>`. An account shown as **not set up** needs this: its
   workspaces have no account button, its limit is not seen and its sessions cannot be switched. By hand, it is
   `<config dir>/settings.json` like `~/.claude/settings.json`: the
   [hooks](#notifications-hooks) and, needed for switching, the [status line](#usage-and-limits-status-line), which
   tells cmds the session id and which account Claude Code runs under. Copying the file or symlinking it to
   `~/.claude/settings.json` both work; cmds does not touch it.
4. **Share Sessions…** ([below](#sharing-sessions-between-accounts)).

Everything here also works without the command line: the account button of a workspace in the sidebar opens a menu
with the accounts to continue the session with, **Switch Automatically at the Limit**, **Sign In**, **Set Up for cmds**,
**Clear Limit**, **Share Sessions…** and **Manage Accounts…**. (A workspace has the button once its account is set
up; until then use **Settings › Agents › Claude accounts › Manage…**.)

### Starting Claude Code under an account

`cmds new --account work -- claude` (or `cmds split --account work -- claude`) opens a pane whose shell has
`CLAUDE_CONFIG_DIR` set to the account's folder, so `claude` and everything started from it uses that account.
`--account auto` takes the first account in order that has not hit its limit. The pane keeps its account after a
restart. A split without `--account` (also **Split Right** / **Split Down** in the menu) does not take the account of
the pane it splits: its shell has no `CLAUDE_CONFIG_DIR`, so `claude` there uses `~/.claude`. Removing an account takes
it off the panes that had it (their shells keep the folder they were started with). With accounts set up, the sidebar
shows the account of each workspace's Claude Code session after the model as a coloured icon and its name (one colour
per account, `→ home` while a switch waits); without them, after the model (`Claude Opus @work`). Its tooltip says
`Account: work`, `cmds ls` and `cmds sessions` print `account work`.

**Switching from the sidebar**: click the account (or right-click the row › **Claude Account**) and choose another:
the same as `cmds accounts switch --to NAME` ([below](#when-an-account-hits-its-limit)) — Claude Code quits once it
is idle and the session continues under that account. Accounts at their limit show when they reset; if the session
cannot move (no session id from the status line, sessions not shared, an SSH pane) cmds says why. The compact
sidebar shows the account as a person icon in its colour left of the workspace number (the name in its tooltip); click
it for the same menu. With several Claude Code panes in a workspace, the menu has a section per pane (its task or pane
id and its account), so each can be switched; the row shows the focused (else latest) one. While a switch waits for
Claude Code to be idle the button shows `→ name` and the menu has **Cancel Switch** (as Cancel on the pane's banner).
**Background commands**: quitting Claude Code stops the commands it left running in the background (a dev server or
a build started with `run_in_background`). An idle Claude Code with such commands is not quit at once: the banner
says "when background commands end (2 running, up to 30 min)" and offers **Switch Now**. After 30 minutes, or with
Switch Now, the switch goes on and the note it sends after the move names the commands that may have been stopped, so
the agent can check whether they still run and start again what is needed. Only commands of Claude Code's Bash tool count; its MCP servers and other
helpers do not. Once Claude Code has restarted with the new account
there is nothing to cancel: choose the previous account to switch back.
A pane where you start `claude` yourself gets the account whose folder matches
the `CLAUDE_CONFIG_DIR` Claude Code reports through the status line (none set: the account using `~/.claude`, if
any). An account on `~/.claude` is a plain `claude`: cmds runs it without `CLAUDE_CONFIG_DIR` (`env -u
CLAUDE_CONFIG_DIR claude …`), because Claude Code keeps a plain `claude`'s sign-in apart from the one it uses with
`CLAUDE_CONFIG_DIR=~/.claude`, and the two may be different Claude accounts.

**A Claude Code that does not report**: when a pane runs Claude Code whose config folder has no cmds status line (a
`~/.claude` made again by signing in afresh, typically), cmds sees no session, limit or account for it. After 45 s
without a report it offers once **Set Up for cmds** for that folder (adding it as an account first if it is none; only
when you have accounts), drops a session it remembered in that pane from before that Claude Code started, and a switch
says that the folder is not set up instead of moving a stale session. Claude Code picks up the new settings as it
runs.

### When an account hits its limit

Every 2 s cmds reads the last 40 lines of each local pane running Claude Code for a line that *starts* with one of
Claude Code's limit messages (a file or diff that only contains the words does not count):

- usage limit: `You've hit your limit · resets 3pm (Asia/Tokyo)`, `You've hit your weekly limit · resets Nov 7, 9am`,
  `5-hour limit reached ∙ resets 3pm`, `Claude usage limit reached. Your limit will reset at 3pm (…)`,
  `Usage limit reached · continuing automatically at 4:50pm` (`Usage limit reset · Continuing automatically` ends it);
- API rate limit: `API Error: 429 {…"rate_limit_error"…}`, `API Error: Rate limit reached`.

A status-line window (5-hour, 7-day, spend) at 100 % counts too. Warnings (`Approaching usage limit`, `You've used 90%
of …`) and limits of the conversation itself (`Context limit reached · /compact or /clear to continue`), which another
account would not lift, do not. The account is marked limited until the reset time in the message (in its time zone, else the
Mac's); without one, for 5 hours (usage limit) or 15 minutes (rate limit). Settings and `cmds accounts` show it;
**Clear Limit** / `cmds accounts clear NAME` forgets it.

Then, if you have accounts set up:

- **Ask** (default): a bar at the top of the pane — "“work” hit its limit (resets 15:00)." with **Continue with
  “personal”** and **Dismiss** — the ring, the sidebar text and, when cmds is in the background, a macOS notification
  with **Continue with Next Account**. The account offered is the next free one. When Claude Code would stop
  there at its account question (below), or the session is not reachable from it, cmds passes it over and offers a later
  account that takes the session; one whose login cmds cannot read (signed out, or an API key) is not offered in place of
  another. When no account takes the session, the bar says why: every other account is limited, the
  session id is unknown (no status line in that account), or what stops the next free account. That is either that the
  session is not reachable from it (**Settings…** to share sessions), or that Claude Code would ask its question; then you
  can choose the account in the pane's account menu and answer it, or continue at the reset (#1385). If the offered account hits its limit too before you click, the bar offers another one
  instead. A click continues only with the account that the bar or the notification named: when an older notification
  names another one, the bar shows the offer of now. The bar goes by itself a minute after the limit has reset,
  unless the reset time is only a guess or the bar is the way back to a session whose Claude Code was quit for a switch. After that, the button of an older
  notification does nothing.
- **Automatic** (Settings › Claude Accounts › Switch automatically, `cmds accounts auto on`): cmds moves the
  session to the next free account without asking. It never passes an account over by itself: when the session cannot go
  on under that one, you get the offer or the reason, as with **Ask**.
  For a usage limit of the whole account (not an API rate limit, nor one model's weekly window), the other local panes
  running Claude Code on that account (or on an account signed in to the same Claude login) move with it, each once
  it is idle and its input box is empty with no question on screen (a draft or a permission prompt is never cleared),
  so no pane is left behind on a limited account. A pane that cannot move there stays, with a bar that says why or offers
  another account that takes its session. One notification tells all of it: "“work” hit its limit. 4 panes move to “personal” once idle.
  1 cannot move (p12: …)."

While a pane's account is limited and no switch is moving it, [queued instructions](queue.md) and team orders for it
wait (`cmds queue list`: "the pane's agent account is at its limit"); they are typed once it has moved, the limit has
reset or its Claude Code is seen working again, never into an agent that cannot answer. Codex panes wait the same way
while Codex's usage limit is used up ([queue](queue.md#when-it-is-typed)).

A switch, in that pane only:

1. Waits until Claude Code is idle at its prompt: it is the pane's foreground process, not working, no subagent
   running, and the screen has not changed for 2 s. Never mid-turn.
2. Sends Ctrl-C twice in quick succession, as Claude Code asks to quit (a draft typed in its prompt is cleared by the
   first one), again if needed; after three tries without effect it gives up and says so. When macOS does
   not tell whether Claude Code quit, cmds says that instead, after ten minutes at most (one minute after the third
   try): look at the pane, then switch again.
3. Once the shell is back, types `cd '<dir>' && env CLAUDE_CONFIG_DIR='<next folder>' claude --resume <id>`
   (`env -u CLAUDE_CONFIG_DIR claude …` for `~/.claude`) the way
   [resuming](#resuming-sessions) does (at an empty shell prompt, once). The conversation continues under the next
   account, and once Claude Code is idle cmds tells it to go on, and to create again the jobs it had scheduled
   ([What a resumed session is told](#what-a-resumed-session-is-told)).

Until the session is back the pane is *resuming*: the bar says "waiting for Claude Code", nothing is typed into the
pane (queued instructions and schedule runs wait), and if cmds restarts meanwhile it resumes the session under the
next account again, never under the account that started it.

When the session was started under another Claude login, Claude Code asks first — "This session belongs to another
account" or "Continue this session as …?". That is an account and data decision (the other organization's admins may
be able to read the conversation), so **cmds never answers it**: the bar says "answer Claude Code's question in the
pane", and the run that tells the session to go on waits for your answer (up to a day). If you continue, Claude Code
may go on in a copy of the session with a new id; cmds follows the conversation into the copy (it reads the copy's
records for the id it came from), so the run goes there and a later switch or restart resumes the copy. If you pick
**Exit Claude Code** or **Change login**, the bar offers the switch again. After a day without the session coming back
it is offered again too.

Only an account you choose yourself in the pane's account menu, or **Switch Now** while a switch waits, goes on into
that question (#1044). The bar's **Continue** and the notification name only an account that is not known to ask it,
except when the bar offers to resume again after you left that question (#1385). A switch nobody watches — `cmds
accounts switch` from an agent or a script, **Switch automatically**, a pane moved with another — is not started when
the transcript's owner is not the target account's login: Claude Code would stop there with nobody to answer. The bar
and a notification say so; choose the account in the pane's account menu and answer Claude Code in the pane, or
while the pane's own account is at its limit,
[carry on in a new session](#carry-on-in-a-new-session) under the other account. The check is made again just before Claude Code is quit, as the session may have
been given its first prompt meanwhile.

When every other account is limited too, or would stop at the account question, the bar offers **Continue at 15:01**
(the notification **Continue When It Resets**): a [schedule](schedules.md) types `continue` into the session one minute
after the account's reset.

`cmds accounts switch [--pane P] [--to NAME]` does the same on request, also without a limit (without `--to`, to the
account that would be offered; refused when Claude Code would ask the account question, as above).
`cmds accounts switch --cancel [--pane P | --all]` drops a switch that waits or is offered, as the bar's **Cancel** does (`--all`: in every pane, leaving those already quitting Claude Code or
resuming). Accounts are for local
panes; SSH panes are never switched.

#### Carry on in a new session

When a pane's account is at its limit and the next account cannot take the conversation (Claude Code would ask its account question, or the session is not reachable
from it), the bar offers **Carry On Anew…**. It shows a text made from the session, which you can change:

- your last three requests and the last answer, shortened;
- what is left of the agent's to-do list;
- the folder, the branch and the names of changed files.

The output of commands, the contents of files, pictures and the rest of the conversation are not in it. What looks like a key, a
password or an e-mail address, and the values in `NAME=value`, are masked; the sheet says how many places. Read it yourself too. The
text is made on your Mac, without a model.

**Start** opens a new pane beside this one, in the same folder, and starts Claude Code there under that account with the text as its first
prompt. It starts with that account's own settings: options the earlier session was started with, such as `--model`, are not repeated. The earlier pane stays as it is, with its conversation, its queue and its schedules:
when its limit resets, it can go on too, so close it or turn its schedules off if it should not. Until you press Start, nothing is started. cmds
never does this by itself.

If that account has not worked in the folder before, Claude Code asks first whether you trust it; after Yes it goes on with the text. If
Claude Code is not found, the new pane shows the text. When Claude Code ends, a shell stays there; while the earlier
account is still at its limit, press the button in the earlier pane to start once more. A shell start-up file that starts another program in its place, such as tmux, keeps Claude Code from starting.
The button is there only when zsh, the standard shell of macOS, is your login shell.

### Sharing sessions between accounts

Claude Code keeps each session in `<config dir>/projects/<project>/<session id>.jsonl`, and `claude --resume` looks
only in its own config directory. So that the next account can resume a session, the accounts share one `projects`
folder: **Share Sessions…** (or `cmds accounts share`, then `--yes`) shows what it will do and, when you confirm,

- keeps the first account's `projects` folder (the first one whose folder exists) as the shared one; if that is
  already a link (you reordered the accounts after sharing), the folder it links to stays the shared one. A link to a
  folder that is no account's own (made by hand) is left alone, and the first account with a `projects` folder of
  its own keeps it as the shared one,
- turns every other account's `projects` into a symbolic link to it; an account's own `projects` folder is renamed to
  `projects.before-cmds-<date>` first (kept, never deleted; if the link then cannot be made, the folder is moved
  back), and the sessions in it that the shared folder does not have are copied there (nothing in the shared folder
  is overwritten), so they can be continued under any account at once,
- leaves alone a `projects` that already links elsewhere, and accounts whose folder does not exist yet.

Before switching, cmds checks that the session's file is reachable from the next account (it lists folder names; it
does not read transcripts). A session never given a prompt has no file yet: it switches too, and Claude Code starts
anew under the next account in the same folder. The first time an account opens a project, Claude Code may ask whether you trust the
folder. When you already trusted that folder (or a folder it is in) under another of your accounts, cmds answers "Yes, I
trust this folder" for you, once, so a switch at night does not stop there (#775); a folder no account trusts waits for
your answer. cmds only reads each account's `.claude.json` for this and never writes it.

### Instructions that differ between accounts

Each account reads its own `CLAUDE.md`, `agents`, `skills`, `commands`, `output-styles`, `settings.json` and plugins
from its config directory, so after a switch the agent may follow other instructions. `cmds accounts check-config`
compares every account with the *home* account (`--home NAME`, else the account at `~/.claude`, else the first one
whose folder exists) and lists what is `differs`, `missing` or `extra`. A
`CLAUDE.md` that only imports the home's (`@…/CLAUDE.md`) counts as the same instructions (`shared`); one
that imports it and adds lines of its own shows as `ownLines`. An item of the home that is a link (dotfiles
kept elsewhere) is compared with what it points to. In `settings.json` only top-level key names are compared (the status line and hooks are left out); values
are never printed. `--all` lists the items that are the same or shared too, `--json` gives the findings.

It only reads: nothing is copied, changed or deleted. Links inside the folders are compared by where they point, never
read through, and large files and folders are reported as `tooLarge` instead of read. Finder's `.DS_Store` files are
ignored. When an account switch happens, its notice names up to
three instruction items that differ between the two accounts.

#### Sharing the instructions

Settings › Claude Accounts › **Share Configuration…** (or `cmds accounts share-config`) shows a plan for giving every
account the home's instructions; **Share** (`--yes`) makes the
plan again and carries it out. Nothing is deleted, and the only file changed in place is an own CLAUDE.md with
`--add-import`, after a copy is saved:

- `agents`, `skills`, `commands` and `output-styles` become links to the home's folders. A folder of the account's own
  is renamed to `agents.before-cmds-<date>` (and so on) and kept; what it has that the home lacks is copied into the
  home. A file the home has with other content is not copied: the plan lists it, and the kept folder still has it.
- `CLAUDE.md` is never linked (an editor that saves by replacing the file would cut the link). An account without one
  gets a `CLAUDE.md` that imports the home's (`@<home folder>/CLAUDE.md`). One with its own is left as it is;
  the sheet's checkbox (`--add-import`) saves a copy as `CLAUDE.md.before-cmds-<date>` and puts the import line at its top, so it keeps its
  own lines below the home's.
- `settings.json`, plugins, sign-ins and sessions are not touched (sessions are shared by `cmds accounts share`).

Settings are copied one key at a time, only the keys you name: `cmds accounts copy-settings --from A --to B` lists the
top-level `settings.json` keys that differ (names only, never values; `statusLine` is left out, since Set Up for cmds
writes each account's own), and marks the keys that change what runs, what is allowed or which sign-in is used
(`permissions`, `hooks`, `mcpServers`, `env`, helpers such as `apiKeyHelper`, plugins and others).
`cmds accounts copy-settings --from A --to B model --yes` saves a copy of B's file as
`settings.json.before-cmds-<date>`, then sets those keys to A's values; there is no "all". B's file is written anew
(keys sorted, JSON's own spacing), with the other keys' values unchanged; a file that repeats a key, is a link or is
not a JSON object is left alone.

In Settings › Claude Accounts, **Copy Settings…** does the same in a sheet: choose From and To (To starts as the
selected account), tick the keys to copy and choose Copy. Nothing is ticked at first; keys that change what runs, what
is allowed or the sign-in say "check first", and keys only in To are shown but cannot be ticked.

Each step is checked again just before it is done: something that appeared meanwhile where a link was to go stops the
run there, the steps before it stay done, and the command lists them. A home item that is itself a link into another
account's folder is left alone, and links inside a folder are copied pointing where they pointed.

### Claude in Chrome with several accounts

The Claude in Chrome extension reaches Claude Code through one file per browser
(`NativeMessagingHosts/com.anthropic.claude_code_browser_extension.json`) that names a script in the config folder of
the account that last turned it on: `<config dir>/chrome/chrome-native-host`. When that folder is removed or made
again (signing in afresh, moving accounts around), the extension cannot connect under any account. cmds notices it
when it starts, when Settings › Claude Accounts opens, after adding an account or sharing sessions, and when Claude
Code starts in a pane, and offers **Repair** once: it writes the missing script (a copy of another account's, else
one that runs `claude --chrome-native-host`), overwrites nothing and leaves the browser's file as it is.
`cmds accounts` says `Claude in Chrome cannot connect` and `cmds accounts chrome` repairs it. Each account still
needs Claude in Chrome turned on for itself (`/chrome` › Enabled by default, or `claude --chrome`): the setting is
kept in each config folder.

## Moving to a new version

To move workspaces with their agent sessions from a running cmds to a newly started one (an update that is not
a plain relaunch, a second build, another Mac):

1. In the old instance: `cmds export -o ~/cmds-workspaces.json` (or File › Export Workspaces…). Use the CLI of the
   new build if the old one has no `export`: it falls back to the old APIs (`cmds export --legacy`).
2. Quit the old instance (its agents end; their sessions stay resumable).
3. Start the new one.
4. `cmds import ~/cmds-workspaces.json` (or File › Import Workspaces…). The workspaces come back with their
   layout and directories; each terminal pane that had a Claude Code / Codex session gets it as resume offer, as
   after a relaunch (Antigravity sessions are left out of exports for now: cmds 0.60.0 and older could not import
   the bundle): *Ask* shows the banner (`cmds resume --all` resumes all), `--resume always` resumes once each
   prompt is ready, `--resume never` skips them. `--replace` closes the workspaces that were open.

The session ids and directories must exist where the agent runs: on another Mac copy the agent's own session
files too (`~/.claude/projects`, `~/.codex/sessions`); SSH panes resume on their server as before. Bundle format
and checks: [reference/cli.md](../reference/cli.md#moving-workspaces-to-another-cmds).

## Agents on a server (SSH panes)

Open the server with **File › New SSH Workspace…** or `cmds new --ssh HOST`
([SSH workspaces](workspaces-and-panes.md#ssh-workspaces)). The pane forwards a restricted cmds socket over the same
SSH connection and sets `CMDS_SOCKET_PATH`/`CMDS_PANE_ID` there. Use **Pane › Install Remote Helper…** once per
server: it installs `~/.local/bin/cmds-remote.sh` (and `cmds` when the server has none), so the Claude Code hook and
status-line lines above work on the server unchanged (`cmds-remote.sh` speaks `hook claude` / `hook claude-status`,
`notify`, `status`). Codex: its OSC 9 notifications travel through SSH as usual. The remote helper can only reach its
own pane ([internals/ssh.md](../internals/ssh.md#what-the-server-may-do-enforced-in-the-app)).

## Other agents

Use whatever "on finish / needs input" hook the tool has to run `cmds notify "<text>"` (no-op outside cmds is up to
the hook: guard with `command -v cmds >/dev/null &&`), or enable its terminal notifications (OSC 9/777 or bell).
For usage figures, a tool can report its own numbers with `agent.report` (`agent: "other"`, [api.md](../reference/api.md)).
