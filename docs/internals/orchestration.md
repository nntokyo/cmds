# Orchestration (#838)

One pane, the **manager**, keeps several other panes (the **team**) moving.
- The manager is usually an agent, of any kind.
- A team member may be any agent CLI or a plain terminal that runs builds, jobs and servers. Claude Code is one kind among several. To do that it has to:

- see how each team member stands;
- get the stopped ones going again;
- hand out instructions without typing over anyone;
- remember what it asked and follow up.

cmds already does most of the hard parts one by one. A manager still has to glue them together with its own scripts:
- `cmds ls --json` and `cmds read` for every pane, then regular expressions to tell working, waiting, error and idle apart;
- `cmds send` wrapped in checks for a busy agent or text in the input box;
- a log file of what it sent.

Each manager rebuilds this, and it breaks when an agent's screen changes. Orchestration moves the shared part into the app. The manager keeps the judgement: what to ask, whom to consult, what to decide.

Detailed design (types, rules per kind, API, files, tests): [orchestration-detail.md](orchestration-detail.md).

## What exists

| Need | Already there |
|---|---|
| Is the agent working, done, asking? | `AgentActivity` per pane (busy, idle, needsInput), subagents (`cmds agents --subagents`) |
| Usage | `cmds agents`: context, cost, account limits |
| Idle panes | `cmds idle --minutes N` |
| Instruction for a busy pane | `cmds queue add`: typed in when the agent is free, held with a reason (`PaneQueueHold`): busy, asks, a choice on screen, typed text or a person typing (#919), no input box |
| Stuck panes | `cmds stall`, `cmds stall notice`: tells one pane about others stuck on a question or an undelivered instruction |
| Account limit | `cmds accounts switch`, `cmds accounts auto` |
| Regular runs | schedules (`cmds schedule`) |

## Gaps

1. **No single board.** The state a manager needs is spread over `ls`, `agents`, `idle`, `queue list` and the screen. Some states are missing:
   - a turn that ended in an API, network or sign-in error looks "idle";
   - a background task still running after the turn is not shown;
   - nothing gives the agent's last message without reading the whole screen.
2. **Recovery needs screen parsing.** Typing "carry on" after an error, or dismissing Claude Code's rating survey, needs the manager to recognise those screens itself.
3. **No record of orders.** The queue forgets an instruction once it is typed. Who asked for it, when it went in, and whether a follow-up is due live in the manager's own files.
4. **Polling.** The manager learns of a change only on its next cycle.

## Any agent, or none (#841)

Nothing in orchestration assumes Claude Code. Every member is described the same way, from the evidence cmds has for its kind. Where a kind gives no evidence for a field, the field is left empty; it is never guessed.

| Kind | How cmds knows | working / asks / idle | error | usage |
|---|---|---|---|---|
| Claude Code | hooks, status line, title spinner, screen | hooks, title, screen | screen rules (`AgentTurnError`, Claude) | context, cost, 5h/7d limits, account |
| Codex | hooks, session file, title spinner, screen | hooks and title spinner; asks from its approval screen | screen rules (Codex, next release) | context, usage windows (primary, secondary) |
| Antigravity CLI (`agy`) | status line, title, screen | title and screen | screen rules (agy, when real failures are captured) | per-model quota windows (`gemini-5h`, …) |
| Another agent CLI (Gemini CLI, Aider, …) | the foreground process name (a table of known CLIs), the title spinner | title spinner if it draws one, else a changing screen (as Codex is watched without hooks); asks when a numbered choice is on screen | none: left empty | none |
| Plain terminal | shell integration (OSC 133: a command finished, with its exit code), the foreground process | `working` = a program other than the shell runs, shown by its name; `idle` = the shell is in front | the last command's non-zero exit code | none |

The kind decides the rules, while the board's fields and states stay the same for all:
- **State names.** `working`, `asks`, `error`, `idle` and `stopped` apply to every agent kind. `background` applies only where a kind reports background work: today, Claude Code subagents. A terminal is `working`, `error` or `idle`.
- **Kind is remembered.** A pane where an agent ran keeps that kind after the agent exits, so it shows as `stopped` instead of turning into a terminal. A new agent in the pane replaces it.
- **`kind` field.** It names the evidence (`claude`, `codex`, `antigravity`, `agent`, `terminal`), so a manager can tell "no error seen" from "errors cannot be seen for this kind".
- **`last`.** For an agent, the start of its last reply where the kind's screen is understood (Claude Code, Codex), else its title's topic. For a terminal, the program that runs, or the last command's result (`exit 1 after 42 s`) with the title when the shell sets one. cmds does not know a finished command's text.
- **Error rules** are per kind, in CmdsCore, with unit tests built from real screens. A new agent CLI gets rules by adding a detector, not by changing the board.
- **Sending** (phase 2) goes through the queue. Today the queue types only into Claude Code and Codex and refuses SSH panes. Phase 2 extends its rules:
  - another agent CLI is typed into once its screen has settled and no choice is on screen;
  - a terminal only at an empty, settled prompt (`PaneReadiness`), never while a program runs.
  - SSH panes stay out until their state can be read.
  - As built (#841, terminals): a queue item is an agent instruction or, with `shell`, a one-line shell command, and
    the two never cross (a shell command is saved as `command`, so older cmds cannot read it as an instruction).
    `PaneQueueTiming.shellStep` pastes a command only into the pane's own shell (`PaneProcessProbe.isOwnShell`: the
    foreground group leader's parent is cmds' `login` or cmds) while libghostty's prompt state (cmds' patch 0003,
    `ghostty_surface_prompt_state`: OSC 133 marks) says the cursor is at an empty command line, the screen has settled
    (`PaneReadiness.promptSettleTime`, whatever the prompt ends in), no agent is on the terminal and nothing else types; Return only after
    `PaneReadiness.shellLineCheck` finds the text before the cursor ending with it (blanks aside); delivered on the
    shell integration's next finished command (OSC 133;D) or another program in front. New holds: `agentInPane`,
    `notAtPrompt`, `notOwnShell`, `noShellIntegration`. Other agent CLIs are still not typed into.
