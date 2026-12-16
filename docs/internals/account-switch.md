# Account switches: design

Status: design (#858). Detailed design: [account-switch-detail.md](account-switch-detail.md).

cmds can move an agent's session from one account to another, for example when a Claude account hits its limit
(docs/guide/ai-agents.md, "Several Claude accounts"). In a real switch of a dozen panes, this went wrong in several
ways. This document lists what went wrong, why, and what cmds does instead. It covers:
- Claude Code, which cmds switches itself;
- Codex and Antigravity (agy), whose sign-ins change outside cmds;
- terminal panes, which have no account but receive what cmds types.

## What went wrong

1. **Mixed accounts.** Almost every pane moved to the new account, but one idle pane stayed on the old one. Nothing
   showed that it was left behind, or why.
2. **A second pane with the same conversation.** After a pane resumed under the new account, a new pane named
   "Continue after the account switch" opened with a copy of the same conversation. Two agents could then carry on the
   same work.
3. **An old instruction back in the input.** One pane showed Claude Code's "Copied to … The original stays with the
   account that started it." and an instruction typed hours earlier was back in its input line. One Return would send
   it again.
4. **Lost scheduled jobs and background commands.** Jobs the agent had created in the session (CronCreate) were gone,
   and Claude Code said "Background shell command didn't finish before the previous session ended" in several panes:
   builds and other commands running at the switch were killed.
5. **Reconnect storm.** Unrelated to accounts, but in the same incident: after the Mac's network changed, the remote
   connection to the relay server ran ssh again every few seconds. That keeps a server-side ban (fail2ban) from expiring.

## Why

- **Claude Code copies a session it did not start.** Since 2.1.3xx, a transcript starts with a `session-owner` record
  (the account that started it). When `claude --resume ID` runs under another sign-in, Claude Code either asks
  ("Continue this session as …") or, if told not to ask again, copies the conversation into a **new session id**. The
  original stays with the first account. The copy's records keep the original id in their `sessionId` field.
- **cmds follows session ids.** After a switch, cmds schedules a "continue" run for the old id (problem 2). The pane
  now runs the copy, under a new id, so the run finds no pane holding the old id. Its fallback is to resume the session
  in a new workspace. That makes a second copy, and a second agent.
- **Typed text is not checked before Return.** The resumed Claude Code may put text back in its input line. cmds'
  continue run types its note and presses Return without looking at what is already there (problem 3).
- **The switch quits Claude Code as soon as it is idle.** Idle means no turn in progress. Background commands and
  session jobs die with the process, and the note only asks the agent to create jobs again. Claude Code may also carry
  jobs into the copy by itself, which would make duplicates (problem 4).
- **Only panes that hit the limit are moved.** An idle pane on the same account has not hit it yet, so it is not
  offered a switch. It fails on its next turn, or worse, when cmds types a queued instruction into it (problem 1).
- **Codex and agy limits are stored per agent, not per sign-in.** After `codex login` with another account, cmds still
  shows the old account's limit. It may hold work back, or send work to a limited account.
- **The reconnect treats "ssh still running after 4 s" as connected.** A connection hanging at a firewall or a ban
  passes that test. Its failure then resets the backoff to 2 s, so the retries never slow down (problem 5).

## What cmds does instead

### A switch is a move of one conversation, not of a session id

- cmds keeps a **lineage** per pane: the session it resumed, and the copy Claude Code made of it. A copy is recognized
  when the pane's new session's transcript carries the resumed session's id. Every run, order, queue item and resume
  offer that names the old id is then matched to the copy in the same pane.
- A continue run made by a switch belongs to its pane. It never opens a new workspace. When the pane holds neither the
  session nor its copy, the run is skipped with a reason, and the person is told.
- Claude Code's "Continue this session as …" question is an account and data decision (the other organization's admins
  may be able to read the conversation). Like a permission prompt, **cmds never answers it**. The switch stops there,
  the pane's banner says so, and the person answers in the pane. Manager agents (`team send`, the queue) do not type
  into a pane that shows it.

### Nothing is typed over text cmds did not type

- Before a continue note, a queued instruction or a team order is typed, cmds reads the agent's input line. If it holds
  text cmds did not type, nothing is typed and no Return is pressed. The item waits, and the person is told once that
  the pane has unsent text. This applies to every agent and to terminal panes (their prompt line).

### Work in progress is not killed, and jobs are not duplicated

- A switch waits until the agent is idle **and** its background commands have ended, up to a limit (default 30
  minutes; the limited account can do no more turns anyway, so waiting costs nothing). Past the limit, it switches and
  names the commands that were cut off in the note.
- The note after a switch lists the session's jobs (as now), and asks the agent to check CronList first and create only
  the missing ones. That covers both Claude Code carrying them itself and dropping them.

### Every pane on an account moves together

- When an account hits its limit and automatic switching is on, cmds also moves the other idle panes on that account.
  Busy ones move when they become idle. A pane that cannot move (not shared, not reporting, SSH) is listed with its
  reason in one notification and in `cmds accounts`. Mixed accounts are then visible and explained, not silent.
- A pane on a limited account receives no queued instruction or team order until it has moved or the limit has reset.
  The item waits; it is not typed into an agent that cannot answer.

### Codex, agy and terminals

- Codex and agy limits are stored per sign-in. The key is a one-way hash of the account id each agent reports. It is
  never the e-mail address or a token. When the sign-in changes, the old limit is kept for that sign-in but no longer
  applies to the pane. The team board, the stall notice and `--after-limit` schedules use the pane's current sign-in.
- cmds does not switch Codex or agy accounts itself (they have no per-account folder cmds can point a session at). It
  notices the change, shows it on the team board, and applies the same typing rules.
- Terminal panes have no account. They get the input-line rule, and nothing else changes.

### Orchestration across a switch

- The **team board** shows a pane's current account and, during a switch, "switching to X". It never shows a pane as
  idle while a switch is quitting or resuming it.
- An **order** (`team send`) typed before a switch that cut off the agent's turn is marked "interrupted by a switch".
  It is checked again after the continue note has been answered, not reported as failed. Orders follow the lineage, so
  the copy counts as the same agent.
- The **stall notice** does not report a pane as stopped or erring while it is being switched. The limit that caused
  the switch is told once, not again after the move.

### Reconnecting

- A connection counts as up only when it has stayed up for 60 seconds. Shorter runs count as failures, and the delay
  doubles up to 5 minutes, with jitter.
- A change of network or a wake from sleep allows one immediate try, then the backoff goes on from where it was.
- The status says when the next try is. "Reconnect now" (the user's action) is always allowed.

## Security

- cmds never answers an account question or a permission prompt for the person, and never makes a manager agent able
  to.
- Text the person typed is never sent by cmds.
- No account identifier other than a one-way hash is stored. E-mail addresses, tokens and organization ids are not read
  into cmds' files, its logs or the team board.
- A session is never resumed in a new pane by a switch, so a conversation is not copied to an account the person did
  not choose.

## Releases

1. **First:** lineage (problem 2), the input-line rule (3), "never answers the account question", the note's CronList
   wording (part of 4), and the reconnect backoff (5).
2. **Then:** waiting for background commands (4), moving every pane of a limited account and holding items for
   limited panes (1), and orchestration across a switch.
3. **Last:** Codex and agy limits per sign-in.
