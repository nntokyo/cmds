# Account switches: detailed design

Design and reasons: [account-switch.md](account-switch.md). Issue #858.

## 1. Lineage (first release)

**Where:** `Pane.sessionLineage: [String]` holds session ids, oldest first, at most 8. It is saved with the pane in
session.json, so it survives a restart.

**When an id is added:**
- When cmds types a resume (`resumeOffer` → `resumedSessionID`), the resumed id is added.
- When the pane then reports another session id for the same agent within 10 minutes of the resume, cmds checks the new
  transcript (`ClaudeSessionCopy.originalID(transcript:)`, CmdsCore):
  - it reads the first 64 KB, off the main thread;
  - it takes the first record whose `sessionId` differs from the file's own id;
  - that id must equal the resumed id.
  
  Only then is the new id added. A pane that starts an unrelated session (`/clear`, a new `claude`) does not match, and
  its lineage starts again with the new id.
- The account switch adds the new id once the copy is seen.

**Matching:** `AppController.panes(holding id:)` returns a pane when `id` is its running session, or a remembered or
offered session, or **any id in its lineage**. The following call it, replacing their exact-id comparisons:
- `ScheduleRunner.sessionPane`;
- `beginContinue` (a), (b);
- `ContinueAtReset`;
- `TeamBoardSource` (orders);
- the resume offer.

For a run, the id it acts on becomes the pane's current id: the copy, never the original.

**No new workspace for switch runs:** `ContinueSession` gets `ownsNoPane: Bool` (Codable, default false, so older
schedules decode). The switch's and the restart's continue runs set it.
- In `beginContinue`, case `.none` with `ownsNoPane` finishes the run as `.skipped` with a new reason
  `.sessionMovedOn` ("the session's pane no longer holds it").
- The person is notified once.
- Stored schedules made by people keep the current behaviour.

**The account question:** `AgentScreen.accountQuestion(screen:)` (CmdsCore) matches Claude Code's "Continue this
session as" dialog. The match uses the screen's last 30 lines and needs both the dialog's title line and its option
lines, so ordinary output quoting the phrase does not trigger it.
- While it shows, `PaneReadiness` reports `.asking(kind: .account)`.
- The switch moves to `.offered(problem: .accountQuestion)`, whose text is: "Claude Code asks which account to continue
  as. Answer it in the pane."
- The queue, team send, schedule runs and the stall notice treat `.account` like a permission prompt: nothing is
  typed, and the stall notice says "asking (account)".
- No API answers it. `team.send` refuses with "the pane shows a question only the user answers".

## 2. Input line rule (first release)

`PaneInputLine.pending(screen:agent:)` (CmdsCore) returns the text after the agent's input prompt on the last screen
lines:
- Claude Code: the `>` box;
- Codex: the `›` line;
- agy: `>`;
- a shell: the text after the last prompt, read through OSC 133 marks when present. Without marks, nil (unknown).

Rules:
- Placeholder text Claude Code shows in grey (for example `Try "…"`) is not text: cmds compares against the screen's
  dim attribute where it has one, and against a list of Claude Code's placeholder prefixes where it does not.
- Before typing, the queue, team send, schedule runs and the continue note call it:
  - **empty** → type;
  - **text equal to what cmds itself is about to type** → press Return only (a retry after a lost Return);
  - **other text** → do not type; the item stays waiting with state `blocked(.unsentText)`. One notification per pane
    per hour: "Pane P has unsent text in its input; cmds waits."
  - **nil (unknown)** → as today for agents, whose screens cmds reads. A shell without OSC 133 types as today.
- Nothing is cleared or edited. Only the person clears the line.

## 3. The note after a switch (first release)

`ResumeNote.prompt` for `.accountSwitch`, wording of the job part: "These scheduled jobs were in the session before the
switch: … Run CronList first and create only the ones that are missing (Claude Code may have carried some over)." The
`.restart` wording stays: the process ended, nothing was carried.

## 4. Reconnect backoff (first release)

