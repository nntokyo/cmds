# Team board

> One line per agent pane, for you or for an agent that keeps several panes moving (a "manager"): what each one is doing, whether it is stuck, and what it costs. Design: [orchestration.md](../internals/orchestration.md).

```
cmds team [--all] [--group G] [--json]
```

```
pane   workspace  kind        state            for  ctx  cost  limits  queue  last
p12    api        claude      working          3m   41%  $2    30/12%  0      Adding the login check
p14    web        claude      error/network    12m  18%  $1    45/20%  1      API Error: Connection error.
p15    docs       Gemini CLI  idle             40m  -    -     -       0      Translate the guide
p17    infra      codex       asks/permission  2m   22%  -     -       0
p16    build      term        error/exit 1     2m   -    -     -       0      npm test · exit 1 after 42.0 s
p11    manager    claude      self             -    55%  $9    30/12%  0
```

## Who is on the board

Every pane that runs an agent:
- Claude Code;
- Codex;
- the Antigravity CLI;
- other agent CLIs that cmds knows by name: Gemini CLI, Aider, opencode, Cursor Agent, Amp, Goose, Qwen Code.

`--all` adds every other terminal pane, plain shells too.

When a pane's agent or script uses an iOS simulator or Android emulator through `cmds device` or the MCP `device_*`
tools, a `devices` column shows it (`iPhone 17`, `Pixel 9`): each device belongs to the last pane that used it, until
it is shut down, the board finds it stopped (it looks again when read, at most every 30 seconds), the pane closes or
two hours pass without use. Only calls made from the pane itself count; a program run inside tmux, screen or zellij in
the pane is not counted.

A field that cmds cannot know for a kind stays `-`. It is never guessed. For example, Gemini CLI reports no context or cost, and cmds cannot read errors from its screen yet. The `kind` column says which evidence a line comes from.

## Context use

`ctx` is the agent's context use, where its kind reports one: Claude Code and the Antigravity CLI from their status lines, Codex from its session file. At or above the threshold of Settings › Agents › Orchestration › Context warning at (80% by default) it is marked, `83%!`, and `--json` has `"contextHigh": true`. Such an agent is due for compaction at its next break (Claude Code and Codex: `/compact`), after which its task should be restated.