- **Recovery rules** (phase 3) are per kind and off unless that kind has one. A terminal has none: the app never re-runs a failed command by itself.

Panes cmds does not host are not members: an editor's own agent window, or a desktop app. Their agents can still take part by running in a cmds pane, or by calling the cmds CLI.

## Design

### Phase 1: team board (#839)

`cmds team [--group G] [--all] [--json]` and the MCP tool `team_status` (arguments `all`, `group`) return one entry per agent pane in every workspace. With `--all`, every terminal pane is included as well, plain shells too:

| Field | Source |
|---|---|
| pane, tag, workspace, group | the pane and its workspace |
| kind, agent, account | the evidence used (see above), the agent's name, its account where the agent has one |
| state | `working` (a turn or a program runs), `background` (turn over, a subagent runs), `asks` (a question, permission or choice on screen), `error` (the last turn ended in an error), `idle`, `stopped` (no agent runs), `switching` (an account switch moves the session; `switchingTo` names the account, #858) |
| since | when the pane entered that state (minutes in the CLI table) |
| context, cost, limits | the status line report (`cmds agents`) |
| queued | instructions waiting for the pane (`cmds queue list`) |
| last | the start of the agent's last reply or its title topic; a terminal's program or last result (see above); at most 100 characters |
| self | true for the pane that asked |

`error` is new. A detector in CmdsCore (`AgentTurnError`), with rules per kind, reads the rows below the agent's last message; a terminal's error is its last command's exit code. The Claude rules ship first; Codex and agy rules follow with real screens to test against. It reports:
- `api` (API Error with a 5xx status, overloaded);
- `network` (connection error, the "went to sleep mid-response" notice);
- `login` (an expired token, "run /login");
- `limit` (a usage or rate limit, 429 included; `ClaudeLimitDetector` is asked first, so a limit is never called `api`).

A newer turn, or a reply after the error, clears it. The kind goes in the entry (`error.kind`).

Safety:
- **Read-only, local only.** The board is not in `RemoteAPIPolicy.allowedMethods`, so an SSH server's agent cannot read the Mac's team.
- **Boundary.** The local socket admits any process of the user (it checks the uid, not the pane). Any local agent can therefore already run `cmds read` on any pane. The board gives no more than that, and the design does not pretend that a pane id proves who is asking.
- **Screen text to agents.** The MCP tool `team_status` returns states and figures, but no text taken from other panes (`last`, error lines, terminal titles, which may hold whole command lines) unless the user turns on Settings › Orchestration › "Show agents the panes' last lines". When it is on, that text is marked as quoted pane content, not instructions, so a manager agent is not steered by what another pane printed.
- **Usage figures.** The board shows more than `list_agents` does (accounts, cost, context, limits, queue). These are usage figures, not pane content.

The board replaces the manager's snapshot script. Reading a pane in full stays `cmds read`.

### Phase 2: orders with a record

`cmds team send P "text" [--check 60m]` (MCP `team_send`) is `cmds queue add` plus a record in `<support dir>/orders.jsonl`:
- id, from pane, to pane (or tag);
- first line, queued at, typed in at;
- check time.

`cmds team orders` lists them. At the check time, if the target has not worked since the order went in, the sender is told once, through the stall-notice path (no pane text in the notice). The queue's safety stays as it is: an instruction never goes in while the agent works, asks, or has typed text in its box.

### Phase 3: recovery rules (opt-in, off by default)

These live under Settings › Orchestration, with `cmds team recover on|off`:
- After an `error` of kind `api` or `network` that has lasted N minutes (default 3), type a set line ("Please carry on from where you stopped.") once per error.
- Dismiss Claude Code's rating survey.

`login` and `limit` are left to `cmds accounts auto`. The app never answers a prompt (see "Permission prompts" below).

As built (#904, first part): Settings › Agents › Orchestration › "Carry on after API and network errors", off by default and in the app only (like automatic compaction; no `cmds team recover`, so an agent cannot turn it on). `Recovery` (CmdsCore) holds the rules and `RecoveryRunner` checks once a minute: a local pane whose foreground process is Claude Code and which the board has read as `error/api` or `error/network` for 3 minutes gets the line through its queue (`from: cmds:recover`), once per error (an error is the pane, the agent process and the time it was first seen), at most 3 lines an hour per pane and 6 in a row (in a row: until the pane was 30 minutes without an error or a person typed into it; an error that is gone for a moment does not start the count again, so a long outage ends in silence and the board keeps showing the error, #1209; both kept when the setting is turned off and on; not across a restart), not while a person typed in the last 3 minutes or anything waits in its queue. An error counts only while Claude Code's input box is on screen (a pane scrolled back shows old rows) and only when that process was seen working since it started (an earlier session's error left above a new one is not answered). The queue asks `RecoveryRunner.stillWanted` just before pasting (the runner checks once a minute, the queue within seconds); a waiting line is also taken back when the error is gone, a person types, the agent works, 10 minutes pass or the setting is turned off. The stall notice does not report these lines as undelivered, and while the rule is on it tells `api` and `network` errors only after 14 minutes. Known limit: the board's `api` rule matches a 5xx-looking number anywhere after "API Error", so a few 4xx errors read as `api`; at most 3 lines an hour reach them. The rating-survey dismissal waits until the survey's exact screen is captured.

### Phase 4: events and a skill

- Stall notice, which already reports panes stuck on a question, undelivered instructions and idle panes to the pane its `toTag` names, gains `error`. Its notices stay free of pane text, so the manager is told rather than polling, without a new injection path.
- A built-in skill, `orchestrate`, describes a manager loop with these tools: read the board, recover, decide (the manager's own consultations), send with a check time, follow up.

As built: the `error` notice shipped with #849; the `orchestrate` skill (Settings › Skills › Manage other agents, off by default) is in `SkillCatalog+Skills.swift`. It has the manager send the carry-on line itself with `cmds team send` unless the user turned on phase 3's recovery rule (#905). It answers `asks/question` with `cmds team answer` only when the user's instructions or the task settle the answer, and leaves every other prompt to the user.

### Context use (#865)

A member whose context is nearly full is about to compact itself mid-task, or to lose track. The manager should hear of it while the member is between tasks, so it can compact it and restate the task. One threshold, **80%** by default (Settings › Agents › Orchestration, 50 to 95), drives three things:

- **Board.** `cmds team` marks the `ctx` figure at or above the threshold (`83%!`); `team_status` and `--json` carry `contextHigh`. The legend explains the mark.
- **Notice.** The stall notice gains the kind `context`: "p12 context 83%". It is told once each time a member crosses the threshold, through the existing stall-notice path to its `toTag` pane, with no pane text. It is told again only after the figure has fallen below the threshold and crossed it again.
- **Automatic compaction (opt-in, off).** With Settings › Agents › Orchestration › "Compact idle agents at the threshold" on, cmds types the kind's compaction command into a member at or above the threshold. It does this only when all of these hold:
  - the kind has a known command: Claude Code `/compact Keep the current task, decisions, open work and next steps.`, Codex `/compact`;
  - the member has been `idle` for at least 5 minutes, as its agent reports it (hooks), not read from the screen alone: not `working`, `background`, `asks` or `error`;
  - nothing is queued for it, and nobody typed into the pane in the last 5 minutes;
  - it is a local pane (SSH members get the warning and the notice only), and not the pane the stall notice tells (the manager compacts itself);
  - the figure came from the pane's own agent process, and the pane has not been compacted automatically in the last 2 hours.

  The command goes through the queue (`from: cmds:compact`), so every typing rule applies: never while the agent works or asks, and never over text in its input box. It is tried at most 3 times per crossing, 30 minutes apart (2 hours after one that ran). The tries start again only when the pane's own agent reports a figure 10 points below the threshold: a compaction that ran but did not help (a large fixed context, a failed `/compact`) counts, so it cannot go on every 2 hours forever (#1209).
- **After a compaction.** When cmds' command was typed, the agent worked on it and is idle again, the stall-notice pane is told to restate the member's task and key points (kind `compacted`, no pane text). As shipped, compactions cmds did not start (the agent's own, a person's `/compact`) are not told; they re-arm the pane when its figure falls (see the detailed design: Claude Code's `PreCompact` hook was left out).
- **Not a security boundary.** The setting is offered in the app only, not through the socket or the CLI. A process with the user's rights could still change the app's preferences, so the guard that matters is the queue's typing rules, which hold for every line cmds types.

**What the percentage is of (measured 2026-12-23, #1211).** Claude Code's [`used_percentage`](https://code.claude.com/docs/en/statusline#context-window-fields) counts against its auto-compact window since 2.1.336 (before: against the whole context window), and that window is 400K by default on current models with a native 1M context.

- Do such sessions reach 80%? Yes: at about 320K tokens, before Claude Code compacts itself at about 367K (92%). Seen in cmds on Opus 5.6: 180,154 tokens as 45%, 265,231 as 66%, 311,544 as 78%, 363,404 as 91%, each with a reported context window of 1,000,000.
- Where Claude Code compacted itself, by its transcripts of three weeks on one Mac (229 automatic compactions): 217 under 400K, the median about 367K; 12 above. The last of those, at 969,636, was in a session in which `/autocompact 1M` appears; the documentation names more cases (a version before 2.1.334, a resumed conversation already past 400K, a window raised for more than about 180K tokens of fixed prompt).
- Not always, though: after a restart of the Mac, conversations that were resumed and had not worked since showed the same tokens against 1M (180,154 as 18%, 265,231 as 27%). The documentation gives a 1M window only for conversations resumed past 400K, so why these did, and until when, is not known. Meanwhile the mark, the notice and cmds' compaction come later for them.
- With the window set to 1M, 80% is about 800K tokens; with auto-compact off, the figure counts against the whole context window.
- So the mark and the notice at 80% come before Claude Code's own compaction, and automatic compaction by cmds, when on, usually comes first for an agent that is idle then. Not always: a threshold of 95% is past the 92%, `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` moves Claude Code's own lower, and its idle compaction may come at 200K tokens. It stays off by default because the agents do it themselves.

Kinds report context differently:

| Kind | Figure | Board and notice | Compaction |
|---|---|---|---|
| Claude Code | status line (`context_window.used_percentage`, of the auto-compact window) | yes | `/compact` with focus instructions |
| Codex | session file (tokens of the window its model reports, both less a fixed 12K) | yes | `/compact` |
| Antigravity CLI (`agy`) | status line | yes | none known: warning and notice only |
| other agent CLIs, terminals | none | left empty, never guessed | none |

## Permission prompts belong to the user

A pane that `asks` is waiting for one of two different things, and the board says which (`ask`):
- **`permission`**: the agent wants approval to run a tool, edit a file, run a command, or reach the network or another folder. Examples are Claude Code's "Do you want to proceed?" with its notice `notification_type: permission_prompt`, and Codex's approval screen.
- **`question`**: the agent asks something about the work. Examples are Claude Code's AskUserQuestion choices and a plain question in its reply.

Anything the rules cannot place is `unknown`, which is treated as `permission`.

Rules:
- **The user only.** A permission prompt is answered only by the user, at the pane. No team operation types into a pane while it shows one, and neither do the queue, recovery rules or schedules. A manager agent, or any other agent, answering it would hand approval from the user to another agent, bypassing the permission the agent's own settings require.
- **Questions only.** A manager may answer a `question` (phase 2, `cmds team answer`: a choice with its label, or text). The answer is refused unless the pane's prompt is a `question` at the moment it would be typed. Both the type and the prompt are checked again just before typing.
  - As built (#838): `cmds team answer --pane P --question TEXT (--choice N --label LABEL | --text TEXT)`, API `team.answer` (local socket only; `TeamAnswer.swift`). It is off unless the user turns on Settings › Agents › Orchestration › Let a managing agent answer agents’ questions (`orchestration.teamAnswer`). Agents use questions to confirm actions with the user, so no agent may answer them by default. The caller must be verified as running in a cmds pane (`from`, checked against the socket peer), and that pane is never the target: the peer is also checked against the target's terminal. Only Claude Code's selector with one question and one choice (`ClaudeQuestionScreen.isSimpleChoice`). `--question` must equal the question's text as the board shows it (`TeamMember.question`, pane text), or its heading only when it has no text, and option N must still read `--label`. Refusals never echo pane text. A choice is reached with ↑/↓, because a digit becomes text there. `--text` (one line, at most 500 characters, no control characters) goes to "Type something else". The answer is refused when Claude Code is not in front, someone typed in the pane in the last 10 s or composes text, a schedule or the queue types into it, an account switch runs, the pane is the caller's own, or it is an SSH pane. The live screen is read before the keys, after them and before Return: still a `question` (never `permission` or `unknown`), the same question and options, and the cursor on the answer (with the typed text shown). Otherwise nothing more is sent; typed text may stay in the field, and the error says so.
- **No deliveries over a prompt.** `team send` and the queue hold an order while the pane `asks`, whatever the kind of prompt (`PaneQueueHold`: `needsInput`, `choiceOnScreen`). An order never lands on a permission prompt, where a digit or a Return would approve it.
- **Recovery.** The only key the recovery rules press on a prompt is the dismissal of Claude Code's rating survey. It is recognised by its exact text, never by a choice that merely looks like it.

## Out of scope

The app does not:
- make decisions, or consult other agents for the manager (its own subagents do that);
- type into a terminal except at an empty, settled prompt, or into an SSH pane;
- answer permission prompts, for anyone (only the user does).

## First release

Phase 1, the team board (#839), ships first: it is read-only and replaces the most fragile script. It lists every agent kind and, with `--all`, every terminal. It includes `error` rules for Claude Code and terminal exit codes. Codex and agy error rules follow in the next release. Phases 2 to 4 follow, each in its own release.