In `SyncRemote` (CmdsCore):
- `upAfter = 60 s`: a connection counts as up only after 60 s (was 4 s, `settleTime`). The status may still say
  "Forwarding" after 4 s; it is only the failure count that waits for 60 s.
- `restartDelay(failures:)`: 2, 4, 8 … up to 300 s, ±20 % jitter. The jitter comes from a seeded generator that tests
  can inject.
- `networkChanged()`: allows one try now if the next one is more than 10 s away. It does not reset `failures`.
- The status line gives the next try's time. "Reconnect" from the menu resets `failures` (the person's choice).
- The connection settings are not changed or migrated.

## 5. Background commands before quitting (second release)

`PaneProcessProbe.backgroundCommands(agentPID:)` lists the agent's descendant processes that are not MCP servers.
- MCP servers are the children started within 15 s of the agent, plus those whose command line matches its MCP
  configuration.
- Claude Code's footer "N background task(s)" is a second signal, when present.

The switch's `waitingForIdle` waits while the list is not empty, up to `backgroundWaitMinutes` (setting; default 30;
0: do not wait). Then:
- The banner shows "Waiting for 2 background commands (up to 30 min)…" with "Switch Now".
- On a timeout or "Switch Now", the note names the cut-off commands (command name and first argument, cut to 60
  characters).

## 6. Moving every pane of a limited account (second release)

`handleLimitHit` → `offerAccountSwitch` for the pane that hit the limit (as now). With `autoSwitch`, it also covers
every other local pane whose current account is the limited one:
- idle ones: `.waitingForIdle` now;
- busy ones: `.waitingForIdle` (they move when idle);
- ones with a problem: `.offered(problem:)`, silently.

One summary notification: "“work” hit its limit: 11 panes move to “spare”; 1 cannot (p12: not shared)."
`cmds accounts` and `account.list` show the panes per account, with the problem when one cannot move.

**Holding work:** `PaneQueue.Observation.accountLimited` is true when the pane's account is limited and no switch is in
progress. It holds queue items and team orders, with state `waiting(.accountLimited)`. Schedule runs into the pane are
deferred to after the reset when no switch can happen (`ContinueAtReset` exists for that).

## 7. Orchestration (second release)

- **TeamBoard:**
  - `state` is `switching` while `accountSwitch.isInProgress` or `resumeRequestedAt` is within 2 minutes;
  - `account` is shown per pane;
  - the CLI column shows "→ spare" during a switch.
