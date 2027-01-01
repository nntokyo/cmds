# Account switches: detailed design

Design and reasons: [account-switch.md](account-switch.md). Issue #858.

## 1. A switch's continue run stays in its pane (first release)

`ContinueSession` gets `ownPaneOnly: Bool`.
- It is decoded with `decodeIfPresent` (default false), so older schedules decode. It is written only when true.
- The switch's and the restart's continue runs (`prepareResumeNote`, `continueAfterRestart`) set it.

For a run with `ownPaneOnly`, `beginContinue` resolves only the tagged pane:
- **The tag resolves to no pane:** the run is skipped with the new reason `.paneGone`.
- **The pane holds the session** (running, remembered or offered): cases (a) and (b) as now.
- **The pane holds another session:** skipped `.sessionMovedOn` ("the pane went on with another session"). Until
  lineage ships (section 5), this is also the outcome for a copy. The copy's agent then gets no note. That is safer
  than a second agent; the person is told once, by a notification naming the pane.
- **Other panes are never searched, and no workspace is opened.**

Stored schedules made by people keep the current search, including the new-workspace fallback.

## 2. The input box, read again before Return (first release)

`AgentInputBox` stays the one reader (box between the rules, scrolled case, Codex `›` row; placeholders by style; no
styles means typed). It gains `text(rows:runs:) -> Snapshot?`, where `Snapshot` has `text` (the box's own text, lines
joined) and `complete` (false when scrolled, a "more" marker shows, or a collapsed paste `[Pasted text #N …]` is in it).

Every path that pastes and then presses Return (`ScheduleRunTiming` runs, the pane queue, `team.send`, the continue
note, the menu bar reply, the assistant's actions) goes through one function, `PasteDelivery`:
1. Before pasting: `state == .empty`, else hold as today (`.typed` → `inputHasText`; `.missing` → do not type). For
   Codex, `.missing` now also holds; it was typed as unknown before.
2. Paste. cmds records `pendingDelivery = (itemID, text, pastedAt)` on the pane.
3. After `enterDelay`, read the box again. Press Return only when the snapshot is `complete` and its text, with spaces
   at line ends trimmed and nothing else changed, equals the pasted text. A paste that Claude Code collapsed is checked
   by length and the visible first line, since cmds made it, and only within 10 s of `pastedAt`.
4. Otherwise: no Return. The item gets state `blocked(.unsentText)`. One notification per pane per hour: "Pane P has
   text in its input that cmds did not send; it waits." Nothing is cleared.

**Retry after a lost Return:** only when `pendingDelivery` names the same item, is younger than 60 s and the box equals
its text exactly. Equal text with no pending delivery is other text.

**Raw sends:** `pane.send_text` / `cmds send` / `terminal_send` are refused with "not typed (question): …" when all of these hold:
- the caller is an agent, other than the target pane's own: MCP always is. Otherwise (#965) the calling process (the
  socket's peer) decides first: running in the terminal of a pane where an agent runs makes it that agent, whatever
  pane it declares. Only a process in no agent's pane falls back to the declared `CMDS_PANE_ID`, and only when that
  pane runs an agent. The peer check misses processes that left the pane's terminal (`setsid`, a tmux server, a
  shared Codex daemon): a guard, not a boundary;
- the target's live rows (not a view scrolled back over old output) show `choiceOnScreen`, a permission prompt or an
  account question.

Since #1305 every other sender is refused too while the agent in front shows a question or a dialog ("not typed (dialog): …"),
also an agent that sends to its own pane. A person's `cmds send` from a terminal without an agent goes in with `--answer`. Ctrl-C
or Esc alone, from the agent that opened the pane, still goes to a dialog.

**agy** stays untyped (`hold → .otherProgram`). **Shells** keep `PaneReadiness.isShellReady`.

## 3. The note after a switch (first release)

`ResumeNote.prompt` for `.accountSwitch`, wording of the job part: "These scheduled jobs were in the session before the
switch: … Run CronList first and create only the ones that are missing (Claude Code may have carried some over)." The
`.restart` wording stays: the process ended, nothing was carried.

