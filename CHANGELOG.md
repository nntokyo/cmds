# Changelog

All notable changes to cmds are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Operations mode (Settings › Agents, off by default): a switch in the title bar between the panes and a view of the agents that are at
  work and those that have stopped (#1488).

## [0.192.0] - 2027-01-03

Codename Tani. Mac only; no iPhone/iPad release.

### Changed

- New colours in Dark and Light for the sidebar, the tabs, the pane frames, the meters and the state marks, all from one list of roles. In the state
  marks, frames and meters of the main window orange now says only that an agent waits for your answer; warnings are yellow and notices violet-blue.
  With Increase Contrast on, quiet texts and lines are stronger, and the selected workspace has a frame.
  What cmds draws itself (selection, focus, work in progress, frames, marks) no longer follows your macOS accent colour; buttons, switches and selected
  text still do (#1498).
- Listing the workspaces (`cmds ls`, MCP, scripts that ask every second) does less work when cmds has created a worktree: folders outside those
  worktrees are no longer searched for their repository at every request (#1487).

## [0.191.0] - 2027-01-02

Codename Tani. Mac only; no iPhone/iPad release.

### Added

- Website: a roadmap page in Japanese and English, linked from the start pages: what is out, what comes next and where to send a wish (#1483).

### Fixed

- Terminal output above the prompt no longer disappears when a pane becomes very narrow and wide again, nor does output without a newline at its end (#1480).
- Mail panes: the keyboard, the place in the list and an unsent message stay when the pane is moved or changes its width (#1480).
- A playing video goes on when its pane, or another one beside it, is moved (#1480).
- Source files keep the line at the top when the width of their pane changes (#1480).
- The dashboard counts mail panes too, and Duplicate Tab is off for a mail pane; it opened a terminal before (#1480).
- Browser panes: a sign-in that a site renews while macOS asks for the administrator password (**Keep Awake With Lid Closed**) is now kept at a logout or shutdown
  too, if cmds keeps sign-ins at that quit (#1463).
- A Claude Code agent that has lost its connection and only repeats its request is no longer shown as working: `cmds team` and the dashboard show
  `error/network` and since when, the sidebar shows Failed, and the stall notice and the queue name the connection. It is shown as working again once an
  answer comes. A turn that ended because the API could not be reached is now read as `error/network` too, with Claude Code's current texts (#1481).

## [0.190.0] - 2027-01-02

Codename Tani. Mac only; no iPhone/iPad release.

### Added

- Codex panes can be shown as a chat (View › Show as Chat), with Codex's questions as buttons and Stop, on the Mac and on the iPhone/iPad (#593).

## [0.189.0] - 2027-01-02

Codename Tani. Mac only; no iPhone/iPad release.

### Added

- Ask an agent about an open mail: cmds shows what the agent gets and whose service that is, and puts it into the agent's input, marked as somebody else's words.
  Only when you press the button, one mail, without attachments; you send it yourself (#1446).

## [0.188.0] - 2027-01-02

Codename Tani. Mac only; no iPhone/iPad release.

### Added

- Move a draft to the Drafts folder of your mail account, to finish it on your phone or in another mail program. Only when you press the button (#1445).

## [0.187.0] - 2027-01-02
Codename Tani. Mac only; no iPhone/iPad release.

### Added

- Mark mails as read, unread or flagged, archive them, and move them to the Trash or another folder in the mail pane, with a few seconds to
  undo a move. cmds never deletes a mail for good (#1472).

## [0.186.0] - 2027-01-02
Codename Tani. Mac only; no iPhone/iPad release.

### Added

- A link to a mail address in a mail begins a new mail with its recipients, subject and text. It is not sent by itself, and files that the link
  names are not attached. A link with more than 10 recipients, or one that is too long or cannot be read, begins none (#1445).

## [0.185.0] - 2027-01-02
Codename Tani. Mac only; no iPhone/iPad release.

### Added

- Write, answer and forward mail in the mail pane, with drafts on the Mac and a few seconds to undo after Send. Only you can send: no
  command, API method or agent tool can (#1445).

## [0.184.0] - 2027-01-02
Codename Tani. Mac only; no iPhone/iPad release.

### Added

- A mail pane (File › New Mail Pane, `cmds mail open`): the folders, conversations and mails of an IMAP account beside the agents.
  Pictures from the internet and scripts in mails are not loaded, and agents cannot read what the pane shows (#1444).

### Fixed

- Claude accounts: the bar "“work” hit its limit" in a pane goes a minute after the limit has reset, and no longer stays
  until it is dismissed. It stays when the reset time is only a guess, or when it is the way back to a session that
  was quit for a switch (#1434).
- Browser panes: a sign-in that a site renews while macOS asks for the password at the end of cmds is carried over the
  restart too, except at a logout or shutdown (#1463).
- Browser panes: a second ⌘Q while cmds quits no longer loses the sign-ins it is just keeping (#1463).

## [0.183.0] - 2027-01-01
Codename Tani. Mac only; no iPhone/iPad release.

### Added

- Claude accounts: when the account of a pane is at its limit and no other free account can simply continue the conversation, **Carry On
  Anew…** in the pane's bar starts a new session under another account in a new pane (#1434).
  - Its first prompt is a text made from your latest requests, the last answer, what is left to do and the names of changed files. You read
    and can change it before you press Start. It goes to another account; what looks like a key or a password is masked, but not every one
    may be found.
  - The earlier pane keeps its conversation, queue and schedules, and may go on when its limit resets. Close it or turn its schedules off
    if it should not.
  - To move the whole conversation instead, choose the account in the pane's account menu and answer Claude Code's question (share sessions
    in Settings › Claude Accounts first if they are not shared).
  - Only for accounts set up in cmds, while the limit lasts, and with zsh, the standard shell of macOS, as the login shell. Not for sessions
    over SSH.

### Changed

- Keys and tokens right beside Japanese letters, and more forms of passwords, are found (#1434). Send Feedback marks them and asks before it
  sends; it does not remove them. In the suggestions for Claude Code's instructions they are masked. Not every one may be found.

## [0.182.2] - 2027-01-01
Codename Tani. Mac only; no iPhone/iPad release.

### Fixed

- Claude accounts: `claude` started again in a pane under the same account, and refused at once at a new limit whose message reads the same as an
  earlier one ("resets 3pm" on another day), was not shown as limited. It is now, once the earlier message has left the screen (#1434).

## [0.182.1] - 2027-01-01
Codename Tani. Mac only; no iPhone/iPad release.

### Fixed

- Claude accounts: an account was shown as limited, and its panes' queues waited, although it worked (#1434). A reset time with a
  year ("resets Jan 4, 2027 at 5am") was not read; and the limit message of a conversation opened again under another account was taken
  for that account's.
- `cmds browser upload` and `browser_upload`: files of about 6 to 20 MB failed with "connection closed by cmds" (#1455).
- The same on a page opened from a file (`file://`) or from an IPv6 address (`http://[::1]`): larger files failed with "opened no file
  dialog within 3 s", smaller ones took 3 s longer (#1455).
- Voice assistant: cmds no longer stands still for one to three seconds when someone starts to speak, nor when the microphone starts.
  The on-device model and the microphone are now made ready in the background (#1155).
- Voice assistant: changing the noise reduction, the microphone or the way of listening could crash cmds or leave the assistant deaf until
  the next change. It now waits until the microphone is ready, and starts it again when it gives no sound (#1155).

## [0.182.0] - 2026-12-31
Codename Tani. Mac only; no iPhone/iPad release.

### Added

- A notification before a Claude Code, Codex or agy account reaches its limit (#1434): at 80% of the 5-hour and the 7-day limit, and at
  60% of the 7-day limit when it would be used up before it resets. Once each; Settings › Agents › Warn before an account reaches its
  limit turns it off.

### Fixed

- The Window menu shows the whole name of the window also when the title bar shortens it (#1432).

## [0.181.1] - 2026-12-31
Mac only; no iPhone/iPad release.

### Fixed

- With many skills on, agents see all of them again: the MCP server's instructions had grown past the 4,096 characters Claude Code
  reads by default, which cut off the end of the list. They are about 40% shorter now (#1434).

## [0.181.0] - 2026-12-31
Mac only; no iPhone/iPad release.

### Added

- `cmds run -- COMMAND`: runs a build, test or other command that prints a lot, keeps the whole output in a file and prints only the
  status, the failing lines and the last lines, so that it does not fill an agent's context (#1434).
- Agents can ask Apple's on-device model about a long document or log with the MCP tool `ask_on_device`: the file is read on the Mac
  and only the short answer enters the agent's context. Offered only on Macs where the model answers (macOS 26.4, Apple
  Intelligence on). Nothing is sent to a server.

### Changed

- Agents: `browser_snapshot` sends a page at one pixel per CSS pixel instead of two, which takes up to four times less of an agent's
  context. `fullResolution: true` or Settings › Agents › Full-resolution screenshots for agents gives the old size, and `pathOnly: true`
  saves the PNG and returns only its path. The web-check skill reads the page first and takes pictures last (#1434).
- Sidebar footer: less repeated work (#1155). The line with the next schedule is rebuilt, and the width of the account limits' labels
  measured, only when they change. Before, both happened at every update of the system figures and every agent report.

### Fixed

- A long window title, such as a long running command, no longer runs under the buttons at the right of the title bar: it ends in "…"
  before them (#1423).
- Browser panes: in a narrow pane, the page's width and a long profile name in the toolbar no longer push the address out of view
  (#1428). The width is hidden first, then the profile's name is shortened, down to its icon; only then is the address field squeezed.
  Both come back when the pane is wider.

## [0.180.2] - 2026-12-30
Mac only; no iPhone/iPad release.

### Changed

- Window › Agent Turns: its file is written at most every five minutes, when cmds quits and when you clear the list, not after every
  turn (#1279). It holds up to 2,000 turns and is written whole, which was most of what cmds wrote to the disk with many agents at
  work. If cmds ends unexpectedly, about the last five minutes of turns can be missing from it.
- The record of stalls (`hangs/hangs.log`) now gives the full name of a pane request that held cmds up, such as `api.pane.read_text`,
  instead of only `api.pane` (#1155).

### Fixed

- Leftover Processes: after the last pane of a workspace was moved to another one, its programs were listed as leftovers, with a Stop
  button, although they were in use, until the next scan a few seconds later (#1155).

## [0.180.1] - 2026-12-30
Mac only; no iPhone/iPad release.

### Added

- Settings › Assistant: **Remove Key…** deletes the saved NVIDIA API key from the keychain, after a question (#1413). Before, only Keychain
  Access could.

### Changed

- A saved NVIDIA API key causes no connection by itself any more (#1413): cmds asks NVIDIA for its list of voices only while one of
  them is chosen or when you open the Voice list. Before, opening Settings was enough.

### Fixed

- Settings › Assistant and the guide say what goes to NVIDIA when you use one of its voices (#1413): the text of everything the
  assistant speaks, not only answers.
- Leftover Processes in the sidebar's footer: while the list is open, its rows keep their places (#1155). They moved when the memory of the processes
  changed their order and when one ended, so a click on Stop could reach another process. An ended process is marked **Ended**; new
  ones are shown when you open the list again. **Force Stop** comes only when a process still runs a few seconds after Stop, so a double
  click on Stop does not kill it.
- Kept instructions: while the pane's agent works, `cmds queue list` and the stall notice say so, also when a schedule run waits
  for the same pane (#1402). They named the schedule run, and the queue looked stuck.

## [0.180.0] - 2026-12-29
Mac only; no iPhone/iPad release.

### Added

- Browser: for a page that asks for your password again ("Confirm your password"), you can allow cmds once to answer it without asking you
  each time (#1342): one address, account and login profile, for the workspaces named in the question. It is off until you allow a page with Touch ID or your Mac's password (key
  button › Confirm Password Without Asking…). Agents of these workspaces, and programs that can control cmds, then get past that page without you, and on to the payments or settings behind it; cmds never gives them the password. It stops after one try that does not get through. When it
  cannot tell, it sends the password again the next time it is asked, an hour later at the earliest, and stops after three such tries in a row, counting the
  first. It needs a login profile of its own and does not work for Amazon and Google. Settings › Browser › Password Confirmations Without Asking…
  lists the pages, to take each back; what a site has already let through stays open until it asks again. New command: `cmds browser sign-in`.
- Edit › Find › Find in Project (⌥⇧⌘F): the files of the pane's git repository by name, and the lines that contain a text. Return
  shows the file at that line in a preview (#1368).
- Workspace › Run Check (⌃⌘R) runs one command you set for the workspace, such as its tests, in a tab of its own. The tab and the sidebar
  show whether it passed or failed (#1369).
- Previews: a diff of more than one file starts with a list of the files and their added and removed lines, which leads to each file.
  ⌘F searches Markdown, diffs, text and issues in a preview pane (#1367).

### Changed

- While cmds signs in for an agent, some dialogs of the page are shown without their text, and some windows that the page opens are closed (#1342).

### Fixed

- Leftover Processes in the sidebar's footer: after it was opened once, cmds went on building its list anew at every scan until it was quit. Now only while it is
  open, and Stop buttons stay as they are when the memory of a process changes and the order of the list does not (#1155).
- On a very busy Mac, showing a terminal again no longer waits for its picture (#1155); that once held up all of cmds for 17 seconds.
  The terminal may be empty for a moment instead, until its picture is ready.
- When it quits, cmds no longer asks Xcode for the running simulators if it started none, which took 0.5 to 3.6 seconds at the quits we measured, and no
  longer changes the closed Dashboard (#1155). On a very busy Mac quitting can still take long.
- Browser: while you type in a field of a browser pane, such as the address field or Find in Page, or in the find field of a preview, the keyboard stays there when
  the layout changes, for example when an agent opens a pane beside it, or when you go to another tab and back (#1374). The rest
  of the letters went to the page.
- Send Feedback: when GitHub refuses what the GitHub CLI sends, for example because its token may not create issues, the window
  offers **Continue in Browser** (#1375).
- cmds writes its session, the recent agent sessions and the turn log in the background, so a slow or full disk does not hold up
  typing (#1362). A write that failed is tried again, and a file that did not change is not written again.

## [0.179.1] - 2026-12-29
Mac only; no iPhone/iPad release.

### Fixed

- Schedules and the queue (#1395): a long text for Claude Code with exactly one line break is now sent. Claude Code shows it
  shortened, as "+1 line", which cmds took for something you typed, so the text stayed in the input box. When cmds does not
  press Return because the input box changed or someone typed there, the schedule's reason now also says that what cmds pasted
  may still be in the box.
- A question that cmds shows while its window is closed or hidden no longer makes agents and the `cmds` command wait until you
  answer it (#1398). One example is the question whether to turn off Keep Awake With Lid Closed when the Mac goes on battery.

## [0.179.0] - 2026-12-29
Mac only; no iPhone/iPad release.

### Added

- ⌘-click on `path:line` or `path:line:column` in a terminal opens the file at that line, marked (#1359); the line was ignored. In
  Settings › General, **Open texts in** chooses the editor for a preview's Open button, which then opens the file at that line.
- Window › Permission Questions (#1363): what Claude Code asked permission for most in the last 7 days. For certain exact
  commands that read, test or build, you can copy a rule or add it to Claude Code's allow list after seeing the line, the
  file, and that a test, a build or git can start other programs. cmds never answers a question itself, and no rule can be added
  through its command line tool, its socket or MCP. The list stays on your Mac: the tool, the program, the account's folder, and the command where a rule is possible.
- Workspace › Show Changes Since the Last Prompt (#1366): only what changed in the project since you last sent a prompt to Claude
  Code, committed or not, whoever changed it.
- Help › What the Marks Mean (#1364): every state's mark and word on one page.
- Short rows in the sidebar (#1365): name, state and branch, so that about 13 workspaces fit in a window 800 points high at the
  usual text size. The selected workspace keeps its full row; point at another one to see the rest. A question, a failure, a lost connection
  and files changed in two worktrees are never left out, unless you turned that part off. New installations start with short rows. After an
  update your rows stay as they were: turn short rows on with View › Short Rows in the Sidebar, or in Settings › Sidebar.

### Changed

- Among the marks of a state, orange now means one thing only: an agent waits for your answer (#1364). A failure is red, finished work green and a notice
  blue, each with its own shape, in the sidebar, the tabs, the rings, the menu bar, the widget, the dashboard and on the phone (which
  needs its next version). Only a question's ring pulses. Uncommitted changes and running checks are grey. The number on the menu bar
  icon and in the widget counts questions only. The words for the states are the same in all these places. `agent.overview` and `list_agents` have the new
  states `failed` and `notice`.
- Login Profiles (#1344): the question before removing a profile says that it cannot be undone, which websites have data in it and
  which workspaces open their new browser panes in it. Return no longer removes the profile.
- An agent's question stays marked until you answer it, the agent goes on or ends, or you clear the notification (#1358); looking at
  the pane was enough to lose it. ⇧⌘U (now **Jump to Next Attention**) goes to questions first, the oldest first, then to failures,
  finished work and other notices, one per press. In the API, `PaneInfo` has the kind as `attentionKind`.
- After a start, *Resume Agent Sessions on Launch: Always* starts two agents at a time instead of all at once, the panes you see
  first (#1357): with many panes the Mac was slow for a while. A session you resume yourself does not wait.
- A click on a workspace that is shown already no longer moves the keyboard to its pane that asks you something (#1355): hardly
  anything on the screen changed, so the next Return could have answered the question. ⇧⌘U goes to the oldest question.

### Fixed

- Browser: on a very busy Mac, short sign-ins (those that end when the browser quits) could still be gone after an update of cmds.
  While cmds quits to install an update, it now keeps WebKit from slowing down and waits up to 20 seconds for the sign-ins, instead of 8
  (still 8 when you log out or shut down). After the update it puts them back all at once. Usually keeping them takes less than a second.
  What happens at the quit counts from the update after this one: in this one, the cmds that quits is still the old version (#1392).
- Find in All Terminals and `cmds read --scrollback` read only the lines they need from the end of a terminal's history (#1361). They
  read all of it before, which held up cmds for terminals with a long history.
- macOS's administrator password dialog no longer stops all of cmds until you answer it (#1360): Keep Awake With Lid Closed and
  Install Command Line Tool…. Only the dialog that puts sleep back when cmds quits is still waited for.
- A Claude Code session started in your home folder comes back after a restart (#1345). Claude Code asks at every start whether to trust
  the home folder, and ended when nobody answered. The session is now resumed in the folder it worked in last. A trust question for
  another folder is shown as a question, and when Claude Code ends before the session is back, the pane offers it again.

## [0.178.0] - 2026-12-28
Mac only; no iPhone/iPad release.

### Changed

- Browser: while an agent signs in with a saved password (`browser_sign_in`), the checks of where the form goes now also run in cmds
  itself, not only in the page. What cmds cannot prevent stays the same; the guide lists it.

### Fixed

- Browser: on a very busy Mac, short sign-ins (those that end when the browser quits) could be gone after an update of cmds. When cmds
  quits to install an update, it now takes up to 8 seconds to keep them, instead of 3. Usually it takes less than a second (#1392).

## [0.177.0] - 2026-12-28
Mac only; no iPhone/iPad release.

### Changed

- MCP: `notify_user` with `show_pane` (pointing you to another pane) now works only for an agent that runs directly in its
  pane's terminal, not inside tmux, screen or zellij (#1389).

### Fixed

- In terminals, the chat's message box and the files pane, pressing a shortcut could stop all of cmds for a moment: macOS
  may ask then whether Paste is possible, and cmds read the clipboard's contents for the answer, waiting for the program
  that owns them. Now cmds looks only at what kind of contents there is. Pasting itself still reads them.
- Claude accounts: pressing the button of an earlier limit notification could stop a switch that was already quitting Claude
  Code. Now the switch goes on (#1389).
- When you click a notification whose pane has been closed, or one from before cmds restarted, cmds now tells you that the
  pane was closed or not found. Before, it only showed the pane you used last, without a word (#1389).
- Browser (#1373): an agent's sign-in with a saved password (`browser_sign_in`) recognizes more pages that are about something other
  than signing in, and refuses them. On such a page, a button that says more than that it signs in, such as "Sign in to continue", is
  not enough; the reason that the agent gets now says so. The form is handled more strictly.
- Browser (#1349): a short sign-in (one that ends when the browser quits) was dropped 7 days after it was first carried over, even if
  you had signed in again since. Now a cookie's 7 days start anew when the site gives it another value, so a sign-in that the site
  keeps renewing can last longer than 7 days. A site is still kept as a whole or not at all, and ends with its oldest short cookie.
- Docs (#1351): the guide now says what cmds checks about where a password goes, namely the destination that the form names, and what it cannot
  prevent.
- Browser: a correction about agents signing in with a saved password (`browser_sign_in`). On some rare kinds of pages, versions up to
  0.176.0 could put the password in the page's address (URL) or send it to another site. The notes of 0.174.1 said that the address
  problem was fixed, but that fix covered only some of the cases. 0.177.0 covers more of these cases, but not all of them.
  - This concerns you only if you allowed an agent to sign in this way with 0.176.0 or earlier. If you still use such a version, update to
    the latest version.
  - If you then saw your password in a page's address, or came to a site you do not know, change that password on the site you signed in to
    and on every other site where you use it. You may not have noticed anything, so if you are not sure, change it too. The file
    `~/Library/Application Support/cmds/signins.log` lists the time and site of each such request; look at the lines with "refused" too.
  - What cmds cannot stop: a page's own script can read what is typed into the page, or send the form by itself, to any address. Allow a
    sign-in only on a site you trust.
  - We have received no reports of this on GitHub.

## [0.176.0] - 2026-12-28
Mac only; no iPhone/iPad release.

### Added

- MCP: an agent can point you to another pane. `notify_user` takes `show_pane`: the notification names the asking agent's
  workspace and says which pane to look at (its workspace and id). Only your click on it shows that pane (#1385).
- `cmds focus --pane P` works like `cmds focus P` (#1385).

### Fixed

- Claude accounts: when the next free account cannot go on with the conversation without a question ("This session belongs to
  another account"), or cannot reach it, cmds offers a later account that can. When none can, it says why instead of asking
  "Continue with …?". If the reason is that question, it also offers to continue when the limit resets. `cmds accounts
  switch` without `--to` chooses the same way (#1385).
- **Switch automatically** still moves only to the next free account. It never passes one over by itself: when the session
  cannot go on there, you get an offer of another account or the reason (#1385).
- The limit notification's button continues only with the account that the notification named. When the offer has changed
  since, the pane's bar shows the new one (#1385).
- Tiled view: with all workspaces side by side, renaming, moving, grouping or collapsing no longer switches you to another
  workspace, nor moves the keyboard there. Of the changes to the sidebar's rows, only text you type into its filter does
  (#1385).
- Sidebar: while you type in the filter, the keyboard stays there when the shown workspace no longer matches in the tiled
  view, or when a pane or workspace is closed from elsewhere. Before, the next letters went into a terminal (#1385).
- Tiled view: closing one of two tiled workspaces shows the other one, not one that was not on screen (#1385).

## [0.175.0] - 2026-12-27
Mac only; no iPhone/iPad release.

### Added

- MCP: `move_workspace` and `rename_workspace` move a workspace in the sidebar and rename it, for agents that put your
  workspaces in order when you ask. A rename that would make a schedule miss its workspace is refused (#1384).

### Changed

- MCP: `list_workspaces` shows each workspace's terminal panes with their agent and account, so that two workspaces in the
  same folder can be told apart; `group` lists one group only, `tags` adds the panes' tags (#1384).
- MCP: `list_schedules` lists the schedules that are on and says how many are off; `all` lists those too, `group` and `pane`
  only those of a sidebar group or a pane (#1384).

## [0.174.2] - 2026-12-27
Mac only; no iPhone/iPad release.

### Fixed

- Browser: which pages an agent's sign-in with a saved password (`browser_sign_in`) fills in (#1350).

## [0.174.1] - 2026-12-27
Mac only; no iPhone/iPad release.

### Fixed

- Browser: the way an agent's sign-in with a saved password (`browser_sign_in`) handles a page's form. Even after the fix in
  0.173.2, versions up to 0.174.0 could send the password in the page's address (URL) when an agent signed in with a saved
  password (`browser_sign_in`) on certain rare kinds of pages; this is fixed in 0.174.1. Correction: 0.174.1 fixed only some of the cases; see 0.177.0. If you have seen your password in a
  page's address, change it on that site and on every other site where you use it.

## [0.174.0] - 2026-12-27
Mac only; no iPhone/iPad release.

### Added

- Help › Send Feedback… (#1352, ⌥⌘/): tell us from inside cmds what is broken, hard to use or missing. It becomes a public issue in
  cmds' repository, sent from your own GitHub account through the GitHub CLI, or in your browser without it. The whole text is
  shown before it is sent, similar open issues are listed, and you can add your text to one of them. What cannot be sent is kept on
  your Mac. Nothing you write leaves your Mac until you press the button ([guide](docs/guide/feedback.md)).
- cmds notes in `hangs/hangs.log` in its support folder when it did not answer for half a second or more (#1353): when, how long,
  which of its own tasks took most of that time (if known), whether cmds was in front, the number of panes with an agent, and how
  busy the Mac was. Waiting for you in a dialog does not count. The log holds no title, path, command or text of a pane. Each hour
  with cmds in front also gets one line: how long it was in front, and the number and length of the stalls. From 5 seconds on,
  macOS's `sample` tool also records which functions of cmds were running, in a file beside the log (at most once in 10 minutes). It
  can contain the paths of cmds and of libraries. cmds sends none of this anywhere.

### Changed

- Sidebar (#1356): a click on the number of changes shows that workspace and its uncommitted changes, and a click on the pull
  request opens its page in your browser. Both stay visible beside a long branch name. **Show Changes**, the comparison with the base
  branch, is now also in the Workspace menu, in the command palette and, for a terminal pane, in the title bar.
- A click on a workspace in the sidebar goes to its pane that asks you something, not to the pane used last (#1355). ⌘1–9 shows the
  workspace as before; pressed again, it goes to that pane too.

### Fixed

- Preview (#1354): a TypeScript file (`.ts`, `.mts`) opens as source with line numbers when it contains text. macOS declares these names as video types, so it
  opened in the video player. A real MPEG-TS or AVCHD video still plays.

## [0.173.3] - 2026-12-26
Mac only; no iPhone/iPad release.

### Fixed

- Browser (#1348): when you allowed an agent to sign in with a saved password (`browser_sign_in`), cmds also pressed buttons that
  say only "Confirm" or "Continue", because many sign-ins have one. On a page about deleting an account, paying or changing
  something, that could have confirmed it. With such a button, or none, cmds now reads the page's title, its headings and the text
  around the form, and refuses the pages it recognizes, in English and Japanese. It can miss an unusual wording, so the sheet that
  asks you now names the page's title and the button: read both, and look at the page, before you allow it. cmds also sends nothing
  when such a button's text, the page's address or the address its form sends to has changed since you were asked.
  A usual sign-in with a button such as "Continue" or "Sign in to continue" can now be refused too, when words about deleting,
  paying or changing something are on the page. Sign in there yourself.
- Browser (#1348): when cmds stops a sign-in after it filled in the password, it now empties the password fields first and only then
  restores the page's form. Before, a page that sent its form at that moment could put the password in its address.

## [0.173.2] - 2026-12-26
Mac only; no iPhone/iPad release.

### Fixed

- Browser (#1343): when an agent signed in with a saved password (`browser_sign_in`), some pages could send the password in
  the page's address, and cmds could press the wrong button. cmds now sends nothing in these cases. It also refuses pages
  that ask for a new password and forms that would send the password to another site. If the page has not moved on after 10
  seconds, the password is taken out of its field. Until then, cmds refuses agents' calls that read the pane or act in it; a
  script already put into the page can still read the field.
- Browser (#1343): filling in a saved password yourself no longer puts the user name into a search box.

## [0.173.1] - 2026-12-26
Mac only; no iPhone/iPad release.

### Fixed

- Browser (#1338): after an update of cmds, some sites could sign you out, or treat you as signed in while their pages did not work:
  cmds carried over only the part of a short sign-in that is sent over https alone. Now a site's short sign-ins, also those it
  sends without https, are carried over together or, when one of them cannot be, not at all. This also applies if you chose to
  keep them whenever cmds quits.
  **When you update to this version from 0.172.2 or 0.173.0, the problem can still happen once**, because the version that quits
  saves the sign-ins. If a site takes you for signed in but does not work, or still does not work after you sign in again, sign
  out there first, then sign in: we expect that to fix it.
- Browser (#1335): note no longer counts as signed in for a visitor who is not. note sets the cookie that cmds looked for on every
  visit, so a pane could say "note is signed in here", or offer a login profile where it was signed out, and agents got the
  same wrong warning. cmds now says nothing about note's sign-in, even when you are signed in. In the shared data, check the
  account before you or an agent posts there. Your sign-in to note itself was never affected.

## [0.173.0] - 2026-12-26
Mac only; no iPhone/iPad release.

### Added

- Browser (#1331): pages with **temporary** data, for a look as a first-time or signed-out visitor: signed in nowhere, not listed
  as a login profile, gone when the last pane using it closes. In the person menu of a browser pane, `cmds browser open
  --temporary`, `cmds browser profile --temporary`, and `temporary` in the MCP tools `browser_open` and `browser_profile`.

### Changed

- Agents no longer leave a login profile behind for every check (#1331): `browser_open` and `browser_profile` refuse a name no
  profile has, and say what to do instead, unless the agent asks for a new one (`newProfile`). `cmds browser open --profile` and
  `cmds browser profile` still make it, and now say so. Existing profiles and their sign-ins stay as they are.

## [0.172.2] - 2026-12-26
Mac only; no iPhone/iPad release.

### Added

- Browser (#1314): when a site such as X or GitHub is signed out in a pane's login profile but signed in in another one, the pane
  says which and offers to switch. Agents are only told to ask you.
- When cmds has not found an agent's input box for 3 minutes and text waits for it, the pane says so, with how many queued
  instructions wait, and one notification tells you to check the pane (#1320). Before, only `cmds queue list` gave the reason.

### Fixed

- Browser (#1314): most sign-ins that a site keeps only until the browser quits survive the restart of a cmds update, for up
  to 7 days (not those that a site also sends without https). In Settings › Browser › Keep short sign-ins you can also keep
  them whenever cmds quits (less safe, off at first), or never. The update to this version itself does not keep them yet: the
  version before has to do it, so it works from the next update on.
- Browser (#1325): removing a login profile no longer ends cmds when no browser pane was opened since cmds started.

## [0.172.1] - 2026-12-25

### Added

- `cmds read --json` tells what a pane's input shows (`input.state`: empty, a pale suggestion, text not sent, a question, a dialog)
  and whether a person is typing there, so no script has to type something to find out. `cmds send --if-empty` and
  `terminal_send` with `if_empty` type only into an empty input (#1305).

### Changed

- `cmds send` and `terminal_send` type nothing while an input method is converting text in the pane, or while the agent there
  shows a question or a dialog (#1305). `cmds send` then exits 4 and says why ("not typed (question): …"). A script that answers a
  question for a person needs a new option. Before: `cmds send --pane p3 1`. Now: `cmds send --pane p3 --answer 1`. Only a
  person's terminal may use `--answer`: a script that an agent runs is still refused. Otherwise, sending to a shell or a running
  program works as before, also in several parts. One exception: send a numbered list for Codex or Antigravity in one go, with
  `--enter`.
- `cmds queue add` refuses a pane where `ssh` runs, and says so: such an instruction waited without an end (#1305).

### Fixed

- Terminal (#1315): 0.172.0 lacked files that the terminal needs: shell integration, terminfo and themes. Because of this,
  `cmds wait` did not notice the end of a command, commands added with `cmds queue add --shell` did not run, a split did not
  open in the folder of the pane beside it, no notice appeared when a long command ended, and the themes that come with cmds
  could not be used. This is fixed. 0.171.2 does not have these problems.
- Chat (#1280): cmds no longer stops for seconds in long conversations, however far back you went: each message is laid out by
  itself, 60 are made at a time and up to 180 kept, also when you come back to a chat, change its text size or many messages come at once.
  Page Up at the oldest message shown goes on into the earlier ones.
- Chat (#1297): a chat at its newest message stays there when its pane is split or resized.
- Isolated instances (`CMDS_SUPPORT_DIR`, #1298) leave more of the cmds in use alone: they count their workspaces and
  panes for themselves, an update test puts back the time of the last update check, and choices such as the last SSH host
  are their own.
- On a Mac under heavy load cmds is less likely to freeze for long when macOS is slow to tell how another program was started (#1291): it
  goes on after half a second, and reads what a session needs for resuming beside its windows. Once it took 45 seconds.
- The same limit holds for the list of programs on a terminal (#1301), which cmds reads before it types into a pane by
  itself. It is one question to macOS now, not one for each program on the Mac. When macOS is too slow to tell whether an
  agent sends a text into a question, `cmds send` types nothing and exits 4 ("not typed (late): …").
- A schedule run, or a queued line that is already in the input box, no longer ends because macOS was slow once to tell what
  runs in the pane (#1311): cmds looks again for up to a minute. An account switch no longer says then that Claude Code did not
  quit, and `cmds team answer` does not stop halfway (#1312).
- Browser (#1286): while an agent's call waits for a page or for you to point at something, takes a picture or runs a script,
  however long, cmds does not offer to save a password in that pane, the key button fills no saved one, and a page's passkey
  request is refused. Before, only the first 20 seconds counted.
- Browser (#1306): a damaged list of login profiles is moved aside and kept (`browser-profile-stores.json.corrupt-<time>`), and
  one that cannot be read is left as it is; profiles cannot be renamed or removed until it can. Before, cmds took it for empty
  and wrote over it, and which sign-ins belong to a renamed profile was lost. A renamed profile still starts signed out until
  the list is put back.

## [0.172.0] - 2026-12-25

### Added

- iPhone chat (#1282; the field comes with the next iPhone version): a question of Claude Code that takes an answer in your own words has a field for it under its choices.
  The Mac needs this version for it.
- iPhone chat (#1283; comes with the next iPhone version, not with a Mac release): VoiceOver says whether a tool is running, done or failed, how many lines an edit changed, that a result
  is shortened, and when a message was written.
- Settings › General › Main window (#1106): the main window can be light, or follow the system. It stays dark unless you choose
  otherwise. Terminals take their side of `theme = light:NAME,dark:NAME` with it.

### Fixed

- Terminals (#1290): a pane whose command has ended keeps its output also after the terminal font was changed in Settings while
  the command ran. Before, the pane closed with the command.
- Chat (#1280): cmds stops for a shorter time in long conversations. About 400 messages are drawn at a time; Show Later, and
  Find, go on to the newer ones. In a very long conversation (over a thousand messages) it can still stop for a few seconds,
  rarely for more than ten.
- iPhone chat (#1281; comes with the next iPhone version, not with a Mac release): when the Mac does not answer a message within 30 seconds, the chat says so and puts the message back in
  the box, instead of waiting without an end. If the answer comes later after all, the message leaves the box again, or
  the chat says it was sent when you have changed it meanwhile.

## [0.171.2] - 2026-12-24

### Changed

- Less work while nothing happens (#1155): listing the workspaces looks at each pane's program once, and answers to scripts
  and agents are written in one pass: about half the processor time for each listing.

### Fixed

- Terminals (#1288): with a theme for each appearance in the Ghostty config (`theme = light:NAME,dark:NAME`), a new terminal
  runs its command and has cmds' variables again. Since 0.169.0 it started a plain shell instead: SSH panes, commands given to
  `cmds new` and agents' reports to their pane did not work.
- Browser (#1274): with several devices side by side, an agent's snapshot of a page whose window is covered no longer waits
  for ever: every device keeps drawing for it, not only the first. A page is given time to draw before an agent's first look
  also when its window was covered or the iPhone's picture of it was just being taken. A pane closed while an agent's call
  waits for its page no longer leaves an invisible window behind.
- Files and terminals (#1274): a question from a pane whose workspace is not shown (a name conflict, a program that asks for
  the clipboard) is asked in the main window, with the workspace's name. Before, it stopped every terminal and agent until it
  was answered or, beside a page an agent works on, opened where nobody could see it.

## [0.171.1] - 2026-12-24

### Fixed

- Browser (#1270, #1273): a page an agent works on keeps drawing after you show its workspace and leave it again, during the
  agent's call and for 20 seconds after it. Before, it stood still, and waiting for something on the page could time out.
- Browser (#1273): while an agent works on a page in a tab that is not in front, a click elsewhere in the window can no longer
  bring that tab to the front, and moving the focus or dropping a pane no longer takes it for one on screen.

## [0.171.0] - 2026-12-24

### Changed

- Menu bar item (#1236): the arc around the blue number stands still while the menu is closed and turns as before while it
  is open, so macOS no longer draws the item again every second while agents work. Settings › Menu Bar says so under
  **Animate while agents work**. The numbers, the red dot and the assistant's dot are as before.
- Queue and schedules (#1264): when a question, a dialog, typed text or a limit has kept an instruction or a scheduled
  prompt waiting for 15 seconds, cmds reads the pane's screen every 2 seconds instead of about 3 times a second (for a
  queued instruction also when another program is in front). The same for a schedule while the agent reports work, and for
  both while a subagent runs. When the agent reports a change cmds looks at once; otherwise the text can be typed up to 2
  seconds later than before.
- Reading a pane's screen (#1267) costs less: the check for a line break in each row looks at the bytes instead of running
  a general text search, and the search for the agent's input box passes over most rows without a regular expression. The
  text read and the box found are the same.

### Added

- iPhone app (#1263; comes with the next iPhone version, not with a Mac release): where the system says it is required (on
  iOS 26.2 and 26.3: where it says that age features apply), the app asks for your age range at launch. It is neither
  stored nor sent, and nothing in the app changes with the answer.

## [0.170.0] - 2026-12-24

0.169.1 was prepared but not released; its changes are in this version.

### Changed

- Menu bar item (#1221): while agents work and the menu is closed, the arc around the number moves on by one step a
  second. It moved about 7 times a second with cmds in front and 3 times behind other apps, and macOS draws the whole
  item again for each step. With the menu open it turns as before, and so it
  does while the assistant listens. Measured with optimised Debug builds on a test instance
  with 6 working agents (medians of three 7-second runs, this Mac busy with other builds): the app's CPU 11.6 % in front
  and 6.3 % behind → 2.4 %; 0.7 % with the arc still.
- Settings › Agents › Orchestration › **Compact automatically** (#1211) says that you normally do not need it, as Claude
  Code and Codex compact by themselves, and links to their pages. It stays off by default. If you turned it on, it stays
  on; since 0.169.0 it stops after 3 tries that did not bring the context down (#1209). The mark and the notice at the
  threshold (80%) stay as they are.
- Socket API and MCP (#1223): a result becomes the reply's JSON value directly. It was written as JSON text and read back
  first, on the main thread. In a small optimised program, a list of 9 workspaces with 18 panes takes 0.11 ms instead of
  0.94 ms for this step; the replies are the same.
- Queue (#1225): while an instruction waits for a Claude Code or Codex that reports it is working, cmds looks at the pane
  every 2 seconds instead of about 3 times a second. When the work ends it looks at once, as before; as it counts from
  there how long the screen has been still, the text can be typed up to 2 seconds later than before.
- Team board (#1227): a pane's state, error and last reply are worked out again only when its screen or something else
  they depend on has changed, not every 3 seconds. The board shows the same.

### Fixed

- Claude accounts (#1216): a limit message left on the screen of an idle pane was taken for a new limit after 5 hours, and
  its "resets 3pm" for tomorrow's 3 pm: cmds then showed the account as limited, offered another account (or switched to
  it, with automatic switching) and held the pane's queue. A line already handled now counts again only when
  its limit is over and Claude Code shows it once more. The same for the old messages a resumed session shows again.
- Resume Always (#1217): an agent whose shell is cut off again and again is resumed by itself 3 times in a row, then only
  offered, with a notification.
- Previews (#1209): a file that is there but cannot be read was loaded again every second.
- Subagent cards and the title bar's buttons (#1219) log fewer conflicting layout constraints while they have no width.
- Assistant (#1232): a microphone that kept stopping every few seconds was started again without an end, and one that
  stopped more often was left off without a word. After 5 restarts in 10 seconds, or 10 in a row less than a minute apart,
  the assistant pauses and Settings › Assistant says why. Resume works after a microphone that could not be started, and
  the reason goes away with it.
- S3 (#1232): listing a bucket ends with an error when the server repeats a page of its list; it went on without an end.
- iPhone app (#1229; comes with the next iPhone version, not with this Mac release): a Mac that ended each connection right after the welcome was asked again twice a second, and one that
  refuses to send earlier output every few seconds; both waits now grow (to 30 seconds and a minute).
- Waits without an end (#1229, all places in the code that act later or again are now looked at one by one):
  - Converting a GIF in the video editor could wait forever after the writer failed (a full disk), and later exports with it.
  - The energy saver tried to shut down an idle device again every 20 minutes when that kept failing: now 3 times.
  - A timer went on after the video editor closed while an export was starting, and after the last SSH files connection.
  - An agent's resume that waits for a prompt is looked at every 2 seconds after the first minute (every 0.4 before).
- Browser panes (#1230): a page that opened itself in a new window or tab when it loaded could go on without an end. After 10
  in a row without a click or key in the page, cmds opens no more and says so in the pane; a click allows them again. Links to other apps
  (`mailto:`) that a page follows by itself count too.

## [0.169.0] - 2026-12-23

### Changed

- Sidebar (#1185): the tooltip on a workspace's agent lines (every agent's figures and the account's limits) is made
  when it is about to show, instead of again with every status report. It says the same as before.
  Measured with Debug builds (optimised) on a test instance with 20 workspaces, each with an agent reporting once a
  second (medians of three 60-second runs, the builds alternated, range in brackets; this Mac was busy with other
  builds, which the ranges show): the app's CPU 3.5 % → 3.0 % (3.3–3.6 → 2.7–3.2), bringing the sidebar's rows up to
  date 502 ms → 167 ms a minute (202–927 → 118–822).

### Fixed

- Loops without an end (#1209):
  - **Reload on File Changes** no longer reloads a page forever when the server writes a file into the watched folder
    with each request: it stops after 5 reloads in a row (or 30 in 10 minutes, or 100 while nobody uses the Mac), says so on
    the button, still reloads (twice at most) when the files have been quiet for 10 seconds, and goes on with later changes.
  - The **responsive view** no longer sends its frames back and forth when a page redirects by size a while after
    loading, and a page whose web process ends again and again (twice within a minute, or 3 times in a row) is
    not reloaded again until you press Reload.
  - **Compact automatically** gives up after 3 compactions that did not bring the context down (before:
    one every 2 hours, without an end).
  - **Carry on after API and network errors** sends at most 6 lines in a row in a long outage (before: 3 an hour,
    without an end).
  - **Chat view**: a table that fits only while no scroll bar takes room (System Settings › Appearance › Show scroll bars:
    Always, or a mouse) is no longer drawn again and again.
  - A queued instruction whose Return was pressed just before cmds quit is not typed a second time after the restart.
  - An agent whose own work restarts cmds is told to continue after 3 restarts in a row at most, then you are notified.
  - An account switch that waits while another program is in front of the pane gives up after 10 minutes.
- Terminal (#1198): with a theme for each appearance in the Ghostty config (`theme = light:NAME,dark:NAME`), terminals
  have the dark one, as cmds' window is always dark. They always had the light one. A program that asks for the
  appearance is told "dark" from the start.

## [0.168.0] - 2026-12-22

### Changed

- Claude limits (#1179): looking for limit messages on the screens of Claude Code panes, every 2 seconds while agents
  work, takes much less of the app's main thread. A screen is read in one go instead of row by row where that gives
  the same answer, and each pane remembers the lines it already checked, so only new lines are looked at. The same
  messages are found at the same time as before. Measured with Debug builds (optimised) on a test instance with 20
  workspaces, each with a stand-in agent printing a working line 4 times a second (medians of three 60-second runs,
  the builds alternated, range in brackets; this Mac was busy with other builds, which the ranges show): per scan,
  6.3 ms → 2.4 ms (5.3–12.8 → 1.7–3.1) when the screens never mention a limit, and 47 ms → 14 ms (21–139 → 5.6–38)
  when they show lines with the word "limit" in them (code, tool output), which before put all of the last 40 lines
  through the limit patterns on every scan.
- Agent activity (#1173): a busy agent's animated title and its status reports take less of the app's main
  thread. Measured with Debug builds on a test instance with 9 workspaces, 19 panes and 6 agents reporting once a
  second with an animated title (medians of three 60-second runs): main thread busy 1.14 % → 0.78 %, main-thread
  work per report 0.34 ms → 0.30 ms.
- Background scan (#1172): the scan behind the sidebar (every 2 seconds while an agent works) looks at a folder's
  branch again only when its `.git` files change, instead of reading them every time. Checked side by side with the
  old reading through branch switches, a detached head, new and removed worktrees and a deleted folder: the same
  branches and folders. Measured with Debug builds on a test instance with 10 workspace folders: 0.02–0.03 ms per
  folder instead of 0.2–0.3 ms; cmds's CPU changed by less than the run-to-run spread.
- Sidebar (#1170): an agent starting or finishing work no longer rebuilds every row of the sidebar. Changes are
  batched per turn of the event loop, only the rows that changed get the costlier work, and a row sets only the
  text, colours and tooltips that differ. While the window is covered or minimized the rows and the footer wait
  (the selection still follows) and catch up as soon as it shows. In off-screen comparisons the sidebar draws the
  same as before in Light and Dark. Measured on a test instance with 9 workspaces, 19 panes and 6 agents changing
  state about 6 times a second: the sidebar's main-thread work per change went from about 3.8 ms to 0.3 ms with the
  window in view and to almost nothing while covered; the app's main thread was busy 2.5 % instead of 5.2 % (1.1 %
  instead of 5.2 % while covered), and its CPU went from about 7 % to 5.5 % (3.3 % while covered).
- Memory (#1171): terminal panes in workspaces you have not opened since cmds started (restored at launch, opened
  in the background, a tab behind another) no longer keep drawing and no longer hold graphics memory; they draw when
  you first show them. Measured with Debug builds on a test instance with 19 terminals in 9 workspaces, right after a
  restart that restored them: memory 666 MB before, 233 MB after (graphics surfaces 413 MB → 39 MB). Once every
  workspace has been shown, memory is about the same as before (220 → 241 MB in the same test). With four of those
  terminals printing all the time in unopened workspaces, cmds's CPU went from about 2.3 % to 0.6 %. Showing a
  workspace takes about 3 ms more per terminal for its first picture (a two-terminal workspace: 23 ms → 29 ms in the
  median); at most four terminals are drawn that way at once, the others draw a moment later as before.

### Fixed

- Terminals (#1175): terminals in workspaces you have not opened since cmds started (restored at launch, opened in
  the background) and tabs behind other tabs now have the width and height they will have when you show them. Before,
  they used a small default size (about 49 columns by 17 rows) until first shown, so programs and agents started there
  wrapped their output at that width and redrew when you opened the workspace. Changing the window size or the
  sidebar width while a workspace is not shown now updates its terminals too (once, about 0.2 seconds after the
  change ends), so they no longer change size when you switch to it, also when only one of the two workspaces shows
  subagent cards under its terminals.
- Terminals (#1171): showing a workspace, a split, zoom, a tab change, or moving or closing a pane no longer leaves
  its terminals empty for a moment before they draw, for up to four terminals at a time; when more appear at once
  (the tiled view), the others still show empty for a moment. A terminal first shows the screen it last drew, then updates:
  that can be an empty screen for a pane never shown since launch, or older text for a pane that printed while
  hidden. After a font or text size change, or on a screen with another scale, it waits for its new picture instead.
- Codex (#1162): a Codex approval request or finished turn that came right after Codex started, or right after
  `/new`, before cmds had seen that Codex, was lost: no "needs you" banner, sound or dock badge. cmds now holds such
  an event for up to 10 seconds and shows it on the right pane as soon as it finds that Codex, usually within
  2 seconds. It never goes to a Codex started after the event, and a request you already answered does not notify.

## [0.167.0] - 2026-12-21

### Changed

- Agent status reports (#1165): cmds does less with each status-line report, which Claude Code sends about once a
  second for every agent. Reports from SSH panes are read once instead of twice, and a local report is decoded
  directly. The account a pane's report names, and that account's folder, are looked up again only when they change.
  Rows, notifications, resume data and the phone show the same as before. Measured on a test instance with 20
  agents reporting every second through their accounts: about 0.85 ms of main-thread work per report before and
  about 0.4 ms after. The app's CPU went from about 3.3 % to 2.9 %.

### Fixed

- Isolated test instances (#1163): an instance started with its own support folder (`CMDS_SUPPORT_DIR`) no longer
  saves the position and size of the Dashboard, Agent Turns and Schedules windows, or the Schedules table columns,
  into the app's shared settings, and opens these windows centred; a test that moves one of these windows no longer
  moves it for the next normal launch. Normal launches keep their saved window positions.

## [0.166.0] - 2026-12-21

### Changed

- Dashboard (#1152): the dashboard is now where you manage all workspaces; it shows in the Dashboard window and in
  the console's Overview.
  - Every workspace in the sidebar's order, under its group (the ones outside a group under "Not in a Group"), as one
    card: its folder or SSH host, its panes, its … menu (go to, rename, move to a group, start Claude Code or Codex,
    close; also as VoiceOver actions on its name) and its agents, one short row each (state, account, cost, for how
    long, the question or last line, a thin context bar; the ones that need you first; Stop while one works).
  - Without agents, a card says what runs in its terminals. A workspace with an agent that needs you is framed in
    red and says how many.
  - Cards share columns across groups, each in the shortest one, so short cards leave no holes.
  - Recently closed workspaces follow, with Reopen.
  - The console's separate Workspaces tab is gone (a console left on it opens on the Overview).
- Menu bar item (#1157): the spinner and the assistant's pulse cost much less while agents work. Each frame of the
  icon is drawn once and reused (drawn again when the counts, the menu bar's look or the accent colour change), one
  timer runs both animations, and while cmds is behind other apps the arc turns at the same speed in half as many
  steps. Measured on a test instance with one agent working: roughly 16 % CPU before, roughly 13 % with cmds in front
  and roughly 7 % behind other apps; the icon looks the same.
- Sidebar (#1158): cmds does less while nobody looks at it. The working pulse and the sliding progress bar rest while
  the window is covered or cmds is in the background (the bar shows dimmed at full width), and the working spinner and a
  pane's attention ring rest while the window is covered (the row shows the working dot instead); all move again as soon
  as the window shows. Rows catch up with CPU, memory and agent figures when the window shows rather than on every
  sample while covered, and the agent and account-limit tooltips are built again only when what they say changes. When
  cmds is fully quiet and unseen (no window on screen, no agent working, no Codex, no phone or menu bar menu, no recent
  request from the `cmds` CLI, an agent's hooks or status line), ports, branches, CPU and memory refresh every 6 seconds
  instead of 2 and are read again at once when a window shows; with agents at work this rarely happens. The chat view and the usage-limit check read an agent's screen again only
  after it wrote to its terminal (and at least every 2 seconds).

### Fixed

- Dashboard and console (#1156): the console's overview no longer keeps the Mac busy while nothing changes.
  - Times show in whole minutes ("5m", "1h 5m", "< 1m", as in the Timeline tab) and change once a minute, on the
    minute: how long an agent has been in its state, since a command finished, a run failed or an order was sent,
    and until the next schedule or a limit's reset (rounded up). They no longer count the seconds, which laid the
    whole overview out again every second. A local model's "unloads in" and the schedule timeline's now mark also
    move on the minute.
  - The Mac's CPU and memory redraw only their own tile.
  - The console's hidden tabs and a collapsed console are no longer read or drawn; a tab is read again before it
    shows.
  - With 54 agents in 9 workspaces, cmds used about 13 % CPU with the console on its overview, chat or collapsed,
    and about 3 % now.

## [0.165.0] - 2026-12-21

### Fixed

- Chat view (#1028): changing the text size at the bottom of a long chat draws only the last page again (not every
  message Show Earlier had shown, then trimmed), and a resize no longer lays out every reply with code a second time
  for its hidden copy buttons. A text-size change no longer reads a reply out to VoiceOver as new.

## [0.164.0] - 2026-12-21

### Changed

- Chat view (#1028): a Claude Code command that opens a screen of its own (`/model`, `/resume`, `/config`, `/status`,
  `/mcp` and the like, without arguments) sent from the chat now shows the CLI for it instead of leaving the chat with
  "not at its prompt"; the chat comes back once the session waits at its empty prompt again.

### Added

- Chat view (#1028): right-click a message for "Copy From Here to the End" and "Copy Conversation", which copy several
  messages at once as Markdown (as Export Chat writes them, without its title); in a message's text the two items
  follow the text's own Copy and Look Up.
- Chat view (#1028): Find also counts hits in the messages behind Show Earlier ("3/12 +5": about five more there), and
  Return or ⌘G past the oldest shown hit shows those messages and goes to the next hit up, instead of wrapping to the
  newest.

### Fixed

- Chat view (#1143): a long output cut to its start and end no longer shows the raw base64 of a clipboard copy (OSC 52)
  or an inline image at the start of its kept end, no longer ends its kept start inside a link, and progress output
  (lines ended by a carriage return) no longer loses up to 2,000 more characters at the cut. Past 1,000 kept lines,
  the button reads "Show 1,000 of N Kept Lines", so it says that the middle was left out. An output ending in a CRLF
  line break is no longer counted one line too long, and an output of exactly 40 lines no longer ends in a "…"
  without a button.

## [0.163.0] - 2026-12-20

### Changed

- Chat view (#1028): a tool result or command output longer than 8,000 characters keeps its start and its end (where
  errors and results usually are) instead of only its start, with a line in between saying how many characters were
  left out; its button reads "Show N Kept Lines" instead of "Show All", since the middle is not kept. Past 1,000
  lines, Show All also shows the first and last lines with how many are not shown between them. A file change's diff over
  100,000 characters keeps its start and end the same way. Long `! command`
  output is now kept the same way instead of in full. Export Chat (4,000 characters) and the iPhone chat (2,000) also
  keep the start and the end, and the count includes what an earlier cut left out.

### Added

- Chat view (#1028): a copy button on tool results and command output (shown while the pointer is over the output;
  a Copy action for VoiceOver) copies the output without terminal codes; for a long output it says that it copies the
  start and end only.

### Fixed

- Chat view (#1028): typing after clicking or selecting text in the conversation goes to the message box instead of
  being lost, and so does ⌘V; Space with the box empty pages the conversation (⇧Space back). ⌘C, ⌘A, the arrow keys,
  Page Up / Page Down, Home, End and Esc still act on the conversation. A message being written keeps its text: the
  key goes in after the box's selection, never over it. While Claude Code asks a question, an option's number typed
  there is not moved to the box, so it never answers the question.

## [0.162.0] - 2026-12-20

### Fixed

- Keychain: whether an NVIDIA API key is set, the voice list in Settings and the look-up at launch never put a keychain
  dialog up; macOS may ask for a key stored from a terminal only when an answer is to be spoken with an NVIDIA voice.
  cmds Dev and isolated test instances keep their own NVIDIA key item instead of reading the release app's (#1135).
- Console Timeline: the lane of an agent on a local model is named by its agent and model ("Claude Code · qwen3:8b ·
  local") instead of the typed `ollama launch` line, also after the agent ended (#1136).

## [0.161.0] - 2026-12-20

### Added

- Agents on a local model (#1121): File › New Agent on Local Model… starts Claude Code, Codex, OpenCode or Qwen Code
  (those installed) on one of the model server's local models through `ollama launch`, in a new workspace in the
  focused terminal's folder. While it runs, its pane shows the model and "local" instead of an account (also in
  `cmds ls` and `cmds team`); its reports carry no cost and no account limits, account limits and switches leave it
  alone, and its conversations are never resumed on an account (not offered or listed in File › Recent Agent Sessions,
  and a schedule that would continue one is refused; kept across restarts). Says why when Ollama, an agent or a local
  model is missing, the server does not answer, or the launch cannot start.
- Chat with a local model (#1121): the console's Chat tab lists your model server's installed models (Ollama; not its
  cloud models) after the agents. Picking one talks to the model directly: its reply as it is written, Stop, Copy on
  each message and New Conversation. cmds adds no system prompt (a model's own from its Modelfile applies), sends only
  to the server set, and keeps the conversation on this Mac per server and model (readable only by you).

## [0.160.0] - 2026-12-20

### Added

- Issues pane (#1119): File › New Issues Pane (or `cmds issues [folder]`) shows the GitHub issues of the repository the
  focused pane is in: open, closed or all, newest updated first, with labels, author and last update; a click shows an
  issue with its comments and attached pictures (a public repository's). Read with the GitHub CLI (`gh`), which keeps
  the sign-in; pictures load only from GitHub's storage of attachments. The paired iPhone shows the repository's issues
  on github.com.
- Chat view (#1028): while Claude Code works on a turn, a badge at the bottom of the conversation says so, with the
  time so far.
- Chat view (#1028): a permission question shows what Claude Code asks to do above the options, as its dialog does
  (the tool with its command, or the file with its content, as far as the screen shows them; Codex's command too), in
  a box that scrolls and can be copied from; VoiceOver reads it after the question.
- Local models (#1121): `cmds llm` shows the local model server (Ollama): its version, the models installed and the
  ones in memory. `cmds llm chat <model>` asks one of them and prints the reply as it is written, `cmds llm unload`
  frees its memory. Agents get the same through the MCP tools `local_llm` and `local_llm_chat`. Prompts go only to
  the model server, on the Mac or the computer `OLLAMA_HOST` names: Ollama's cloud models are marked "cloud" and
  refused (the command line sends to one only with `--cloud`). A prompt longer than Ollama keeps for the model's
  context is reported as cut (`--context` / `context` sets a larger one). See docs/guide/local-models.md.
- Local models in the dashboard and the console (#1121): a Local models section shows Ollama's version and where it
  runs, the models in memory (the memory each takes, its share on the GPU, when it is freed, and Unload) and the
  installed ones ("cloud" marked). It is read about every 5 seconds while shown; the section shows when Ollama answers
  or was chosen. Settings › Agents › Local models sets the server (else `OLLAMA_HOST`, else this Mac).
- Console (#1118): View › Toggle Console (⌥⌘0) shows the overview of everything running, now in a sidebar at the right
  of the main window: agents by state with the ones that need you first, accounts' limits, schedules, team orders and
  the Mac's load. It keeps the width you drag it to and stays shown after a restart. Its Chat tab talks to an agent
  picked from any workspace: its conversation, a message box to send it an instruction and buttons for its questions,
  as in a pane's chat view (a click on an agent in the overview opens it there, or goes to the agent's pane when the
  chat cannot show its conversation; Show CLI goes to its pane). Its Workspaces tab lists every workspace by group
  with its folder and branch, its panes, its agents with their state (a click talks to one; Stop ends a Claude Code
  or Antigravity turn) and what runs in its terminals; each workspace's menu goes to it, renames it, moves it to a
  group, starts Claude Code or Codex in it (in a background tab, without a terminal in front of you; Claude Code is
  then talked to in the Chat tab) or closes it.
  Its Timeline tab draws the Claude Code turns of the last hour, 6 or 24 hours by workspace, each in its own colour,
  with the span's turns, time and cost; a click on a turn shows its details. A pane's earlier turns stay in its lane
  after cmds starts again or its workspace is reopened.
- File › Reopen Closed Workspace (⌥⇧⌘T, #1118) opens the workspace closed last again as it was: its panes, folders,
  pages, files, group, accounts and agent sessions (offered with Resume, never resumed on their own). The console's
  Workspaces tab lists the last 10 closed since cmds started, each with Reopen.
- Shortcuts: a key you gave a menu item stays yours when a newer cmds gives the same key to a new command (that
  command then has none); before, your key was dropped at launch.

### Changed

- Chat view (#1028): Page Up / Page Down in the message box scroll the conversation, Home and End go to its top and
  to the newest message. Esc while Claude Code asks a question answers it as the terminal does (No) instead of leaving
  the chat; Esc right after sending stays in the chat and stops the turn once it starts. Return no longer beeps for
  the second after a question is answered.

### Fixed

- The sidebar's topic and agent lines and status dots, the compact sidebar's status bar and dots, faint text and
  coloured backgrounds in chat output, the terminal find bar's marker and the browser's point outline take their
  colours from the window's appearance: made while macOS was in Light mode, they could keep Light-mode colours (black
  text and bars) on the always-dark window (#1129).

## [0.159.0] - 2026-12-19

### Added

- Terminal engine (cmds engine, #1047): ⌘-click opens a link (an OSC 8 link, a URL or an existing file path) as the
  default engine does, and ⌘-right-click selects the whole link.
- Terminal engine (cmds engine, #1047): with ⌘ held, the link under the pointer is underlined and the pointer becomes
  a hand; elsewhere the pointer is the text cursor.

### Fixed

- Security: ⌘-click on a terminal link no longer opens an app's own URL scheme (`facetime:`, settings panes, custom
  handlers) from a link a program wrote with other text (OSC 8); such links also may not use `ssh:` or `tel:`, and a
  `file:` link must name a local file by its full path. Finder aliases, Internet shortcuts (`.url`), app extensions,
  scripting additions, configuration profiles, other location files and disk images are only shown in Finder, like
  apps and scripts. `FILE:` in capitals is read as `file:` (it skipped the SSH pane check). A path with a colon in a
  folder name and a `:line` suffix now opens the right file, a relative `main.swift:12` opens in a preview pane
  (it was taken for a URL scheme), and a relative path whose folder is unknown no longer resolves against cmds' own
  folder (#1110).

## [0.158.0] - 2026-12-19

### Added

- Agent turns (#1096): **Window › Agent Turns** lists every prompt Claude Code answered in any pane, with its
  workspace, pane, account, model, time and cost, searchable, with the total of the turns shown. Prompts are never
  kept.
- Terminal engine (cmds engine, #1047): ⌘Home and ⌘End go to the top and bottom of the history, ⌘Page Up and ⌘Page
  Down scroll a screen, ⌘↑ and ⌘↓ jump between shell prompts and ⌘J scrolls to the selection, as in the default
  engine.
- Terminal engine (cmds engine, #1047): dragging a selection past the top or bottom of the pane scrolls through the
  history, so a selection can be longer than the pane.

## [0.157.0] - 2026-12-19

### Added

- Checkpoints (#1096): each prompt sent to Claude Code in a local pane whose folder is a git project saves the
  project's files (untracked included, ignored left out) as a commit under `refs/worktree/cmds/checkpoints/`, without
  touching your commits, branches, staged changes or stash. **Pane › Restore Checkpoint…** shows the files that change
  and brings them back; files added since go to the Trash, and the files as they were are saved first so a restore can
  be undone. Repositories with submodules, a sparse checkout or Git LFS are left out. Settings › Agents › Checkpoints.
- Recent steps (#1096): the sidebar tooltip of a Claude Code pane shows its last steps ("Read a.swift → Bash swift →
  Edit b.swift") and the iPhone shows the last three under the agent. Only the tool and a short target are shown: a
  file's name, a URL's host, or a command's program when it is a common developer tool.
- First run (#1096): a new user is asked what to start with (agents with the guide beside the terminal, the iPhone, or
  just a terminal); **Help › Getting Started** asks again.
- Devices: energy saver (#1097), on by default (Settings › General › Memory). Android emulators cmds starts get 2 GB
  of memory (never more than the AVD's own), two cores and no audio or cameras; simulators and emulators cmds started
  shut down after 20 minutes with no device command, live view, recording or `flutter run`. Devices you started
  yourself are never stopped.
- Claude Accounts window: a Usage column with each account's 5-hour and 7-day figures (#1095).
- Terminal engine (cmds engine, #1047): the wheel, find and keys scroll through the history; the alternate screen
  sends the wheel to the program (mouse reporting or cursor keys, mode 1007).

### Fixed

- Claude limits with two accounts (#1095): the 5-hour and 7-day figures were kept once for Claude, so each account's
  report overwrote the other's in the sidebar, menu bar, widget, `cmds agents`, the team board and on the phone. They
  are now kept per account, and a pane shows its own account's.
- Asking a pane whose account switch still waits for Claude Code to be idle to switch to the account it already uses
  now drops the waiting switch (#1095).

### Security

- ⌘-clicking a terminal link to something that would run when opened (an app, a `.command`, `.tool` or `.terminal`
  script, an Automator workflow, an installer, an executable file) now selects it in Finder instead of opening it:
  a program could give an OSC 8 link harmless-looking text and a script as its target (#1089).

## [0.156.0] - 2026-12-19

### Fixed

- Schedules window (#1056): removing several schedules at once could be confirmed by mistake, and on 2026-12-19 a
  Select All and one confirmation removed every schedule. The question for several now names them (the first five
  and how many more, and how many are on), Remove is marked destructive and Return does not press it, and Edit ›
  Undo (⌘Z) in the window puts back the schedules the last removal took. Removing one schedule is unchanged.

## [0.155.0] - 2026-12-19

### Fixed

- Chat view (#1028): when another session starts in the pane (`/clear`, a new session, an account switch), the chat
  stays the same view and reads the new session. The message box keeps its text, its undo and an input method's
  composition, and an open find bar searches the new conversation. The command list, the Up/Down history position
  and a cannot-answer note from the session before are cleared, and Export saves the conversation that was shown.

## [0.154.0] - 2026-12-19

### Added

- Schedules window (#1045): several schedules can be selected (⇧/⌘-click, ⌘A) and turned on or off, run, skipped,
  cancelled or removed together; a search field over name, trigger and action; sorting by a click on a column header;
  Return edits, Space turns on or off, Delete removes, ⌘N adds and ⌘D duplicates; a right-click menu on the list.

### Changed

- Schedules window (#1045): the window and its columns keep their size and place; Next Run says Off or None left
  instead of a dash; the editor sheet can be resized (the prompt box grows); a new schedule shows what is missing once
  something has been entered, not in red at once; + while an editor is open brings it to the front.

### Fixed

- Chat view: a message that could not be sent (the agent's screen changed before Return) is no longer lost from the
  box: Up brings it back until the next send, and the note under the box follows the agent's input (it goes once the
  input is free again, sent or cleared there) (#1028).

## [0.153.0] - 2026-12-19

### Added

- `cmds accounts switch --cancel [--pane P | --all]` (API `account.switch_cancel`) drops account switches that wait (#1044).

### Fixed

- An account switch nobody watches (`cmds accounts switch`, Switch automatically, panes moved together) no longer
  leaves Claude Code stopped at "This session belongs to another account": when the session was started under another
  Claude login than the target account's, the switch is not started (checked again just before Claude Code is quit),
  and the bar and a notification say why. Switches you choose yourself still go on to the question (#1044).

## [0.152.0] - 2026-12-19

### Added

- `browser_upload` / `cmds browser upload` take files up to 1 GB together (20 MB before). Over 20 MB the CLI copies
  them into a private folder cmds hands out (a clone on APFS: no time, no memory) and they reach the page through its
  file dialog; a drop zone still takes up to 20 MB (#1041).
- Dashboard (Window › Dashboard, ⇧⌘0): everything running at a glance — tiles for agents, the ones that need you,
  working and idle, the next schedule and the Mac's load; cards for every agent pane (a click goes to it); each
  account's limits as rings; schedules due in the next 12 hours on a timeline with recent failures; the latest team
  orders (#1036).

## [0.151.0] - 2026-12-18

### Fixed

- Chat view: a question can be answered from the keyboard: with the message box empty, its number (1, 2, …) picks
  that option, and the box says so. VoiceOver reads out a new question, a note that a message was not sent, and a new
  reply in the chat you are in (#1028).
- iPhone chat: code blocks, headings, lists, quotes and tables in a reply are drawn as on the Mac (they showed as
  typed Markdown, with ``` and ##); a code block scrolls sideways and VoiceOver reads it as code (#1028).

## [0.150.0] - 2026-12-18

### Fixed

- iPhone chat: reading earlier messages is no longer pulled back to the end by each new one; a Latest button goes
  there, and a growing last reply is followed while you are at the end. A question's options scroll within part of the
  screen, so many or long options leave the conversation visible (#1028).
- Chat view: clicking an answer cmds cannot press (a question screen it does not recognise in full) says to answer it
  in the CLI instead of doing nothing; a question's options show in full as a tooltip when the pane is narrow (#1028).
- Chat view: Stop comes back when the agent is still working a few seconds after it was pressed, so the chat can
  stop it again; it stayed hidden for the rest of that stretch (#1028).

## [0.149.0] - 2026-12-18

### Fixed

- Chat view and iPhone chat: a message typed while Claude Code works shows in the chat (Claude Code writes it as a
  queued command, which the chat skipped); Up recalls it too (#1028).
- iPhone chat (#1028): a half-written message stays in its pane's box while you look at the terminal or another
  pane, and a pane opened again shows Chat if you left it there. A refused message goes back to its own pane's box
  (it could land in another pane's), and that pane's alert shows there; a pending answer no longer holds up other
  panes' buttons. When the connection drops before the Mac answers, the chat says it may not have been done and puts
  the message back. Offline, the chat says it is not connected (instead of loading for good) and Stop and the answer
  buttons are off; a message over 16 KB says it is too long before sending; "1 image" is singular.
- Chat view (#1028): a half-written message is still in the box after Show CLI and Show as Chat. Esc in the box with
  nothing to stop no longer opens the word completion list.

## [0.148.0] - 2026-12-18

### Fixed

- Schedules: a daily or weekly schedule keeps its last run in the history (Schedules window, `cmds schedule`, the
  phone) even when other schedules run every few minutes; they used to push it out after a day or so (#1024).

## [0.147.0] - 2026-12-18

### Fixed

- iPhone chat: tapping an answer that the Mac could not press now says so ("the question changed", or "the agent
  cannot take that now" for a selector cmds cannot drive) instead of showing it as done (#1021).

## [0.146.0] - 2026-12-18

### Fixed

- Panes started with a command (such as `cmds new -- agy`) are seen as running that agent: kept
  instructions, team orders and schedule prompts no longer wait forever with "another program runs in the pane" (#1018).
- Antigravity CLI: answering its question from the phone, the Mac's chat view or the menu bar picks the option (agy
  ignores the digit cmds typed before; it now moves with ↑/↓ and presses Return, as for Claude Code) (#1018).
- Isolated test instances (`CMDS_SUPPORT_DIR`) no longer leave an empty settings file in the Preferences folder
  when they quit (#1016).

## [0.145.0] - 2026-12-18

### Fixed

- Phone sync: a file the phone asks for while another is on its way is sent after it instead of being refused, so a
  file opened after a stalled one no longer fails; errors of a file that fails later name it (#1013).

## [0.144.0] - 2026-12-18

### Fixed

- iPhone: opening another file or page picture while one is loading no longer fails it; it loads once the first is
  done. A file that was loading when the connection dropped is asked for again, once (#1007).
- Phone sync: closing a preview, files or browser pane on the Mac stops sending its file or page picture to the
  phone; the phone's next file no longer waits behind the rest of it (#1010).

## [0.143.0] - 2026-12-18

### Fixed

- iPhone: an error for another request (scrolling back in a closed pane, typing too fast, sign-ins) no longer fails a
  file preview that is loading; the Mac names every request its errors answer (#1004).

## [0.142.0] - 2026-12-18

### Fixed

- iPhone chat: Show Earlier no longer keeps loading when the Mac refuses the request; it can be tapped again (#999). The Mac now
  names the refused request in its error, so a refused chat request no longer fails a file preview that is loading
  on the phone (#1001).

## [0.141.0] - 2026-12-18

### Fixed

- Team orders sent from an agent's pane without `CMDS_PANE_ID` record that pane as the sender, so `--check` tells it
  how the order went (#993).

## [0.140.0] - 2026-12-18

### Added

- iPhone and iPad: a pane running Claude Code or Antigravity shows its conversation as a chat (Terminal / Chat), with
  Show Earlier, a message box that sends as the Mac's chat view does, the agent's questions as buttons and Stop (#593).
  The Mac sends it to phones that ask (sync feature `chat`; the protocol version stays the same).

### Fixed

- The menu bar's reply panel fits the screen with many long choices: the screen mirror gets shorter first, then the
  choices (three lines, two, one) (#990).

## [0.139.0] - 2026-12-18

### Fixed

- A device live view (`cmds device show`) is named by its device ("iPhone 16") in its header, the sidebar and
  `cmds ls`, with its OS in the header, also while stopped after a restart, instead of `live-<UDID>.png` (#987).
- The menu bar's reply panel shows a long choice of an agent's question whole, on up to three lines, with its wrapped
  lines under the label. A permission option such as "Yes, and don't ask again for … commands in …" was cut to one
  line, hiding what it allows from then on (#985).

## [0.138.0] - 2026-12-18

### Added

- Kept instructions (`cmds queue add`, `cmds team send`, a map's send action) and schedule prompts can now go to a pane
  running the Antigravity CLI (`agy`), which cmds refused before. cmds reads agy's screen as the chat view does: it
  types only at agy's empty input box when agy is not working and its screen has settled, and presses Return only
  while agy's input box shows the text. Text for agy starting with `/`, `@` or `!` is refused, since agy opens a list
  there that Return could pick from (#841).

## [0.137.0] - 2026-12-18

### Fixed

- A cmds restart (an update, for example) no longer loses an agent's waits silently. A resumed Claude Code session is
  now also told about its one-time `CronCreate` jobs and the commands it left running in the background, and when
  their time is known (a one-time job, a `sleep` until a time) cmds wakes the session itself then with a one-time
  schedule that outlives restarts and Mac sleep. One-time jobs are kept this way after an account switch too. A
  `/loop`'s wake-up is named with the time it was due (#980).

## [0.136.0] - 2026-12-18

### Fixed

- `cmds agents`, the sidebar's agent details and the phone no longer show ">200k" next to a context of 0 tokens.
  Claude Code keeps that flag from the last request until the next one, so right after `/clear` or `/compact` it
  contradicted the new count; it is no longer shown while the context is under 100k tokens (#977).

## [0.135.0] - 2026-12-18

### Fixed

- The team board's "for" no longer counts across turns it did not see. The board samples panes only while it is in
  use, so an agent seen idle before and after a gap showed as idle for hours although it had just answered. Idle is
  now counted from the agent's last sign of work (#972).

## [0.134.0] - 2026-12-18

### Changed

- `cmds read --lines N` and the MCP tool `terminal_read` say when they return only the screen because the pane has
  no rows above it. Full-screen programs such as Claude Code, vim and less keep no scrollback, so asking for 3000
  lines there gives one screenful (#969).

## [0.133.0] - 2026-12-18

### Security

- `cmds send` refuses to type over another pane's permission prompt or question also when the calling process runs
  in an agent's pane but leaves out its pane id or declares another one. `cmds send` and `terminal_send` read the
  pane's live rows rather than a view scrolled back over old output (#965).

## [0.132.0] - 2026-12-18

### Added

- `cmds team answer --pane P --question TEXT (--choice N --label LABEL | --text TEXT)` lets a managing agent answer
  Claude Code's question in another pane (one question, one choice). It is off until you turn on Settings › Agents ›
  Orchestration › Let a managing agent answer agents’ questions. The screen is read before the keys, after them and
  before Return. A permission prompt is refused. The board's `question` gives the text and options, and the Manage
  other agents skill answers only when the task settles the answer and the question asks no approval (#838).

### Fixed

- Picking an option of a Claude Code question (AskUserQuestion) from the menu bar's reply panel, the chat view or the
  assistant now picks it. Before, the option's number went into "Type something else" as text. Permission prompts
  still take the number (#962).

### Changed

- The team board reports a Claude Code question as `asks/question` instead of `asks/unknown`. Permission prompts stay
  the user's (#962, #838).

## [0.131.0] - 2026-12-17

### Added

- An SSH pane whose host stops answering says so: after Return, when nothing on the screen changes for 10 seconds,
  a bar offers Reconnect (ends that `ssh` and starts it again) or Dismiss. No ssh options are added; nothing is ended
  without a click (#919).
- In an Android emulator's live view, a click on the picture taps the emulator and a drag swipes (#861).
- Flutter Hot Reload and Hot Restart for a device's live view (title bar buttons, Pane menu): they type `r` or `R`
  into the terminal pane whose `flutter run` drives that device (#861).
- In a map from `cmds team map`, each order node is a link: it shows that order's record as it is now (target pane,
  state, times, check and first line), read only (#852).

## [0.130.0] - 2026-12-17

### Added

- A mind map node or roadmap task whose label names a pane by its tag (`@t1a2b3c4d`) is a link in the preview. Clicking
  it asks first, in a sheet showing the file and line, the pane the tag names now and the text; **Send** keeps the text
  (the label without the tag) for that pane like `cmds team send`, so it is typed only into Claude Code or Codex when
  free. Cancel is the default button, and a pane running anything else or a tag no pane has is refused. Only labels
  the sheet can show in full become links: one tag, at most 500 characters, no invisible characters, not starting with
  `!` or `/` (#852).

### Security

- Markdown link targets with control characters are dropped in the preview: the browser removes those characters, so
  a target such as `\u0001javascript:` could otherwise pass the check as a relative link (#852).

## [0.129.0] - 2026-12-17

### Added

- Buttons for the focused pane at the right of the window's title bar, so no pane command needs a shortcut: split
  right and down, new tab, browser and files panes always; the focused pane's own commands in fixed places, menu
  commands without a shortcut included (find, zoom, export scrollback; a files pane's preview, edit, rename, new
  folder, other-pane copy, move and compare, go to folder, connect to server, reload, trash); and, only while they
  apply, resume sessions, jump to attention, show as chat, stop editing and back to a single workspace. Commands a pane
  already has in its own bar are not repeated. A … button lists what does not fit beside the title, the whole Pane menu
  and Close Pane. Tooltips name each command with its shortcut (#953).

## [0.128.0] - 2026-12-17

### Added

- `cmds map add FILE --under LABEL TEXT` adds a node to a Mermaid mind map in a Markdown file, and `cmds map done FILE
  ID` marks a gantt task done by its id, so people and agents can keep a map up to date without rewriting the file. A
  label or id must match exactly one node or task, text is written as text, and the edited map must read back as the
  preview reads it before the file is changed (#852).
- `cmds roadmap` and `cmds team map` take `--every SECONDS` (60 to 86,400, with `--out`) to write the map again at
  that interval until stopped, so a preview beside it stays current. It runs in the terminal that started it, never as
  an app timer (#852).
- The team board shows which pane uses which iOS simulator or Android emulator: `cmds team` has a `devices` column
  when a pane's agent or script used one through `cmds device` or the MCP `device_*` tools, `team.status` members carry
  `devices`, and the team map lists them under the pane. Only calls made from the pane itself count (not from inside
  tmux or screen); a device is freed when it is shut down, when the board finds it stopped (it lists the devices again
  when read, at most every 30 s), when the pane closes, or after two hours without use (#861).

## [0.127.0] - 2026-12-17

### Fixed

- Schedules, kept instructions and team orders aimed at a pane that was lost because its shell ended (not closed by
  you) find it again when its agent's conversation is resumed in a new pane: the new pane takes the lost pane's tag once
  the agent reports its session, instead of every schedule having to be pointed at it by hand (#919).
- When cmds's notifications are turned off in System Settings, Settings › General says so under "Notify when a command
  finishes", with a button to the notification settings, and an agent's `notify_user` is told that no banner
  appeared on the Mac instead of being told the user was notified (#919).

## [0.126.0] - 2026-12-17

### Added

- `cmds queue add --shell` and `cmds team send --shell` keep a one-line shell command for a terminal pane, typed one
  after another. A command goes only into the pane's own shell (not a script, nested or root shell started from it)
  when the shell itself reports an empty command line through its shell integration: never into an agent, a running
  program, a script waiting in `read` or text a person typed. Return follows only when the prompt line ends with the
  command; `cmds queue list` marks shell commands with `$` and says when a failed one may have left its text on the
  prompt line (#841).

### Fixed

- A pane no longer disappears, with its workspace and the schedules aimed at it, when its shell is killed while an
  agent is running in it: the pane stays, a new shell starts in it and the agent's session is offered for resuming
  (resumed by itself under Resume Agent Sessions › Always), as after a restart of cmds. A plain `exit` still closes
  the pane (#942).

## [0.125.0] - 2026-12-17

### Fixed

- A device's live view no longer freezes silently: when the device shuts down or stops sending its screen, a line
  under the pane's header says so with a Resume button, within about 10 seconds instead of minutes. Live views
  restored after cmds restarts resume by themselves when the device runs (#919).
- The `cmds` command no longer asks "is the app running?" when a sandbox or the socket's permissions refused the
  connection (as in an agent's sandboxed commands): it says the process may not use the socket and how to run it.
  Other failures name the reason without guessing (#919).
- An agent's click or script that makes the page show an alert, confirm or prompt returns at once, saying which
  dialog waits for the person, instead of waiting 30 seconds and reloading the page. Dialogs (also the ones cancelled
  because the pane was not on screen) and downloads with their file paths now appear in the pane's console
  (`browser_console`, `cmds browser console`), so agents can see them (#919).
- A Claude Code folder whose own status-line script does not report to cmds is no longer passed over in silence
  (for people who use Claude accounts in cmds): cmds explains once per run what is missing, with the line to add
  (Copy Line), Show Script, and "Do not ask again for this folder". cmds still never edits your script, and stays
  quiet when it cannot read it (`npx …`, unreadable files). `bash ~/script.sh`, quoted paths and `$HOME` are now
  read as the script (#919).
- The stall notice no longer stops without a word when the pane it tells is closed (or cannot be typed into): after
  two minutes of other panes stalling, a notification says so once, with the command to choose another pane; it is
  taken back when the pane is open again, another one is chosen or the notice is turned off (#919).

## [0.124.0] - 2026-12-17

### Fixed

- Copy Settings says what is wrong with an account's settings.json in your language (not a file, unreadable or over 1 MB, not a JSON object, a key written twice), names the file, and wraps the message instead of cutting its reason off. Share Configuration… reads "Looking at Accounts…" while it works out the plan (#919).

- Splits can be resized from the keyboard: **Pane › Move Divider Left / Right / Up / Down** (⌃⌘ + arrow keys) moves the nearest divider across that direction from the focused pane by 40 pt (each side keeps at least 60 pt or 8%, whichever is larger), saved like a drag, and VoiceOver says where it is; before, only dragging with the mouse did (#919).

- VoiceOver reads a pane's tab bar as tabs: each tab's title (and “needs attention”), whether it is shown and its folder or address; pressing one shows it, its actions include Close Tab, and ⌄ (All Tabs) and + (New Tab) are buttons. Before, the bar was a single element VoiceOver could not go into (#919).

- Images in a preview pane zoom: pinch, **View › Bigger / Smaller** (⌘+ / ⌘-) or a double-click, up to 800% with scrolling; **Actual Size** (⌘0) or a double-click shows one point per pixel, and fits the picture again when it is already at that size. Before, a large picture could only be seen shrunk to the pane (#919).

## [0.123.0] - 2026-12-17

### Fixed

- Instructions kept for a pane are cancelled when the pane is closed, and a day after they were added when their pane is not open at all, instead of waiting in `cmds queue list` (and the stall notice) forever (#919).
- The team board and the stall notice show Codex's turn errors (`error/api`, `error/network`, `error/login`, `error/limit` with Codex's message), read from its session file until a new turn starts; before, a Codex turn that failed looked idle (#919).
- Resuming a Claude Code or Codex session (after a restart, an account switch or a schedule's Continue) repeats the options the agent was started with, such as `--dangerously-skip-permissions`, `--model` or Codex's `--yolo`, instead of coming back with the defaults; only listed options with plain values are typed (#919).
- Queued instructions, team orders and schedule runs wait while a Codex pane's account has used up its usage limit, as they do for a limited Claude account, instead of being typed into Codex only to be refused; `cmds queue list` says "the pane's agent account is at its limit" (#919).

## [0.122.0] - 2026-12-17

### Changed

- ⌘W, ⇧⌘W, a tab's × and the sidebar's close ask first when a coding agent, another program or an SSH session still runs in the pane, not only for agents the sidebar recognised; **Don't ask again** and a checkbox in Settings › General turn it off and on (#919).
- Quitting lists everything it ends: agent sessions, terminals running a program or an SSH session, file transfers and browser downloads (#919).
- `cmds queue add` and `cmds team send` refuse a pane that runs Antigravity (`agy`) in its interactive mode or another agent CLI whose input box cmds does not read (Gemini CLI, Aider, opencode…), saying why, instead of keeping the instruction as "another program runs in the pane" forever (#919).

### Fixed

- Queued instructions, schedules and recovery lines are not pasted while a person types in the pane: during Japanese input not yet committed, within 10 seconds of a key press, and after text sent from the iPhone, the menu bar's reply, a chat pane or the assistant (#919).
- Preview panes read Shift_JIS, EUC-JP, ISO-2022-JP and UTF-16 text (saying which) instead of showing garbled characters or Quick Look's icon, and say why a file cannot be read instead of showing a blank page (#919).
- Design and accessibility polish (#919):
  - The video bar's volume sliders have names for VoiceOver.
  - The ER table editor names its fields for VoiceOver, explains PK, FK and UK, and has a caption row above the attributes.
  - The files pane's path bar shows the keyboard focus ring again.
  - Clearer captions in the menu-bar dashboard and larger labels under the assistant's rings.
  - Dark mode uses a brighter red for the roadmap's today line and critical tasks.
  - In a narrow pane, a mind map shrinks only to 75% and then scrolls sideways, so its text stays readable.

## [0.121.0] - 2026-12-17

### Added

- Android emulators take input from agents and scripts: `cmds device ui` lists the screen's elements with where to tap, and `cmds device tap`, `swipe`, `type` and `key` act on them (MCP `device_ui`, `device_tap`, `device_swipe`, `device_type`, `device_key`). Input goes only to the emulator (#861).
- Settings › Skills › Check apps on devices (`device-check`, off by default): the agent installs the app it built on a simulator or emulator, launches it, looks at the screen, uses it and reads its log before calling it done, then stops the devices it started (#861).

### Fixed

- The device list shows an Android emulator's API level for every AVD, read from its `.ini`, not only for AVDs named `…_API_NN` (#914).

## [0.120.0] - 2026-12-17

### Added

- `cmds roadmap` writes a roadmap (Mermaid `gantt`) of a repository's GitHub issues with the start and target dates of a GitHub Project (`--project N`): closed issues are done, started ones active, with sections per `--label` or milestone. Titles are written as text, never syntax (#852).
- `cmds team map` writes the team board as a mind map: groups, agent panes with their states, and their waiting instructions. Nothing read from a pane is written, and workspace and group names only when Settings › Agents › Orchestration allows agents to see pane text (#852).
- `cmds device record` (MCP `device_record`) records a simulator's or emulator's screen for 1 to 180 seconds: `.mov` from the iOS Simulator, `.mp4` from Android, kept in cmds' support folder for 7 days unless `--out` names a file (#861).

### Fixed

- `cmds device launch` starts apps on Android emulators without hardware keys (it failed with "SYS_KEYS has no physical keys") (#861).
- An Android emulator started by cmds no longer saves its Quick Boot state when it stops, so the AVD is left as it was; an AVD without a saved state then starts from cold each time (#861).
- Diagrams in the preview link an issue only from a `#123` written as such: a `#` written as the code `#35;` no longer links (#852).

## [0.119.0] - 2026-12-17

### Added

- `cmds er` also reads Prisma schemas (`schema.prisma`, or a folder of `.prisma` files, with the join tables of implicit many-to-many relations) and Rails `db/schema.rb`, as text that is never run (#855).
- `cmds er` also reads SQL schema files (`pg_dump --schema-only`, `mysqldump --no-data`, `sqlite3 .schema`), migrations folders and SQL on stdin (`pg_dump --schema-only mydb | cmds er -`), as text that is never run (#855).
- `cmds er app.db` writes an ER diagram (Mermaid `erDiagram`) of a SQLite database: tables, columns, keys, and a relationship for each foreign key. The file is opened read-only and never changed or locked; `--out FILE` puts the diagram into a Markdown file between `<!-- cmds:er -->` markers and replaces only that block when run again (#855).
- Settings › Agents › Orchestration › Carry on after API and network errors (off by default): a Claude Code agent stopped on an API or network error for 3 minutes is asked to carry on through its queue, once per error and at most 3 times an hour (#904, #838).
- Settings › Skills › Manage other agents (the `orchestrate` skill, off by default): a guide for a manager agent to keep other agent panes moving with the team board, `cmds team send --check` and the stall notice, leaving every prompt in other panes to you (#838).

## [0.118.0] - 2026-12-17

### Added

- `cmds accounts copy-settings --from A --to B` lists the settings.json keys that differ between two Claude accounts (names only) and, with the keys you name and `--yes`, copies them after saving a copy of the target; keys that change what runs, what is allowed or the sign-in (permissions, hooks, MCP servers, env, helpers, plugins) are marked (#858).
- Settings › Claude Accounts › Copy Settings… lists those keys with a checkbox each, none ticked at first, and copies the ticked ones from the From account to the To account (#858).

## [0.117.0] - 2026-12-17

### Added

- `cmds accounts share-config` shares CLAUDE.md, agents, skills, commands and output styles from one home account with the other Claude accounts: folders become links to the home's (an account's own folder is renamed and kept, and what the home lacks is copied into it), and a CLAUDE.md imports the home's. It shows the plan first and changes something only with `--yes`; nothing is deleted, an own CLAUDE.md is changed only with `--add-import` after a copy is saved, and settings are not touched (#858).
- Settings › Claude Accounts › Share Configuration… shows the same plan in a sheet and shares when you choose Share; a checkbox adds the import to CLAUDE.md files of their own (#858).

### Changed

- `cmds accounts check-config` compares with the home account Share Configuration uses (`--home NAME`, else the account at `~/.claude`, else the first) (#858).

### Fixed

- `cmds queue add`, `cmds team send` and the `queue.add` API refuse an instruction of more than 800 characters that starts with a Claude Code slash command (or one of your commands or skills), and say why: Claude Code took such a paste as pasted text and sent it as a message, so the command (a `/compact` with a long note) did not run (#895).

## [0.116.0] - 2026-12-17

### Changed

- The stall notice tells every pane waiting at Claude Code's account question after an account switch in one line (reason `account-question`, with the panes and the longest wait), not one line per pane (#858).
- When a pane hits its Claude account's limit after a `cmds team send` instruction went in, the instruction's check waits for the account switch (or the reset), then 10 minutes more, and says the turn stopped at the limit and whether the pane worked again after that; `cmds team orders` marks it (#858).
- A schedule no longer types into a Claude Code pane whose account is at its limit while no account switch moves it: a prompt for the agent is kept for the pane (its queue holds it until a switch or the reset), and a session to continue waits for the switch or the reset, up to 8 hours (#858).

## [0.115.0] - 2026-12-17

### Changed

- With automatic account switching, every local pane running Claude Code on the account that hit its limit moves with it (each once idle), and one notification lists the panes that move and the ones that cannot, with why. Queued instructions and team orders wait while a pane's account is limited and no switch is moving it (#858).
- The team board shows a pane whose session an account switch moves as `switching→NAME` instead of idle or working, and the stall notice does not count it as idle; a permission prompt or question in it still shows as `asks` and is told (#858).

## [0.114.0] - 2026-12-17

### Changed

- An account switch waits for the commands Claude Code left running in the background (its Bash tool's `run_in_background`) before quitting it, up to 30 minutes; the banner offers Switch Now, and the note after the switch names the commands that may have been stopped (#858).

### Added

- ER diagrams in the Markdown preview can be explored and arranged: zoom, fit and pan; click a table to highlight its relationships and see its attributes and relationships in full; drag tables (or ⌥ arrow keys) to arrange them, kept per file without changing the Markdown, with Reset Layout; edit a table's name, attributes and relationships, or add a table, in a sheet that rewrites only the changed lines of that diagram (⌘Z undoes) (#878).

## [0.113.0] - 2026-12-17

### Added

- The Markdown preview draws Mermaid `erDiagram` blocks: entities with their attributes (type, name, PK/FK/UK, comment), crow's-foot relationships with solid or dashed lines and labels, top to bottom or `direction LR`, with a text version for VoiceOver. Blocks outside the subset stay code with a note naming the line (#854).

## [0.112.0] - 2026-12-16

### Added

- Settings › Agents › Orchestration › Compact automatically (off by default): Claude Code and Codex agents over the context threshold get `/compact` through the pane's queue once they have been idle 5 minutes with nothing queued and no typing in their pane, at most once in 2 hours each, never in the stall notice's pane; only figures reported from the pane itself count. Afterwards the stall notice's pane is told to restate the agent's task (#865).

## [0.111.0] - 2026-12-16

### Changed

- After an account switch the pane stays *resuming* until the session is back: nothing is typed into it meanwhile, and a restart in between resumes the session under the new account instead of moving it back to the account that started it. Claude Code's account question is recognized in both wordings ("This session belongs to another account", "Continue this session as …?") and left to you; the switch's continue note waits for your answer, and Exit or Change login offers the switch again (#858).
- cmds follows a conversation into the copies Claude Code makes of it under another login (a new session id), so continue notes, later switches and restarts reach the copy instead of skipping it as another session (#858).

## [0.110.0] - 2026-12-16

### Added

- `cmds accounts check-config` compares the Claude accounts' instructions (CLAUDE.md, agents, skills, commands, output styles, settings key names, plugins) with the first account's, read only; the notice after an account switch names up to three items that differ (#858).

## [0.109.0] - 2026-12-16

### Added

- Simulators and emulators: `cmds device list|boot|shutdown|show|install|launch|terminate|open-url|screenshot|logs` and the `device_*` MCP tools let you and any agent use the iOS Simulator and the Android Emulator from cmds to check an app while it is built. Devices start without their own windows after a memory check; `show` puts a device's screen in a preview pane beside you; the devices cmds started stop when it quits. Physical phones are never listed or used (#861).
- Context use on the team board (#865): `cmds team` marks an agent at or above Settings › Agents › Orchestration › Context warning at (80% by default) as `83%!` (`contextHigh` in `--json` and `team_status`), for Claude Code, Codex and the Antigravity CLI. With the stall notice on, its pane is told once per crossing (reason `context-high`; `cmds stall notice --context off` stops it).

## [0.108.0] - 2026-12-16

### Fixed

- After an account switch (or a restart), the run that tells a resumed session to continue stays in that session's pane: it no longer searches other panes or opens a new workspace. Claude Code resumes a session started under another account as a copy with a new id, and the run used to resume the original a second time elsewhere, so two agents carried on the same conversation (#858).
- The note after an account switch asks the agent to run CronList first and create only the scheduled jobs that are missing, so none is created twice (#858).
- Remote access (iOS Sync through a relay host): ssh that ran under 60 seconds now counts as a failed attempt, also when a sync restart stopped it, and retries back off to 5 minutes. A network change, a wake or a sync restart gets at most one early try between two scheduled ones. A connection hanging at a firewall or a ban used to count as connected after 4 seconds, so ssh retried every few seconds and kept a server-side ban from expiring (#858).
- Before pressing Return after a schedule's prompt or a queued instruction, cmds reads the agent's input box again: when it holds anything besides the pasted text (an old instruction a resumed session put back, text typed meanwhile), nothing is sent, the text stays, and the run fails with that reason. A paste not drawn yet is waited for up to 15 seconds; Codex's blank lines, hint rows and long-paste label count as the paste (#858).
- `cmds send` from a cmds pane that runs an agent, and MCP `terminal_send`, no longer type into another pane while it shows a permission prompt, a numbered choice or Claude Code's account question: only the person answers those. A person's `cmds send` from a shell is unchanged (#858).
- A continue run after a switch is skipped on its pane (which gets the notice) when the pane went on with Claude Code's copy of the session, and it no longer waits for the old, limited account (#858).

## [0.107.0] - 2026-12-16

### Added

- The Markdown preview draws Mermaid roadmaps (`gantt`) and mind maps (`mindmap`) as diagrams, following Mermaid's rules so they match GitHub, with `#123` issue links, Light and Dark mode, and a text version for VoiceOver, copy and print. Blocks cmds cannot draw exactly stay code with a note naming the line. Markdown is now rendered off the main thread on the Mac and on iPhone and iPad (#853).

## [0.106.0] - 2026-12-16

### Added

- The stall notice tells about an agent stopped on an error (the `error` state of `cmds team`: API or network error, expired login, usage limit) after `--error-minutes` (default 3; 0: off), with the same fixed line and no pane text; such a pane is not also told as idle (#849).

## [0.105.0] - 2026-12-16

### Added

- `cmds team send` and `cmds team orders`: hand an agent an instruction through the queue with a record of who sent what to whom and how it went in; `--check MINUTES` tells the sender then whether it went in, whether the pane worked on it and how the pane stands, with no pane text (#846).

## [0.104.0] - 2026-12-16

### Added

- Team board: `cmds team` and the MCP tool `team_status` show one line per agent pane with its state and for how long, context, cost, limits, kept instructions and the start of its last reply, for you or an agent that coordinates the others.
  - The agents are Claude Code, Codex, the Antigravity CLI, and Gemini CLI and other agent CLIs known by name.
  - `--all` adds terminal panes.
  - New states: `error/<kind>` (API, network, sign-in, limit; a terminal's failed command) and `asks/permission`, which only you answer.
  - Agents see other panes' text only with Settings › Agents › Orchestration (#839, #841).

### Fixed

- `cmds wait` and `terminal_wait` on a pane whose shell ends (`exit`) said "pane not found"; they now say the shell ended (`cmds wait` exits 1), also when the wait starts just after the pane closed (#835).

## [0.103.0] - 2026-12-16

### Added

- CLI: `cmds wait --lines N` prints the pane's last N lines after the result (also on a timeout), as the MCP tool `terminal_wait` does (#833).

## [0.102.0] - 2026-12-16

### Changed

- Bluetooth sync: after about an hour of failed tries in a row it tries every 30 minutes instead of every 5; turning Bluetooth off and on still starts over at once (#830).

## [0.101.0] - 2026-12-16

### Changed

- CLI: `cmds read` takes `--lines N`, the name the MCP tool `terminal_read` uses, as well as `--scrollback N`; so does `cmds-remote read` over SSH (#827).

## [0.100.0] - 2026-12-16

### Changed

- `cmds queue list`: an instruction held back says which it is: the agent asks for input or permission, shows a numbered choice, or its input box is not on screen (#824).

## [0.99.0] - 2026-12-16

### Changed

- CLI: an unknown option names the closest one ("did you mean --name?") or lists the command's options when there are a few, instead of only "unknown option" (#821).

## [0.98.0] - 2026-12-16

### Fixed

- Schedules and kept instructions: an earlier prompt that began "1. …", still on screen above Claude Code's input box, is no longer taken for a question; it kept cmds from typing into the pane until it scrolled away (#818).

## [0.97.0] - 2026-12-16

### Changed

- CLI: `cmds schedule add` with words outside its options (a name without `--name`, an unquoted `--send` text) says where they belong, instead of only the usage line (#813).

## [0.96.0] - 2026-12-16

### Changed

- CLI: a pane id or tag given where a workspace is expected (`cmds close p12`) says whose pane it is and points to the pane commands, instead of only "workspace not found" (#810).

## [0.95.0] - 2026-12-16

### Changed

- `cmds doctor`: only schedules that are on, and those cmds turned off because their pane was gone, count as schedule problems; a schedule you turned off or a past one-time one never runs, and the Schedules window and `cmds schedule list` still show its problem (#807).

## [0.94.0] - 2026-12-16

### Changed

- Schedules: a schedule whose last run ended on what only you can fix shows "Its last run needs you" in the Schedules window, `cmds schedule list` and `cmds doctor`, until a run ends another way, it is turned off or it types into another pane (#804).

## [0.93.0] - 2026-12-16

### Changed

- Schedules: a failure only you can fix (Claude Code's question about another account's session, a failed sign-in) is notified once, like a missing pane; the next runs that end the same way are only in the history until the reason changes, and told again each 12 hours it lasts (#801).

## [0.92.0] - 2026-12-16

## [0.91.0] - 2026-12-16

### Changed

- Accounts: an account whose Claude Code sign-in was seen failing (a scheduled prompt answered "Please run /login") shows "sign-in failed" in `cmds accounts`, the account menu and the Accounts window, automatic switches skip it and `--account auto` takes it only when no other is free, until a prompt works under it again or for 12 hours (#797).
- Agents: a restored session is moved to its owner's account only when its owner record was made through a sign-in (`via: login`), the case seen to stop at "This session belongs to another account"; other sessions resumed fine under another login and keep the account they had (#794).

## [0.90.0] - 2026-12-16

### Changed

- Agents: after a restart, a Claude Code session saved under an account signed in with another Claude login than its owner is resumed under the account of its owner, instead of stopping at "This session belongs to another account" (#790).
- Schedules: a prompt Claude Code answers with "Login reached its time limit · Please run /login" (its sign-in expired) fails the run with that reason, and you are notified; it was reported as started while nothing was done (#790).

## [0.89.0] - 2026-12-16

### Changed

- Schedules: when Claude Code asks what to do with a session of another account (a session resumed under a different login), a run fails at once with that reason, and you are notified; it no longer waits up to 30 minutes on a screen only you can answer while the next firings are skipped (#787).
- Schedules: the error at the limit of 50 schedules on also says the schedule can be added turned off (`--disabled`, or `enabled: false`) and turned on later (#785).

## [0.88.0] - 2026-12-16

### Changed

- Schedules: with 50 schedules on, an agent's proposal is no longer refused out of your sight: it reaches you with a note that the limit is reached, and the editor saves it (or a new schedule) turned off with **Save Off**; the agent is told so (#782).
- Schedules: a schedule that finished 30 days ago (a one-time schedule whose time passed, one past its end date; off, and not edited or restored since) moves from the list to Recently Deleted, where it can be restored for 30 more days; schedules made for one day no longer pile up toward the limit of 200 (#780).

## [0.87.0] - 2026-12-16

### Fixed

- Schedules: continuing a session known only from Recent Sessions (`--continue --session ID` after its pane was closed or cmds restarted) resumes it in the folder and under the account cmds remembers, instead of failing with "its folder is not known" (#777).
- Claude accounts: a session moved to another account no longer stops at Claude Code's folder trust question when you trusted the folder under another of your accounts; cmds answers it once (a folder no account trusts still waits for you). Two switched sessions had waited 12 hours at night (#775).

## [0.86.0] - 2026-12-15

### Changed

- Schedules: a schedule turned off because its pane was gone says so in `cmds schedule list` and the Schedules window, with since when, instead of the note for a schedule that is still skipping (#772).
- Schedules: a schedule whose pane has been gone for a day (skipped 3 times in a row, the first 24 hours or more ago) is turned off and kept in the list, with one notification; choose a pane in the Schedules window, then turn it on (#770).

## [0.85.0] - 2026-12-15

### Fixed

- Phone: a multi-line message from the phone (the line field, or text pasted into the terminal view) is pasted on the Mac as one piece instead of line by line; key bar keys are typed as before (#767).
- Menu bar replies and the assistant's replies to an agent are pasted whole and sent once; a multi-line reply used to be sent line by line (#765).

## [0.84.0] - 2026-12-15

### Fixed

- Schedules: a multi-line instruction sent to Claude Code or Codex (`--send … --to agent`, or kept for a busy pane) is pasted whole and sent once; each line break used to act as Return, so it arrived in pieces (#762).

### Changed

- Agents: MCP `terminal_send` takes `enter: true` without `text` to press Return alone (#760).

## [0.83.0] - 2026-12-15

### Added

- Schedules: the Schedules window's editor can set, change and remove a repeating schedule's end date (**Ends: Last day to run**), in the schedule's time zone; it is hidden for schedules that run once (#753).

### Fixed

- Agents: a call on a pane that is not open says why: a pane closed in this run gives its kind, page or folder and when it closed, with what to do next; an unknown id notes that pane ids change when cmds restarts (#757).
- Browser panes: a page an agent works on keeps rendering off screen until its script or wait returns, not only for 20 s, so a long `browser_eval` or `browser_wait_for` no longer finds the page hidden partway through (#755).

## [0.82.0] - 2026-12-15

### Added

- Schedules: a repeating schedule can have an end date, the last day it runs (`cmds schedule add … --until 2026-12-31`, `cmds schedule edit ID --until none` to remove it; `until` in `schedule.add` / `schedule.update`). After that day it turns off and stays in the list, also when the day passed while cmds was not running; `cmds schedule` shows it (#750).

### Fixed

- Agents: `browser_eval` says when a navigation (a redirect, a sign-in) replaced the page while the script waited, instead of "not a JSON-compatible value", and returns values on pages that replace `JSON.stringify`, and `terminal_send` with an empty text says to pass `enter: true` to press Return alone (#748).

## [0.81.0] - 2026-12-15

### Fixed

- Browser panes for agents: a snapshot of a busy page (a game, photos) no longer fails with "line exceeds 8388608 bytes" or a closed connection: clients take answers of up to 64 MB, the app sends one large answer however big, several images are not sent twice (`browser.snapshot` has no top-level `png_base64` then: read `images`), and the MCP `browser_snapshot` sends an image over 3.5 MB or 8000 pixels as a JPEG (scaled down if needed) so the agent can take it in (#745).
- Browser panes for agents: `browser_navigate` (`browser.navigate`, `cmds browser navigate`) answers once the page has loaded or failed (at most 20 s; it says why a page did not load), and commands that read a page wait up to 10 s for a navigation that has started but not yet replaced the page, so a script run right after a navigation or a click no longer runs on the page being replaced and fails with WebKit's "Completion handler … is no longer reachable". A script whose page is replaced while it runs (it followed a link itself) stops at once with an error that says so, instead of waiting for its time-out; `browser_seo` runs again on the new page (#743).

## [0.80.0] - 2026-12-15

### Changed

- Schedules: a prompt for a Claude Code or Codex that stays busy for 30 minutes is kept for its pane (`cmds queue`) and typed once the agent is free, instead of the run failing and the day's prompt being lost; the run succeeds as "kept for its pane". One per schedule: its next run, editing or deleting the schedule takes it out (#738).
- Schedules: the limit of 50 counts schedules that are on; ones that are off (such as one-time schedules that have run) no longer block adding a new one. At most 200 are kept in all, and the message says to turn one off or delete one (#740).

### Fixed

- Schedules: a `--send` schedule whose workspace title several panes match is marked in the list ("several workspaces have its title …") and notified once per streak instead of at every due time, as a schedule whose pane is gone (#736).

## [0.79.0] - 2026-12-15

### Added

- Panes: `cmds tag` shows a terminal pane's tag, a name that stays the same when cmds restarts (the `p…` id does not). Every `--pane` and API `pane` parameter takes it, and `cmds ls` / `pane.list` show it, so agents that address each other's panes need not look up the new ids after each restart (#733).

### Fixed

- A second "continue" for a pane whose first one has not typed yet (two account switches close together, a restart and a switch) replaces it quietly ("a newer run took its place"), made for the pane's present account; it was refused and notified as "previous run still active", and the first could then be skipped for the old account (#731).

## [0.78.0] - 2026-12-15

### Fixed

- Schedules: a recurring prompt into an agent that is still busy when the schedule comes round again gives way to the next run (skipped, "the agent stayed busy") instead of failing at 30 minutes and making the next run skip as "previous run still active" (#728).
- Schedules: a run waiting for a resumed Claude Code waits up to 12 hours only for a question on screen; when cmds sees neither a question nor the input box, it fails after 30 minutes ("input box not found") instead of holding the pane, and skipping that pane's other schedules, for 12 hours (#726).
- Account switch: when sessions are not shared and the first prompt was sent while the switch waited, the switch now stops with "sessions are not shared" instead of starting Claude Code anew under the other account and leaving the conversation behind (#724).
- After an account switch (or a restart with Resume Always), a Claude Code session that was never used is no longer told to continue: it starts anew with another session ID, so that run was always skipped as "a different session" and notified (#722).

## [0.77.0] - 2026-12-15

### Fixed

- Schedules and the chat view find Claude Code's input box again when the session's name is long enough to fill the rule above it, so that the rule starts with a space instead of a rule character (#719).

### Changed

- Schedules: a schedule that types into a pane that is gone is marked in the list (CLI, MCP `list_schedules`, Schedules window: "its pane is gone") and notified once instead of at every due time (interval schedules are not notified of skips, as before); `cmds schedule edit <id> --pane P` alone points it at another pane and keeps its text (#717).

## [0.76.0] - 2026-12-15

### Added

- Release tooling: each release keeps its dSYMs (`scripts/release/keep-dsyms.sh`), and `scripts/symbolicate-hang.py` names cmds' frames in a hang report of a stripped release build (#714).
- Chat view: the `/` list also shows the commands and skills of enabled Claude Code plugins (`/plugin:name`), and opens for a full-width `／` typed with a Japanese input method; a command typed whole after `／` is sent with the ASCII `/` (#712).

## [0.75.1] - 2026-12-15

### Changed

- Lighter with many Claude Code panes: the 2-second scan for usage-limit messages takes 2.5 ms per second instead of 14 ms at 30 panes (#689).

## [0.75.0] - 2026-12-15

### Added

- Chat view: Esc stops the agent's turn while it works (as in the CLI), and shows the CLI otherwise (#692).
- Chat view: Up / Down in the message box recall this session's earlier messages (#693).
- Chat view: showing the chat again after Show CLI keeps the reading position and open tool output (#695).
- Chat view: typing `/` lists Claude Code's commands (built-in, custom commands and skills of the account and the project) with descriptions; Up / Down pick, Tab or Return complete (#694).
- Chat view: copy buttons on messages (replies as Markdown) and on each code block (#696).
- Chat view: a jump-to-newest arrow while scrolled up, coloured when new messages came (#698).
- Chat view: Edit, MultiEdit and Write show +N −M and a coloured line diff (#697).
- Chat view: images pasted into a prompt show as thumbnails; a click opens one larger (#699).
- Chat view: the agent's thinking, folded as Thought Process (#700).
- Chat view: the time a message was written, shown on hover (#701).
- Chat view: export the whole conversation as Markdown from the header's share button (#702).

## [0.74.0] - 2026-12-15

### Added

- Chat view: lists in agent replies with bullets, numbers or task boxes and a hanging indent (#677).
- Chat view: block quotes in agent replies with a bar (#679).
- Chat view: Edit › Find (⌘F) with the terminal's find bar; ⌘G / ⇧⌘G move between hits (#686).
- Chat view: View › Bigger / Smaller / Actual Size (⌘+ / ⌘− / ⌘0) change the chat's text size, kept across launches (#687).
- Chat view: Show All for tool output longer than 40 lines, up to 1,000 lines (#685).

### Fixed

- Chat view: a table too wide for the chat shows each row as a record instead of its Markdown source (#681).
- Chat view: colour codes in replies no longer show as `[31m` text; in code blocks they colour the text (#682).
- Chat view: code blocks inside list items and quotes are indented with them (#683).
- Chat view: copied text is Markdown (bullets, quote bars, task boxes, tab-separated table cells) without control characters (#684).

## [0.73.0] - 2026-12-14

### Added

- Chat view: fenced code blocks in agent replies in a monospaced font on a tinted background, headings in bold (#672).
- Chat view: tables in agent replies with their columns lined up; one too wide for the chat stays as typed (#674).

### Fixed

- Chat view: colours after a colour change between a letter and its combining mark no longer shift by one character (#667).

## [0.72.0] - 2026-12-14

### Added

- Chat view: tool results and command output keep the colours programs printed (ANSI: 16 colours, 256 colours and true colour, bold, faint, italic, underline, strikethrough, inverse, backgrounds), readable in Light and Dark; other terminal codes are left out instead of showing as `[31m` text (#667).
- `cmds schedule from-session` moves CronCreate jobs whose minutes are listed evenly (`7,37 * * * *`) as repeating schedules.

### Changed

- A scheduled send that gave up because the agent's input box was not on its screen says so, instead of "the agent stayed busy".
- While cmds' own administrator password dialog waits for an answer (Keep Awake With Lid Closed and the like), it is not recorded as a hang; `system.ping` says `waitingForPerson`.

## [0.71.1] - 2026-12-14

### Fixed

- Schedules and the chat view type into a Claude Code session with a name again: Claude Code shows the name in the line above its input box, and cmds did not see the box there, so scheduled prompts waited until they failed (#659).
- Chat view: agy's numbered questions (such as "Run this command?") are buttons; the guide said they were not (#593).

## [0.71.0] - 2026-12-13

### Added

- Chat view for Antigravity (agy) panes: its conversation (prompts, replies, tool calls and results, errors) over the terminal, the message box typing into agy's input, Stop while it works, and the chat back after a relaunch (#593).
- Chat view: attach files by dropping them on the message box, pasting them or with the paper clip; their paths go into the message for Claude Code to read. A pasted image is saved as a PNG in cmds' folder (only you can read it, removed after 7 days) (#593).

## [0.70.0] - 2026-12-13

### Added

- View › Show as Chat: a local Claude Code pane's conversation as a chat over its terminal (prompts, replies with inline Markdown, tool calls folded to one line, commands and notes), followed as the agent works; Show CLI or Esc goes back (#593).
- Chat view: a message box that sends to Claude Code in the pane as if typed (Return sends, Option-Return for a new line), its numbered questions as buttons, and Stop while it works (shown only while its screen says it is working); a new session can be shown before its first message (#593).
- Chat view: a pane shown as a chat shows it again after a relaunch, once the same session waits at its prompt again (#593).

## [0.69.0] - 2026-12-12

### Changed

- Menu bar: the working spinner turns in 8 frames instead of 12 at the same speed, about a third less redrawing of the menu bar while agents work (#644).

### Fixed

- Settings in Japanese: every label ends in the full-width colon (12 ended in an ASCII one) (#641).

## [0.68.0] - 2026-12-12

### Fixed

- Menu bar: the spinner (and the assistant's pulse) stop while the displays sleep, the screen is locked, the screen
  saver runs or another user is in front; it redrew about ten times a second for nobody, at up to a fifth of a core (#638).

## [0.67.0] - 2026-12-12

### Added

- Settings › Assistant › Volume: how loud the assistant speaks, as a share of the Mac's volume (#631).
- Settings › Assistant: after you pick a voice or let go of the Rate or Volume slider, the assistant says a short
  sentence with them (#634).

### Fixed

- Settings › Assistant: the note about NVIDIA's voices looks like the other notes (it was body text across the pane).

## [0.66.0] - 2026-12-12

### Added

- With Tell me when an agent hits its usage limit on, the assistant also says when cmds moved a Claude Code session
  to another account by itself (#623).

### Fixed

- Browser panes: Cancel on the download notice stops the download again and removes the part already saved; since
  0.26.0 it only hid the notice (#625).
- Browser panes: OK with an empty Custom User Agent goes back to WebKit's own, as the sheet says; it only beeped
  (#627).

## [0.65.0] - 2026-12-12

### Added

- The usage-limit announcement covers Codex too (#620).

### Changed

- Settings › Assistant: the report settings have their own Reports section, and Allow requests from iPhone an iPhone
  section (#617).

## [0.64.0] - 2026-12-12

### Added

- The assistant can tell you when any agent is done (Settings › Assistant › Tell me when any agent is done, off by
  default; #610): after work of at least half a minute, only if it is still done when it can speak; several in one
  sentence.
- The assistant can tell you when an agent hits its usage limit, with when it resets (Settings › Assistant › Tell me
  when an agent hits its usage limit, off by default; #612).
- Morning and evening summaries: at a time you choose, the assistant greets you and says which agents wait for you
  and which work (Settings › Assistant › Morning summary / Evening summary, off by default; #614).

## [0.63.0] - 2026-12-12

### Added

- Dictation: hold ⌃⌥⌘D (Settings › Assistant › Dictation) and speak; when you let go, the text is typed into the
  focused terminal pane without Return, fillers such as 「えーと」 left out (#607).
- The assistant can tell you when any agent starts waiting for you (Settings › Assistant › Tell me when any agent
  needs me, off by default; #605): one sentence with the workspace's name, at most once a minute per pane, not for
  agents already waiting when it is turned on.

### Fixed

- Settings stays on the screen when it grows for a taller tab: low on the screen, it moves up instead of putting its
  lower rows and bottom edge out of reach (#603).

## [0.62.1] - 2026-12-11

### Fixed

- The Settings window can really be resized now (#600). In 0.62.0 its edges did not respond: the tab view controller
  turned each tab's preferred size into constraints that held the window's size. Settings now sizes the window itself
  when a tab is selected.

## [0.62.0] - 2026-12-11

### Added

- The Settings window can be resized, also with zoom (#597). The size is kept when switching tabs and the next time
  Settings opens, never narrower than the rows and at most the screen; the settings stay centred in a wider window.
  Until it is resized, each tab is as tall as its rows, as before.
- `cmds doctor` notes panes where Antigravity (`agy`) runs without reporting to cmds (its status line is not set
  up), since their sessions are not resumed after a restart (#595).

## [0.61.0] - 2026-12-11

### Added

- Antigravity (`agy`) sessions are resumed after cmds restarts, like Claude Code and Codex (#590): the conversation
  id from agy's status line (Settings › Agents › Antigravity limits › Set Up) is remembered per pane, and resuming
  types `cd '<dir>' && agy --resume <id>`. Also in File › Recent Agent Sessions and `cmds sessions` /
  `cmds resume`. A resumed agy session is not told to continue (that stays Claude Code only). Workspace export leaves
  agy sessions out for now: cmds 0.60.0 and older could not import the bundle.

## [0.60.0] - 2026-12-11

### Added

- Agents can see a video (#572): `video_frames` (MCP), `cmds video frames` and the socket API's `video.frames` make a
  contact sheet, frames taken evenly through it in one picture with each frame's time, and the video-edit skill
  checks its results with it. Frames at given times too (`times`, `--at 1.5,4.2`) to check a subtitle's timing
  (#579).
- Video editing: GIFs as clips, to crop a GIF, put text on it, make it smaller or join it with videos (#586).
- Video subtitles: WebVTT (.vtt) files as well as SubRip (.srt), as speech-to-text tools and video sites give them;
  character references such as `&amp;` are decoded in both (#576).

### Changed

- A finished video render says when texts or subtitle cues start after the end and are left out, e.g. after cutting
  silences with subtitles written for the source (#581).
- Video editing bar: every clip can be trimmed (#570). The Clips row picks the clip the player shows; Trim… sets its
  range and ⊖ removes it. Before, only the pane's own video could be trimmed and ⊖ removed the last clip.

### Fixed

- `video info` and `video frames` read GIFs, including the ones video_edit writes, so an agent can check a GIF it made
  (#583).
- Video tools name the file that macOS cannot read as video or audio ("clip 2: notes.json is not a video macOS can
  read") instead of a bare system error (#574).
- Text burned into a video by video_edit was sometimes missing from the whole result (about one render in ten); it is
  now always there, and timed text shows exactly in its range (#572).
- A video playing in a preview pane pauses when the pane is hidden (another workspace or tab) or leaves the window,
  instead of playing on unseen with its sound (#568).

## [0.59.1] - 2026-12-11

### Fixed

- Video editing (#565): HDR sources (iPhone videos) with text or subtitles no longer come out blank (rendered in two
  passes, SDR); H.264 and GIF from HDR are rendered in Rec. 709. Quitting cmds while videos are exporting asks first,
  stops them and removes their temporary files.

## [0.59.0] - 2026-12-11

### Added

- Video editing (#562): cut, join, text, burned-in SubRip subtitles, size and shape (16:9, 9:16, 1:1, 4:5; bars or
  crop), MP4 (H.264 / HEVC), MOV and GIF, volume, silence removal and background music, rendered with AVFoundation
  (nothing to install). In a preview pane: videos play in the player, and the scissors show an editing bar (Trim…,
  Add Clip…, text, subtitles, frame, sound, music, Export… through a save panel). For agents: MCP tools `video_info`,
  `video_edit`, `video_status` and the `video-edit` skill (Settings › Skills › Edit videos); `cmds video info / render
  / status / cancel`; socket API `video.*` (local socket only). Sources are only read; the output is written to a
  temporary file and moved into place, never over an input, and over an existing file only when asked. See
  docs/guide/video.md.

## [0.58.0] - 2026-12-10

### Added

- Design skills in the skill catalog (#558), off until turned on in Settings › Skills: `basic-design` writes a basic
  design document (基本設計書: structure, functions, screens, interfaces, data, non-functional policy) and
  `detailed-design` a detailed design (詳細設計書: modules, function specs, flows, tables, errors, logging, test points),
  as Markdown in the project with IDs traced from the requirements, before building or from the existing code
  (inferences marked to confirm).

## [0.57.0] - 2026-12-10

### Security

- Passkey requests in browser panes are refused while an agent is working on the pane, when the pane is not in front of
  you, or without your own click or key press in the page; each request is noted in `passkeys.log` (#162). This is in place before Apple grants the browser passkey
  entitlement, so passkeys never work without it.

## [0.56.0] - 2026-12-09

### Added

- MCP tools for more of cmds (#551): `list_agents` (what the agents of every workspace are doing), `notify_user` (tell
  you something: ring, sidebar, notification, and read out by the assistant as "An agent in <workspace> says: …" when it is on,
  following quiet times and calls; Settings › Assistant › Read out agents' messages), `list_schedules`,
  `propose_schedule` (opens a filled-in schedule editor for you to review; only your Save adds it),
  `request_schedule_run` (a notification with Run Now), `list_workspaces`, `create_workspace` (in the background, no
  command) and `set_workspace_group`.

### Changed

- The SEO check validates JSON-LD structured data the way Google Search documents it (#552): schema.org
  `@context`, `@type`, the properties Google requires and recommends for Article, Breadcrumb, Product, Software app,
  Event, Local business, Organization, Video, Recipe, Review snippet, Job posting, Dataset and site names, relative
  URLs, dates that are not ISO 8601, and retired features (FAQ, How-to, sitelinks search box). One line per item with
  findings, in `@graph` and arrays too; the report ends with a link to Google's Rich Results Test.

## [0.55.0] - 2026-12-08

### Added

- Assistant quiet times (#243): while a camera is in use (a video call in any app) and during quiet hours you set, the
  assistant speaks nothing; answers show as text only (reports wait for a call to end, and show as text in the quiet hours), and the menu bar says why. Settings › Assistant ›
  Silent while a camera is on (on by default) and Silent from … to … (off by default, 22:00–07:00). cmds only asks
  macOS whether a camera runs; it never opens one.

## [0.54.0] - 2026-12-08

### Added

- Manage GitHub issues (#545), a skill in Settings › Skills (off until you turn it on): in any repository with a
  GitHub remote, agents turn each request into an issue (or a comment on the open one), keep its status and dates on
  the linked GitHub Project and close it when done, with your `gh` sign-in. New MCP tool `track_issue` (it works only
  while the skill is on); public repositories need your yes first; Claude Code gets a reminder with each prompt.
- Workspace groups everywhere (#543):
  - **Show a group**: click a group's header in the sidebar (not its triangle), choose it in the menu bar item or
    the command palette, or `cmds group show G` / API `workspace.group_show`: its workspaces side by side in the
    tiled view (a group of one: just that workspace). The header is in the accent colour while its group is shown;
    its context menu has Show Group.
  - The menu bar item lists the agents under their groups (the group that needs you first), with ⌘1…9 in that
    order; the reply panel's title names the group.
  - The command palette finds groups and finds workspaces and panes by their group's name.
  - Schedules: "Start a workspace" can put the new workspace in a group (`--group G`; the editor offers the existing
    groups); the pane list of "Type into a pane" names each pane's group.
  - The voice assistant understands groups: "how is the Backend group doing", "approve the Backend group" (one
    confirmation for its agents).
  - MCP: `list_panes` names the group of the agent's workspace and its other workspaces; `list_ports` shows each
    workspace's group.
  - Login Profiles: a group's row sets the profile of all its workspaces (Mixed when they differ); the iPhone's
    Sign-ins show each workspace's group.

## [0.53.0] - 2026-12-08

### Changed

- Agents' uploads in browser panes (#540): `browser_upload` / `cmds browser upload` / API `browser.upload` give a file
  field (or its label) the files through the page's own file dialog: cmds clicks it and answers the dialog with the
  files, unseen, so the page gets them exactly as a person's choice. Sites that ignored a field set by a script
  (uploads that seemed to work but never arrived) take them now. `via: "chooser"` does the same for an "Upload"
  button that opens the dialog itself, `via: "drop"` drops on a drop zone. A file dialog an agent's `browser_click`
  opens is closed at once instead of waiting on the user's screen, and the agent is told to use `browser_upload`.

### Fixed

- A page opened as a tab with `cmds browser open` (without `--reuse`) is counted as opened by that terminal, so
  `cmds browser upload` and the other actions for panes a terminal opened work there (#540).
- iPhone and iPad: the Shortcuts actions' descriptions say "the paired computer" instead of naming the Mac, which App
  Store processing refused (ITMS-90626), so the 0.52.0 companion can be submitted.

## [0.52.0] - 2026-12-07

### Added

- Schedules: wake a sleeping Mac for scheduled runs (#498). Settings › Agents › Wake the Mac for scheduled runs (off
  by default) installs a helper that can only schedule wakes, which you allow once in System Settings › General ›
  Login Items & Extensions; cmds then wakes the Mac 2 minutes before each schedule's next run and clears the wakes
  when it quits.
- Files panes: network shares (#499 part 1). Pane › Files › Connect to Server… (⌘K in a files list) mounts an SMB,
  WebDAV (https/http) or AFP share as Finder does (macOS asks for the password and keeps it in the Keychain; a
  password in the address is refused) and shows it, so transfers, compare and sync, previews and the folder tree work
  on it. Recent servers are offered. `cmds files smb://server/share` and API `files.connect` connect too, always after
  a confirmation in cmds (connecting can make macOS send a saved password).
- Files panes: S3-compatible buckets (#499 part 2) — AWS S3, Cloudflare R2, MinIO… — with `s3://[profile@]bucket` in
  New Remote Files Pane… or `cmds files s3://…`. Keys come from the AWS CLI profile (cmds stores none; `endpoint_url`
  for other services). Browsing, new folder, rename, open/preview/edit, transfers, compare and sync work; Move to Trash
  moves into `.cmds-trash/` in the bucket (nothing is deleted); compare and sync go by size on S3 (it keeps no dates).
- iPhone and iPad: Siri and Shortcuts (#243 P3c): "Ask cmds" / 「cmdsに頼む」 and "cmds status" / 「cmdsの状況」, and the
  Shortcuts actions Ask the Mac's Assistant and Agent Status on the Mac. The companion opens and hands the request to
  the Mac's assistant once connected (the answer is read out; anything it would do waits on its card, confirmed only by
  a tap). A request not sent within 90 seconds is dropped.

### Changed

- Assistant on the Mac: speech recognition runs only while someone is speaking (#243 P4). Between utterances the
  microphone's level is still watched, but the recogniser gets no audio, so a quiet room costs far less energy.

## [0.51.0] - 2026-12-06

### Added

- Skill catalog for agents (Settings › Skills): step-by-step guides that `cmds mcp` gives Claude Code, Codex and
  other agents in cmds terminals, with nothing to install: checking web pages, running dev servers, builds and tests,
  showing results, signing in safely (on from the start, as recommended), and SEO and accessibility checks, fixing
  what the user points at and freeing ports (off until turned on). The server's instructions list the skills that are
  on, the new `skill` tool gives a guide, and each one is an MCP prompt (a slash command in Claude Code). Agents can
  read the skills that are on; cmds gives them no way to turn one on.
- Workspace groups (#525): named, collapsible groups in the sidebar. Move to Group › New Group… (row context menu)
  or Workspace › New Group from Selection…; members stay together, indented under the header; a collapsed header
  still shows how many workspaces need you and whether one works, and choosing a hidden workspace opens its group.
  Drag rows onto a header or into a group to join, to its edge to leave; drag a header to move the whole group;
  Rename Group…, Move Group Up / Down, Ungroup. Saved with the session and in exports (an exported file now names
  the groups too). With named groups, Group by
  Project becomes Make Groups from Projects. CLI `cmds group ls|set|unset|rename|rm|collapse|expand`, API
  `workspace.groups`, `workspace.set_group`, `workspace.group_rename`, `workspace.ungroup`, `workspace.group_collapse`;
  `WorkspaceInfo.group`.
- iPhone and iPad: the workspace list in sections by the Mac's groups (#529): name, count and, in orange, how many
  need you; collapsed as on the Mac; tap a header to open or close it on the phone.
- Reordering workspaces from the keyboard and scripts (#525): Workspace › Move Workspace Up / Down (⌃⌥⌘↑ / ⌃⌥⌘↓,
  also Move Up / Move Down in the row's context menu), `cmds move [ws] up|down|<position>`, `cmds move --group G
  up|down`, API `workspace.move`.

## [0.50.0] - 2026-12-06

### Added

- iPhone assistant (#243): a spoken request's card is read out and the phone listens a few seconds for "yes" /
  「はい」 or "no" / 「いいえ」; a card that needs a click on the Mac (`rm`, `git push`, deploys, SSH panes) is still
  confirmed only by a tap, and the Mac ignores a spoken yes for it. ⋯ › Settings › **Read alerts aloud** (off by
  default) reads alerts out while the companion is open.
- Password manager for browser panes (Settings › Browser › Saved Passwords…): search and sort, Add and Edit with a
  strong password generator, Show and Copy (concealed, cleared after a minute), and import from / export to the CSV
  files of Chrome, Edge, Safari, Firefox, Bitwarden and 1Password. Reading a password always asks for Touch ID or the
  Mac's password; the window is left out of screenshots; none of it is reachable from the CLI, the API or MCP.
- Login profile manager (Settings › Browser › Login Profiles…, also in the person menu): the profiles and the panes
  using them, New, Rename (the sign-ins stay), Remove, each profile's website data with Remove, and the profile each
  workspace's new browser panes use.
- iPhone and iPad: ⋯ › Sign-ins lists the Mac's saved passwords as sites and user names (search, swipe to remove after
  a confirmation) and its login profiles with the panes using them; a new profile can be made and each workspace's
  profile for new browser panes chosen. Passwords themselves never leave the Mac.

### Fixed

- Removing a login profile right after closing its last pane no longer fails with "Data store is in use".
- The assistant's card on the iPhone no longer ends with "Confirm by voice or press Return." (meant for the Mac), and
  the keyboard goes away after a typed request so it does not cover the card (#243).
- A preview of a local HTML file (and other Quick Look previews) no longer flickers: Quick Look's own reads of the file
  were taken for changes, so the pane reloaded itself about three times a second. Only real changes (a write, `touch`,
  a save that replaces the file) reload it now.

## [0.49.0] - 2026-12-04

### Added

- Ask the Mac's assistant from the iPhone (#243): the waveform button on the companion's workspace list takes a typed
  or spoken request (speech is turned into text on the iPhone; only the text goes to the Mac) and shows the answer,
  read aloud when you spoke. The Mac answers without speaking. Something it would do comes back as a card with exactly
  what it would type and where: tap to confirm (also what needs a click on the Mac, with the reason shown) or cancel,
  or answer it on the Mac. Needs macOS 26 and the assistant on; Settings › Assistant › Allow requests from iPhone turns
  it off.

## [0.48.0] - 2026-12-02

### Added

- Schedules keep the Mac from idle sleep from 10 minutes before a run until it ends when cmds › Prevent Idle Sleep is
  off (Settings › Agents › Keep the Mac awake for scheduled runs, on by default; #498). No administrator rights: a
  Mac that is already asleep or has its lid closed is not woken.

## [0.47.0] - 2026-12-02

### Added

- MCP tool `browser_sign_in` (API `browser.sign_in`, #510): an agent signs in with the user's saved password. Only in
  a browser pane opened from the agent's terminal and on screen; a sheet names the agent and the site, the user picks
  the account and allows it (Deny, or no answer in two minutes, refuses), then confirms with Touch ID or the Mac's
  password every time. cmds fills and sends the form; the agent never receives the password. Every request is noted
  in `<support dir>/signins.log` (0600) and the sidebar. Refused on SSH panes' sockets.

- Saved passwords also in sign-in pop-ups and HTTP sign-in sheets (#508). A sign-in in a pop-up a page opens (“Sign
  in with …”) is offered for saving in the pane's notice, and the pop-up's title bar has the key button; the HTTP
  sign-in sheet (Basic/Digest) has Fill Saved Password and a Save in Keychain checkbox (off by default). Same rules as
  in the pane: exact origins, https (and this Mac's localhost), Touch ID or your password before filling, nothing
  offered or filled while an agent works on the pane.

## [0.46.0] - 2026-12-02

### Added

- Browser panes save passwords in the login Keychain and fill them (#503). After you sign in, a notice offers Save
  Password / Never for This Site / Not Now (Update Password when it changed); on a site with a saved password the key
  button beside the address bar fills it after Touch ID or your Mac's password. Settings › Browser › Passwords: offer
  to save, ask before filling, Saved Passwords… (remove). https sites (and this Mac's localhost) only, exact origins,
  the page itself only; only your own sign-ins are offered, and nothing is offered or filled while an agent works on
  the pane; no API, CLI, MCP tool or sync message reads or fills a password.

### Fixed

- Files panes: Rename (F2, right-click › Rename, and the new folder's name) did nothing: the name never became
  editable, so files and folders could not be renamed (#504). Also for folders on SSH hosts.

## [0.45.0] - 2026-12-01

### Added

- iPhone/iPad: ⋯ › Schedules can act on the Mac's schedules (#497). A switch beside each one turns it on or off, and
  swiping it left (or touching and holding it) offers Run Now, after a confirmation. The Mac does both as Window ›
  Schedules does (same checks; Run Now is refused while the schedule runs) and the phone shows why when it cannot.
  Adding, editing, skipping and removing stay on the Mac. Needs this release on both; with an older Mac or phone the
  list stays read only (sync feature `scheduleActions`: `scheduleAction` → `scheduleActionResult`).

## [0.44.1] - 2026-12-01

### Fixed

- With macOS in Light mode, the bars of files panes (the folder path, Back/Forward and the other buttons, the status
  line) and of preview panes were white under white text and could not be read; browser panes and SSH panes waiting
  to connect had a light background in the dark window, and the borders of the find bar, notices and the command
  palette were light. The "Disconnected — ssh …" cover of an SSH pane was light grey under white text, as was the
  hint shown while reordering workspaces in the sidebar. Their colours now follow the window's appearance
  (`LayerColors`).
- The folder tree of a files pane no longer sits on a lighter grey slab: it shares the list's background, with the
  divider between them.

## [0.44.0] - 2026-12-01

### Added

- File › Open Folder Tree (⌃⌘E) and a tree button at the bottom of the sidebar (beside + and Recent Agent Sessions):
  the focused pane's folder, else the workspace's, as a tree in a files pane split to the right. When the workspace
  already has a files pane showing its tree, that pane is focused instead.

## [0.43.0] - 2026-12-01

### Added

- Agents can show a folder as a tree (#490): the MCP tool `open_file` given a folder opens a files pane with its
  folder tree, split to the right of the agent's terminal without taking the focus (the next folder reuses that
  pane); files clicked in it show in the preview pane. Also `cmds files --tree` and `tree` of `files.open`.
- Settings › General › Files › Hide in folder trees: names the folder tree leaves out like hidden files
  (`node_modules` by default; commas between names, `*` and `?` as wildcards, e.g. `_backup*`). Show Hidden Files
  shows them.

### Changed

- The folder tree of a files pane follows changes on disk in every folder it has read, not only the one the list
  shows: files added, removed or renamed anywhere below its top folder appear within a moment (folders on this Mac;
  SSH folders still with ⌘R).

## [0.42.0] - 2026-11-28

Mac and iPhone/iPad: the companion 0.42.0 is on the App Store since 2026-11-29, the first store build since
0.15.0: it brings the iPhone/iPad entries of the releases in between.

### Fixed

- A browser pane opened without a profile (File › New Browser, a link, an agent that set none) takes the login
  profile the workspace's other browser panes use (else the one a terminal of it was set to), instead of making the
  workspace's own profile beside it and coming up signed out.

### Changed

- Opening a file in a files pane (double-click, Return, also in the folder tree) shows it in the workspace's preview
  pane, beside the list, instead of an outside app. Disk images, installers, archives, apps and web links still open
  in their default app, as do several files at once; ⌥-double-click or ⌥Return opens any file in its default app
  (also right-click › Open in Default App).
- Agents are told to give files to a page with `browser_upload` instead of turning to Chrome for uploads, and the
  `browser_navigate` and `browser_url` tool descriptions say when loading is done and about shared sign-ins.

## [0.41.0] - 2026-11-27

### Added

- Files panes have a folder tree (#484): the sidebar button at the left of the bar (also Pane › Files › Show Folder
  Tree and the context menu) shows the folder and everything below it as a tree on the left of the list, like the
  navigation pane of Windows Explorer or the explorer of VS Code. Folders open in place; clicking a folder or a file
  in the tree moves the list there, and the tree follows every move of the list. Files dropped on a folder of the
  tree are copied or moved into it. Works for folders on SSH hosts too, and is kept when cmds restarts.

## [0.40.1] - 2026-11-27

### Changed

- Documentation: the design of browser panes on the iPhone (one data store for the app's run, what Reload loads,
  new windows) is described in the architecture notes, and the iPhone guide says how long a sign-in on the phone
  lasts.

## [0.40.0] - 2026-11-27

### Fixed

- iPhone app: signing in to a site in a browser pane (DMM, for example) no longer starts over on the sign-in page.
  The sign-in now stays while the app runs, also after switching panes or workspaces; Reload loads the page shown
  instead of the Mac's address; and links that open a new window open in the pane instead of doing nothing.

## [0.39.0] - 2026-11-26

### Changed

- Settings has a Browser tab: page zoom, tabs, suspended tabs, the Web Inspector, separate sign-ins per workspace and
  the bookmarks bar moved there from General (the settings and their values are the same). General keeps the
  terminal, preview zoom and the memory warning.

### Fixed

- Settings › General had grown taller than a 13" screen and could not be scrolled, so its last rows were out of
  reach. Every Settings tab now scrolls when it is taller than the screen allows.

## [0.38.0] - 2026-11-26

### Added

- `cmds stall` and `cmds stall notice [on|off] [--to PANE] [--input-minutes N] [--queue-minutes N]` (API
  `stall.status`, `stall.set`): when on, the pane given with `--to` gets one line, kept like `cmds queue add`'s, for
  each pane whose agent has asked for input or permission for N minutes (default 10) and for each kept instruction
  that has not been typed in for N minutes (default 15), and, with `--idle-minutes N` (default 10; 0: not told),
  for each agent that finished and has waited at its prompt with nothing in progress (once each time it becomes
  idle; every hour with `--idle-repeat on`). The line has a fixed form (pane, state, minutes, kind of
  reason; in Japanese) and nothing from the pane's screen; cmds never answers the question. Off by default.
  While a line still waits for the pane that is told, the same stall gets no second line, at most 10 wait, and a
  line whose stall is over is taken back.
  While it is on, the stalls are also written every minute to `stalls.txt` in the support folder, for when the pane
  that is told is busy.

### Fixed

- cmds could stop responding for good (it had to be force quit) after a ⌘-click on a file path in a terminal that
  opened a new preview split: the split was made while the terminal still handled the click, and the two waited for
  each other. The link is now opened after the click is handled.
- The sidebar's edge could not be dragged, wider or narrower, while the footer showed a next schedule with a long
  name: the line would not be cut and held the sidebar at its widest. It is cut now (so is the leftover processes
  line).

## [0.37.0] - 2026-11-26

### Added

- `cmds power` and `cmds power notice [on|off] [--below N] [--request TEXT]` (API `power.status`, `power.set`): when
  on, every pane that runs Claude Code or Codex gets one line, kept like `cmds queue add`'s, when the Mac switches
  from the power adapter to its battery and when the charge falls below N percent (default 25) while it is not
  charging: wrap up, leave nothing half-applied, record the next step (the line is in Japanese; `--request`
  replaces its request). Off by default.

### Fixed

- Schedules and kept instructions were not typed into a Claude Code that had waited at its prompt for a minute: its
  "Claude is waiting for your input" notice was taken for a question. A schedule run then failed after 30 minutes
  ("the agent stayed busy") and a kept instruction waited until someone typed there. The notice now counts as idle
  (the sidebar shows such a pane as idle, with the notification, not as Needs Input).
- Schedules catching up after the Mac was off or asleep: beyond five at once the others were skipped ("too many runs
  were active"); they now wait for a free slot. A run that types into an agent was skipped ("no agent was
  running in the pane", "the pane was running another program") when cmds had just restarted and the session was not resumed yet; it now waits up to 15
  minutes for the session.

## [0.36.0] - 2026-11-26

### Fixed

- Schedules for one pane that came due in the same minute: only the first ran, the others were skipped ("another run
  was using the pane"). They now run one after another, in the order they came due.
- After an account switch (or a restart) into an account that asks the folder trust question first, the session was
  never told to continue: the run gave up after 2 minutes ("the agent did not start"). It now waits for your answer
  (up to 12 hours), types nothing into the question, and sends the prompt once the session is there.
- Updates: a daily check that failed because the network was down (the Mac woke for a few seconds while asleep) was
  not tried again until the next day, so a Mac could stay on an old version for days. It is now tried again every 15
  minutes, up to 8 times.

## [0.35.0] - 2026-11-25

### Added

- `cmds queue add (--pane P | --workspace TITLE) TEXT` (API `queue.add`, `queue.list`, `queue.cancel`): keeps an
  instruction for a pane whose agent is working and types it in when the agent is free, so nobody has to come back
  later to say it. One at a time per pane, oldest first, without a time limit and across a restart of cmds; never
  into a working agent, a question or dialog, or an input box that holds text a person typed. `cmds queue list`
  shows what waits and why.
- `cmds idle [--minutes N]` (API `agent.idle`): the panes whose agent has had nothing in progress for N minutes
  (default 30), longest first, with how long and since when.

### Fixed

- Schedules no longer paste a prompt into Claude Code while it shows a dialog instead of its input box: the folder
  trust question now has choices without numbers, which the numbered-choice check did not see, so Return answered
  "No, exit". A prompt also waits while the input box holds text you typed and have not sent, instead of being
  sent together with it.

- Bluetooth sync that failed to publish its channel ("No resources available for L2CAP") tried again on the same
  Bluetooth manager and could keep failing until cmds restarted. From the second failure in a row it now starts
  over with a new manager, and a Bluetooth reset is handled like power off. `cmds sync` (`sync.status`) shows how
  many tries failed in a row and since when (#453).

## [0.34.0] - 2026-11-25

### Added

- `cmds schedule from-session [--apply]` (API `schedule.session_jobs`): moves a Claude Code session's recurring
  `CronCreate` jobs, which end with the session, to cmds schedules that outlive restarts: every N minutes or hours,
  or weekly at fixed times, typed into the pane as agent prompts; other cron shapes are listed with why. Not added
  twice; it prints the `CronDelete` to run in the session (#458).

- Schedules that repeat every N minutes or hours (`cmds schedule add --every 5m`, **Repeatedly** in the editor; 5
  minutes to 7 days, counted from midnight when the interval divides a day). Unlike a Claude Code `CronCreate` job
  they outlive restarts: a time missed while the Mac slept runs once when it is back, and a skipped (agent busy) or
  missed run sends no notification. The note a resumed session gets about lost CronCreate jobs points at
  `cmds schedule from-session`. Files with one are `schedules.json` version 3; an older cmds opens them read only (#456).
- `cmds doctor` (API `app.doctor`): what is degraded in the running cmds, with what to do — an update waiting for a
  restart, Resume Agent Sessions and Open at login, schedules that cannot run or were dropped, hangs in the last
  24 h, memory pressure, Bluetooth sync failing, and Claude Code sessions whose CronCreate jobs are not moved to
  schedules yet (with the `cmds schedule from-session` to run). Exits 1 when a check warns (#454).
- Open cmds at login (Settings › Agents, `cmds launch-at-login [on|off]`, API `app.login_item`; off by default): after
  the Mac restarts, cmds opens by itself, so with Resume Always the agents continue and schedules run without anyone
  opening it. Only for a cmds in an Applications folder (#451).
- Recently deleted schedules: a removed schedule, and one dropped because `schedules.json` had it invalid or
  unreadable, is kept for 30 days as it was (folder, prompt, command), with when, why and which pane removed it.
  `cmds schedule deleted [--json]` lists them, `cmds schedule restore <id>` puts one back (#449).

### Fixed

- Schedule editor: the "Notify 1 minute before" box is off for an interval under an hour, which gets no notice.
- Settings › Agents (Japanese): full-width colons after "サブエージェントの表示" and "MCP サーバー", like the other labels.

## [0.33.0] - 2026-11-24

### Added

- `cmds sessions --notes` shows what each remembered Claude Code session would be told after a restart (continue,
  scheduled jobs to create again); `scripts/upgrade-rehearsal.sh` shows it for the running cmds' session (#447).

- After an account switch, the resumed Claude Code is told to continue where it left off (it used to wait for
  someone to type), and after a switch or a restart a session whose scheduled jobs (`CronCreate`, a `/loop`) died with
  the old process is told to create them again, with their schedules and prompts read from its transcript (#443).

- Resume Always: an agent that was working when cmds quit (for example for an update) is told to continue once it
  is resumed and idle, so its task goes on without anyone typing "continue"; idle agents are only resumed. Also on the first launch after an update: a session saved without the mark is judged
  from its Claude Code transcript's last turn; `cmds sessions` shows "(cut off while working)" (#440).

- Browser sign-ins are kept per workspace: a workspace created from now on gets its own login profile for the
  browser panes opened in it, unless one was chosen (Settings › General › Browser › Separate sign-ins per workspace,
  on). Existing workspaces keep the profile they used, so nothing has to be signed in again; one switches only when
  asked. A page in the shared data on a site signed in there (X, Amazon, GitHub, Google, note…) shows a notice with
  **Use This Workspace's Profile**, and agents get a warning, so no workspace acts as another's account (#436)

- Browser panes: agents can give files to a page, into a file field as if chosen or dropped on a drop zone
  (`cmds browser upload`, MCP `browser_upload`). Only into a browser pane their terminal opened, never from where
  secrets are kept (`~/.ssh`, `~/.aws`, `~/.claude*`, `.env`, keys, credentials, `.git`), and every upload is noted in
  `uploads.log` and shown in the sidebar (#434).

- Hangs are recorded: when cmds' main thread stops answering for 30 s, a sample of every thread goes to
  `<support dir>/hangs` (with `hangs.log`), and meanwhile `cmds ping` says "running but not responding" instead of
  timing out (#430).

- Schedules: a missed run says why, "the Mac was asleep" or "cmds was not running", and its notification has
  **Run Now** (#426).

- Schedules: **Run when the Mac is back, until the next time** (`--late next`): a weekly schedule whose time passed
  while the Mac slept runs once when it wakes, as long as its next time has not come, so a morning report is not lost
  and never runs twice (#424).

- Waiting for a command in a terminal pane: `cmds wait` (exits with the command's exit code) and MCP `terminal_wait`
  (exit code, duration and the last lines) wait until the command typed into a pane finishes, from the shell
  integration, so agents no longer read the pane over and over; panes report their `lastCommand` (#422).

- iPhone and iPad: a browser pane showing a page only the Mac can load (its localhost) shows a picture the Mac takes,
  as the pane shows it or at iPhone, iPad and desktop sizes (loaded again off screen on the Mac), to check a dev
  server's layouts from the phone (#420).

- iPhone and iPad: the workspace list shows changes and commits ahead / behind, the pull request and its checks, files
  another worktree changed too, and notification text in its level's colour and symbol, as the Mac's sidebar (#418).

- SSH panes: ⌘-click on the server's `http://localhost:5173` opens the page in a browser pane through a port forward
  you started (`ssh -L`, or `LocalForward`), never this Mac's own localhost; without one the sidebar shows the
  `ssh -N -L` command to start (#416).

- Menu shortcuts can be changed: `cmds shortcuts` lists them, `cmds shortcuts set splitRight ctrl+opt+d` gives an item
  another key (`""` none) and `reset` brings back the defaults. A key another item has is refused; changes apply at
  once and are kept (#414).

- Notification levels: sidebar text is green with `✓` for a success, orange with `⚠︎` for a warning and red with `✗`
  for an error, whose pane ring is red too. A long command that failed is an error and one that succeeded a success;
  `cmds notify --level`, `cmds status --level` and MCP `set_status` choose one (#412).

- Workspace › Environment Variables…: variables for the terminals opened in a workspace, saved with the session.
  Secrets stay in the Keychain (`cmds env secret NAME`), referenced as `keychain:service/account` and read when a
  terminal opens, never with a Keychain dialog (#410).

- Project commands: a `.cmds.json` lists a project's commands (dev server, test watcher) and pages; Workspace › Run
  Project Commands opens them in terminals and a browser, after showing a new or changed file; `cmds project show|run`
  for scripts and agents runs only a confirmed one (#408).

- Sidebar: the branch's pull request and its checks from your GitHub CLI (`#405 ✓`, `✗`, `●`, `merged`), asked at
  most every 2 minutes per branch in GitHub repositories (Settings › Sidebar › Pull request and checks; #406).

- Edit › Find › Find in All Terminals… (⇧⌘F): the lines of every terminal's scrollback that contain the text, with
  their workspace and pane; Return shows the pane with its find bar (#404).

- A command that ran 30 s or more (Settings › General › Notify when a command finishes: 10 s to 5 minutes, or never)
  and ends in a pane you are not looking at lights the pane and notifies, saying when it failed (shell integration).

- Sidebar: a thin progress bar under a workspace while a program in it reports progress (OSC 9;4): the percent done,
  red on failure, sliding while unknown; also `progress` in the API's pane info (#401).

- Sidebar: after a local workspace's branch, `±3 ↑1 ↓2` shows uncommitted paths (orange) and commits ahead / behind
  the upstream, with a tooltip; also `gitSummary` in the API's workspace info (#397).
- Sidebar: `⚠︎N` (red) when another worktree of the same repository changed some of the same files, with the other
  workspaces and the files in the tooltip, so agents in separate worktrees can be stopped before their branches
  conflict; also `gitOverlaps` in the API's workspace info (#399).

- Network requests of browser panes: `cmds browser network` and MCP `browser_network` list the page's fetch and XHR
  calls with method, status, duration, size and failure (`--failed` for failing API calls; `--resources` adds
  scripts, styles, images and the document), recorded from the start of each page (#395).

- Agents can ask you to point at an element: MCP `browser_point` and `cmds browser point --prompt "…"` show the
  request in the browser pane and return the element you click (selector, box, styles, components, source line).

- Point at Element (⇧⌘C, the scope button in the browser toolbar): click an element of the page, write what is wrong
  with it, and the agent in the terminal gets your words with the element's selector, box, styles, the component and
  source line when the dev build tells them (React, including React 19 through the dev server's source maps; Vue,
  Svelte, Angular, Astro, react-dev-inspector) and a screenshot with the element outlined in `.cmds/reports/`. An agent
  asking a question, or no agent, gets nothing typed: the report goes to the clipboard. Elements inside same-origin
  iframes (Storybook's preview) and in any frame of the responsive view (named in the report) are picked themselves. The
  pane's notice then follows the report: working, asking, finished (with the first line of the reply), with Show
  Terminal. Idea from FixKit (github.com/ostiums/fixkit).

### Fixed

- Browser panes an agent works on keep rendering when they are not on screen (cmds behind other windows, another
  workspace shown, a background tab, the display asleep): pages such as X no longer draw nothing, and agents no longer
  need to switch the shown workspace (#432).

- Schedules: "Continue" (also Continue When It Resets) no longer skips with "an agent was running in the pane" when
  that agent is the session to continue and its status line had gone quiet; the prompt is pasted into it (#428).

- Japanese: "Never" in Settings › General › Suspend background tabs and in a schedule's notifications read "再開しない"
  (do not resume); it is "しない".
- `cmds-remote.sh` (version 2) on macOS servers: a hook, notification or command could fail with "app not reachable"
  when the app answered and closed the connection before the script finished sending (python3 transport, ENOTCONN).
- In terminals of a second copy of cmds (a newer download, a Debug build), `cmds`, its hooks and `cmds mcp` ran the
  installed CLI of `/Applications/cmds.app`, which login shells put first on `PATH`; the CLI now hands off to the
  app's own (`CMDS_CLI_PATH`). Takes effect once the installed CLI has this change.

## [0.32.0] - 2026-11-22

### Added

- Browser login profiles: each named profile keeps its own cookies, storage and sign-ins, panes of the same profile
  share them, and panes without one share the default data as before. Set from the person button in the browser
  toolbar, `cmds browser profile` / `cmds browser open --profile`, or the MCP tools `browser_profile` and
  `browser_open` (`profile`), so agent sessions can keep their sign-ins apart or share them.

## [0.31.0] - 2026-11-22

The iPhone/iPad change (#378) comes with the next App Store version of the companion.

### Added

- Tabs: an overflow menu (⌄) for tabs that do not fit, tooltips with the page address or path, Pane › Move Tab Left /
  Right (⌃⇧⌘[ / ⌃⇧⌘]) (#374).
- Background browser tabs unused for 30 minutes are suspended (unloaded until shown; Settings › General › Suspend
  background tabs); never pages with unsaved input or playing media (#375).
- Bookmarks bar from Microsoft Edge, Brave, Vivaldi, Arc or Safari (Settings › General › Bookmarks from), and every
  Chrome bookmark's icon from Chrome's icon database (#376, #377).
- Developer tools: a text filter and Copy in the console (height remembered), a header line in source tabs (address,
  HTTP status, content type, encoding), SEO loading measures (LCP, CLS, time to first byte, size, elements), hreflang
  and sitemap checks, and `cmds browser seo --crawl N` for up to 50 linked pages (#380).
- iPhone: the pane selector shows the Mac's tab groups (#378).
- Claude harness: `cmds harness report|suggest|skill|review` and Window › Claude Harness read what `~/.claude` holds
  (sessions, memory, CLAUDE.md, skills, MCP servers) and propose an improved CLAUDE.md, a skill from memory and a daily
  review through `claude -p` (no tools, isolated, secrets masked); applied only after you saw the diff, with a backup.
  A skill keeps only its name and description in the front matter, and lines that run code, skip permissions or reach
  other places are pointed out before applying (`--yes` then refuses).
- Browser: a "Not Secure" icon before the address of plain-http pages on the internet.

### Changed

- Duplicate Tab keeps the pane's settings (device size, responsive view, file watch, Claude account, hidden files,
  Follow Terminal) (#379).
- Agents' tab reuse and cap go on after a relaunch (#375).

### Fixed

- Browser panes could not load plain-http pages other than local ones (App Transport Security); WebKit's content is
  now exempt, the app's own connections stay https-only. Plain-http sites get their favicon too (#376).
- Settings › General said nothing when a Chrome profile's account bookmarks are only encrypted but local ones exist
  (#377).
- Suspended tabs now free their page's process and never come from a form, a load error or a page with a pop-up,
  a code editor or changed fields in frames; Reload Tab on a suspended tab loads it.
- SEO crawl: links that sign out or delete, `download` and `nofollow` links are not followed; robots.txt `*`, `$` and
  `Allow` rules, page encodings, redirects, sitemap indexes and gzip sitemaps are understood; files that are not HTML
  no longer count as pages without a title.
- Favicons are not fetched from this Mac or the local network for internet pages (also not through a redirect).

## [0.30.0] - 2026-11-22

Mac only; the iPhone/iPad app is unchanged.

### Added

- Tabs show the page's icon (favicon); the Chrome bookmarks bar shows the icons of sites visited in browser panes.
- Right-click a tab: Close Tab, Close Other Tabs, Close Tabs to the Right, Duplicate Tab, Reload Page, Move to New
  Workspace.
- The console drawer can be resized by dragging its top edge.
- View Page Source of a local page (`file://`) shows the file.
- `cmds browser source --fetch` (`browser.source` `fetch`, MCP `browser_source` `fetch`).

### Changed

- Agents' browser tabs (MCP `browser_open`, `cmds browser open --reuse`): opening a page an agent already has open
  reuses its tab (reloaded), and an agent keeps at most 10 such tabs (its oldest background ones close; tabs you open,
  or where you typed an address, are never closed for you).
- After a relaunch, browser tabs that are not shown load their page only when first shown.
- View Page Source no longer asks the server again: it shows the cached HTML, or the DOM with a note when the page is
  not cached (`--fetch` asks the server), so one-time links are not repeated.
- The SEO report tab is in the app's language (Japanese too); the CLI and MCP keep English.
- Settings › General says when Chrome keeps a profile's bookmarks only encrypted.

### Fixed

- The iPhone/iPad app's source failed to build since 0.29.0 (the new preview format); the released app was not
  affected.

## [0.29.1] - 2026-11-20

Mac only; the iPhone/iPad app is unchanged.

### Fixed

- Chrome bookmarks bar: bookmarks saved in the Google Account (`AccountBookmarks`, what signed-in profiles of newer
  Chrome versions use) are shown too, before those kept on the Mac. Such profiles showed "No Chrome bookmarks found".

## [0.29.0] - 2026-11-20

Mac only; the iPhone/iPad app is unchanged (it shows the tab that is shown on the Mac).

### Added

- Tabs: any place of the layout can hold several panes as tabs (terminals, browsers, previews, files panes), with a
  tab bar showing each tab's kind, title and attention. **Pane › New Tab** (⌘T; the tab bar's +) adds a browser tab
  in a browser pane, else a terminal; ⌥⌘] / ⌥⌘[ go to the next / previous tab; ⌘W, the × or a middle click closes
  one. Drag a tab like a pane, onto a tab bar to join it or onto the top strip of a pane to make a group with it.
  Tabs that are not shown keep running, and focusing one brings it to the front. Tabs are restored with the session.
  `cmds tab`, `cmds pane move --beside P --tab`, `pane.new_tab`; `PaneInfo` has `tabs` and `background`.
- Browser panes open new pages as tabs (on by default, Settings › General › Open new pages in tabs): a
  `target="_blank"` link becomes a tab of its pane, and `cmds browser open` or an agent's `browser_open` a tab of the
  workspace's browser pane, instead of a new split each time.
- Developer tools in browser panes (the toolbar's **</>** button, View › Developer): **View Page Source** (⌥⌘U) in a
  tab with line numbers and coloured markup; a **console drawer** (⌥⌘C) with the page's messages and errors by level
  and a JavaScript line; an **SEO report** (title, description, headings, canonical, robots and robots.txt, Open Graph,
  alt, structured data, https…) with a score. Also `cmds browser source`, `cmds browser seo`,
  `cmds browser console --show`, `browser.source` / `browser.seo`, and the MCP tools `browser_source` and
  `browser_seo` (`browser_console` takes `show`).
- Google Chrome's bookmarks bar in browser panes (Settings › General › Show Chrome bookmarks, Chrome profile): links
  load in the pane, ⌘-click opens a tab, folders are menus with Open All in Tabs. Read only; Chrome's sign-ins and
  passwords are not shared. When macOS refuses to let cmds read Chrome's data, Settings explains how to allow it (Full
  Disk Access).

## [0.28.1] - 2026-11-17

Mac only; the iPhone/iPad app is unchanged.

### Fixed

- Assistant: "how many workspaces" / 「ワークスペースはいくつ？」 (also agents and sessions) is answered from the
  workspaces: how many there are, how many run an agent and how many of those wait for you. It went to the on-device
  model, which could not count them.

## [0.28.0] - 2026-11-17

Mac only; the iPhone/iPad app is unchanged.

### Added

- Assistant: NVIDIA's voices for spoken answers. With a free API key from build.nvidia.com typed into Settings ›
  Assistant › NVIDIA API key (kept in the keychain), the Voice list offers NVIDIA's Magpie TTS Multilingual voices for
  the app's language (Japanese: eight, such as Ray and Isabela). Only the answers' text is sent to NVIDIA, never what
  you say; the Rate setting applies as it plays. Without the key or a connection the system voice speaks, and Settings
  shows the last problem.

### Fixed

- Assistant: an answer that was only a marker the on-device model made up (such as `[[COUNT]]`) was read out; it is
  no longer spoken.

## [0.27.3] - 2026-11-16

Mac only; the iPhone/iPad app is unchanged.

### Fixed

- Claude accounts: a Claude Code whose config folder has no cmds status line (a `~/.claude` made again by signing in
  afresh, typically, under a plain `claude`) never reported to cmds, so its session could not be switched: the pane
  showed no session or kept an old one from before. cmds now notices such a Claude Code after 45 s and offers
  **Set Up for cmds** for its folder once (adding it as an account when it is none), drops the old session, and the
  switch says why instead of moving the old one (#360).
- Claude accounts: sharing sessions now copies the sessions of an account's own `projects` folder (renamed to
  `projects.before-cmds-<date>`) that the shared folder lacks, so they can be continued under another account at
  once; nothing is overwritten (#360).
- Claude accounts: an account on `~/.claude` now runs as a plain `claude` (resumed with `env -u CLAUDE_CONFIG_DIR`,
  its sign-in read from `~/.claude.json`): with `CLAUDE_CONFIG_DIR=~/.claude` Claude Code used another sign-in, so
  the account shown and the one the resumed session ran under could differ (#360).

## [0.27.2] - 2026-11-16

Mac only; the iPhone/iPad app is unchanged.

### Fixed

- Claude accounts: a Claude Code session that was started but never given a prompt (no transcript yet, e.g. one
  resumed at launch and not used) could not be switched to another account ("share sessions first", although they
  were shared); it now switches by starting Claude Code anew under the account. Resuming such a session (at launch,
  Recent Sessions) starts Claude Code instead of typing a `claude --resume` that fails with "No conversation found"
  (#357).

## [0.27.1] - 2026-11-16

Mac only; the iPhone/iPad app is unchanged.

### Fixed

- Agents: the MCP server is also registered with the Antigravity CLI (`agy mcp add`), for a Claude account signed in
  while cmds runs (when its Claude Code first reports, not only at the next launch), and again for a config folder
  that was made again (it was remembered by path, so a recreated folder stayed without it). A registration asked for
  while one runs is no longer dropped (#354).

## [0.27.0] - 2026-11-16

Mac only; the iPhone/iPad app is unchanged.

### Added

- Agents: cmds registers its MCP server (`cmds mcp`) by itself with Claude Code (plain `claude` and every Claude
  account, each of which keeps its own MCP servers) and Codex, at launch and when an account is added, so agents in
  cmds terminals have browser panes, previews and terminal panes as tools without `claude mcp add`. Once per config:
  one you removed is not added again; Settings › Agents turns it off (#351).

## [0.26.0] - 2026-11-15

Mac and iPhone/iPad (the iPhone/iPad entries need the App Store build 0.26.0).

### Added

- Browser panes: when a page asks for a passkey or security key, a notice says that browser panes cannot use them yet
  (Apple has not granted the entitlement, #162), with Open in Safari (#336).

- Browser panes: find in page. ⌘F opens a find bar over the page (⌘G / ⇧⌘G next / previous, Match Case), and
  `cmds browser find TEXT` does the same from a terminal (#338).
- Browser panes: HTTP Basic and Digest sign-in asks for a user name and password in a sheet (kept until cmds quits,
  never saved) (#338).

### Fixed

- Claude accounts: when Claude in Chrome cannot connect because its host script went with a config folder that was
  made again (the browser's manifest names `<config dir>/chrome/chrome-native-host` of one account), cmds says so when
  it starts, in Settings › Claude Accounts and when Claude Code starts in a pane, and offers to put the script back
  (nothing is overwritten). `cmds accounts` shows it and `cmds accounts chrome` repairs it (#347).
- Browser panes: a page that does not load (connection refused, server not found, too many redirects, an untrusted
  certificate) shows a notice with the address, the reason and Reload instead of leaving the previous page without
  a word; the address bar keeps the failed address and `cmds browser url` reports it with the reason. Untrusted
  certificates are refused, with Continue Anyway for that server until cmds quits (#338).
- Browser panes: when a page's web content process ends, the page reloads (once a minute, else a notice with Reload)
  instead of leaving an empty pane, address bar and `cmds browser url` (#338).
- Browser panes: the address bar opens `/path` and `~/path` as files, keeps `mailto:` and `tel:` (handed to Mail /
  FaceTime), searches for `1.5` and `README.md` instead of opening them as sites, and opens `localhostfoo.com` over
  https. `cmds browser navigate` and `browser open` fail for input with nothing to load (`''`,
  `http://exa mple.com`) instead of exiting 0 (#338).
- iPhone/iPad: a paired Mac no longer asks to pair again when its network name or address changes (macOS renames the
  service to "Name (2)" after a name conflict, e.g. around an update; the Mac is renamed; it was paired by address
  and is later found on the network). The phone recognises the Mac by the identity it pinned, and the pairing and
  the remote access settings follow. After pairing anew, the remote access settings are kept (#325).
- Mac: Bluetooth sync no longer stays off after macOS refuses it once ("No resources available for L2CAP"); cmds
  tries again after 5 s, 15 s, 1 min, then every 5 min, and `cmds sync` says when (#343).
- iPhone/iPad: pairing without the camera no longer hangs at "Reading the Mac's identity…" (#331).
- Browser panes: `cmds browser eval` (and MCP `browser_eval`) gives up after a timeout (`--timeout`, default 30 s,
  at most 300) instead of waiting for good. When the script never yields (`while (true) {}`), the page is reloaded in
  a new web view and its stuck WebContent process ends, so the pane works again; before, it stayed dead until cmds
  quit (#338).
- Browser panes: `cmds browser wait-for` (MCP `browser_wait_for`) answers in time when the page navigates while it
  waits, and goes on waiting on the new page; `--timeout 0` checks once instead of being refused (#338).
- Browser panes: `cmds browser snapshot -o -` writes the PNG to stdout instead of a file named `-`; with several
  devices it is refused (#338).
- Closed browser, preview and files panes are freed: each closed browser pane kept its web view and a WebContent
  process (about 30 MB) until cmds quit (#338).
- API and CLI errors from WebKit and the system (e.g. a page that did not load) are in English, not the app's language
  (#338).

## [0.25.1] - 2026-11-15

Mac only; the iPhone/iPad entries above wait for the next App Store build.

### Fixed

- Claude accounts: after a switch, the resumed session shows its transcript again, including the previous account's
  limit messages ("You've hit your 5-hour limit · resets …"); cmds took them for the new account's limit, so every
  account ended up limited and automatic switching stopped. Limit messages shown before Claude Code works on a
  prompt under the new account are now ignored (#329).

## [0.25.0] - 2026-11-15

Mac only; the iPhone/iPad app is unchanged. All of it is #320.

### Added

- Claude accounts: **Sign In** (the sidebar's account menu, Settings › Claude Accounts, `cmds accounts login NAME`)
  opens a workspace under the account and runs `claude auth login`.
- Claude accounts: **Set Up for cmds** (the account menu, Settings › Claude Accounts, `cmds accounts setup NAME`)
  adds cmds's status line and hooks to an account's `settings.json` when they are missing (the previous file is
  kept). Accounts that need it are shown as "not set up": without it their workspaces had no account button and
  never switched.
- Claude accounts: the sidebar's account menu also has **Switch Automatically at the Limit**, **Clear Limit** and
  **Share Sessions…**, so accounts can be handled without the command line.

### Fixed

- Claude accounts: two accounts signed in to the same Claude account share one limit. They are shown as "same sign-in
  as …" (menu, Settings, `cmds accounts`), are marked limited together, and a session is never switched between them
  (it used to "switch" and stop at the same limit).
- Claude accounts: the limit notice of Claude Code 2.1.3xx (`Usage limit reached · continuing automatically at
  4:50pm`) gives the reset time (it was estimated as five hours later, so the account stayed "limited" and "Continue
  at" came too late); `Usage limit reset · Continuing automatically` ends the limit shown above it.
- Claude accounts: an account whose config directory does not exist is never chosen to continue with (the pane said
  "share sessions first" instead of switching to the next account or offering to continue at the reset), nor by
  `--account auto`.

## [0.24.3] - 2026-11-15

Mac only; the iPhone/iPad app is unchanged.

### Fixed

- Claude accounts: Claude Code's "Context limit reached" (and other limits of the conversation) no longer counts as
  the account's limit, so it no longer switches the session to the next account (#315).
- Claude accounts: a reset time whose time zone wraps onto the next row (`(America/Ne` / `w_York)`) is read in that
  zone, not the Mac's (#315).
- Claude accounts: after a switch, the next account hitting the same limit message in the same pane is detected;
  the previous account's message shown again by the resumed session is still ignored (#315).
- Claude accounts: when the account offered by "Continue with …" hits its limit too, the bar offers the next free
  one instead of continuing with the limited account (#315).
- Claude accounts: Share Sessions after moving an account whose `projects` links to a folder outside the accounts to
  the top keeps the accounts' shared folder, instead of moving it aside (#315).

## [0.24.2] - 2026-11-15

Mac only; the iPhone/iPad app is unchanged.

### Fixed

- Voice assistant (Mac): a command-line tool you chose not to pause for paused it again after an upgrade (Homebrew
  runs it from a versioned folder); it is now matched by its file name (#310).
- Antigravity limits: when agy's status line runs cmds through the PATH or a path that is gone, cmds now says so once
  in a notification at launch; clicking it opens Settings › Agents (Update). The file is not changed (#310).
- Website guide: Don't Pause for … and Settings › Assistant › Remove are described (#310).

## [0.24.1] - 2026-11-15

Mac only; the iPhone/iPad app is unchanged.

### Added

- Voice assistant (Mac): Settings › Assistant › Remove takes one app off the list of apps it never pauses for, or all
  of them. A command-line tool that records (sox, ffmpeg) is named by its file and can be ignored too (#305).

### Fixed

- Voice assistant (Mac): two copies of the same cmds open at once both answered; the one opened later now pauses while
  the other listens (#305).
- Antigravity limits: a status line that runs `cmds hook agy-status` through the PATH or a path that is gone (agy
  outside cmds may run an old copy or a broken link) now shows Update in Settings › Agents, which writes this app's
  full path (#305).

## [0.24.0] - 2026-11-14

Mac only; the iPhone/iPad app is unchanged.

### Added

- Voice assistant (Mac): when it pauses for an app that keeps the microphone open, the menu bar offers Don't Pause
  for that app; it listens again at once and ignores that app from then on. Settings › Assistant lists the ignored
  apps with Clear (#295).
- Siri: cmds can also be called Commands, C M D S, シーエムディーエス or コマンズ in the Shortcuts phrases.
- Sidebar accounts: a workspace with several Claude Code panes shows a section per pane in the account menu; while
  a switch waits for the session to finish, the menu offers Cancel Switch (#296).

### Fixed

- Sidebar accounts: the compact sidebar now shows each session's account icon too, and the icons update at once when
  you add, remove or reorder accounts (#296).
- Voice assistant (Mac): with a cmds Dev build open next to cmds, only one assistant answers; the Dev build pauses
  while the released app's assistant listens (#295).

## [0.23.0] - 2026-11-14

Mac only; the iPhone/iPad app is unchanged.

### Added

- Antigravity limits: Settings › Agents › Antigravity limits › Set Up… adds `cmds hook agy-status` to agy's status
  line (`~/.gemini/antigravity-cli/settings.json`; a copy of the file is kept, and it asks before replacing another
  status line). agy running in a terminal outside cmds now sends its quota too, and the last quota is kept across
  restarts until its windows reset. agy reports it only while an interactive session runs, not with `agy -p` (#290).

### Fixed

- Sidebar footer: Antigravity's limits were cut off ("Antigra", "Gen"). It now shows `agy` with `5h` / `7d` (other
  model groups by name, `3P 5h`), and every agent's meters start at the same place (#290).

## [0.22.0] - 2026-11-13

### Added

- Mac (macOS 26 and later): a voice assistant, "JARVIS" (beta, free for now). Turned on in Settings › Assistant or
  the menu bar item, it listens on this Mac for its name (ジャービス / Jarvis) and answers in Japanese or English:
  which workspaces need you, what an agent is doing (Apple's on-device model), a detailed summary on request
  (`claude -p`). It can reply to an agent, approve or pick an option and start Claude Code or Codex, always shown first
  in a floating HUD and run only after yes or Return (Return or a click for deletes, pushes, deploys and SSH panes)
  (#243). Questions that need the web (weather, news, prices, "search…" / 「検索して」) go to Claude Code with web
  search only (Settings › Assistant › Use Claude for web questions, on by default; uses your Claude Code usage), also
  when the on-device model finds it needs current information. It goes through every session ("check all sessions" /
  「全部のセッションを確認して」, also only the waiting or working ones) and acts on several at once ("approve all",
  「apiとwebに…と伝えて」) on one card, and takes instructions in your own words ("tell the api agent to fix the failing
  test"): Claude Code without tools works out the target and the message, always shown on the card before anything is
  sent (Settings › Assistant › Use Claude to understand free commands). It can speak with your own Personal Voice
  (Settings › Assistant › Use my Personal Voice…), and uses the system voice for a language your Personal Voice does
  not speak.
- Voice assistant (Mac): start Claude Code or Codex with work to do. 「cmds のリポジトリで Claude Code を起動して、ログイン
  画面のテストを書かせて」, "start Claude in api and have it fix the failing tests": one card shows the folder, the agent
  and the exact first prompt, and the new workspace runs `claude '<prompt>'` (one quoted argument, no other flags)
  after yes or Return. The place is a workspace (its folder) or a folder of that name in your project folders
  (Settings › Assistant › Project folders; ~/Source, ~/Developer, ~/Projects and ~/src by default; repositories
  first; several fit: it asks which). 「api で Claude にこのバグを直させて」 gives the task to the Claude already running
  there, else starts one. For a session it started with a task or gave an instruction to, it says when the agent is
  done or asks you something (Settings › Assistant › Report on tasks I gave, on by default) (#243).

- Voice assistant (Mac): faster answers. An utterance ends about 0.8 s after you stop speaking (relative to the room's
  noise, so also in a café or on a platform), the on-device model warms up while you speak, web questions get a short
  「調べます。」 at once and the answer is spoken sentence by sentence as Claude writes it; web answers are reused for
  10 minutes (#248).
- Voice assistant (Mac): a small orb while it waits for its name (Settings › Assistant › Show while waiting): dim
  while paused, orange when a workspace needs you, grows into the HUD when you speak; click it for the last answer,
  drag it anywhere.
- Voice assistant (Mac): loud places. Settings › Assistant › Listening: Automatic, Automatic with noise reduction
  (macOS voice processing) or Push to talk (hold ⌥⌘J, no name needed, letting go ends the request at once);
  Microphone: Automatic (a headset such as AirPods when connected), System Default or one device; in a loud room a
  name speech recognition is unsure of is ignored (#270).
- Voice assistant (Mac): it pauses by itself while another app uses the microphone (a call in Zoom, FaceTime, Meet…)
  and listens again when the call ends; the menu bar says which app (Settings › Assistant › Pause while another app
  uses the microphone, on) (#278).
- Voice assistant (Mac): Siri and Shortcuts. Agent Status (「cmdsの状況」) says and returns the short status; Ask the
  Assistant (「cmdsに頼む」) hands it a request and returns its answer, actions still waiting for your yes on the Mac. A
  morning summary is a Shortcuts automation (#282).
- Sidebar: each Claude Code session shows its account as a coloured icon and name; click it (or right-click the row ›
  Claude Account) to continue the session with another account, as `cmds accounts switch` does (#284).
- Browser panes: Reload on File Changes (the eye button in the toolbar, View menu, `cmds browser watch`, API
  `browser.watch`, MCP `browser_watch`) reloads a local page (`file://`, `localhost`) when files in the workspace's
  folder (or one you choose) change, debounced, ignoring `.git`, `node_modules`, build folders and dot files, and only
  while the pane is on screen; remote pages reload only when you turn that on (#252).

- Terminal panes: Pane › Export Scrollback… (`cmds pane export`, API `pane.export`) writes the whole scrollback to a
  file as plain text, or with colours as ANSI escape codes; the file is readable only by you (0600), an existing file
  is replaced only when asked, and long histories are read in chunks while the pane keeps running (#253).

- iPhone/iPad 0.15.0 (on the App Store since 2026-11-11, listed here with the Mac release it was written for): browser
  panes show their page in a web view (Reload, Open in Safari), loaded by the phone itself; pages
  only the Mac can reach (`localhost`, files) say so instead. Preview panes render Markdown and diffs like the Mac and
  show other text files as text; the same for files opened while browsing a files pane.

### Fixed

- Voice assistant (Mac): it no longer hears itself. Its own long answer, picked up by the microphone and transcribed
  after it finished, was sent to Claude again; now, while it speaks and a second after, only its name counts, and
  what is mostly its own words is dropped. Its name interrupts it at any time (while speaking, thinking or searching
  with Claude, also to answer a card) and takes the new request at once, stopping Claude's search; without the name
  only short follow-ups count, from when it has finished speaking. Answers are short: only what was asked, in a
  sentence (「明日の船橋は晴れ、最高20度、最低9度です。」), the status as 「入力待ち2件: api, api-v2。作業中1件: web。」, one sentence
  per session; of a long answer only the first sentence is spoken and the HUD shows the rest. Claude Code runs for it
  without your CLAUDE.md, hooks, output style or plugins, saves no sessions, uses Sonnet (Haiku for free commands),
  and its runs no longer show up as agent activity in cmds (#243).
- Voice assistant (Mac): misheard names. Speech recognition now expects the assistant's names, Claude Code, Codex,
  cmds and your workspaces' names; 「クロトコート」 / "cloud code" count as Claude Code, and a workspace name heard in
  katakana or as other letters (エーピーアイ, EPA for api) finds the workspace when no other is called so (otherwise
  it asks which). 「Claude Code を立ち上げて」 without a place starts it where the last request was about or in the
  selected workspace; several requests in one sentence (「Claude Code を立ち上げて、API の進捗を教えて」) are done one
  after the other, the next after the card. The on-device model no longer apologises that it cannot start apps: a
  request to act goes to the command interpreter instead (#243).
- Browser reload on file changes: a watched folder that is removed or moved, or one macOS cannot watch, no longer
  stops the reloads silently. The eye button turns red with the reason in its tooltip and menu, and
  `cmds browser watch` / `browser.watch` report it (`error`, `active: false`); watching resumes when the folder is
  back. **Choose Folder…** and **Also Reload Remote Pages** beep when they fail, like the button itself (#259).

## [0.21.0] - 2026-11-11

Mac only; no iPhone/iPad release (the Unreleased entry above ships with the next companion release).

### Added

- Browser panes: pop-ups open in a small window that keeps its link to the page (Sign in with Google / Apple, OAuth
  and payment pop-ups), `target="_blank"` links open in a new browser split, `alert` / `confirm` / `prompt` appear as
  sheets naming the page's host, file fields open the file panel, and downloads are saved to the Downloads folder
  with a notice in the pane (#235).

### Fixed

- A Codex usage limit reached without a reset time now expires a day after it was last seen, not first seen (#231).

### Changed

- Building from source: Debug builds are a separate app, "cmds Dev" (`tokyo.n-n.cmds.dev`, URL scheme `cmds-dev`),
  so they no longer take over the release's macOS privacy permissions such as Screen Recording (#236).
- Building from source: Debug builds keep their workspaces, sessions and API socket in
  `~/Library/Application Support/cmds-dev` (their bundled `cmds` CLI and widget follow), and macOS no longer reopens
  them, or isolated instances, after a restart: a Debug build reopened without its environment had restored the
  installed cmds' workspaces and resumed its Claude sessions a second time (#247).

## [0.20.0] - 2026-11-11

Mac only; no iPhone/iPad release (the Unreleased entry above ships with the next companion release).

### Added

- A Codex account over its usage limit shows as Codex at 100 % with the reset time from Codex's message (rings,
  sidebar footer, red dot, `cmds agents`, schedules waiting for Codex's limit), until the reset passes or newer
  figures arrive. The last known Codex limits are kept across relaunches, and limits are also picked up from recent
  Codex sessions not running in a pane (`codex exec`, `codex review`) (#227).

## [0.19.0] - 2026-11-11

Mac only; no iPhone/iPad release (the Unreleased entry above ships with the next companion release).

### Added

- Move panes within a workspace, to another workspace or into a new one, with what runs in them (#218): drag the grip
  that appears at a pane's top edge onto another pane's edge (split there) or centre (swap), onto a workspace in the
  sidebar, or out of the window (new workspace); Pane › Swap with Pane Left / Right / Up / Down (⌥⇧⌘ + arrow keys),
  Move to Workspace…, Move to New Workspace; `cmds pane move` / `cmds pane swap` and `pane.move` / `pane.swap`.

## [0.18.0] - 2026-11-11

Mac only; no iPhone/iPad release (the Unreleased entry above ships with the next companion release).

### Added

- Menu bar: answer a waiting agent without switching to cmds (#213). Choosing a workspace in the menu bar menu opens a
  panel under the icon with a live view of the pane's last lines, the agent's numbered choices as buttons (Claude
  Code, Codex; keys 1–9 pick them), a reply field (Return sends; empty, it presses Return) and Esc / ↑ / ↓ / ⏎ / ⌃C
  keys. ⌘↩ opens the pane in cmds, ⌘↑ / ⌘↓ go to the other workspaces, Esc or a click elsewhere closes it. Hold ⌥ in
  the menu to open a workspace in cmds as before; Settings › Menu Bar › Reply from the menu bar turns the panel off.

## [0.17.0] - 2026-11-10

Mac only; no iPhone/iPad release (the Unreleased entry above ships with the next companion release).

### Added

- Memory (#193): `cmds stats` and `system.stats` show swap used (`swapUsedBytes`, `swapTotalBytes`). `cmds top` lists
  the heaviest processes started from cmds terminals (memory, CPU, pane, workspace, command; socket
  `system.processes`), also *leftover* ones whose pane or workspace was closed but which still run (a dev server
  started with `&`, a test runner, a browser driver); `cmds top --leftover` lists only those. `cmds kill PID [--force]`
  (socket `system.kill_process`) stops one of them and refuses any other pid, checked by the app. The sidebar footer
  shows "N leftover processes · X GB" with a list and Stop buttons, the workspace usage tooltip its three heaviest
  processes, and a notification warns when the memory pressure stays at warning for a minute (at most every 30
  minutes; Settings › General › Memory). `cmds mcp` gains `system_stats` (with `advice: ok|wait` before heavy jobs)
  and `list_processes`. Not available from SSH panes.

## [0.16.0] - 2026-11-10

Mac only; no iPhone/iPad release (the Unreleased entry above ships with the next companion release).

### Added

- `cmds mcp`: terminal tools for agents that only speak MCP (#171). `terminal_split` opens a terminal pane beside the
  agent's terminal without taking the focus and types a command into its shell (the pane and its output stay when the
  command exits); `terminal_read` (screen or last lines with scrollback) and `terminal_send` (text, Return) reach only
  terminal panes opened from the agent's terminal (`terminal_split`, `cmds split`), never its own, the user's or
  another agent's, checked by the server and by the app (`openedBy` on `pane.read_text` / `pane.send_text`);
  `list_panes` and `list_ports`. Terminal panes now remember the terminal they were split from over the API, so
  `close_pane` closes them too.

- Mac: clicking a listening port in the sidebar opens it in a browser split of that workspace; `cmds ports` lists the
  ports with their workspaces (#171).

- Mac: find in a terminal pane (#173). Edit › Find › Find… (⌘F) opens a find bar over the pane: libghostty's own
  search highlights every hit in the scrollback and on the screen and scrolls to the selected one; Find Next / Find
  Previous (⌘G / ⇧⌘G, Return / ⇧Return in the bar) go up and down through them, Esc closes. Match Case and Regular
  Expression search the rows in cmds instead (read in slices, matched off the main thread) and outline the selected
  hit. While the bar is open no key reaches the program in the terminal.

- Mac: command palette (#173). View › Command Palette… (⇧⌘P) finds workspaces, panes, enabled menu commands, recent
  agent sessions and listening ports (opened in a browser split) by fuzzy search, also in Japanese; ↑/↓ and Return
  run one, Esc closes.

- Mac: worktree workspaces for agents working side by side (#172). File › New Worktree Workspace… (⌥⌘N, also in a
  workspace's sidebar menu) or `cmds new --worktree BRANCH [--base REF] [--path DIR]` fetches, creates a new branch
  (without upstream) and a git worktree for it, by default in `<repo>-worktrees/<branch>` next to the repository, and
  opens a workspace there; an existing branch or folder is an error. Show Changes in the sidebar menu (`cmds changes`)
  opens the branch's commits and its diff against the base, working tree included, as a diff preview. Closing such a
  workspace offers Close and Remove Worktree (`cmds close --remove-worktree`): `git worktree remove`, refused while
  there are uncommitted changes, untracked files or unpushed commits, and never for worktrees cmds did not create
  (remembered in `worktrees.json` in the support folder).

- Mac: File › Recent Agent Sessions (also the clock button at the bottom of the sidebar) lists the 5 newest Claude
  Code and Codex sessions seen in any pane, kept after the agent exits or the pane closes and across restarts.
  Choosing one shows the pane that still has it, or resumes it in a new workspace in its folder, under its Claude
  account or on its SSH host, typed only once that new shell's prompt is ready. `cmds sessions --recent` /
  `agent.history` list them.

- Mac: cmds can be chosen as the default web browser; links opened from other apps open in a browser split beside the
  focused pane. First step towards passkeys in browser panes (#162).

- Mac: browser panes check responsive layouts. The device button in the toolbar shows the page at an iPhone, Pixel,
  iPad or desktop size (or a custom one, rotated if you like), scaled down to fit the pane, with that device's user
  agent; the toolbar shows the page's CSS width and which media-query breakpoint range it is in. Pages can be shown
  light or dark (`prefers-color-scheme`), or follow the Mac. Kept per pane across relaunches and in exported
  workspaces. `cmds browser device`, MCP `browser_set_viewport`, socket `browser.set_viewport`. WebKit does not
  emulate the pixel ratio, touch, `<meta viewport>` or reduced motion; check those on a device (#168).

- Mac: browser screenshots of the whole page (`cmds browser snapshot --full`), of one element (`--selector`), and at
  other sizes, up to four in one go (`--device iphone,ipad,desktop-1440 -o shot.png` writes `shot-iphone.png`, …;
  each size loads the page again off screen). The pane is not scrolled or resized. MCP `browser_snapshot` takes the
  same and returns one image per size; socket `browser.snapshot` answers with `images`. An older app gives a clear
  "update cmds" error instead of a visible-page image (#169).

- Mac: responsive view. Browser panes can show one page at phone, tablet and desktop size side by side (device menu ›
  Responsive View, `cmds browser responsive [URL]`, MCP `browser_responsive`); 2–4 sizes. Navigating in any frame
  loads the page in the others, scrolling keeps them at the same proportion of their page (Sync Scrolling), Reload
  reloads them all and a `file://` page reloads when saved. Screenshots of such a pane have one image per frame.
  Kept across relaunches; each frame is its own WebKit process, freed when the view is turned off (#170).

- Mac: DevTools for agents in browser panes. `cmds browser console` (MCP `browser_console`) returns the page's
  console messages, uncaught errors and unhandled promise rejections, recorded from the start of each page;
  `cmds browser tree` (`browser_snapshot_tree`) the page as roles and names with refs, which `cmds browser click` /
  `fill` act on (also by CSS selector; fill sends input and change events); `cmds browser wait-for` waits for an
  element or text with a timeout. Works on pages with a strict Content Security Policy. cmds › Settings… › General ›
  Allow Safari's Web Inspector makes browser panes inspectable from Safari's Develop menu (off by default) (#167).

### Changed

- Mac: browser pages follow the Mac's light or dark appearance by default; before, they were always dark (#168).

### Fixed

- Mac: Show Changes' diff file (in the temporary folder, `cmds-changes/<workspace>`) is deleted when its workspace
  closes, and is no longer written when the workspace closed while git ran (#176). They used to stay until macOS
  cleaned the temporary folder.

- Mac: the command palette also matches English names in a localized UI (#186). With the app in Japanese, "split"
  or "browser" found nothing; menu commands now also match their English titles and menu path, and panes their
  English kind and default title (`split` finds 右に分割, `browser` ブラウザを分割して開く and browser panes).

- CLI: bare arguments a command does not take are a usage error instead of being ignored (#185).
  `cmds new --worktree B /path/to/repo` ignored the directory and created the branch and worktree in the repository
  of the current directory; `cmds new` now takes a single bare existing directory as `--cwd` (not together with
  `--cwd`) and refuses anything else. `cmds ping`, `quit`, `identify`, `ls`, `panes`, `remote-helper`, `events` and
  `mcp` refuse bare arguments with their usage.

- Mac: `cmds mcp`'s `close_pane` also closes browser, preview and files panes the agent opened from its terminal with
  the CLI (`cmds browser open`, `cmds open`) or before the MCP server restarted. cmds remembers the terminal pane each
  such pane was opened from (`openedBy` in `cmds panes --json`, kept across a relaunch); panes opened from another
  terminal or by you are still refused, with a hint to `cmds close-pane <id>` (#165).

## [0.15.1] - 2026-11-08

Mac only; no iPhone/iPad release (the Unreleased entry above ships with the next companion release).

### Fixed

- Mac: moving a pane's Claude Code session to another account often ended with "Claude Code did not quit": Claude
  Code quits only on a second Ctrl-C within about 0.7 s of the first, and cmds sent them too far apart. Each attempt
  now sends both Ctrl-Cs at once (#159).

## [0.15.0] - 2026-11-08

Mac and iPhone/iPad. Browsing on the phone needs cmds 0.15.0 on the Mac and the next companion release; older Macs
and phones keep working as before.

### Added

- Mac: phones can browse the folder of a files pane, read only: they ask for a folder's contents (folders first, then
  by name, at most 2,000 items; hidden items only when the pane shows them) and open a file in it (up to 10 MB), only
  phones that ask for it (sync feature `filesBrowse`). A pane on an SSH host is listed through the connection the pane
  already has open; the phone never makes cmds connect. Nothing can be changed from the phone (#26).
- iPhone/iPad: a files pane lists its folder with icons, sizes and dates; tap a folder to go into it (on the phone
  only, the Mac pane stays where it is), Back to return, pull to refresh, and tap a file to open it: images and PDFs
  with the preview viewer, text files (source code, logs, JSON…) as text. Macs without the feature keep showing the
  folder's path (#26).

## [0.14.0] - 2026-11-07

Mac and iPhone/iPad. The iPhone/iPad features need cmds 0.14.0 on the Mac; older Macs and phones keep working as
before.

### Added

- Mac: terminal screens go to the iPhone/iPad with their colours and attributes (palette, 256 and RGB colours, bold,
  faint, italic, underline, inverse, strikethrough), only to phones that ask for them (sync feature `styles`); older
  phones keep getting plain text. The rows above the screen (earlier output) keep theirs too. Built on a new libghostty patch, `ghostty_surface_read_text_vt` (#113).
- iPhone/iPad: terminal screens and their earlier output in colour, with bold, italic, underlined, inverse and faint text and backgrounds on the
  cell grid, from a Mac that sends them; the 16 ANSI colours use a palette made for the dark terminal screen (#113).
- Mac: schedules go to the iPhone/iPad as a read-only summary (name, trigger, kind of action, next run, results and
  recent runs; never prompts, commands, texts or folders), only to phones that ask for them (sync feature
  `schedules`) (#45).
- iPhone/iPad: ⋯ › Schedules lists the Mac's schedules with their next run, the run in progress or the last result
  with its reason, and the recent runs, read only, from a Mac that sends them (#45).
- Mac: compare and sync folders. **Compare and Sync with Other Pane…** (⇧F2, Pane › Files or the right-click menu)
  compares the folders of two files panes, on this Mac or SSH hosts (local ↔ remote, remote ↔ remote, local ↔ local),
  recursively by name, size and date, and lists what differs: only on one side, modified, a link (never followed or
  synced) or a folder that could not be read. A sync copies one way (new and modified items; with **Move extra items
  to the Trash**, items only on the target side go to its Trash) or both ways (missing items both ways; items that
  differ are conflicts settled by Newer wins, Left wins, Right wins or Skip, or per item). The window shows each
  planned action with a checkbox before anything runs; Sync queues them as one transfer in Window › Transfers.
  Replaced items go to the Trash of their side (the server's Trash on a host), nothing is deleted, and an item that
  changed after the comparison is left as it is. Also `cmds files compare` / `cmds files sync` and `files.compare` /
  `files.sync` (#26).

## [0.13.0] - 2026-11-07

Mac only; the iPhone/iPad app is unchanged from 0.11.0.

### Added

- Mac: ctx rings in the menu bar item's menu: the context window of the fullest agents, by workspace (Settings ›
  Menu Bar › Menu).
- Mac: Google Antigravity's CLI (`agy`). `cmds hook agy-status` as its status-line command reports the model, context
  and quota windows (Gemini 5h / 7d, third-party models) like Claude Code's status line; they show in the sidebar,
  the menu bar rings, the widget and on the iPhone (named “Agent” there until the iPhone app's next update). Limit rows with more windows than fit continue on the next row.
- Mac: Codex hooks. `cmds hook codex` in `~/.codex/hooks.json` shows when Codex works, asks for approval
  (`PermissionRequest`, with what it wants to run) or finishes a turn, like the Claude Code hooks; also for Codex TUIs
  on the shared app-server daemon, matched to their pane by session (#128). A turn that Codex's usage limit stops
  (no `Stop` hook) goes back to idle when its title spinner stops.
- Mac: edit files on SSH hosts. **Edit** (F4, the right-click menu or Pane › Files) in a remote files pane downloads
  the file into an editable copy and opens it in its default app; every save is uploaded over the server's file
  (written under a temporary name, then renamed over it in one step, keeping its permissions) and listed in Window ›
  Transfers. If the file changed on the server meanwhile, cmds asks: Keep Mine, Keep Theirs, Save Mine as a Copy or
  Cancel. **Stop Editing**, closing the pane or quitting ends it; quitting warns about edits not uploaded yet (#26).

## [0.12.0] - 2026-11-07

Mac only; the iPhone/iPad app is unchanged from 0.11.0.

### Added

- Mac: a **cmds** widget for the desktop and Notification Center (small, medium): the badges of the menu bar item,
  the workspaces that need you (and since when) or are working, and rings for the account limits, CPU and memory.
  Clicking it opens cmds on that workspace (`cmds://workspace/<id>`) (#96).

## [0.11.0] - 2026-11-07

Mac and iPhone/iPad. The iPhone/iPad app also brings the 0.4.0 changes that had not reached the App Store (earlier
output that keeps up while you read it, #22): the App Store had 0.3.0.

### Added

- Mac: unpair one iPhone or iPad: **Revoke…** next to each device in the pairing window, `cmds sync devices` and
  `cmds sync revoke <id|name>` (`sync.devices`, `sync.revoke`, local socket only). The device is disconnected at once;
  the others stay paired (#114).
- iPhone/iPad: a workspace's agent line shows the Claude account its pane runs under (`@work`, as in the Mac's
  sidebar) and, while that account is at a limit, when it resets. The Mac sends its limited accounts in `state`
  (`accountLimits`, names and reset times only; older phones ignore it) (#112).
- iPhone/iPad: files panes appear with a folder icon and their folder's path (sync feature `files`). Older companion
  versions see them as browser panes (#26).

### Fixed

- iPhone/iPad: rows with Japanese and other wide characters are laid out on the terminal's cell grid, so the cursor
  sits right after the text and columns line up; before, the cursor drifted half a cell to the right per wide
  character (#115).
- Mac: the 16 px app icon (Finder lists, non-Retina displays) is drawn on the pixel grid, so ">_" reads instead of
  blurring (#115).

## [0.10.0] - 2026-11-06

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Added

- Mac: menu bar item — rows that need you say since when; ⌘1…⌘9 choose a workspace while the menu is open; limit
  rings count down to their reset within a day (`in 2h10m`); a red dot on the icon warns of a limit at 95 % or
  critical memory pressure; Menu Bar Settings… in the menu. Settings › Menu Bar chooses what the icon and the menu show
  (working badge, red dot, animation, CPU and memory, AI limits, workspaces) (#105).
- Mac: Settings › Sidebar chooses what each workspace row shows (Git branch, directory, ports, agent
  model/context/cost, latest notification) and what the footer shows (AI limits, CPU and memory) (#107).

### Changed

- Mac: Settings is split into tabs (General, Sidebar, Agents, Menu Bar, Updates), so the window fits small screens and
  each setting sits under its area (#107).

## [0.9.1] - 2026-11-06

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Fixed

- Mac: in the menu bar item's menu, the line under a workspace (the agent and what it is doing) was cut off (#101).

## [0.9.0] - 2026-11-06

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Added

- Mac: a menu bar icon with an orange badge (workspaces that need you) and a blue one with a turning arc (agents
  working). Its menu shows ring charts for CPU, memory and the Claude Code / Codex limits, and each agent workspace
  with a state mark and what the agent is doing; choosing one takes you there. Settings › Agents › Show in menu bar
  (#95).

## [0.8.2] - 2026-11-06

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Fixed

- Mac: `cmds browser eval` and the MCP `browser_eval` failed with "EvalError: Refused to evaluate a string as
  JavaScript" on pages whose Content Security Policy forbids `unsafe-eval` (GitHub, many production sites). There
  the script now runs as an expression, or as a function body whose value is what it `return`s (#88).
- Codex: `cmds mcp` offered no tools, because Codex starts MCP servers without the `CMDS_*` variables. The Codex
  setup in the guide adds `env_vars = ["CMDS_PANE_ID", "CMDS_WORKSPACE_ID", "CMDS_SOCKET_PATH"]`, and `cmds mcp`
  outside a cmds terminal says so (#90).

## [0.8.1] - 2026-11-04

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Fixed

- Mac: `cmds mcp`: after you close the browser pane the server opened, the browser tools use the workspace's browser
  pane instead of failing, and an empty request batch gets an error (#83).
- Mac: snapshots of two browser panes in a hidden workspace taken at the same time no longer come out blank (#83).

## [0.8.0] - 2026-11-03

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Added

- Mac: `cmds mcp`, an MCP server for agents in a cmds terminal (Claude Code, Codex, …): open and check web pages in
  browser panes instead of Chrome (`browser_open`, `browser_eval`, `browser_snapshot` returned as an image, …), show
  files in preview panes, set the sidebar status. Register it with `claude mcp add --scope user cmds -- cmds mcp` or in
  Codex's `config.toml` (#76).
- cmds skill: inside cmds, agents open and check web pages in a cmds browser pane (`cmds browser open/eval/snapshot`)
  instead of Chrome; the same skill installs for Codex (`~/.codex/skills/cmds/`) (#74).

### Fixed

- Mac: `cmds browser snapshot` of a browser pane in a workspace that is not shown failed with "PNG encoding failed";
  the pane is now rendered off screen for the snapshot (#76).
- Mac (Japanese): File › New Remote Files Pane… is called 新規リモートファイル一覧ペイン…, like 新規ファイル一覧ペイン,
  instead of 新規リモートファイルパネル… (#68).

## [0.7.0] - 2026-11-02

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Added

- Mac: files panes on SSH hosts. File › New Remote Files Pane… (⌥⇧⌘E), ⇧⌘E in an SSH pane, or
  `cmds files HOST:PATH` lists a folder on a host over SFTP with your own `ssh` (`~/.ssh/config`, keys, agent, an open
  `ControlMaster`). cmds never asks for or stores a password and never adds host keys: password-only hosts, unknown and
  changed host keys are refused with a note on what to do. Rename, New Folder, Open and preview (a downloaded copy),
  Open Terminal Here (an SSH pane), and Move to Trash, which moves items to the server's own Trash
  (`~/.local/share/Trash`) and never deletes them. Remote panes come back after a relaunch and wait for Connect (#26).
- Mac: a transfer queue for copies and moves between the Mac and SSH hosts, or two hosts (F5 / F6, drag and drop,
  dropping from the Finder, ⌘C / ⌘V): progress in the pane, Window › Transfers (⌥⌘T) with Pause, Cancel, Retry and a
  log per transfer, and the usual Keep Both / Replace / Skip conflicts (Replace moves the existing item to the Trash
  of its side). Files arrive under a temporary name and get theirs only when complete; Cancel removes only what the
  transfer wrote, and a temporary file left by quitting mid-transfer is removed at the next launch (on the Mac) or the
  next connection (on a host). `cmds transfers` and `transfer.*` on the socket (#26, #64).
- Mac: schedules can type into an existing pane (`--send TEXT --to shell|agent`, Type into a pane in the editor): a
  one-line command at an empty shell prompt, or a prompt into an idle Claude Code or Codex. The pane is chosen by a tag
  kept in the saved session (it survives a relaunch) or by the title of a one-pane workspace; when no pane or several
  match, the run is skipped (#45).
- Mac: schedules continue Codex sessions too (`codex resume`), and run when Codex's limit resets
  (`--after-codex-limit`). Codex is typed into only when its session file has been quiet for 90 s, its screen has not
  changed for 5 s and shows no working line or choice (#45).
- Mac: limit schedules can repeat ("Every time it resets", `--repeat`): one run per new reset, never two for the
  same one (#45).
- Mac: a notification a minute before a scheduled run, with Skip (`cmds schedule skip`, Skip Next Run in the
  window; `--no-warn` turns it off), and the next run in the sidebar's footer (#45).

### Changed

- Mac: schedule runs also wait while Claude Code's screen shows its working line (`esc to interrupt`). Reasons that
  named Claude Code now say "the agent" (#45).
- Mac: `schedules.json` is written as version 2 once a schedule uses a feature added here; cmds 0.6 then shows such a
  file read only instead of running it. Files with only 0.6-style schedules stay at version 1 (#45).

### Fixed

- CLI: `cmds read p2` read the focused pane, not p2: a pane id given without `--pane` was ignored. `cmds read`,
  `cmds browser url` and `cmds browser snapshot` now refuse a bare argument with their usage; use `--pane P` (#61).
- Mac: a schedule that continues a session held by several panes remembered its pane by id, which changes when cmds
  restarts, so after a relaunch it could prefer another pane holding the same session. It now keeps the pane's tag in
  the saved session, as Type into a pane does (`paneTag`). A pane remembered by cmds 0.6 is forgotten; such a run uses
  the only pane holding the session, or is skipped when several do, until you choose the pane again (#58).

## [0.6.0] - 2026-11-02

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Added

- Mac: schedules (Window › Schedules…, Settings › Agents, `cmds schedule`, socket `schedule.*`). Start a workspace in
  the background (folder, account or `auto`, a command typed at its prompt, a first prompt for the Claude Code it
  starts) or continue a remembered Claude Code session (resumed first when it is not running) once, on weekdays at
  set times, or when an account's limit resets. Nothing is typed into a busy agent, a pane running another program, or
  a pane the schedule did not create or target, and nothing is typed twice. Missed times get one catch-up run within
  the schedule's late policy, else a missed notice. A history shows how each run ended. Schedules run while cmds runs;
  `schedule.*` is refused on SSH panes' sockets (#45).
- Mac: when every account has hit its limit, the bar in the pane offers Continue at 15:01 (and the notification
  Continue When It Resets): `continue` is typed into the session after the reset (#45).

### Fixed

- Mac: a remembered Claude Code or Codex session no longer takes the command line typed to start it (e.g.
  `cd '…' && env CLAUDE_CONFIG_DIR=… claude --resume …`) as its title. `cmds sessions`, the resume banners and
  schedules show the session's own title, or none, also for sessions remembered before (#49).
- Mac: the files pane's Git column no longer keeps old `M` / `A` / `?` marks after a commit, `git add` or checkout, or
  after files were edited in another app. It is read again when Git changes the repository and when the window becomes
  active, not only when files are added to or removed from the shown folder (#43).
- Mac: removing a Claude account takes it off the panes that had it; `cmds ls` and the sidebar no longer show
  `account <name>` for an account `cmds accounts` does not list (#44).
- `cmds accounts move NAME 9` with fewer accounts is refused (exit 1, `the position must be 1 to 3`) instead of moving
  the account to the end (#44).
- Docs: a split without `--account` does not take the account of the pane it splits (#44).
- Mac: a damaged `claude-accounts.json` is no longer replaced by the next change to the accounts. It is kept as
  `claude-accounts.json.corrupt-<time>` in the cmds support folder and cmds says so; a file it cannot read at all is
  left alone and not saved over (#46).

## [0.5.0] - 2026-11-02

Mac only; the iPhone/iPad app is unchanged from 0.4.0.

### Added

- Mac: several Claude accounts of your own. An account is a name and a Claude Code config directory
  (`CLAUDE_CONFIG_DIR`) that you sign in to yourself; cmds stores only names and paths, never credentials
  (Settings › Agents › Claude accounts, `cmds accounts`). `cmds new --account NAME -- claude` (and `cmds split
  --account`, `--account auto`) starts a pane under an account; the sidebar shows it after the model. Use only your
  own accounts; you are responsible for following Anthropic's terms for each (#31).
- Mac: when Claude Code shows "You've hit your … limit · resets …", an API rate-limit error, or a status-line limit
  at 100 %, cmds records the account's reset time and offers to continue the session with the next account
  (a bar in the pane and a notification with one click), or does it by itself (`cmds accounts auto on`). It waits
  until Claude Code is idle at its prompt, quits it and resumes the same session with `claude --resume` under the
  next account that has not hit its limit (#31).
- Mac: Share Sessions… (`cmds accounts share`) lets every account reach the same session transcripts: each account's
  `projects` folder becomes a symlink to the first account's, after asking; an account's own folder is renamed, never
  deleted (#31, #39).
- Mac: files panes, a local folder as a list next to your terminals (#26). Columns for name, size, date modified, kind
  and Git state (inside a repository); sorting, hidden files (⇧⌘.), type-to-select, back / forward / enclosing folder
  and a clickable path. Return opens, Space shows the file in the preview pane. Two files panes side by side copy and
  move between each other (F5 / F6, drag and drop, ⌘C / ⌘V / ⌥⌘V) in the background, with progress, Cancel and a
  choice for names that are taken (keep both, replace, skip, for all). Rename (F2), New Folder (F7) and Move to Trash
  (⌘⌫); nothing is deleted for good. Follow Terminal keeps the pane in the directory of the workspace's terminal; Open
  Terminal Here opens one in the folder. File › New Files Pane (⇧⌘E), Pane › Files, `cmds files [PATH]` and the
  socket method `files.open`; files panes come back after a relaunch and in exported workspaces (#40).

### Changed

- Mac: file paths dropped or pasted into a terminal are also quoted when they contain `~`, `^` or `%`, and names with a
  line break are put in single quotes (#26).

## [0.4.0] - 2026-11-02

Mac and iPhone/iPad.

### Added

- Mac: while a phone shows a pane's earlier output, the rows that scroll off the pane's screen are sent along with the
  screen updates, so the earlier output continues without gaps, also while a full scrollback drops its oldest rows
  (sync feature `scrollbackStream`, for phones that support it) (#22).

### Fixed

- iPhone/iPad: earlier output keeps up while you read it. The rows that scroll off the screen meanwhile are added
  between the earlier output and the screen, instead of missing until you return, and the text you read does not move.
  Needs cmds 0.4.0 or later on the Mac (#22).
- Mac: the earlier output of a pane is read without moving the terminal's view. A pane on screen no longer flickers
  while a phone follows it, and a pane scrolled up on the Mac now gives the phone the rows above what it shows (it gave
  none) (#21).
- Mac: a phone's request for a pane's earlier output that comes within 0.5 s of the previous one, or while output
  keeps the screen moving, is answered as soon as possible instead of being dropped (#22).
- Mac: Settings › Terminal font showed some Japanese fonts with garbled names (e.g. `ÇcÇeïΩê¨ÉSÉVÉbÉNëÃW3` for
  ＤＦ平成ゴシック体W3); the list now uses the names Font Book shows (#28).

### Changed

- Building from source: `scripts/build-ghostty.sh` builds GhosttyKit with cmds' patches on libghostty
  (`vendor/ghostty-patches`); a plain GhosttyKit no longer builds the app (#21).

## [0.3.0] - 2026-11-01

Mac and iPhone/iPad.

### Added

- iPhone/iPad: swipe down in a terminal for its earlier output (up to 500 rows above the screen, 200 over Bluetooth).
  The screen stays put while you read it, and Latest returns to the live screen. Needs iOS 18 and cmds 0.3.0 or later
  on the Mac (#19).
- Mac: answers the phone's requests for the rows above a pane's screen (sync feature `scrollback`) (#19).

## [0.2.1] - 2026-11-01

Mac only; the iPhone/iPad app is unchanged from 0.1.3.

### Fixed

- `cmds --version` printed 0.1.0 in every release; it now prints the version of the cmds it comes with (#16).

## [0.2.0] - 2026-11-01

Mac only; the iPhone/iPad app is unchanged from 0.1.3.

### Added

- Mac: automatic updates (Sparkle). cmds checks cmds.n-n.tokyo once a day, downloads a new release in the background
  and installs it when it quits; cmds › Check for Updates… installs it right away, and cmds › Settings… › Updates
  turns either off. Updates and the update feed are EdDSA-signed. Only the downloaded release updates itself, and the
  first update to this version is manual (#13).

## [0.1.3] - 2026-10-31

iPhone/iPad only; the Mac app is unchanged from 0.1.1.

### Added

- iPhone/iPad: shortcut buttons above the key bar that send a canned reply or command with Return (承認, 考慮, 別案,
  再確認, `claude`, `codex` by default), editable in Settings (#8). In line mode, while a line is being typed, a
  shortcut is added to it instead of sending it.

## [0.1.2] - 2026-10-31 [YANKED]

Withdrawn from App Review before release; its changes ship in 0.1.3.

## [0.1.1] - 2026-10-31

### Fixed

- Remote access (iOS sync over SSH): a failure to save the settings is logged and shown in the window instead of
  being ignored.
- Remote access: the relay port is shown without a thousands separator ("62198", not "62,198").
- Remote access: stopping with no relay host shows "Choose a relay host" instead of "Waiting for iOS Sync".
- Remote access: an ssh left over from a previous run is only terminated when its pid, start time and path all match
  the one cmds started, so a reused pid can no longer hit an unrelated ssh.
- Bluetooth sync: a channel that opens without streams is refused instead of crashing the app.

## [0.1.0] - 2026-10-30

First release (`MARKETING_VERSION` 0.1.0, build 1). Development started 2026-10-29.

### Added

#### Mac app

- Native AppKit app with libghostty terminals (GhosttyKit built from the `vendor/ghostty` submodule), Ghostty's
  terminfo and shell-integration resources bundled; `TERM=xterm-ghostty`.
- Workspaces as vertical tabs (drag to reorder, rename, ⌘1…⌘9) with nested right/down splits, draggable dividers,
  pane zoom and directional focus.
- Tiled view: several workspaces side by side as live tiles (sidebar ⌘-click / ⇧-click, View › Tile All
  Workspaces ⌃⌘T, `cmds tile`, `view.tile`), automatic grid up to 9, draggable and remembered dividers, tile
  headers with agent state and attention ring, tile zoom (⇧⌘↩); saved in the session. Tiling by drag: sidebar rows
  dropped on a tile's edge or middle (snap-style highlight), tile headers dragged to move or swap tiles or back onto
  the sidebar to remove them, View › Move Tile … (⌃⇧⌘ + arrow); the arranged rows are kept in the session and
  reported by `cmds tile` / `view.tile` (`rows`).
- Sidebar rows with git branch, directory, listening ports, CPU and memory per workspace (processes attributed by
  environment, pane tty and ancestry), latest notification text and attention dot; footer with Mac-wide CPU, memory
  and memory pressure; compact 52 pt rail (⌃⌘S).
- Sidebar agent state per workspace (Working / Needs Input / Done / Idle / Stopped, from Claude Code hooks, the
  terminal-title spinner and status-line reports), the agent's task as the row's second line, session-only figures per
  row (account limits in the footer), paths shortened by leading components, hover × and Clear Notification,
  filter (⌥⌘F) and Group by Project; stale notifications clear when you type in the pane or the agent works again
  (`UserPromptSubmit` hook).
- Attention ring on OSC 9/777 notifications, the bell and `cmds notify`, with macOS notifications in the background
  and Jump to Latest Attention (⇧⌘U).
- Browser panes (WKWebView) with address bar, reload, back/forward and scripting.
- Preview panes: images, Quick Look (PDF, video, Office, text), rendered Markdown with local images, coloured unified
  diffs; live reload including atomic saves; File › Open in Preview… (⇧⌘O) and ⌘-click on file paths.
- SSH workspaces: the user's `ssh` with a restricted per-pane API socket forwarded to the server, host completion
  from `~/.ssh/config`, reconnect overlay, Install Remote Helper… (`cmds-remote.sh`), remote cwd and branch.
- Session restore of workspaces, layouts, directories, URLs, previewed files and SSH hosts.
- Coding agents: Claude Code usage and account limits from its status line (`cmds hook claude-status`), Codex usage
  from its session files, notifications from Claude Code hooks (`cmds hook claude`); per-pane agent line and
  account-limit meters in the sidebar.
- Resuming Claude Code and Codex sessions after a restart (Ask / Always / Never), also on SSH panes.
- Export and import of workspaces with their agent sessions (File › Export/Import Workspaces…, `cmds export` /
  `cmds import`).
- Keep awake: idle-sleep assertion while cmds runs, optional display assertion, opt-in Keep Awake With Lid Closed
  (`pmset disablesleep` through the administrator dialog, restored on quit, recovery after a crash).
- English and Japanese localization (String Catalogs), with a Language menu.
- Settings window (⌘,): terminal font family and size layered over the Ghostty config and applied live, sidebar text
  size (Small / Medium / Large), default browser and preview zoom; View › Bigger / Smaller / Actual Size (⌘+ / ⌘− /
  ⌘0) for the focused pane. The companion's ⋯ › Settings… has Fit to width or a fixed terminal font size.
- App icon for macOS and iOS.

#### `cmds` CLI and socket API

- Unix-socket JSON-lines API (same-user only) and the `cmds` CLI bundled in the app, with Install Command Line Tool….
- Commands: `ping`, `identify`, `ls`, `panes`, `new`, `select`, `close`, `rename`, `split`, `focus`, `close-pane`,
  `send`, `read`, `notify`, `status`, `open`, `browser open|navigate|url|eval|snapshot`, `events`, `rpc`, `stats`,
  `agents`, `sessions`, `resume`, `sync`, `reconnect`, `remote-helper`, `export`, `import`, `hook claude`,
  `hook claude-status`; `--json` everywhere; English output in every language.
- Claude Code skill (`integrations/claude/skills/cmds`).

#### iOS/iPadOS companion

- SwiftUI app mirroring workspaces and terminal screens (screen diffs at ~10 Hz), with a key bar, direct and line
  input, hardware keyboard support, pinch zoom, CPU/memory and agent usage, notifications, image and PDF previews,
  and demo data.
- Sync protocol v2: WebSocket over TLS 1.3 pinned to the Mac's self-signed keychain certificate; QR-code pairing and
  manual pairing with identity comparison; pairing only while the Mac's pairing window is open; rate limits.
- Bluetooth LE fallback (L2CAP relay carrying the same TLS session) when the Mac is not reachable over IP.
- Remote access through an SSH relay host (`ssh -R` on the Mac, swift-nio-ssh on the phone with a restricted
  forwarding-only key and pinned host key).
- Sync diagnostics: `cmds sync` / `sync.status`, forced transports and a device driver for testing.

#### Distribution

- Release builds of the Mac app and the CLI run under the hardened runtime with the entitlements a terminal needs
  for the programs it runs (`App/cmds.entitlements`: Apple Events, microphone, camera, contacts, calendars, location,
  photos) and matching usage strings in English and Japanese.
- `scripts/release/build-dmg.sh`: Release build, Developer ID signing, DMG, notarization with a keychain profile,
  stapling, SHA-256 and `site/public/download/` (docs/internals/release.md).
- Website for cmds.n-n.tokyo in `site/` (Japanese and English, usage guide with screenshots, privacy policy;
  Firebase Hosting configuration).

[Unreleased]: https://github.com/nntokyo/cmds/compare/v0.71.0...master
[0.71.0]: https://github.com/nntokyo/cmds/compare/v0.70.0...v0.71.0
[0.70.0]: https://github.com/nntokyo/cmds/compare/v0.69.0...v0.70.0
[0.69.0]: https://github.com/nntokyo/cmds/compare/v0.68.0...v0.69.0
[0.68.0]: https://github.com/nntokyo/cmds/compare/v0.67.0...v0.68.0
[0.67.0]: https://github.com/nntokyo/cmds/compare/v0.66.0...v0.67.0
[0.66.0]: https://github.com/nntokyo/cmds/compare/v0.65.0...v0.66.0
[0.65.0]: https://github.com/nntokyo/cmds/compare/v0.64.0...v0.65.0
[0.64.0]: https://github.com/nntokyo/cmds/compare/v0.63.0...v0.64.0
[0.63.0]: https://github.com/nntokyo/cmds/compare/v0.62.1...v0.63.0
[0.62.1]: https://github.com/nntokyo/cmds/compare/v0.62.0...v0.62.1
[0.62.0]: https://github.com/nntokyo/cmds/compare/v0.61.0...v0.62.0
[0.61.0]: https://github.com/nntokyo/cmds/compare/v0.60.0...v0.61.0
[0.60.0]: https://github.com/nntokyo/cmds/compare/v0.59.1...v0.60.0
[0.59.1]: https://github.com/nntokyo/cmds/compare/v0.59.0...v0.59.1
[0.59.0]: https://github.com/nntokyo/cmds/compare/v0.58.0...v0.59.0
[0.58.0]: https://github.com/nntokyo/cmds/compare/v0.57.0...v0.58.0
[0.57.0]: https://github.com/nntokyo/cmds/compare/v0.56.0...v0.57.0
[0.56.0]: https://github.com/nntokyo/cmds/compare/v0.55.0...v0.56.0
[0.55.0]: https://github.com/nntokyo/cmds/compare/v0.54.0...v0.55.0
[0.54.0]: https://github.com/nntokyo/cmds/compare/v0.53.0...v0.54.0
[0.53.0]: https://github.com/nntokyo/cmds/compare/v0.52.0...v0.53.0
[0.52.0]: https://github.com/nntokyo/cmds/compare/v0.51.0...v0.52.0
[0.51.0]: https://github.com/nntokyo/cmds/compare/v0.50.0...v0.51.0
[0.50.0]: https://github.com/nntokyo/cmds/compare/v0.49.0...v0.50.0
[0.49.0]: https://github.com/nntokyo/cmds/compare/v0.48.0...v0.49.0
[0.48.0]: https://github.com/nntokyo/cmds/compare/v0.47.0...v0.48.0
[0.47.0]: https://github.com/nntokyo/cmds/compare/v0.46.0...v0.47.0
[0.46.0]: https://github.com/nntokyo/cmds/compare/v0.45.0...v0.46.0
[0.45.0]: https://github.com/nntokyo/cmds/compare/v0.44.1...v0.45.0
[0.44.1]: https://github.com/nntokyo/cmds/compare/v0.44.0...v0.44.1
[0.44.0]: https://github.com/nntokyo/cmds/compare/v0.43.0...v0.44.0
[0.43.0]: https://github.com/nntokyo/cmds/compare/v0.42.0...v0.43.0
[0.42.0]: https://github.com/nntokyo/cmds/compare/v0.41.0...v0.42.0
[0.41.0]: https://github.com/nntokyo/cmds/compare/v0.40.1...v0.41.0
[0.40.1]: https://github.com/nntokyo/cmds/compare/v0.40.0...v0.40.1
[0.40.0]: https://github.com/nntokyo/cmds/compare/v0.39.0...v0.40.0
[0.39.0]: https://github.com/nntokyo/cmds/compare/v0.38.0...v0.39.0
[0.38.0]: https://github.com/nntokyo/cmds/compare/v0.37.0...v0.38.0
[0.37.0]: https://github.com/nntokyo/cmds/compare/v0.36.0...v0.37.0
[0.36.0]: https://github.com/nntokyo/cmds/compare/v0.35.0...v0.36.0
[0.35.0]: https://github.com/nntokyo/cmds/compare/v0.34.0...v0.35.0
[0.34.0]: https://github.com/nntokyo/cmds/compare/v0.33.0...v0.34.0
[0.33.0]: https://github.com/nntokyo/cmds/compare/v0.32.0...v0.33.0
[0.32.0]: https://github.com/nntokyo/cmds/compare/v0.31.0...v0.32.0
[0.31.0]: https://github.com/nntokyo/cmds/compare/v0.30.0...v0.31.0
[0.30.0]: https://github.com/nntokyo/cmds/compare/v0.29.1...v0.30.0
[0.29.1]: https://github.com/nntokyo/cmds/compare/v0.29.0...v0.29.1
[0.29.0]: https://github.com/nntokyo/cmds/compare/v0.28.1...v0.29.0
[0.28.1]: https://github.com/nntokyo/cmds/compare/v0.28.0...v0.28.1
[0.28.0]: https://github.com/nntokyo/cmds/compare/v0.27.3...v0.28.0
[0.27.3]: https://github.com/nntokyo/cmds/compare/v0.27.2...v0.27.3
[0.27.2]: https://github.com/nntokyo/cmds/compare/v0.27.1...v0.27.2
[0.27.1]: https://github.com/nntokyo/cmds/compare/v0.27.0...v0.27.1
[0.27.0]: https://github.com/nntokyo/cmds/compare/v0.26.0...v0.27.0
[0.26.0]: https://github.com/nntokyo/cmds/compare/v0.25.1...v0.26.0
[0.25.1]: https://github.com/nntokyo/cmds/compare/v0.25.0...v0.25.1
[0.25.0]: https://github.com/nntokyo/cmds/compare/v0.24.3...v0.25.0
[0.24.3]: https://github.com/nntokyo/cmds/compare/v0.24.2...v0.24.3
[0.24.2]: https://github.com/nntokyo/cmds/compare/v0.24.1...v0.24.2
[0.24.1]: https://github.com/nntokyo/cmds/compare/v0.24.0...v0.24.1
[0.24.0]: https://github.com/nntokyo/cmds/compare/v0.23.0...v0.24.0
[0.23.0]: https://github.com/nntokyo/cmds/compare/v0.22.0...v0.23.0
[0.22.0]: https://github.com/nntokyo/cmds/compare/v0.21.0...v0.22.0
[0.21.0]: https://github.com/nntokyo/cmds/compare/v0.20.0...v0.21.0
[0.20.0]: https://github.com/nntokyo/cmds/compare/v0.19.0...v0.20.0
[0.19.0]: https://github.com/nntokyo/cmds/compare/v0.18.0...v0.19.0
[0.18.0]: https://github.com/nntokyo/cmds/compare/v0.17.0...v0.18.0
[0.17.0]: https://github.com/nntokyo/cmds/compare/v0.16.0...v0.17.0
[0.16.0]: https://github.com/nntokyo/cmds/compare/v0.15.1...v0.16.0
[0.15.1]: https://github.com/nntokyo/cmds/compare/v0.15.0...v0.15.1
[0.15.0]: https://github.com/nntokyo/cmds/compare/v0.14.0...v0.15.0
[0.14.0]: https://github.com/nntokyo/cmds/compare/v0.13.0...v0.14.0
[0.13.0]: https://github.com/nntokyo/cmds/compare/v0.12.0...v0.13.0
[0.12.0]: https://github.com/nntokyo/cmds/compare/v0.11.0...v0.12.0
[0.11.0]: https://github.com/nntokyo/cmds/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/nntokyo/cmds/compare/v0.9.1...v0.10.0
[0.9.1]: https://github.com/nntokyo/cmds/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/nntokyo/cmds/compare/v0.8.2...v0.9.0
[0.8.2]: https://github.com/nntokyo/cmds/compare/v0.8.1...v0.8.2
[0.8.1]: https://github.com/nntokyo/cmds/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/nntokyo/cmds/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/nntokyo/cmds/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/nntokyo/cmds/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/nntokyo/cmds/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/nntokyo/cmds/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/nntokyo/cmds/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/nntokyo/cmds/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/nntokyo/cmds/compare/v0.1.1...v0.2.0
[0.1.3]: https://github.com/nntokyo/cmds/compare/v0.1.1...v0.1.3
[0.1.2]: https://github.com/nntokyo/cmds/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/nntokyo/cmds/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/nntokyo/cmds/releases/tag/v0.1.0