- **TeamOrders:**
  - an order whose pane's switch began after `typedAt` and before the turn ended gets `outcome .interrupted(by:
    .accountSwitch)`;
  - its check is rescheduled for 10 minutes after the continue note is answered;
  - `worked` reads the lineage (the copy's activity counts).
- **StallNotice:**
  - panes in `switching` are excluded from idle, asking and error;
  - the limit carried by `carryLimitLines` is not told again (existing key, now also for the lineage).
- **Recovery (phase 3):** these rules are inputs to the recovery design. A pane in `switching` is never recovered.

## 8. Codex and agy per sign-in (third release)

`AgentLimitsStore` keys records by `(agent, signIn)`.
- `signIn` is the first 16 hex characters of SHA-256 over the agent's account id:
  - Codex: `tokens.account_id` in `$CODEX_HOME/auth.json`, read with the GitRemote file rules (regular file, 64 KB,
    O_NONBLOCK). Only that field is decoded; the rest of the file is never kept.
  - agy: the account id field of the plan it already reports.
- An unknown sign-in keys as `nil` and behaves as now.
- Files written before this decode as `signIn nil`. They apply only until a known sign-in is seen.
- The pane's `signIn` is shown on the team board as "account changed" for 10 minutes after it changes. No identifier is
  shown.

## 9. Configuration check and sharing (check: first release; sharing: second)

**Model:** `AgentConfigLayout` (CmdsCore) lists each agent's items:
- each item has a relative path, a kind (`.instructionFile`, `.instructionFolder`, `.settings`, `.perSignIn`,
  `.shared`) and whether it is a file or a folder;
- Claude Code: `CLAUDE.md` (instruction file); `agents/`, `skills/`, `commands/`, `output-styles/` (instruction
  folders); `settings.json`, `plugins/` (settings); `projects/` (shared); everything else is unlisted and not read.
- Codex: `AGENTS.md`; `prompts/`, `skills/`; `config.toml`.
- agy: `GEMINI.md`; `settings.json`.

**Check:** `ConfigCheck.compare(accounts:home:)` → per item and account, a state.

| State | Means |
|---|---|
| `shared` | A link resolving to the home item. |
| `same` | The same content: SHA-256 over sorted relative paths and file contents, folders at most 2,000 files / 20 MB, past that `tooLarge`. |
| `ownLines` | A CLAUDE.md whose first non-empty line imports the home one, plus other lines. |
| `differs` | Anything else. |
| `missing` | No item. |
| `tooLarge` | Over the folder limits. |

- It reads with the GitRemote rules: lstat; regular files and folders only; symlinks are resolved only to say
  `shared`, not followed for content outside the account folder; non-blocking; 1 MB per file.
- `settings.json` is parsed as JSON and compared by top-level key. The cmds status line and hooks entries are ignored,
  since each account has them by design. Values are never shown or sent, only key names and whether they differ.
- It runs off the main thread when Settings opens, on `cmds accounts`, and before a switch. The switch uses a cached
  result younger than 5 minutes.
- The switch's warning: one line in the banner and the notification, naming up to three items.

**Share plan:** like `ClaudeSessionSharing.plan`. Steps:
- `linkFolder`;
- `moveAsideAndLinkFolder(backup:)`, then copy what the home lacks (never replacing; same-name conflicts listed);
- `createImport` (a CLAUDE.md with `@<home>/CLAUDE.md`);
- `addImportLine(backup:)`, only when the person picks it;
- `copySettingsKeys([key], backup:)`, only for ticked keys;
- `skip(reason:)` for an item that is a link elsewhere, or an account folder that does not exist.

Apply never deletes. A rename whose target exists fails that step. A link where something appeared meanwhile fails it.
A failed link after a rename moves the folder back.

**API:**
- `account.config_check` (read only, local socket);
- `account.share_config` with `plan` or `apply`, `home`, `items`, `settingsKeys`;
- CLI `cmds accounts check-config`, `cmds accounts share-config [--home NAME] [--yes]`.
- `settingsKeys` must be named one by one; there is no "all".

## 10. Tests

- **Lineage:** the copy is recognized from transcript fixtures, and not for an unrelated session. Matching finds the
  pane through the lineage. A switch continue run with no pane is skipped and never opens a workspace.
  `ContinueSession` decodes without `ownsNoPane`.
- **Account question:** detected from screen fixtures (the dialog; a quote of it in output does not count). The queue,
  `team.send` and the stall notice each treat it as a question only the user answers.
- **Input line:**
  - Claude Code, Codex and agy fixtures for empty, placeholder, the same text and other text;
  - the queue blocks and notifies once;
  - nothing is cleared.
- **Note:** the switch wording asks for CronList first; the restart wording is unchanged.
- **Backoff:**
  - a 5 s run counts as a failure;
  - delays grow to 300 s with jitter bounds;
  - a network change gives one early try without resetting the count;
  - "Reconnect" resets it.
- **Configuration:**
  - states for links, copies, own lines, differing and missing items, over temp folders, with a FIFO and a symlink out
    of the account folder that is not followed;
  - settings compared by key without values in the output;
  - the plan and apply never delete or overwrite, and move back on a failed link;
  - `settingsKeys` refuses "all";
  - the switch warning lists the missing items.
- **Second and third releases:** background wait and timeout, the summary notification, held items, the team board
  `switching` state, interrupted orders, per-sign-in limits and old-file decoding.
- **Live check (isolated instance):** two fake accounts, and a fake `claude` that copies the session on resume. Check
  that:
  - one pane holds the conversation;
  - no new workspace opens;
  - typed text is not sent;
  - the note waits for the question.