## 4. Reconnect backoff (first release)

In `SyncRemote` (CmdsCore) and `SyncRemoteAccess`:
- **Up time:** `upAfter = 60 s`, measured with `DispatchTime` (monotonic, stops during sleep). A run shorter than that
  counts as a failure, even when "Forwarding" was shown after `settleTime`. The status may still say "Forwarding"
  after 4 s; only the failure count waits for 60 s.
- **Delay:** `restartDelay(failures:)` is `min(300, 2 · 2^failures)` × a jitter factor in [0.8, 1.0]. The jitter only
  shortens the delay, so the cap holds. The factor comes from an injectable generator, so tests can fix it.
- **Early try:** `networkChanged()` (NWPathMonitor updates, wake) allows one try now only when all of these hold:
  - no ssh is running or connecting;
  - the next try is more than 10 s away;
  - no early try happened in the current backoff period.
  
  It never resets `failures`. Repeated path updates within the same period do nothing.
- **An ssh still running on the old interface** is left to its ServerAlive timeout (about 45 s). Its exit then counts
  by the rules above.
- **Status:** the status line gives the next try's time. Changing the remote access settings (or turning it off and on)
  resets `failures` (the person's choice); there is no separate Reconnect action.
- **Settings:** the connection settings are not changed or migrated.

## 5. Resuming, lineage and the account question (second release)

**Resuming phase:** `AccountSwitch.Phase.resuming(since:)`.
- It is set by `finishAccountSwitch` instead of clearing `pane.accountSwitch`. It is saved with the pane, with `from`,
  `to` and the session.
- It ends when one of these happens:
  - the pane reports the resumed session or a lineage copy (done);
  - the account question is answered with Exit or Change login (back to `.offered(problem: .resumeDeclined)`, with the
    resume offered again);
  - 24 hours pass (offered again, with "the resume did not come back").
- While resuming:
  - the banner shows "Waiting for Claude Code" or "Answer Claude Code's question in the pane", and has no button that
    sends keys;
  - nothing is typed into the pane (queue, orders and runs hold with `.switching`);
  - `quitWhenIdle` never runs.
- **After a restart in this phase:** the restore resumes the newest lineage id under `to`, never the original under its
  owner (`accountToResume` is skipped for a pane in `resuming`).

**Lineage:** `Pane.sessionLineage: [String]`, oldest first, saved.
- **Up to 8 ids.** The first, the root, is kept when trimming, so a stored schedule naming it keeps working.
- **Started** when cmds types a resume, with the resumed id.
- **Extended** when the pane reports another id for the same agent while `resuming`, or within 10 minutes after the
  account question disappeared. The new transcript is checked by `ClaudeSessionCopy.sourceIDs(path:)`:
  - it parses each JSON line's top-level `sessionId` (never a text search);
  - it reads up to 2 MB and 400 records, off the main thread;
  - it collects the ids that differ from the file's own.
  
  The new id is added when any collected id is in the lineage. A file still being written is read again after 1, 2 and
  4 s.
- **A run waits while a check is pending:** the run's step sees `.lineagePending` and waits; it does not skip as
  `.differentSession`.
- **Cleared** by `forgetAgentSession`, a dismissed offer, the pane closing, and a new session that does not match.

**Matching:** `ScheduleRunTiming.Expectation.sessionIDs: Set<String>` replaces the single id for `ownPaneOnly` runs. It
is the pane's lineage when the run is planned and is refreshed each step. Search across panes (stored schedules):
- exact ids beat lineage ids in every tier;
- a lineage id found in more than one pane is `.ambiguous`;
- `switchableSession` takes the newest lineage id, so a second switch never resumes the original again.

**The account question:** `ClaudeSessionOwner.accountQuestion(screen:) -> Kind?` (one detector).
- Kinds:
  - `.belongsToAnother`: today's `otherAccountQuestion` wording;
  - `.continueAs`: "Continue this session as …", with its own option lines taken from the 2.1.3xx screens.
- Fixtures cover both wordings. A quote of either in output does not count.
- It feeds the existing gates: `choiceOnScreen`, the run's `.sessionOfOtherAccount`, the queue hold, `team.send`'s
  refusal, the stall notice ("asking (account)"), and the raw-send guard.
- The folder-trust answer (`.answerTrust`, #775) requires `accountQuestion == nil` on the same screen read.
- **A run waits instead of failing:** during `resuming`, a continue run that sees the question waits, its record showing
  "waiting for the person to answer Claude Code", for up to 24 hours. Outside `resuming`, it fails as now (#787).
- **Privacy:** the dialog's text (it shows an e-mail address) is never copied into run records, logs or the team board.
  Those record the kind only.

## 6. Background commands before quitting (third release)

`PaneProcessProbe.backgroundCommands(agentPID:)` lists the agent's children that are Claude Code Bash tool commands
(`ClaudeBackgroundCommands.isBashTool`): a shell `sh|bash|zsh -c` whose script sources Claude Code's
`shell-snapshots/snapshot-…` file, or (no snapshot) has `eval '…'` followed by `< /dev/null && pwd -P >| ` (the
cwd file). Their age does not matter: idle, Claude Code runs no foreground command, so even a `run_in_background`
dev server started a second ago counts (a command just ending is gone at the next look). A child whose arguments
cannot be read is skipped.
- As shipped this replaces the planned "not an MCP server" rule (children started within 15 s of the agent): a live
  Claude Code also has MCP servers started later, a language server, `caffeinate` and MCP wrapper shells as children,
  and none of them has the Bash tool's shape. Hooks and the status line are assumed not to have it either: Claude
  Code does not run them through the snapshot shell. A command a Bash command detached (`nohup … &`, reparented to
  launchd) is not seen.
- Claude Code's footer is not read: version 2.1.348 has no fixed "N background task(s)" text to match.
- The note's summary is the command text, the `eval '…'` part of the script (from the first `&& eval '`, else the
  first `eval '`: the command may contain `eval '` itself, the prelude does not), unquoted, one line, cut to 60
  characters; a backtick in it becomes `'` in the note.

The switch's `waitingForIdle` waits while the list is not empty, up to `ClaudeBackgroundCommands.waitLimit` (30
minutes from the first idle look that found commands; time Claude Code spends busy meanwhile counts; no setting yet,
"Switch Now" ends the wait).
- While waiting, the idle checks (conversation left behind, the agent's pid, its children) run at most every
  `ClaudeBackgroundCommands.probeInterval` (3 s), not every tick; the agent's pid is found without reading its
  environment (`PaneProcessProbe.claudePID(onTerminalOf:)`).
- The banner shows "Switching to “spare” when background commands end (2 running, up to 30 min)…" with "Switch Now"
  and Cancel; after Switch Now it shows the plain switching text.
- Before quitting after a wait, the accounts are looked at again (as `continueAccountSwitch` does): a target that hit
  its limit or failed to sign in meanwhile is not quit for (`offerAccountSwitch` again; for an automatic switch with
  notification, so it may go on with the next account, the time waited still counting); an automatic switch whose
  account is no longer limited is dropped (not after Switch Now).
- On a timeout or "Switch Now", the note after the switch names the commands that were still running ("may have been
  stopped"; it tells the agent to check whether they still run, processes and ports, before starting them again).
  When the switch fails after the quit (`finishAccountSwitch`: sessions not shared, no session), the warning names
  them instead.

## 7. Moving every pane of a limited account (third release)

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

**As built (third release, part 2):**
- `AppController.moveOtherPanes(on:with:)` runs after `handleLimitHit` started the limited pane's automatic switch, and
  only for a limit of the whole account (`ClaudeAccountLimit.coversWholeAccount`: a usage limit, not an API rate limit
  and not one model's window such as "Opus weekly limit reached"). It takes local terminal panes whose reported
  account (`Pane.claudeAccount`, never the default-folder guess) is the limited one or shares its sign-in, with Claude
  Code's own process on the terminal (`claudePID(onTerminalOf:)`), and not already switching. Each gets the limited
  pane's target (one destination for all) and `together`. A pane with a `switchProblem` stays and
  gets an offer of its own (`offerAccountSwitch(notify: false)`: another account that works, or the problem), never an
  automatic switch to a different account (#1385).
- A `together` switch is not quit while the pane's input box holds typed text or it shows a numbered choice
  (`holdsPersonsInput`): the person may not have seen that pane stop. The limited pane itself keeps the old rule.
- The config-difference notice is read for each account the moved panes come from.
- SSH panes are left out: their Claude Code runs under the remote Mac's accounts, not a local one.
- One notification on the limited pane replaces its own ("“work” hit its limit. 4 panes move to “spare” once idle.
  1 cannot move (p12: …)."); with no other pane, the usual one. `offerAccountSwitch(announceAuto: false)` skips it.
- Holding: `ScheduleRunTiming.Observation.paneAccountLimited` (set by `PaneQueueRunner` from
  `isOnLimitedAccount`: Claude Code panes, the reported account, a whole-account limit, and not once the pane's Claude
  Code has worked since the limit was seen), separate from a run's `accountLimited`. `PaneQueueTiming.step` holds
  with `PaneQueueHold.accountLimited` unless a switch is in progress (then `otherInput`). The stall notice reports it
  as `limit`.
- `cmds accounts` already lists the panes per account.
- Schedule runs into a limited pane (`ScheduleRunner.observe` sets `paneAccountLimited` and `accountFreeIn` from
  `AppController.paneAccountLimit` while `waitingForAgent` with Claude Code): a `sendText` to the agent is kept for
  the pane (`keepForPane`, tried once; the queue holds it); other runs wait. `ScheduleRunTiming.agentStep` returns
  `holdForPaneLimit` only after its other checks pass (the agent in the foreground, the session, no account question),
  within `accountWait`; it hands over to the schedule's next run like a busy agent (`skip(.accountStillLimited)`),
  else `fail(.accountStillLimited)` (not turned into `allAccountsLimited` for `auto` runs: that is the account stage
  only). When a hold ends, the run's waits are timed again from then (`heldByPaneLimit`).
  `ContinueAtReset` was not needed: the run itself waits.
- A `cmds` older than the app cannot decode `queue.list` while an item shows `accountLimited` (the bundled CLI is the
  app's own version).

## 8. Orchestration (third release)

**As built (third release, part 3):** `MemberState.switching` with `TeamMember.switchingTo` (`cmds team` shows
`switching→spare`), from `Pane.isSwitchingAccount` (in progress, or resuming without the account question: a pane
showing the question reads `asks`, as only the person answers it). A permission prompt, question or choice on screen
reads `asks` too and is told by the stall notice; only idle leaves those panes out, and their errors are not read.
Order checks count `switching` as work (a switch quits only an idle agent, so it follows the order's turn). Queue
holds are still reported (`waiting`), with their reason. Panes asking Claude Code's account question while resuming
(`StallNotice.Asking.accountQuestion`: `isResuming && questionShown`) are one stall, reason `accountQuestion`, with
`panes` and a key holding the panes (part 5): a pane that comes to the question later is told at once in a new line,
and the earlier line, if still waiting, is taken back. An older `cmds` cannot decode `stall.status` while that
reason (or `context-high`) is listed; the bundled CLI is the app's own version.

**As built (part 4):** not an `Outcome` case but optional `TeamOrder.stoppedAtLimit` (with `limitDeferredSince`,
`limitSettling`), so an older cmds still decodes the orders. `Pane.limitHitAt` is set by `handleLimitHit` for a new
usage limit of the whole account only (not a rate limit or one model's window). At a due check,
`TeamOrderBook.limitCheckStep`: a limit hit after `typedAt`, with no end of the order's turn before it
(`turnEnded`: the board's history shows working after `typedAt`, then idle or stopped more than a minute before the
hit), puts the check off 10 minutes at a time while the pane is switching or `isOnLimitedAccount` (at most 6 h from
the first put-off), then once more 10 minutes after that ends unless the pane worked since the hit
(`limitSettling`), then checks. The line says the turn stopped at the limit, and whether the pane worked since the
hit (`agentSignals.workedSince(limitHitAt)`; the board's `switching` is not counted there). `Pane.limitHitAt` is not
saved: after a restart (or with the pane closed), orders already marked keep the mark and are told "not seen working
since" rather than claiming work cmds cannot see.

- **TeamBoard:**
  - `state` is `switching` while the pane's switch is `waitingForIdle`, `quitting` or `resuming`. It never uses
    `resumeRequestedAt`, which ordinary restart resumes also set.
  - `account` is shown per pane.
  - The CLI column shows "→ spare" during a switch.
- **TeamOrders and queue items stay tied to the pane tag.** No session id is added.
  - The switch never interrupts a turn: it quits only when idle, and the queue holds during a switch.
  - An order whose turn ended on the limit error gets `outcome .stoppedAtLimit`. Its check is rescheduled for 10
    minutes after the continue note is answered.
- **StallNotice:**
  - panes in `switching` are excluded from idle, asking and error;
  - panes in `resuming` that show the account question are told in one summary line per notice ("3 panes wait for you
    to answer Claude Code's account question");
  - the limit carried by `carryLimitLines` is not told again.
- **Recovery (phase 3):** these rules are inputs to the recovery design. A pane in `switching` is never recovered.

## 9. Codex and agy per sign-in (any release)

**Store format:** `AgentLimitsStore` keeps one file per agent. Its format changes from one `AgentLimits` object to:

```
{ "version": 2, "agent": "codex", "signIns": { "<key>": AgentLimits, ... }, "current": "<key>" }
```

- A file without `version` is read as the record for an unknown sign-in. It applies until a known sign-in is seen.
- An older cmds reading the new file decodes nothing and starts empty. Nothing breaks; it relearns limits from the
  running sessions.

**The key** is `HMAC-SHA256(installKey, agent + ":" + accountID)`, the first 16 hex characters.
- `installKey` is 32 random bytes in `sign-in-key` (0600, support folder), made on first use.
- **Codex:** `tokens.account_id` from the `auth.json` in the `CODEX_HOME` of the pane's Codex process. That comes from
  the process's environment, else `~/.codex`. It is read when that process starts, with the GitRemote file rules
  (regular file, 64 KB, O_NONBLOCK). A streaming decoder keeps only that string; tokens are never held in a model.
- **agy:** to be confirmed from its plan report before this ships. If the field is an e-mail address, the HMAC above
  still keeps it from being guessed.
- **Display:** the pane's key is never shown. The team board says "account changed" for 10 minutes after it changes.

## 10. Configuration check and sharing (check: first release; sharing: third)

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
- CLI `cmds accounts check-config [--home NAME]`, `cmds accounts share-config [--home NAME] [--add-import] [--yes]`.
- `settingsKeys` must be named one by one; there is no "all".

**As built (stage 1):** `ConfigSharing` (CmdsCore) with `home(accounts:named:)`, `plan(accounts:home:addImport:)` and
`apply(_:)`. Step actions are `none`, `link`, `moveAside` (with `backup`, `copies`, `conflicts`), `addImportFile`,
`addImportLine`, `keep` (an own CLAUDE.md without `--add-import`) and `skip`. Settings keys (`copySettingsKeys`) and the
Settings window are stage 2. `apply` checks every step against the disk again: a link where something appeared, a
rename whose target exists or a folder that changed kind fails that step; copies are worked out again while copying
and returned. A home without the folder gets one (`mkdir`, no overwrite). `account.config_check` takes `home` too and
uses the same default home (the account at `~/.claude`, else the first), so the check and the share agree.
Review fixes: a home item that is a link into the account's folder is skipped (a loop otherwise); accounts on one
folder are planned once; a folder is copied into the home before it is renamed and linked; links are copied pointing
where they pointed (absolute) and the copy never goes through a link in the home; `apply` returns the steps done with
the failure (`failure` in the API, an error after the steps in the CLI); the import line is written in place, only
over what was read and backed up; a home path with white space gets no import line (unverified that `@` takes it).
`--yes` plans again, so its steps can differ from a plan shown earlier.
Settings › Claude Accounts › Share Configuration… (stage 2, first part) shows the same plan in a sheet (home: the
default) with a checkbox for `addImport` when an account has its own CLAUDE.md; Share plans again and applies off the
main thread, and a failure lists the steps done. `debug.offscreen_snapshot` draws the window (`claude_accounts`) and
the sheet (`share_config`).
Settings keys (`copySettingsKeys`) as built: `SettingsKeyCopy` with `differences(source:target:)` (names, `inSource`,
`inTarget`, `sensitive`) and `copy(keys:source:target:)`, API `account.copy_settings`, CLI
`cmds accounts copy-settings --from A --to B [KEY…] [--yes]`. `statusLine` is refused; a linked or non-object target is
left alone; the target is rewritten in place only over what was read. Settings › Claude Accounts › Copy Settings…
(`SettingsCopySheet`) lists `differences` off the main thread (again when From or To changes; a late, older read is
dropped) with one checkbox per key, none ticked; keys only in the target are disabled and sensitive ones say "check
first". Copy runs `copy` off the main thread and reports the keys and the backup name. `debug.offscreen_snapshot`
draws it as `copy_settings`.

## 11. A new session in a pane of its own

#1434. `SessionHandover` (CmdsCore) makes the text from the record, `SessionCarryOn` decides and starts, `AppController+CarryOn` shows
the sheet. An earlier design started the new session in the same pane, typed the text into it, and went back to the old session when it did
not arrive. Its faults were all in those states ("has it reported", "did it arrive", "which session does the pane hold"), so there are none:
Claude Code gets the text as its first prompt when it starts, and afterwards the pane is like any other. Nothing of it is saved.

| State | What the person sees | What may happen | Test |
|---|---|---|---|
| A switch stops for the same reasons without a limit, or the limit ended | the bar without the button (one that was there already goes at the press) | nothing | `testOfferedOnlyAtTheLimit`, by hand |
| The login shell is not zsh | the bar without the button | nothing | `testTheShell`, by hand with bash |
| The account is at its limit, the next one cannot take the conversation (`ownerQuestion`, `notShared`) | the bar with **Carry On Anew…** | the press reads the record | by hand |
| The sheet is open | the text, masked | nothing is written or started before Start | `SessionHandoverTests`, by hand |
| Start, but something is not so any more (`SessionCarryOn.Refusal`, looked at anew) | the reason, and the text | change it, Start, Cancel | `testStartIsRefusedWithAReason` |
| Start | a new pane to the right, Claude Code with the text | it is given once: its file is gone before Claude Code runs | `testClaudeCodeGetsTheTextAsItsFirstPrompt`, `testTheTextIsGivenOnce` |
| Claude Code is not found, or the folder went in the last moment | one line and the text in the new pane, then a shell | | `testWithoutClaudeCodeTheTextIsShown`, `testAFolderThatWentInTheLastMoment` |
| The account has not worked in the folder before | Claude Code's own question whether to trust it | Yes: it goes on with the text. No: it ends, as below | by hand, with Claude Code 2.1.358 |
| Ctrl-Z in the new pane, each time | Claude Code stops, and is back at once | it goes on | `testCtrlZThreeTimesComesBackEachTime`, by hand |
| Ctrl-C in the new pane | Claude Code takes it; when it ends by it, a shell | the shell stays | `testCtrlCThreeTimesLeavesAShell`, by hand |
| The new pane is closed | nothing | Claude Code ends with it | `testThreeClosedPanesLeaveNothingRunning`, by hand |
| Claude Code ends | a shell in the new pane | the button in the old pane starts once more, while the limit lasts | by hand |
| cmds ends after Start | the new pane like any with a session | the usual resume, without the text; a text not used yet is removed (`removeLeftovers`) | `testWhatIsWrittenIsForThisUserOnly` |

- **The old pane is only read.** Its bar stays too: a second press makes a second session, which the person sees.
- **Sign-ins** are neither read nor copied: the pane has the account's folder in `CLAUDE_CONFIG_DIR`, as a pane opened with an account.
- **The text** is in a file of this user only, in `carry-on` of the support folder, until the new pane's script reads it. In the arguments of
  the `claude` process other processes, of other users of the Mac too (`ps`), can see it while it runs; so can they read the record it is made from.
- **The start command** is run by the person's own shell as an interactive login shell, because that one knows where `claude` is. Only zsh is
  used for it: macOS' own bash (3.2) leaves the loop that brings a stopped Claude Code back at the second Ctrl-Z, and others were not tried.
  With job control turned off, or `posix_jobs` set, in a start-up file, Ctrl-Z leaves Claude Code stopped; a stopped job that a start-up file began is brought to the front too.
- **The options of the earlier session are not repeated**: one that skips the permission questions would do so under the other account, with a
  text nobody has tried yet.

## 12. Tests

- **Continue runs (first release):**
  - an `ownPaneOnly` run with a gone pane, a pane holding another session, and a pane holding the session;
  - another pane running the exact id is never used;
  - no workspace is opened;
  - `ContinueSession` decodes without `ownPaneOnly`.
- **Input box (first release):**
  - snapshots for empty, typed, placeholder, grey suggestion, scrolled, "more" marker and a collapsed paste, for Claude
    Code and Codex;
  - Return only when the second read equals the pasted text exactly;
  - text arriving between paste and Return blocks the item;
  - equal text without a pending delivery is other text;
  - a prefix of the pasted text, or a box whose last line matches, does not count;
  - Codex `.missing` holds;
  - nothing is cleared;
  - the raw-send guard refuses agent callers at a choice, a permission prompt and an account question, and lets a
    person's send through.
- **Note:** the switch wording asks for CronList first; the restart wording is unchanged.
- **Backoff:**
  - a 5 s run counts as a failure;
  - delays grow to 300 s and never exceed it with jitter;
  - five path updates in one period give one early try, none while ssh is connecting, and none reset the count;
  - a settings change resets it;
  - up time does not count sleep (an injected clock).
- **Resuming and lineage (second release):**
  - the phase survives a restart and resumes the newest lineage id under the target, not the original under its owner;
  - copies are recognized over two and three switches, with the first record over 64 KB, and from a file written late;
  - an id quoted in message content does not count;
  - a run waits while a check is pending;
  - the lineage is cleared on exit, dismiss and close;
  - exact ids beat lineage ids, and a lineage id in two panes is ambiguous;
  - both question wordings are detected, and quotes are not;
  - trust is not answered while an account question shows;
  - a run waits through the question during `resuming`;
  - Exit / Change login offers the resume again.
- **Configuration:**
  - states for links, copies, own lines, differing and missing items, over temp folders, with a FIFO and a symlink out
    of the account folder that is not followed;
  - settings compared by key without values in the output;
  - the plan and apply never delete or overwrite, and move back on a failed link;
  - `settingsKeys` refuses "all";
  - the switch warning lists the missing items.
- **Third and later releases:**
  - background wait and timeout;
  - the summary notification;
  - held items;
  - the team board `switching` state;
  - stopped-at-limit orders;
  - per-sign-in limits, old-file decoding, and HMAC keys that differ per installation.
- **Live check (isolated instance):** two fake accounts, and a fake `claude` that copies the session on resume and can
  show either question wording. Check that:
  - one pane holds the conversation;
  - no new workspace opens;
  - text put in the box after the paste is not sent;
  - the note waits for the question.
