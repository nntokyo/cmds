# Schedules

> Start a workspace, continue a Claude Code or Codex session, or type into a pane later: at a set time, on weekdays,
> or when a limit resets. What a schedule does, when it runs, what it never does, and where to see what happened.

Open **Window › Schedules…** (also Settings › Agents › Schedules) or use `cmds schedule`
([CLI reference](../reference/cli.md)). Schedules run only while cmds runs.

## What a schedule does

A schedule has a **trigger** and an **action**.

| Trigger | When it fires |
|---|---|
| Once | At a date and time (`cmds schedule add --at "2026-11-04 02:00"`, `--at 02:00`, `--in 90m`) |
| Weekly | On the chosen weekdays at one or more times of day, 5 minutes apart at least (`--every weekdays --time 09:00,13:30`). In a time zone you choose, or the Mac's (`--tz Asia/Tokyo`) |
| When an account's limit resets | When one of your [Claude accounts](ai-agents.md#several-claude-accounts) is usable again, plus a delay (default 1 minute; `--after-limit work --delay 2m`). It follows the account: a later reset moves it; clearing the limit fires it at once |
| When Codex's limit resets | When Codex is usable again: the latest reset of a window at 100 % that cmds read in a Codex session file, plus the delay (`--after-codex-limit`). cmds learns Codex's limits only while a Codex runs in one of its panes; after cmds restarts, the time it had stays until Codex reports again |
| Repeatedly | Every N minutes or hours, 5 minutes to 7 days (`--every 5m`, `--every 2h`; **Repeatedly** in the editor). An interval that divides a day counts from midnight, so `5m` runs at :00, :05, :10 …, as cron would. Unlike a Claude Code `CronCreate` job, which ends with its session, it outlives restarts of Claude Code and cmds. A time missed while the Mac slept runs once when it is back (not once per missed time); a run skipped because the agent was busy, or missed, is only noted in the history (no notification), and there is no "starts in 1 minute" notice under an hour |
| Every time it resets | Either limit trigger with `--repeat` (**Every time it resets** in the editor): it stays on and runs once for each new reset; a reset it has run (or skipped) never runs again, and a limit cleared early does not run it |

