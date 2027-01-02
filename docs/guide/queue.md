# Kept instructions and idle panes

> Hand work to an agent that is busy without waiting for it, and see which agents have stopped: `cmds queue` keeps an
> instruction for a pane and types it in when the agent is free; `cmds idle` lists the panes with nothing in progress.

## Keeping an instruction for a busy pane

```sh
cmds queue add --pane p12 "When the build is done, run the tests and report the failures"
cmds queue add --workspace sales - < instructions.txt     # the only terminal pane of the workspace titled "sales"
cmds queue list
cmds queue cancel q1a642b50
```

`cmds queue add` returns at once. cmds keeps the text and pastes it into the Claude Code or Codex in that pane, then
presses Return, as soon as the agent is free. Several instructions for one pane go in one at a time, oldest first, each
after the agent has finished the one before. An instruction waits as long as it takes (it does not time out), also
across a restart of cmds: the pane keeps a tag in the saved session, as a [schedule](schedules.md)'s pane does, and the
instructions are in `pane-queue.json` in the support folder (readable by you only).

The pane is `--pane P` (an id from `cmds ls`) or `--workspace TITLE`. Words are joined with spaces; `-` reads the text
from stdin, with its line breaks. At most 20 instructions wait per pane, each up to 8 KiB.
An instruction that starts with one of Claude Code's slash commands, or one of your commands or skills
(`/compact Keep …`), is at most 800 characters: Claude Code shows a longer paste as `[Pasted text #1]` and sends it as
a message, so the command would not run; cmds refuses it and says why (#895). Text that starts with a path
(`/tmp is full…`) goes as text at any length.
A pane that runs another agent CLI whose input box cmds does not read (Gemini CLI, Aider, opencode…) is refused at
once, with the reason, instead of keeping the instruction forever (#919); `cmds team send` says the same.
The Antigravity CLI (`agy`) is read by its screen, as the [chat view](ai-agents.md) reads it (#841): it is typed into
only when its input box is on screen, empty and in its normal mode, its last line is not "esc to cancel" (it works)
and its screen has not changed for 5 seconds; Return only while its input box shows the instruction (its start, or
for a long one the end agy shows under "↑ N more lines"). Text for agy that starts with `/`, `@` or `!` is refused: agy
opens its command list, file picker or shell mode there, and Return could pick from the list instead of sending it.

### When it is typed

The rules are a schedule run's ([Safety](schedules.md#safety)); an instruction is typed only when all of these hold:

- Claude Code, Codex or the Antigravity CLI is in the foreground of the pane, not working, and no subagent runs;
- it does not ask for input or permission and shows no choice or dialog: Claude Code's input box must be on screen
  (a paste and Return would answer a dialog such as the folder trust question);
- **its input box is empty.** Text a person typed there and has not sent stays as it is: the instruction waits until
  the box is empty again. A placeholder or a suggested prompt (drawn faint) does not count as typed text;
- no schedule run, account switch or queued resume is using the pane.

Otherwise it waits, and `cmds queue list` says why:

```
q27ae3e08  p12  sales  next · waits: a person is typing, or its input box holds typed text  When the build is done, run the tests and…
q29eec7ff  p12  sales  place 2 · behind 1  Then tidy the folder
  q1a642b50  p12  delivered 2026-11-25 15:38
```

When cmds has not found the agent's input box for 3 minutes, the pane shows a bar with the number of instructions that
wait, and one notification tells you to check the pane: close the dialog or menu there, scroll back to the end, or press a key so
that the agent draws its screen again. The bar goes away when the box is back; **Dismiss** closes it for this wait. The same bar tells about
a scheduled prompt. It is there for Claude Code and the Antigravity CLI: for Codex cmds cannot tell a missing box. You are told
once, until text has gone in again or nothing has waited so for 12 hours.

Reasons: the agent is working; it has no connection and keeps trying; it asks for input or permission; it shows a numbered choice (a permission prompt or a
question); its input box is not on screen (a dialog, or a screen cmds cannot read); a person is typing (a key in the last 10 seconds, or Japanese still being composed), or its input box holds typed text; no
agent runs in the pane (a shell is never typed into: start the agent, the instruction then goes in); another program
runs in the pane; `ssh` was started in the pane after the instruction was kept (it waits until `ssh` ends); a schedule run, account switch or resume is using the pane (while the agent works, a schedule run is not named: the reason is then that the agent is working); the pane's agent account is at its limit
(it waits for a switch or the reset; [accounts](ai-agents.md#when-an-account-hits-its-limit)); the pane is not open.
A Codex pane counts as at its limit while one of Codex's usage windows is used up and has not reset, or after Codex
refused a turn at its usage limit, by the newest figures Codex wrote (without a reset time: for 2 hours, then one
instruction goes in to try again), until it is seen working again. A
[schedule](schedules.md) run into such a pane waits for the reset when it comes within the run's wait for its agent,
and otherwise leaves its message in the pane's queue.

Closing a pane (⌘W, its shell exiting, closing its workspace, an import that replaces the workspaces) cancels what
waits for it; `cmds queue list` shows them as `cancelled`. One already being typed ends as its typing went. An
instruction whose pane is not open at all (closed while cmds was not running) is cancelled a day after it was added.
Quitting cmds keeps the queue for the next launch.

The lines below the waiting ones are the last 50 instructions that left the queue: `delivered` (typed, and the agent
was seen starting on it), `unconfirmed` (typed with Return, the agent was not seen starting within 20 s), `failed` (the
agent left the foreground between the paste and Return, someone typed there meanwhile, or macOS did not tell for a minute
what runs there; nothing more was typed. What cmds pasted may still be in the input box; later instructions wait until
it is sent or cleared) or `cancelled`. An instruction is typed
once and never again. `cmds queue cancel ID` takes out one that still waits.

A pane where `ssh` runs is refused at `add`: cmds cannot tell when an agent on the other side is free. (A shell command,
`--shell`, waits until `ssh` ends.)

#### `cmds send` instead of the queue

`cmds send` types at once, with two exceptions. It types nothing while an input method is converting text in the pane, or while
the agent there shows a question or a dialog. It then exits 4, and the message says why: `not typed (question): …`. A script should
check for exit code 4 and try again later, or leave the answer to a person.

| To do | Before | Now |
|---|---|---|
| Answer a question on screen (a person's terminal only) | `cmds send --pane p3 1` | `cmds send --pane p3 --answer 1` |
| Send only when nobody's text is in the way | type a character and look (never do this) | `cmds send --pane p3 --if-empty --enter 'Run the tests'` |
| See what the input holds | read the screen | `cmds read --pane p3 --json`, field `input.state` |

`input.state` is `empty`, `suggestion` (the agent's pale hint in an empty box), `typed` (text not sent), `question`, `dialog` or
`unknown`. For 1 second after a send, `--if-empty` types nothing (`unknown`): the screen may not show the sent text yet. For Claude
Code on a server, reached with `ssh`, cmds reads the input box from the screen; when it sees no box there it says `unknown`, and
`--if-empty` types nothing. When the agent on the server does not report to
cmds, its questions are not recognised, so a person's plain `cmds send` still goes in there.

A numbered list for Codex or Antigravity goes in with `--enter` in one send: while the list waits in their input, cmds takes it for a
question.

### Shell commands for a terminal pane

`--shell` keeps a one-line shell command for a pane with no agent: a dev server's pane, a build or test terminal
(#841).

```sh
cmds queue add --pane p7 --shell 'npm test -- --watch=false'
```

- It is typed only into **the pane's own shell** (the one the pane started, not a script, `bash`, `sudo -s` or `su`
  started from it) when that shell itself reports an **empty command line** through its shell integration (the
  prompt marks cmds' terminal sets up for zsh and for a bash other than macOS's own `/bin/bash`, which gets no
  integration and so always waits), the screen has settled, no agent is on the terminal, nobody
  is typing in the pane (also an input method's unfinished composition), and no schedule run, account switch or
  resume uses the pane. A script waiting in `read` behind a line that looks like a prompt, a program on the alternate
  screen, text a person typed anywhere in the command line and an unfinished one (after a trailing `\`, in a heredoc
  or an open quote) all keep it waiting (`waits: another program runs in the pane`, `an agent runs in the pane`, `the shell is not at an
  empty prompt yet`, `a person is typing…`, `the shell in front is not the pane's own`, `the pane's shell does not report its prompt (shell
  integration is off)`).
- Return follows only when the line before the cursor ends with the command as pasted (blanks aside; a suggestion your
  shell draws after the cursor does not count); otherwise it `failed` and Return is not pressed. Its text may then
  still be on the prompt line, not run: `cmds queue list` says so, and cmds does not clear the line for you.
- `cmds queue list` shows shell commands with `$ ` before the text.
- A cmds from before this feature cannot read a queue file that holds a shell command: it sets the file aside and
  starts empty, rather than typing the command into an agent.
- `delivered` when the shell integration reports the command finished, or another program came to the front;
  otherwise `unconfirmed` after 20 s.
- One line, at most 2,000 characters, no tabs or control characters, given as one quoted argument so its quoting and
  operators are kept (`cmds queue add --pane P --shell 'make && make test'`), or `-` to read it. A right prompt
  (zsh's `RPROMPT`) does not count as typed text. A prompt theme that redraws itself later without new prompt marks
  (some asynchronous ones) can make the line look typed in: the command then waits rather than being typed. Several commands for a pane run one after another, each when the previous one is done.
- The two kinds never mix: an instruction without `--shell` is never typed into a shell, and a shell command never into
  an agent. Local panes only (SSH panes stay out).

## On battery

A closed lid on battery stops every agent in the middle of its turn. cmds can tell them first:

```sh
cmds power                               # the power source, the charge, whether the notice is on
cmds power notice on                     # tell the agents (off by default)
cmds power notice --below 30             # the level in percent (default 25; 5 to 95)
cmds power notice --request "Stop at a good point and write your next step in NEXT.md."
cmds power notice off
```

When it is on, cmds keeps one line for every pane that runs Claude Code or Codex, exactly as `cmds queue add` would
(typed in when the agent is free, never into a question or over text you typed), at two moments:

- the Mac switches from the power adapter to its battery: 「この Mac の電源が電池に切り替わりました（残り 59%）。区切りをつけ、
  途中の反映を残さず、次の一手を 1 行で記録してください。」 (the Mac switched to battery power, 59% left; wrap up at a good
  stopping point, leave nothing half-applied, record your next step in one line);
- on battery, the charge falls below the level: 「この Mac の電池の残りが 25% を下回りました（残り 24%、充電されていません）。…」
  (also when the adapter is unplugged below the level, in place of the first line, and when the notice is turned on
  or cmds starts in that state).

The line is in Japanese whatever the Mac's language; `--request` replaces the sentence after the reason (one line),
`--default-request` puts the usual one back. Each moment is told once: the switch again only after the Mac was on the adapter in between, the level again only after
it was on the adapter or 5 points above the level, and a pane that has not read cmds's last line gets no second one.
Panes without an agent get nothing. The lines show in `cmds queue list` and can be cancelled there; `cmds power`
shows the last one sent. The setting is kept in `power-notice.json` in cmds's support folder. A Mac without a
battery never sends anything.

## Stalled panes

An agent that asks for permission waits until someone answers, and an instruction kept for a pane waits as long as
its input box holds text. cmds can tell one pane (the one that hands out the work) when that lasts
(the steps on one page, in Japanese: [stall-notice.ja.md](stall-notice.ja.md)):

```sh
cmds stall                                   # the panes that are stuck now, and whether the notice is on
cmds stall notice on --to p3                 # tell pane p3 (off by default; --to is needed the first time)
cmds stall notice --input-minutes 5 --queue-minutes 20
cmds stall notice --idle-minutes 30          # an agent with nothing to do (default 10; 0: not told)
cmds stall notice --idle-repeat on           # tell about an idle agent every hour, not once
cmds stall notice --error-minutes 5          # an agent stopped on an error (default 3; 0: not told)
cmds stall notice --context off              # stop telling about agents whose context is high
cmds stall notice off
```

When it is on, cmds looks at the panes once a minute and keeps one line for the pane given with `--to`, exactly as
`cmds queue add` would (typed in when its agent is free), for:

- an agent that has asked for input or permission for `--input-minutes` (default 10):
  「cmds 詰まり通知: ペイン p7 / 入力待ち / 12 分 / 理由 permission-or-question」;
- an instruction kept for a pane that has not been typed in for `--queue-minutes` (default 15):
  「cmds 詰まり通知: ペイン p9 / 預けた指示が未達 / 15 分 / 理由 typed-input」;
- an agent that finished its work and has waited at its prompt, with nothing in progress and nothing asked, for
  `--idle-minutes` (default 10; 0 turns only this kind off):
  「cmds 詰まり通知: ペイン p5 / 待機中 / 10 分 / 理由 idle」. So whoever hands out the work need not look at every
  pane to find the ones with nothing to do;
- an agent stopped on an error for `--error-minutes` (default 3; 0 turns only this kind off): the `error` state of
  [`cmds team`](team.md), an API or network error, a login that expired or a usage limit:
  「cmds 詰まり通知: ペイン p4 / エラーで停止 / 3 分 / 理由 network-error」. It is told as that only: not also as idle,
  asking (a usage limit's menu is a question too) or with an instruction not typed in. The minutes count from when the
  notice first saw the error. Errors are read where cmds understands the agent's screen (Claude Code today).
- an agent whose context use crossed the threshold of Settings › Agents › Orchestration (80% by default), once per
  crossing, whatever it is doing: 「cmds 詰まり通知: ペイン p12 / コンテキスト 83% / 理由 context-high」. It is told
  again after its figure falls 10 points below the threshold and crosses it again. Agents that report no figure are
  not told ([team board](team.md#context-use)). `--context off` turns only this kind off.

The line always has this form: the pane, the state, the minutes and one of a fixed set of reasons (for
`account-question`: the panes and the longest wait)
(`permission-or-question`; `account-question`, one line for every pane at Claude Code's account question after a switch, sent anew when the panes change; `idle`; `api-error`, `network-error`, `login`, `limit` for an error; for a kept instruction `busy`, `needs-input`, `typed-input`, `no-agent`, `other-program`,
`other-input`, `pane-closed`, the reasons `cmds queue list` gives). Nothing from the pane's screen is in it. cmds
never answers the question, never types into the stuck pane and never brings a window forward: the pane that is told
decides what to do. A question or an instruction that stays stuck is told again every hour; an idle agent is told once each
time it becomes idle (a night with every agent idle is one line per agent), every hour only with `--idle-repeat on`.
A pane with both kinds for the same question gets
one line (so does an idle agent whose kept instruction is not typed in: that instruction is told), and the pane that is told is never reported itself. The minutes of a question and of an idle agent count from when the agent
last worked (for an agent cmds never saw working: from when it started, at the earliest when cmds did); a pane
without an agent is never idle. A dialog an agent shows without reporting it (the folder trust question at its start) is only seen
through an instruction kept for its pane. `cmds stall` lists the stalls also while the notice is off.

The line for the pane that is told waits, like any kept instruction, while its agent works. So, while the notice is
on, every check also writes the stalls to `stalls.txt` in cmds's support folder (`cmds stall` prints the path): a
first line `cmds stall <time, ISO 8601> <number of stalls>`, then one line per stall in the same fixed form. It is
written again every minute, also when there is no stall (the time shows it is fresh), and removed when the notice is
turned off. Anything may read it without asking cmds: a person, a status line, an agent's hook.
 The setting is
kept in `stall-notice.json` in cmds's support folder; the pane is remembered by its tag, so it is found after a
restart.

While a line still waits for the pane that is told (its agent works), the same stall gets no second line, and at most
10 lines wait there, so its queue keeps room for instructions; the others follow as lines are typed in. A line still
waiting when its stall is over is taken back. Turning the notice on or off, or telling another pane, takes back the
lines that wait and starts over: every stall there is then is told to the pane chosen now. So does a restart of cmds.

## Panes with nothing in progress

```sh
cmds idle                 # nothing in progress for 30 minutes or longer
cmds idle --minutes 10
```

```
p3  sales  claude  idle 45m00s (since 2026-11-25 15:15)
p7  legal  codex  asks for input ≥2h05m (since 2026-11-25 13:55) · 2 kept instructions waiting
```

A pane is listed when its agent waits for a prompt (`idle`; Claude Code's own "waiting for your input" notice a
minute after a turn is that, not a question) or asks for input or permission (`asks for input`), no
subagent runs, nothing is being typed into it by a schedule or a kept instruction, and that has been so for the given
minutes (default 30; 1 to 10080). Longest first. `≥`: cmds has not seen this agent work since it started watching the
pane (since cmds started, or the agent did), so it may have been idle for longer. A pane with kept instructions
waiting is listed too: something holds them (`cmds queue list`). Panes without an agent are not listed. Read only.

What it cannot see: a background command the agent started and is waiting for, or a timer inside the agent's session.
A [schedule](schedules.md) that will type into the pane later does not count as work in progress either.

API: `queue.add`, `queue.list`, `queue.cancel`, `agent.idle` ([reference](../reference/api.md)); local socket only.
