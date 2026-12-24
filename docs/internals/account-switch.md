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
5. **Configuration that differs per account.** Each Claude account has its own config folder (`CLAUDE_CONFIG_DIR`).
   Session transcripts and memory (`projects/`) are shared by a link, but nothing else is:
   - the user-wide CLAUDE.md was in one folder only, and another had a one-line CLAUDE.md that a session had made;
   - agent definitions (`agents/`) were in one folder only;
   - each folder had its own `settings.json` (some settings only in one), skills and plugins.
   
   A pane moved to another account silently lost the user's instructions and agents.
6. **Reconnect storm.** Unrelated to accounts, but in the same incident: after the Mac's network changed, the remote
   connection to the relay server ran ssh again every few seconds. That keeps a server-side ban (fail2ban) from expiring.

## Why

The incident ran on cmds 0.87.0. Later releases already handle part of it:
- 0.89.0 fails a schedule run at Claude Code's other-account question (#787);
- 0.90.0 resumes a session under its owner account (#790);
- 0.91.0 counts only `via: login` owner records (#794).

The design below builds on those, not around them.

- **Claude Code copies a session it did not start.** Since 2.1.3xx, a transcript starts with a `session-owner` record
  (the account that started it). When `claude --resume ID` runs under another sign-in, Claude Code either asks or, if
  told not to ask again, copies the conversation into a **new session id**. Its question reads "This session belongs to
  another account" (options Exit Claude Code / Change login / Copy to …), and newer wordings say "Continue this
  session as …". The original stays with the first account, and the copy's records keep the original id in their
  `sessionId` field.
- **cmds follows session ids.** After a switch, cmds schedules a "continue" run for the old id (problem 2). The pane
  now runs the copy, under a new id, so the run finds no pane holding the old id. Its fallback is to resume the session
  in a new workspace. That makes a second copy, and a second agent.
- **Typed text is checked before pasting, not before Return.** cmds reads the input box (`AgentInputBox`: empty, typed,
  or missing; grey placeholders and suggestions are told apart by style) and pastes nothing over typed text. But it
  pastes, waits a moment, then presses Return without looking again. A resumed Claude Code that puts text back while it
  finishes starting (problem 3), or a person typing in that moment, gets that text joined to cmds' and sent. Raw
  `cmds send` (`pane.send`) checks nothing at all.
- **The switch quits Claude Code as soon as it is idle.** Idle means no turn in progress. Background commands and
  session jobs die with the process, and the note asks the agent to create the jobs again. Whether Claude Code carries
  any into a copy is not known; the note is written to be right either way (problem 4).
- **Only panes that hit the limit are moved.** An idle pane on the same account has not hit it yet, so it is not
  offered a switch. It fails on its next turn, or worse, when cmds types a queued instruction into it (problem 1).
- **Codex and agy limits are stored per agent, not per sign-in.** After `codex login` with another account, cmds still
  shows the old account's limit. It may hold work back, or send work to a limited account.
- **Only `projects/` is shared.** Session sharing (#360) links each account's `projects/` to one store, which also
  shares memory. Everything else a session reads from its config folder stays per account. Sessions and people edit
  those files in whichever folder they run under, so the folders drift apart with every switch.
- **The reconnect treats "ssh still running after 4 s" as connected.** A connection hanging at a firewall or a ban
  passes that test. Its failure then resets the backoff to 2 s, so the retries never slow down (problem 6).

## What cmds does instead

### A switch is a move of one conversation, not of a session id

- **A switch's continue run belongs to its pane.** Runs made by a switch or a restart resolve only the pane they were
  made for (its tag). They never search other panes, and never open a new workspace. When that pane holds neither the
  session nor its copy, the run is skipped with a reason, and the person is told. This alone stops problem 2, and it
  ships first.
- **A switch lasts until the agent is back.** A new phase, *resuming*, lasts from the resume command until the pane
  reports the session or its copy, or the person answers Claude Code's question. It is saved, so a restart in between
  neither resumes the original again nor moves it back to its owner.
- **cmds keeps a lineage per pane:**
  - It holds the session cmds resumed there and the copies Claude Code made of it.
  - A copy is recognized when the new session's transcript carries an id already in the pane's lineage (parsed per
    record, never by text search).
  - Switch and restart runs check their expected session against the lineage on every step, and wait while a check is
    pending.
  - Ids are looked up across panes as today: an exact id wins over a lineage id, and a lineage id found in two panes is
    ambiguous.
  - The lineage ends when the agent exits, the person dismisses the offer, or the pane closes.
- **The account question is the person's.** It is an account and data decision: the other organization's admins may
  be able to read the conversation. Like a permission prompt, **cmds never answers it**.
  - Both wordings are detected by one detector.
  - Behind it, cmds only types into an input box it can see is empty, so a wording cmds does not know still gets
    nothing typed.
  - The banner says "Answer Claude Code's question in the pane", with no button that sends keys. The continue note
    waits until the question is gone.
  - If the person picks Exit or Change login, the pane offers the resume again and shows the switch banner.
  - The folder-trust question (#775), which cmds answers after a switch, is answered only when no account question is
    on screen.
- An automatic switch at night therefore stops at the question in every pane whose session needs it. The stall notice
  sends one summary for those panes instead of one line per pane.

### Nothing is typed over text cmds did not type

The existing check (`AgentInputBox`) is hardened, not replaced:
- **Before Return, cmds reads the box again.** It must hold exactly what cmds pasted: the same text, not scrolled, no
  "more" marker, nothing collapsed that cmds cannot compare. Otherwise cmds does not press Return. The item waits, and
  the person is told once that the pane has unsent text.
- **"Return only" exists for one case:** a delivery cmds itself recorded as pasted and not yet entered. Equal text from
  anywhere else (a person, restored history, a grey suggestion) is other text.
- **Unknown is not empty.** When cmds cannot read the box, it does not type. This is today's rule for Claude Code, and it
  now applies to Codex too. agy is still not typed into.
- **Shells** keep today's rule: never into a half-typed command (`PaneReadiness`). Without OSC 133 marks, cmds cannot
  always tell; that risk is named in the guide.
- **Raw `cmds send`** from an agent (a pane's own CLI, MCP `terminal_send`) is refused while the pane shows a numbered
  choice, a permission prompt or the account question. The person's own `cmds send` from a plain terminal needs `--answer` there (#1305).

### Work in progress is not killed, and jobs are not duplicated

- A switch waits until the agent is idle **and** its background commands have ended, up to a limit (default 30
  minutes; the limited account can do no more turns anyway, so waiting costs nothing). Past the limit, it switches and
  names the commands that were cut off in the note.
- The note after a switch lists the session's jobs (as now), and asks the agent to check CronList first and create only
  the missing ones. It is right whether or not Claude Code carried any. Jobs are read from the copy too; they are
  deduplicated by schedule and prompt, as now.
- Each switch of a session owned by another login leaves a copy of the transcript behind. cmds does not delete
  transcripts; the guide says so.

### Every pane on an account moves together

- When an account hits its limit and automatic switching is on, cmds also moves the other idle panes on that account.
  Busy ones move when they become idle. A pane that cannot move (not shared, not reporting, SSH) is listed with its
  reason in one notification and in `cmds accounts`. Mixed accounts are then visible and explained, not silent.
- A pane on a limited account receives no queued instruction or team order until it has moved or the limit has reset.
  The item waits; it is not typed into an agent that cannot answer.

### Codex, agy and terminals

- Codex and agy limits are stored per sign-in. The key is a keyed hash (HMAC with a secret kept per installation) of
  the account id each agent reports. It is never the e-mail address or a token, and it cannot be matched across Macs.
  A running Codex keeps the sign-in it started with, so the pane's sign-in is the one current when that process
  started, read from that process's own `CODEX_HOME`. When the sign-in changes, the old limit is kept for that sign-in but no longer
  applies to the pane. The team board, the stall notice and `--after-limit` schedules use the pane's current sign-in.
- cmds does not switch Codex or agy accounts itself (they have no per-account folder cmds can point a session at). It
  notices the change, shows it on the team board, and applies the same typing rules.
- Terminal panes have no account. They get the input-line rule, and nothing else changes.

### Orchestration across a switch

- The **team board** shows a pane's current account and, during a switch, "switching to X". It never shows a pane as
  idle while a switch is quitting or resuming it.
- **Orders and queue items are tied to the pane (its tag), not to a session.** That stays. The switch itself never cuts
  off a turn: it waits for idle, and the queue holds during a switch. The real case is an order whose turn ended on the
  limit error. It is marked "stopped at the limit" and checked again after the continue note has been answered, not
  reported as failed.
- During *resuming*, the team board shows "switching to X", and nothing is typed into the pane.
- The **stall notice** does not report a pane as stopped or erring while it is being switched. The limit that caused
  the switch is told once, not again after the move.

### Configuration is checked, shared on request, never overwritten

cmds treats an account's config folder as two kinds of things:

| Kind | Items (Claude Code) | What cmds does |
|---|---|---|
| Instructions and definitions: text the agent reads | `CLAUDE.md`, `agents/`, `skills/`, `commands/`, `output-styles/` | Checked. Shared on request, from one *home* account. |
| Settings that change what runs or what is allowed | `settings.json` (permissions, hooks, MCP servers, status line, model), `plugins/` | Checked and compared key by key. Never linked. A key is copied only when the person picks it. |
| Per sign-in | credentials, `remote-settings*`, `.claude.json` account state | Never touched or read. |
| Already shared | `projects/` (transcripts, memory) | As today (session sharing). |

- **Check (read only):**
  - `cmds accounts` and Settings › Claude Accounts show, per item and per account: *shared*, *same*, *differs*,
    *missing* or *own lines*. "Own lines" means a CLAUDE.md that imports the home one and adds lines of its own.
  - A switch, manual or automatic, says before it starts what the target lacks or has differently ("“spare” has no
    agents/ and a different CLAUDE.md"). It does not stop the switch.
  - `account.config_check` gives the same through the API.
- **Share (on request):** "Share Configuration…" in Settings, or `cmds accounts share-config --yes`. It plans, shows the
  plan and then applies it, as session sharing does:
  - the person picks the *home* account (default: the one at `~/.claude`, which other Claude tools also read; else
    the first);
  - **folders** (`agents/`, `skills/`, `commands/`, `output-styles/`):
    - a missing folder becomes a link to the home one;
    - a folder of its own is renamed to `NAME.before-cmds-DATE` (never deleted), linked, and what it has that the home
      lacks is copied into the home;
    - a file with the same name and other content is not copied; it is listed as a conflict for the person.
  - **CLAUDE.md:** not linked. Claude Code and editors may replace the file when saving, which would silently cut a
    link. Instead, an account without one gets a CLAUDE.md that imports the home one (`@HOME/CLAUDE.md`). An account
    with its own is left as it is and listed; "Add Import" puts the import line at the top, after saving a copy as
    `CLAUDE.md.before-cmds-DATE`.
  - **settings.json:** a table of keys that differ, per account. The person ticks keys to copy from one account to
    another, after a copy of the target is saved. `permissions`, `hooks`, `mcpServers` and `env` are never
    pre-ticked; they change what runs under that account. The cmds status line and hooks stay as "Set Up for cmds"
    makes them.
- **Drift after sharing:**
  - a link that became a plain file or folder (cut by a save) is shown as *differs*, with "Share Configuration…";
  - a CLAUDE.md that a session made in an account folder is shown as *own lines*, or as *differs* when it does not
    import the home one.
- **Codex and agy:**
  - cmds runs them with one folder each (`CODEX_HOME`, default `~/.codex`; agy's `~/.gemini`). A sign-in change
    (`codex login`) keeps that folder, so their instructions (`AGENTS.md`, `GEMINI.md`), prompts, skills and
    `config.toml` do not split.
  - When panes run the same agent with different folders (a `CODEX_HOME` set in a shell profile), the check lists the
    same kinds for them: `AGENTS.md`, `prompts/` and `skills/` as instructions; `config.toml` as settings, compared
    key by key and never linked.
  - Sharing for them waits until cmds manages more than one Codex or agy folder.

### Reconnecting

- A connection counts as up only when it has stayed up for 60 seconds. Those seconds are measured on a clock that does
  not run during sleep. Shorter runs count as failures, and the delay doubles up to 5 minutes; jitter only ever
  shortens it.
- A change of network or a wake from sleep allows one early try, at most once per backoff period. It is skipped while an
  ssh is still connecting. Then the backoff goes on from where it was.
- The status says when the next try is. Changing the settings, or turning remote access off and on (the person's
  action), starts afresh.

## Security

- cmds never answers an account question or a permission prompt for the person, and refuses agents' raw sends while
  one shows. The one question cmds answers itself, folder trust after a switch (#775), is answered only when it is the
  only question on screen.
- Text cmds did not paste is never entered by cmds: the box is read again just before Return.
- The account question shows an e-mail address. Screen excerpts with it are not logged, not put in run records, and not
  shown on the team board.
- Configuration sharing never deletes or overwrites: everything moved is renamed with a date, and copies never replace
  a file. Settings that change what runs (permissions, hooks, MCP servers, environment) are never shared by default.
  Credentials and per-sign-in files are never read.
- No account identifier other than a one-way hash is stored. E-mail addresses, tokens and organization ids are not read
  into cmds' files, its logs or the team board.
- A session is never resumed in a new pane by a switch, so a conversation is not copied to an account the person did
  not choose.

## Releases

1. **First:**
   - a switch's continue run stays in its pane (problem 2);
   - the input box read again before Return, and the raw-send guard (3);
   - the note's CronList wording (part of 4);
   - the reconnect backoff (6).
2. **Next:**
   - the configuration check (5), read only, in `cmds accounts`, Settings and the switch's warning (moved here so the
     first fixes ship sooner);
   - the *resuming* phase, saved;
   - lineage;
   - the account question with both wordings, waiting through it, and the Exit / Change login outcome.
3. **Then:**
   - waiting for background commands (4);
   - moving every pane of a limited account, and holding items for limited panes (1);
   - orchestration across a switch;
   - Share Configuration (5).
4. **Any time:** Codex and agy limits per sign-in (independent of the rest).