A repeating schedule (weekly, every N minutes, every time a limit resets) can have an **end date**: the last day it
runs, `--until 2026-12-31` (in `--tz` or the Mac's zone). It does not run after that day; it then turns off and stays
in the list, like a one-time schedule that has run. If the end date passed while cmds was not running, there is no
catch-up run after it. `cmds schedule edit <id> --until none` removes it; `cmds schedule` shows it as
`… until 2026-12-31`, and the Schedules window under the list. An end date that leaves no run (a Monday schedule
ending on a Tuesday, or today after today's time) is refused. One-time schedules have none. In the editor, turn on
**Ends: Last day to run** and choose the day (the day counts in the schedule's time zone); turn it off to remove the
end date. A schedule that ended stays off after you move or remove its end date: turn it on again in the list. (A Mac with an older cmds ignores the end date and keeps running the
schedule, and drops the end date when it saves the schedules.)

| Action | What happens |
|---|---|
| Start a workspace | A new workspace opens in a folder, in the background: it is not selected and does not take the keyboard. Optionally under an account (or `auto`, the first account without a limit), with a title, in a sidebar **group** (an existing one from the list, or a new name; `--group G`), a **command** typed at its shell prompt (e.g. `claude`), and a **first prompt** pasted into the Claude Code that command starts, once it is idle. A weekly schedule opens a new workspace each time. (A Mac with cmds older than 0.54 keeps the schedule but drops its group when it saves the schedules.) |
| Continue a session | A remembered Claude Code or Codex session gets a prompt (default `continue`). If the agent is running it in a pane, the prompt is pasted there once it is idle, also when its status line has not reported for a while (the pane's remembered session counts when the Claude Code in the foreground started before it last reported it; one started later is left alone). If the pane is at its shell prompt, the session is resumed first (`claude --resume <id>` under the account, or `codex resume <id>`). If no pane holds it any more, it is resumed in a new background workspace in its folder (the one Recent Sessions remembers, under the session's account, when the schedule has none). If several panes hold it, the pane the schedule was made for is used (it keeps a tag in the saved session, so this works after cmds restarts too); when that is not one of them, the run is skipped. Codex sessions have no account |
| Type into a pane | Text goes into a pane you choose (`--send TEXT --to shell\|agent`): **as a shell command** (one line, typed at an empty prompt with Return) or **as an agent prompt** (pasted into Claude Code, Codex or the Antigravity CLI once it is idle, then Return). The pane is `--pane P` (default: the pane you run `cmds` in) — it keeps a tag in the saved session, so the schedule finds it again after cmds restarts — or `--workspace TITLE`, the only terminal pane of the workspace with that title. When no pane or several panes match, the run is skipped. A schedule whose pane is gone (closed, or its workspace replaced), or whose workspace title several panes match, is marked in the list ("its pane is gone", "several workspaces have its title") and notified once, not at every due time (a repeating `--every` interval schedule is not notified of skips at all); point it at another pane with `cmds schedule edit <id> --pane P` (or `--workspace TITLE`), which keeps its text. A pane's tag follows its agent's conversation (#919): when the pane was lost because its shell ended (killed, or its last command exited) and the same Claude Code or Codex session is resumed in a new pane (`claude --resume <id>` keeps the id), the new pane takes the lost pane's tag once its own agent reports, so schedules, kept instructions and team orders aimed at it go there again without editing. Within 30 days; never while the old pane is still open, never onto a pane that has a tag of its own, never from an agent started in the background from another pane, and never for a pane you closed yourself (its tag ends with it). When its pane has been gone for a day (3 skips in a row, the first 24 hours or more before), the schedule is turned off and kept, with one notification, and the list says since when its pane has been gone; choose a pane, then turn it on |

Examples:

```sh
# Continue this pane's session when the "work" account's limit resets.
cmds schedule add --name "Continue after reset" --after-limit work --continue

# Weekdays at 09:00: open ~/src/app under the first free account, start Claude Code and give it a task.
cmds schedule add --name "Morning tests" --every weekdays --time 09:00 \
  --start ~/src/app --account auto --prompt "Run the test suite and summarise failures" -- claude

# Tonight at 02:00: run a benchmark in a new workspace.
cmds schedule add --name bench --at "2026-11-04 02:00" --start ~/src/app -- make bench

# Every time Codex's limit resets: tell the Codex in this pane to go on.
cmds schedule add --name "Codex goes on" --after-codex-limit --repeat --send continue --to agent

# Every 5 minutes: tell the agent in this pane to look at its queue (it outlives restarts, unlike CronCreate).
cmds schedule add --name "Queue" --every 5m --send "Check the queue and handle what is new" --to agent

# Move this session's CronCreate jobs to schedules (see "Moving a session's CronCreate jobs" below).
cmds schedule from-session --apply

# Weekdays at 18:00: run the tests in the "API" workspace's terminal, if its shell is free.
cmds schedule add --name "Evening tests" --every weekdays --time 18:00 --send "make test" --to shell --workspace API
```

### When every account is limited

When Claude Code hits its limit and no other account is free, the bar in the pane offers **Continue at 15:01**
(and the notification **Continue When It Resets**): it adds a schedule that types `continue` into the session one
minute after the account's reset. The sidebar says when.

### Moving a session's CronCreate jobs

Jobs a Claude Code session makes with `CronCreate` live only in that Claude Code: a restart of cmds or Claude Code, or
an account switch, ends them. `cmds schedule from-session` (in the session's pane, or `--pane P`) lists the session's
live recurring jobs and what each becomes; `--apply` adds one schedule per job that pastes its prompt into the pane
once the agent is idle (**Type into a pane** as an agent prompt, **Run when the Mac is back, until the next time**).

| Cron | Becomes |
|---|---|
| `*/5 * * * *`, `3-58/5 * * * *`, `7/15 * * * *` (every N minutes, N divides an hour, at least 5) | Every N minutes, keeping the offset (`3-58/5`: :03, :08 …) |
| `7,37 * * * *`, `0,15,30,45 * * * *` (minutes listed evenly around the hour) | Every N minutes the same way (`7,37`: every 30 minutes at :07 and :37) |
| `0 * * * *`, `30 */2 * * *` (every N hours at one minute, N divides a day) | Every N hours |
| `0 9 * * 1-5`, `0,30 9,13 * * *` (fixed minutes and hours, any weekdays) | Weekly at those times |
| Anything with a day of month or a month, more often than every 5 minutes, or uneven steps | Not moved; the reason is shown |

A job moved before (a schedule already types the same prompt into that pane) is not added again. cmds cannot stop a
job inside Claude Code: run the `CronDelete <id>` it prints in that session, or the prompt arrives twice.

## Safety

A schedule types only where it may, and only once:

- **Never into a busy agent.** A prompt is pasted only when Claude Code is in the foreground, not working, not
  asking for input or permission (including its numbered choices such as the folder trust question), no subagent is
  running, its screen has not changed for 2 s and shows no working line (`esc to interrupt`), no account switch is in
  progress and no resume is queued. Its input box must be on screen and empty: a dialog (the folder trust question,
  whose choices carry no numbers) would take Return as its answer, and text you typed there and have not sent would
  be sent along with the prompt. A placeholder or a suggested prompt in the box does not count as typed text. Nor
  while a person types in the pane: a key in the last 10 seconds (also text from the iPhone, the menu bar's reply, a
  chat pane or the assistant) or Japanese still being composed (#919). The Antigravity CLI (`agy`) reports no turns:
  its screen decides (#841): its input box on screen, empty and in its normal mode, no `esc to cancel` line, the
  screen unchanged for 5 s; Return only while its input box shows the prompt. It waits for up to 30 minutes. Then a
  prompt for a busy Claude Code, Codex or Antigravity CLI is kept for its pane
  ([`cmds queue`](queue.md)) and typed once the agent is free; the run succeeds as "kept for its pane". A schedule
  keeps one prompt: its next run, editing, turning off or deleting the schedule takes it out. For another agent, or
  when the queue is full, the run fails: "the agent stayed busy". Otherwise the run fails: "the agent's input box was not found
  on its screen" when it was idle but cmds did not see its box (a dialog left open, or a screen cmds cannot read).
  When the schedule comes round again before that (every 5 or 30 minutes into a long job), the waiting run gives
  way to the new one: it is skipped ("the agent stayed busy") and the new run waits in its place (not for a schedule
  that starts a workspace of its own).
  (To hand an agent work without a time limit, keep an instruction for its pane: [`cmds queue`](queue.md).)
- **Not into a pane whose account is at its limit.** When the Claude account of the pane's Claude Code is at its
  limit (the whole account, not one model's) and no [account switch](ai-agents.md#several-claude-accounts) is moving
  it, the prompt would only get the limit error. A prompt for the agent (`--send … --to agent`) is kept for the pane
  at once ([`cmds queue`](queue.md) holds it until a switch moves the pane or the limit resets); the run succeeds as
  "kept for its pane" (if the queue is full, the run waits as below). Any other run (a session to continue, a
  workspace's first prompt) waits for the switch or the reset, up to 8 hours ("the account was still limited" after
  that, or at once when the reset is later or unknown); when the schedule comes round again first, the new run takes
  its place (not for a run that opened its own workspace).
- **Codex, more carefully.** Codex tells cmds less (no hooks), so a prompt goes into Codex only when all of these
  hold: Codex is the foreground process; cmds has matched its session file to the pane and the file has not been
  written for 90 seconds (Codex writes to it while it works); the screen has not changed for 5 seconds (its working
  line counts seconds); the bottom of the screen shows no working line and no numbered choice or approval. A Codex
  that has not finished a first turn yet has no session file to match, so it is never typed into. A pane whose agent
  cmds cannot tell is never typed into either.
- **Shell input only at an empty prompt.** A command (or a resume) is typed only when the pane's shell is in the
  foreground with nothing typed after its prompt. A pane running any other program is left alone: the run is
  skipped.
- **Only its own panes.** A run types into the pane it created, the pane holding the targeted session id, or the
  pane its target names (a pane's tag, or the only terminal pane of a workspace title); if that pane now runs another
  session or another program, or the target matches no pane or several, the run is skipped. SSH panes are never
  targets. One run at a time per pane: schedules for one pane that are due in the same minute run one after another,
  in the order they came due (a run waits up to 30 minutes for the pane, then it is skipped).
- **A question before the session starts is yours to answer.** When a resumed Claude Code asks something before its
  session begins (the folder trust question under an account that has not opened the folder, as after an account
  switch), the run waits for your answer, for up to 12 hours, and types nothing into the question. The one exception
  is the folder trust question for a folder you trusted under another of your Claude accounts: the run answers "Yes"
  itself (#775). Once you have
  answered and the session is there, the prompt goes in ("continue" after an account switch or a restart included).
  A screen with neither a question nor an input box cmds can read is waited for 30 minutes only, then the run fails
  ("the agent's input box was not found"), so it does not hold the pane for hours. After 3 minutes
  the pane shows a bar and one notification asks you to check it. Claude Code's question about a
  session of another account (resumed under a different login: exit, change login or copy it) fails the run at once,
  with that reason, so you are told and choose in the pane (#787). A prompt Claude Code answers with its expired
  sign-in line ("Please run /login"; read from the session's transcript within 5 seconds of Return) fails the run
  too, instead of counting as started (#790). Both wait for you, so like a missing pane they are notified once: the
  next runs that end the same way are only in the history until the reason changes, and told again each 12 hours it lasts; a restart's continue is told every time (#801). Meanwhile
  the Schedules window, `cmds schedule list` and `cmds doctor` show the schedule as waiting for you, until a run ends
  another way, it is turned off or it types into another pane (#804).
- **Once.** Nothing is retried. A failed run is reported; Run Now tries again when you choose.
- **Limits.** At most 50 schedules on at once (schedules that are off, such as one-time schedules that have run,
  do not count; 200 kept in all), one active run per schedule, five runs at work at once (more wait for a slot, up
  to 30 minutes) and one typing per pane. A prompt
  is at most 8 KB (line breaks and tabs, no other control characters); a command is one line of at most 1 KB.
- **Local only.** `schedule.*` is refused on the sockets of SSH panes, so a server cannot create schedules.
- **Visible origin.** Schedules made with the CLI or the socket API (for example by an agent) are marked in the
  window, with the pane that made them. They run without asking, like `cmds send` would.
- **Agents propose, you decide.** Through cmds' MCP server an agent cannot add or run a schedule: `propose_schedule`
  notifies you ("An agent proposes a schedule", **Review…**) and opens the schedule editor filled in and marked as an
  agent's proposal, with what it types or starts shown in full; only your **Save** adds it (with the agent's pane as
  its origin; Return does not save a proposal) and **Cancel** drops it. Proposals you have not reviewed open when you
  next open the Schedules window (at most 5, two per agent, one a minute, kept 24 hours, forgotten on a relaunch).
  With 50 schedules already on, a proposal still reaches you, and the notification says so; the editor's button is
  then **Save Off** (a new schedule you make there too): it is added turned off, and you turn it on in the list once
  another is off (#782). The agent is told it will be saved off.
  `request_schedule_run` asks with a notification whose **Run Now** runs it (unlocked Mac, within an hour, only if the
  schedule is unchanged) ([MCP server](ai-agents.md#mcp-server), #551). This holds for the MCP tools only: an agent
  allowed to run shell commands can still run `cmds schedule add` or `cmds schedule run` itself, which needs no click,
  so keep commands like those behind your agent's own permission prompt.

## Before a run: the notice and Skip

A minute before a scheduled run, a notification says "Schedule “X” starts at 09:00" with **Skip** (and Open
Schedules). Skip, `cmds schedule skip ID`, or **Skip Next Run** in the window leaves out that one run: the history
notes it as skipped and the schedule moves on (a one-time schedule is turned off). Turn the notice off per schedule
(**Notify 1 minute before, with Skip** in the editor, `--no-warn`). Catch-up and Run Now runs come without one.

The sidebar's footer shows the next run (`Morning tests · 09:00`; the next three in its tooltip); click it to open
the Schedules window.

## When the Mac sleeps or cmds is not running

Schedules run only while cmds runs; cmds keeps the Mac from idle sleep by default
([Keeping the Mac awake](workspaces-and-panes.md#keeping-the-mac-awake)), but a closed lid still sleeps it. With
cmds › Prevent Idle Sleep off, Settings › Agents › **Keep the Mac awake for scheduled runs** (on by default) still keeps
it from idle sleep from 10 minutes before a run until the run ends (`pmset -g assertions` shows
`cmds: scheduled run "…" at 09:00`).

To have a Mac that is already asleep woken for a run, turn on Settings › Agents › **Wake the Mac for scheduled runs**
(off by default). It installs a small helper that can only schedule wakes; macOS lists it in System Settings ›
General › Login Items & Extensions, where you allow "cmds" once (macOS asks for an administrator password; cmds never
sees it and never opens that prompt itself). Then cmds wakes the Mac 2 minutes before each enabled schedule's next
run (up to 20 runs, up to 8 days ahead, at least 15 minutes apart: runs closer together share a wake, as the Mac stays awake from 10 minutes before each) and keeps it awake for the run as above (`pmset -g sched` lists the wakes,
by `tokyo.n-n.cmds.wakehelper.uid501` or your user's number). The wakes are updated whenever the schedules change and cleared when cmds quits, as
only a running cmds starts runs. Turning the setting off clears them and removes the helper. A closed lid can still
put the Mac back to sleep at once after waking, especially on battery: leave the lid open, or use cmds › Keep Awake
With Lid Closed… (also needs an administrator).

So that a
restart (a macOS update, a power cut) does not stop them until someone opens cmds, turn on Settings › Agents ›
**Open cmds at login** (`cmds launch-at-login on`; [Resuming sessions](ai-agents.md#resuming-sessions)).

When cmds starts, and when the Mac wakes, every schedule whose time has passed gets **one** catch-up run if it is
late by at most its **If late** setting (default: 6 hours for once and limit schedules, 15 minutes for weekly
ones); otherwise the history notes it as missed and you get a notification saying why: "did not run at 09:00: the
Mac was asleep" (it woke after the time), "…: cmds was not running" (cmds started after it), or both when neither
was seen. **Run Now** on that notification runs it right away, cmds staying in the background. Several missed times
never cause several runs. A one-time schedule that ran or
was missed is turned off and kept.

For a weekly schedule whose work is still worth doing late, such as a morning report, choose **Run when the Mac is
back, until the next time** (`--late next`): when the Mac wakes (or cmds starts) after the time, it runs once, as
long as the schedule's next time has not come. A weekday 09:00 report missed while the Mac slept runs when you open
it at 10:15; after a weekend asleep only the latest time runs, once. It never adds a second run before the next time.
For other schedules `next` allows the longest window (7 days).

After the Mac was off or asleep for hours, every schedule whose time passed catches up at the same moment. None is
dropped for that: at most five runs work at a time and the others wait for a free slot; runs for one pane go one after
another; and a run that types into an agent waits up to 15 minutes for the pane's session when cmds has just
restarted and the session is still to be resumed ([Resuming sessions](ai-agents.md#resuming-sessions): by itself
with Resume Always, else by you). A schedule never runs twice at once, and each catches up once: the latest time
that passed, never one run per missed time. `cmds schedule from-session` gives the schedules it makes `--late next`;
for others choose it per schedule with `cmds schedule edit <id> --late next` (or `skip`, or a number of minutes).

## Seeing what happened

The window lists each schedule's trigger, action, next run and last result; the history below shows the runs of
the selected schedule (or of all schedules) with why each ended as it did. `cmds schedule history` prints the same.

- **Failed, skipped and missed runs** light the run's pane (or post a notification with **Open Schedules** when
  there is no pane; a missed run's also has **Run Now**), unless the schedule's **Notify** is Never.
- **Successful runs** with Notify **Always** set the workspace's sidebar text, without the attention ring.

Run Now runs a schedule at once (also one that is off); Cancel Run stops an active run (nothing more is typed).

In the list (#1045): select several with ⇧-click, ⌘-click or **⌘A**; **Space** turns them on (when any is off) or
off, **Delete** removes them (after asking; for several the question names them, Return does not confirm it, and
**Edit › Undo** (⌘Z) in the window puts back what the last removal took, #1056), and Run Now, Skip Next Run and Cancel Run act on each that it applies to
(those that cannot are named after). **Return** edits the selected schedule, **⌘N** adds one and **⌘D** duplicates it
(the editor opens with a copy named "… copy"; nothing is added until Save). Right-click a row for the same; on a row
inside the selection the menu acts on all selected. The search field above the list keeps the schedules whose name,
trigger or action contain every word typed; a click on a column header sorts by it (Next Run: soonest first, off ones
last), a click on the same header the other way. Next Run says **Off** for a schedule
that is off and **None left** for one that is on but will not run again. The window and its columns keep their size and
place. The editor sheet can be resized (the prompt box grows with it); a new schedule shows what is missing once
something has been entered.

**On the iPhone/iPad**: ⋯ › **Schedules** shows the same list and the recent runs (with a cmds release after 0.13.0 on
the Mac and the companion). The phone gets each schedule's name, trigger, kind of action, next run and results, never
its prompt, command, text, folder or session. With 0.45.0 or later on both, each schedule has a switch that turns it
on or off, and swiping it left (or touching and holding it) offers **Run Now**, after a confirmation; the Mac does
both as Window › Schedules does, with the same checks, and the phone shows why when the Mac refuses. Schedules are
still made, changed, skipped and removed on the Mac only ([iphone.md](iphone.md#what-the-companion-shows)).

## Where schedules are kept

`schedules.json` (definitions) and `schedule-runs.json` (history: at most 50 runs per schedule, 300 in all, 90 days)
in the support folder (`~/Library/Application Support/cmds`, readable by you only). Prompts and commands are stored
there in plain text; they are never logged and never sent to the iPhone (it gets only a summary, see above). A damaged file is renamed to
`schedules.json.corrupt-<time>` and kept; a file written by a newer cmds is shown but not changed.

### Recently deleted

A removed schedule is not gone at once: `schedules-deleted.json` keeps it for 30 days (at most 100), as it was, with
when and by whom it was removed (the window, or the pane whose agent ran `cmds schedule remove`). So does a schedule
that cmds had to drop while reading `schedules.json` (it was invalid or could not be read), with the reason.
So does a schedule that **finished 30 days ago** (#780): a one-time schedule whose time passed (it ran, or it stayed
off) or a schedule past its end date, while it is off (limit triggers stay). They leave the list then, so schedules
made for one day do not pile up. When Recently Deleted is full these go first, never a schedule someone removed, and a
finished schedule with no room there stays in the list. One you restore or edit stays another 30 days.

```sh
cmds schedule deleted          # id, name, removed/dropped/cleared when and by whom, what it did
cmds schedule deleted --json   # each schedule as it was stored: folder, prompt, command
cmds schedule restore s1a2b3c4d # put it back (a new id if its id was taken); a passed one-time schedule comes back done
```

A dropped schedule that cannot be read cannot be restored, but `--json` still shows its folder and prompt, so you
can add it again with `cmds schedule add`.

Going back to an older cmds: as long as your schedules only start workspaces and continue Claude Code sessions once,
cmds 0.6 keeps running them. Once one types into a pane, continues Codex, follows Codex's limit or repeats, the file
says so (`version` 2) and cmds 0.6 shows the schedules but runs and changes none of them. An interval schedule
(`--every 5m`) makes it `version` 3: a cmds from before it shows the file read only in the same way. Pane tags live in
`session.json`; an older cmds drops them when it saves, and a schedule that targets a pane then skips its runs
(`the target pane was not found`) until you choose the pane again (a session schedule then uses the only pane holding
its session).
