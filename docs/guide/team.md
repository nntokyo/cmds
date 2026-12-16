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

A field that cmds cannot know for a kind stays `-`. It is never guessed. For example, Gemini CLI reports no context or cost, and cmds cannot read errors from its screen yet. The `kind` column says which evidence a line comes from.

## Context use

`ctx` is the agent's context use, where its kind reports one: Claude Code and the Antigravity CLI from their status lines, Codex from its session file. At or above the threshold of Settings › Agents › Orchestration › Context warning at (80% by default) it is marked, `83%!`, and `--json` has `"contextHigh": true`. Such an agent is due for compaction at its next break (Claude Code and Codex: `/compact`), after which its task should be restated.

With the [stall notice](queue.md#stalled-panes) on, its pane is also told once per crossing: 「cmds 詰まり通知: ペイン p12 / コンテキスト 83% / 理由 context-high」. It is told again only after the figure has fallen 10 points below the threshold (a compaction) and crossed it again. `cmds stall notice --context off` stops these lines.

## States

| State | Agent | Terminal |
|---|---|---|
| `working` | a turn runs (hooks or the title's spinner); for an agent CLI without either, its screen keeps changing | a program other than the shell runs; `last` names it |
| `background` | the turn is over, a Claude Code subagent still runs | — |
| `asks/permission` | it asks to run a tool, edit a file or run a command. **Only you answer it**, at the pane: nothing cmds or another agent sends goes in while it shows | — |
| `asks/unknown` | a prompt cmds cannot place, treated as a permission prompt | — |
| `error/api`, `error/network`, `error/login`, `error/limit` | the last turn ended in an API error (5xx, overloaded), a network error, an expired sign-in or a usage or rate limit (Claude Code; Codex and the Antigravity CLI follow) | — |
| `error/exit N` | — | the last command failed; it clears when another command finishes |
| `idle` | waits for the next instruction | the shell waits at its prompt |
| `stopped` | the agent exited; its shell is back | — |
| `self` | the pane you ran `cmds team` in | |

`for` is how long the pane has been in that state, kept while the board is in use (and for 15 minutes after).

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
- The instruction is typed into Claude Code or Codex only when the agent is free.
- It is never typed over text in the input box, and never while any prompt is on screen. Only you answer a permission prompt.

It also keeps a record: who sent it (the pane you ran it in), to which pane, its first line, when it went in and how. `cmds team orders` lists the last 200 records.

With `--check MINUTES` (1 to 1440), the sending pane is told at that time, through its own queue, how things stand. The note says:
- whether the instruction went in, or was taken out or not finished;
- whether the pane was seen working since;
- the pane's state now.

The note carries ids, states and minutes, never the other pane's text or even the workspace's title (it can be a folder name the pane chose).

Rules for when the note is delivered:
- It goes to the sending pane only while an agent runs there. A note left in a shell would be typed into whatever agent starts there later, so then it stays on the record only (`cmds team orders`).
- The sender and the target are found by their tags, so a check still reaches them after cmds restarts.
- A check due while cmds was closed runs when cmds opens again.

## Related

- [Kept instructions](queue.md): hand an agent work for when it is free; `cmds idle` lists panes with nothing in progress.
- `cmds stall notice` tells one pane when another is stuck.