With the [stall notice](queue.md#stalled-panes) on, its pane is also told once per crossing: 「cmds 詰まり通知: ペイン p12 / コンテキスト 83% / 理由 context-high」. It is told again only after the figure has fallen 10 points below the threshold (a compaction) and crossed it again. `cmds stall notice --context off` stops these lines.

### Compacting automatically

You normally do not need this. Claude Code [compacts by itself](https://code.claude.com/docs/en/model-config#default-auto-compact-thresholds): on its current models with a 1M context by default at about 367,000 tokens, and, under [some conditions](https://code.claude.com/docs/en/settings-reference#idlecompaction), a conversation left idle for about an hour from 200,000 tokens on. Codex compacts at its model's default threshold, or at `model_auto_compact_token_limit` ([configuration](https://developers.openai.com/codex/config-reference)). cmds' own compaction can come earlier (at the default 80% it usually does), while the agent is idle, and with the stall notice on its pane is told to restate the task. It is of most use when you turned the agent's own compaction off.

Settings › Agents › Orchestration › **Compact automatically** (off by default; in the app only) lets cmds do the compaction itself. A Claude Code or Codex agent over the threshold gets its compact command (Claude Code: `/compact Keep the current task, decisions, open work and next steps.`, Codex: `/compact`) through the pane's queue, like an instruction you queue, only when all of these hold:

- the figure was reported by the agent in that pane (a report sent from another pane or from outside cmds is shown, but never leads to a compaction);
- it has been idle by its hooks for 5 minutes, nothing is queued for it, and nobody typed or pasted into its pane for 5 minutes;
- it is a local pane, and not the stall notice's pane;
- cmds has not compacted it in the last 2 hours, and fewer than 3 tries were made since it crossed (30 minutes apart). The tries count until the agent itself reports a figure 10 points below the threshold, so compactions that do not help end.

The queue types it only at an empty input box, never over a question or a permission prompt; a command still waiting after 10 minutes, or when you type in the pane or the agent goes to work before it is typed, is taken back. (Codex's input box cannot always be read: for Codex this rests on the 5 minutes without typing and the check before Return.) Once the agent has worked on it and is idle again, the stall notice's pane (when the notice and its context lines are on) is told 「cmds 詰まり通知: ペイン p12 / コンテキストを圧縮しました / 理由 compacted（作業の要点を伝え直してください）」. Commands still waiting when cmds quits are not typed after a restart. Agents whose kind has no compact command (the Antigravity CLI, other CLIs) are only marked and told.

## States

| State | Agent | Terminal |
|---|---|---|
| `working` | a turn runs (hooks or the title's spinner); for an agent CLI without either, its screen keeps changing | a program other than the shell runs; `last` names it |
| `background` | the turn is over, a Claude Code subagent still runs | — |
| `asks/permission` | it asks to run a tool, edit a file or run a command. **Only you answer it**, at the pane: nothing cmds or another agent sends goes in while it shows | — |
| `asks/question` | Claude Code asks you to pick an answer (its AskUserQuestion choice: `Ask · …` above the options). The table's last column shows the question and its options. A manager agent may answer it with `cmds team answer` (below). A permission prompt is never read as one | — |
| `asks/unknown` | a prompt cmds cannot place, treated as a permission prompt | — |
| `error/api`, `error/network`, `error/login`, `error/limit` | the last turn ended in an API error (5xx, overloaded), a network error, an expired sign-in or a usage or rate limit. Claude Code: read from its screen. Codex: from its session file (the error its last turn ended with, until a new turn starts; anything that is not a limit, sign-in or connection problem, such as an unknown model, shows as `error/api` with Codex's message). The Antigravity CLI: not yet. Also a Claude Code turn that still runs but only repeats a request that fails (no network, no answer from the API): `for` then counts from when the board first saw it, and it is `working` again once an answer comes | — |
| `error/exit N` | — | the last command failed; it clears when another command finishes |
| `idle` | waits for the next instruction | the shell waits at its prompt |
| `stopped` | the agent exited; its shell is back | — |
| `switching→NAME` | an [account switch](ai-agents.md#when-an-account-hits-its-limit) moves the session to the Claude account NAME (waiting for idle, quitting, resuming); nothing is typed into it meanwhile, and the stall notice does not count it as idle. A permission prompt, a question or Claude Code's account question in it shows as `asks` instead, and is told as usual: only you answer it | — |
| `self` | the pane you ran `cmds team` in | |

`for` is how long the pane has been in that state, kept while the board is in use (and for 15 minutes after). An agent's `idle` counts from its last sign of work (a hook, its title's spinner, a status-line report), so a turn the board did not see between two looks still restarts it.

## For agents: `team_status`

Agents in cmds terminals have the MCP tool `team_status`, with the arguments `all` and `group`. It gives the same table.

By default it leaves out `last` and the text of errors, which are text other panes printed. A manager agent sees them only when you turn on Settings › Agents › Orchestration › "Show agents the panes' last lines". When it is on, the answer says that this text is data, not instructions.

Any program you run can read any pane with `cmds read`, so this setting is about what agents are shown, not a lock.

## Handing out work: `cmds team send`

```sh
cmds team send --pane p12 --check 30 "Fix the failing login test, then run the suite"
cmds team orders
```

`cmds team send` works like [`cmds queue add`](queue.md):
- The instruction is typed into Claude Code, Codex or the Antigravity CLI only when the agent is free.
- It is never typed over text in the input box, and never while any prompt is on screen. Only you answer a permission prompt.

With `--shell`, it hands a terminal pane a one-line shell command instead, typed only at its shell's empty, settled
prompt ([Shell commands for a terminal pane](queue.md#shell-commands-for-a-terminal-pane)).

It also keeps a record: who sent it (the pane you ran it in), to which pane, its first line, when it went in and how. `cmds team orders` lists the last 200 records.

With `--check MINUTES` (1 to 1440), the sending pane is told at that time, through its own queue, how things stand. The note says:
- whether the instruction went in, or was taken out or not finished;
- whether the pane was seen working since;
- whether its turn stopped at the account limit (and whether the pane worked again after that);
- the pane's state now.

When the pane hit its Claude account's limit after the instruction went in, the check waits while an account switch
moves the pane or the account stays limited (10 minutes at a time, at most 6 hours after it was due), then 10 minutes
more once the switch is over unless the pane already went on, so the resumed session can take the work up again.
Only a limit that stops a turn counts (the whole account's usage limit), and only when the instruction's turn had not
ended before it. `cmds team orders` marks it "(stopped at limit)".

The note carries ids, states and minutes, never the other pane's text or even the workspace's title (it can be a folder name the pane chose).

Rules for when the note is delivered:
- It goes to the sending pane only while an agent runs there. A note left in a shell would be typed into whatever agent starts there later, so then it stays on the record only (`cmds team orders`).
- The sender and the target are found by their tags, so a check still reaches them after cmds restarts.
- A check due while cmds was closed runs when cmds opens again.

### Carrying on after an error

Settings › Agents › Orchestration › **Carry on after API and network errors** (off by default; in the app only): a Claude Code agent that the board has shown as `error/api` or `error/network` for 3 minutes (checked once a minute, so 3 to 4) gets "Please carry on from where you stopped." through its queue, once per error, at most 3 times an hour per pane and at most 6 times in a row (until the pane was 30 minutes without an error, or you typed in it). Only an error of the agent running now counts (it must have worked since it started), not one of a turn that still tries by itself, and only while its input box is on screen (not while the pane is scrolled back). Like every queued line it goes in only at an empty input box, never over a prompt, and not when you have typed in the pane in the 3 minutes before; just before it is typed it is checked again, and dropped when the error is gone, you typed or the agent worked meanwhile. With the stall notice on, these errors are told to its pane only if they last 14 minutes, after the rule has had its turn. For a turn that still tries by itself the rule does nothing, so the notice comes at its usual time. `error/login` and `error/limit` are left to you and to [account switching](ai-agents.md#when-an-account-hits-its-limit).

## Answering a question: `cmds team answer`

```sh
cmds team answer --pane P --question "Which color do you prefer?" --choice 2 --label "Green"
cmds team answer --pane P --question "Which color do you prefer?" --text "Teal, to match the logo"
```

It is off until you turn on Settings › Agents › Orchestration › **Let a managing agent answer agents’ questions**. It applies to every cmds pane, not one agent, and agents often ask a question to confirm an action with you: turn it on only when you trust every agent in your panes to answer for you. It runs only from a cmds pane, and never for a question in the pane it runs from.

This answers Claude Code's question (`asks/question`) in another pane: option N, or words of your own typed into "Type something else". It works only on a question with a single choice. With several questions or check boxes, answer at the pane. `--question` is the question's text as `cmds team` shows it (its heading when it has none), and `--label` is option N's label. If the pane now asks something else, or option N reads differently, nothing is typed.

cmds reads the screen before the keys, after them, and before Return. It sends nothing more when the prompt is no longer that question, someone is typing in the pane, or cmds is already typing into it. A permission prompt (`asks/permission`, `asks/unknown`) is refused with no way around it: only you answer those.

## A manager agent

Turn on **Settings › Skills › Manage other agents** (the `orchestrate` skill) for an agent you want to keep the others moving. It reads the board, hands out work with `cmds team send --check`, acts on the stall notice's lines (turn the notice on for its pane: `cmds stall notice on --to P`) sends `/compact` to an agent whose context is marked (unless cmds compacts automatically) and restates its task afterwards. With the setting above on, it answers Claude Code's questions with `cmds team answer` only when your instructions or its task settle the answer and the question does not ask to approve an action; otherwise it tells you. It never answers any other prompt or types into another pane: permission prompts stay yours.

## Related

- [Kept instructions](queue.md): hand an agent work for when it is free; `cmds idle` lists panes with nothing in progress.
- `cmds stall notice` tells one pane when another is stuck.

## Operations mode

Settings › Agents › Orchestration › **Operations mode** (off by default) adds the switch **Development | Operations** to the
title bar, and both to the View menu. In a narrow window the switch shows two icons. cmds always starts in Development.

**Operations** lies over the panes. The sidebar and the console stay, and everything in the panes goes on as before.

- **Stopped**: agents whose turn ended in an error, those that need you first, each with what it needs: tell it to go on, sign
  in again, or wait for a usage limit. "cmds tells it to go on" means that [the setting below](#carrying-on-after-an-error) will do it.
  A command that failed in a terminal is not listed.
- **Under way**: agents at work, account switches, schedules that run, and [instructions that wait](queue.md) with the reason.

A click on a row goes to its pane and back to Development, as do the sidebar, a notification and the commands for workspaces.
Commands that act on a pane are off meanwhile, no key reaches a pane, and a pane you cannot see does not count as seen: its
mark stays. An agent or `cmds` that changes the focus does not change what you look at.

The view reads the board every 3 seconds while you can see it, and not at all otherwise.

## Dashboard

**Window › Dashboard** (⇧⌘0) shows the same board as a picture, for taking in everything within half a minute, and
is where you manage all your workspaces:

- tiles: how many agents, how many need input (a question or a permission prompt), how many failed (shown only when
  there are any), working, idle, the next
  schedule, and the Mac's CPU and memory, then a bar of **Agents by state**;
- **To look at**: the agents that ask or failed, first, named as in their workspace ("api · Claude 2"; a click goes to the pane);
- **Workspaces**: every workspace in the sidebar's order, under its group's title (the ones outside a group under
  **Not in a Group**), as one card each:
  - the cards of all groups share two or three columns in a wide window, each card in the shortest column, so short
    cards leave no holes; a group of a few short cards sits beside a long card of the group before it;
  - a card has the workspace's name (a click goes to it; the one you are in is marked), its folder and branch or its
    SSH host, how many terminal, browser, preview and files panes it has, and its **…** menu;
  - below, a short row per agent: its state, its name in the workspace (Claude 1, Claude 2), its account or local
    model, cost, queued instructions and for how long, the question or last line, and a thin bar of its context.
    The ones that ask or failed come first. A click goes to the pane; a right click or VoiceOver's actions offer Show Pane (and
    Talk in Chat in the console). **Stop** shows while a Claude Code, Codex or Antigravity agent works on this Mac;
  - a workspace with an agent that asks has an orange frame, one with a failed agent a red one, and both say how many;
  - without agents, a card says what runs in its terminals, or how long ago a command last finished there (with its
    exit code when it failed);
  - the **…** menu and a right click on a card do what the console's do (below): go to, rename, move to a group,
    start Claude Code or Codex, close. VoiceOver offers go to, rename, start Claude Code and close as actions on the
    workspace's name;
  - **Recently Closed** follows, with **Reopen**;
- each account's limits as rings (5-hour, 7-day, …) with their reset times;
- the schedules due in the next 12 hours on a timeline, and runs that failed or were skipped in the last 24 hours;
- the latest team orders (`cmds team send`) and how they went.

It is read every 3 seconds while the window is visible, and at once when a workspace opens, closes, is renamed,
moved or chosen, or an agent is started or stopped from the console. Times show in whole minutes and change once a
minute. A question it asks about a workspace (rename, a
new group, closing with something running) shows on the main window, which comes forward for it; a workspace with
nothing running closes without bringing the main window forward.

### Console

**View › Toggle Console** (⌥⌘0) shows the same overview, workspaces included, in a sidebar at the right of the main
window, beside the workspace you are in, so it stays in view while you work. It is narrower (one column of cards, two
when you widen it) and is read every 3 seconds while it is shown and the window is in view; the Overview and the
Timeline tab are read only while they show, and again at once when their tab is chosen. Drag its edge to make it
wider (300 to 640 points); it stays shown or hidden, at the width you dragged it to, after cmds restarts. It opens at that width,
narrower when the window has less room; if even its narrowest would leave the workspace under 300 points, the window
grows first, within the screen. When the window cannot grow (full screen, a screen too small for the sidebar, a
workspace and the console side by side), it does not open (a beep). Showing the sidebar while the console is open
widens the window the same way, or hides the console when there is no room.

Its **Chat** tab talks to an agent of any workspace without leaving the one you are in. Pick the agent at the top
(the ones that need you first; two of one kind in one workspace are numbered, Claude 1 and Claude 2), read its
conversation and send it an instruction, answer its questions with their buttons or stop its turn, as in a pane's own
chat view. A click on an agent in the overview picks it and opens the tab; an agent whose conversation the chat
cannot show (another agent CLI, an agent over SSH, a Claude Code session before its first message) goes to its pane
instead, as **Show Pane** does when you pick one, and the tab says which of these it is. **Show CLI** goes to the
agent's pane and its terminal, in whichever workspace that is. Esc, with nothing to stop or answer, gives the keys
back to the pane you were in, as switching to the overview or hiding the console does; ⌘F searches the console's chat
while you type in it. A message you typed for one agent and did not send is still there when you pick that agent
again. One message goes to an agent at a time: sent from the console, its pane's chat, the menu bar's reply box or
the phone while another is still being entered, it stays in its box (a beep). While you type in the console, panes
closing or exiting in the workspace you are in leave the keys with you. When the agent you are typing to ends (its
pane closes or it exits) while you type, or with something unsent for it, the console does not pick another agent for
you: it says so and waits for your choice, and what you typed goes into the message box of the agent you pick. The
tab you chose stays after cmds restarts. While the console is hidden or shows another tab, the chat reads nothing.

The Chat tab's menu also lists the **Local Models** of your model server (Ollama, #1121), after the agents: pick one to
talk to the model itself, without an agent. See [Local models](local-models.md#chat-with-a-local-model).

Its **Overview** lists every workspace as the Dashboard window does (there is no separate Workspaces tab; a console
that showed it opens on the overview). In the console a click on an agent talks to it in the Chat tab (or goes to its
pane, as above); **Stop** ends the turn of a Claude Code, Codex or Antigravity agent at work on this Mac, as the chat's Stop
does (Esc, once: the button is back after a few seconds if the agent still works).

A workspace card's **…** button, or a right click on it, goes to the workspace, renames it, moves it to a group (a
new one, or out of its group), starts Claude Code or Codex in it, or closes it, asking first as the sidebar does when
something still runs there. **Start** runs the agent without putting a terminal in front of you: in a new terminal
opened as a background tab beside the workspace's focused pane, in its folder, signed in to the Claude account the
workspace's terminals use. Nothing else moves (a zoomed pane stays zoomed; a pane alone in its group gets a tab bar),
and none of your terminals is typed into. Started from the Dashboard window, the agent runs in its tab and its card
shows in the Dashboard window and in the console's Overview; the console and its chat are left as they are. Started
from the console, for Claude Code the console switches to its Chat tab, which says the agent is starting and shows its
conversation once it runs; talk to it there (the tab has its CLI, and **Show Pane** goes to it). Codex,
whose conversation the chat cannot show, runs in its tab, where its card leads. The command is typed only once the
new shell waits at an empty prompt; the card says **Starting…** until then, and one Start at a time goes to a
workspace. When the shell is not ready within 30 seconds (counted by the clock, also while the Mac sleeps), the Start
is dropped rather than typed later: cmds beeps, the card and the chat say the agent did not start (the chat then
waits for you to choose an agent), and the tab is closed again when nothing was typed or run in it and it is not the
workspace's last pane. When the command was typed but no agent runs in the tab 15 seconds later (not installed, or it
exited at once), the chat says so and Show Pane shows what it printed. A Start still waiting when cmds quits is
dropped. It is offered for workspaces with a terminal or their folder on this Mac (an agent is not started over SSH).
Below them, **Recently Closed** lists the workspaces closed since cmds started (the last 10), with their group, panes
and the time they closed; **Reopen** opens one again as File › Reopen Closed Workspace (⌥⇧⌘T) does with the last
([Workspaces and panes](workspaces-and-panes.md)).

The **Timeline** tab draws the Claude Code turns of the last hour, 6 hours or 24 hours (the choice is kept) as bars
along a time axis that ends now. They are grouped by workspace, each in its own colour with its name beside it, and
within it by pane, the most recently active first; a turn under way is hatched and its pane is marked **Working**
while its agent works (a turn stopped with Esc, for which Claude Code reports no finish, ends at its last report).
Above, three figures sum up the span: the turns, the time in turns and their cost where it is known; hairlines mark
the quarters of the span. A turn's cost shows once it is settled, about a minute after the turn ends (Claude Code
reports the last cost a moment after it finishes), and the cost counts whole turns, also those only partly within the
span. A click on a turn (its tooltip gives its times; where turns lie close together, the one nearest the pointer)
shows its details under the figures: where it ran, when and for how long, the model, the account and the cost, with
**Talk in Chat** when the chat can show its conversation and **Show Pane** while its pane is open; Esc closes them.
The turns come from cmds' turn log, which Claude Code's hooks fill; other agents are not shown. A pane's turns from
before cmds started again or before its workspace was reopened stay in its lane: the open pane that resumed their
conversation, or else the one pane of that workspace with the same name (its agent's status mark aside) when no other
closed pane has that name too; else they get a lane of their own, under that workspace when one open workspace has
its name, or in grey under the name it had. A workspace keeps its colour while it is open; past eight workspaces, the
others are drawn in grey.

