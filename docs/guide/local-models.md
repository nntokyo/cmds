# Local models

cmds works with models that run on your Mac, or on another computer on your network, through
[Ollama](https://ollama.com) (#1121). Your prompts and their replies stay on that computer: nothing is sent to an AI
service.

## The model server

cmds talks to Ollama's server, at `http://127.0.0.1:11434` unless you set another address:

- `--host` on the command line;
- else `OLLAMA_HOST`.

Both are read as Ollama reads `OLLAMA_HOST`:
- A host, `host:port`, `:port`, an IPv6 address such as `::1` or `[::1]:11434`, or a URL. Spaces and quotes around it
  are ignored.
- Without a scheme the port is 11434. `http://` means port 80 and `https://` means 443, unless a port is given.
- A path is kept, for a server behind a proxy at `https://gateway/ollama`.
- `0.0.0.0` and `::` (Ollama listening on every address) are reached at `127.0.0.1` and `::1`.
- `ollama.com` alone is Ollama's cloud service (see below).

Start the server with `ollama serve`, or open the Ollama app. Install a model with `ollama pull <model>`. A model you
made yourself with `ollama create <name> -f Modelfile` (your own system prompt, template and parameters) is used the
same way as a downloaded one, by its name.

A server on another computer is reached over plain HTTP unless its address starts with `https://`: use it only on a
network you trust. `cmds llm` and `local_llm` say where the server is: this Mac, another computer (and whether over
plain HTTP), or Ollama's cloud service.

Agents under Codex: Codex starts MCP servers with only the variables its configuration names, so `local_llm` sees
`OLLAMA_HOST` only when the `[mcp_servers.cmds]` table in `~/.codex/config.toml` lists it in `env_vars`. cmds adds it
to the tables it writes; in a table written by cmds 0.159.0 or earlier, add `"OLLAMA_HOST"` to `env_vars` yourself.

### Cloud models

Ollama also runs some models in its cloud service and forwards their prompts there through the same local server:
- any model whose tag is `cloud` or ends in `-cloud` (`gpt-oss:120b-cloud`, `glm-4.6:cloud`);
- a model made from one of them.

Those prompts leave your computers. cmds marks such models "cloud" in its lists and does not send them a prompt:
- `cmds llm chat` refuses unless you add `--cloud`;
- `local_llm_chat` always refuses.

It checks the name first, then the model's details on the server, before anything is sent. A server that does not
give a model's details (a gateway that does not pass `/api/show` on) gets no prompt either: cmds cannot tell where the
model runs (`--cloud` sends it anyway). If a reply still says it comes from elsewhere, it is stopped at its first
line and cmds says that the prompt has gone there. The same applies when the server itself is `ollama.com`.

## In the dashboard and the console

The dashboard (Window › Dashboard) and the console's overview show a **Local models** section while the server
answers:
- Ollama's version and where it runs (this Mac, or its host and port);
- the models in memory, each with the memory it takes, its share on the GPU and when Ollama frees it; **Unload** frees
  it now (the server loads it again when it is next used; not offered for a cloud model);
- the installed models, folded under their count: each with its parameters, quantization and size, and "cloud" for
  the ones that run in Ollama's cloud service.

cmds reads the lists about every 5 seconds while the dashboard or the console's overview or Chat tab shows them, and nothing else:
no prompt is sent from there (only from the [chat](#chat-with-a-local-model), when you write). A Mac without Ollama shows no section. When the server stops answering (twice in a row:
a busy server missing one read keeps its lists), or a server you chose does not answer, the section says so. An
address with a user name or password is not taken (cmds sends none), nor Ollama's cloud service (`ollama.com`): it is
not a model server of yours.

The server is the one set in **Settings › Agents › Local models** (a host, `host:port` or URL, read as `OLLAMA_HOST`
is), else `OLLAMA_HOST` as cmds was started with, else this Mac. macOS lets the app itself use plain HTTP only on the
local network: `localhost`, an IP address, a `.local` name or a name without dots. For a server by its full host name
(`gpu.example.com`) give an `https://` address or its IP address; the section says when macOS refused one. The
setting is the dashboard's and the console's: `cmds llm` and the MCP tools keep using `--host` or `OLLAMA_HOST`, and
macOS does not limit them this way.

## Chat with a local model

The console's **Chat** tab (View › Toggle Console, ⌥⌘0) lists the installed models under **Local Models** in its menu,
after the agents (not Ollama's cloud models). Pick one to talk to it directly:

- What you write goes to the model on its server with the conversation so far, and nothing else: cmds adds no system
  prompt, so a model made with `ollama create` answers with its own (its Modelfile's `SYSTEM`, template and
  parameters). Its reply shows as it is written, with its tokens and speed at the end, and a note when the model read
  only the end of a long conversation ([Long prompts](#long-prompts)).
- **Stop** (or Esc while it writes, also from a message's text) stops the reply where it is; it stays, marked as
  stopped (a reply already complete stays complete). Return sends, Option- or Shift-Return starts a new line (while an
  input method converts, Return and Esc are its own). Esc with nothing to stop gives the keys back to your pane; a held
  Esc's repeats, or an Esc right after Stop, do not reach it.
- Each message has **Copy** (on the pointer, and in its menu); its text can also be selected.
- **New Conversation** (the pencil at the top) clears it.

The conversation is kept on this Mac per server and model (the support folder's `local-chats`, readable only by you;
the last 200 messages, at most 4 MB, a message cut at 400,000 bytes) and comes back when you pick the model again,
also after cmds restarts. A file cmds cannot read (damaged, or written by a newer cmds) is set aside as
`<name>.unreadable`, not written over; if it cannot be moved either, the chat says so and keeps nothing until it can. With a new message the model gets the newest 60:
- a reply that failed (before or after some text) is left out, with the message it answered;
- a reply cut by Stop goes as far as it came; stopped before any text, it is left out and your message stays.

A message goes only to the server set now: when **Settings › Agents › Local models** changes, the chat shows that
model's conversation on the new server, with what you typed and a note (a reply being written is stopped), and the
menu lists the new server's models. The menu's models are read when
the Chat tab shows and when you open the menu, not while you only read a conversation.

## From the command line

| Command | What it does |
|---|---|
| `cmds llm` | The server's version, the models in memory (memory they take, when they unload) and the models installed |
| `cmds llm list` | The installed models: name, size on disk, parameters, quantization |
| `cmds llm ps` | The models in memory now |
| `cmds llm chat <model> [prompt…]` | One question to a model; the reply is printed as it is written. The prompt is what is piped in, then the words after the model (`git diff \| cmds llm chat qwen2.5:7b "Review this diff"`: the diff, then the question) |
| `cmds llm unload <model>` | Frees the memory a model takes now; the server loads it again when it is next used |

`cmds llm chat` options:
- `--system TEXT` replaces the model's own instructions for this question.
- `--context TOKENS` sets the model's context for this question (256 to 2,097,152; the model's own otherwise). A size
  other than the one it is loaded with loads it again, and a larger one takes more memory.
- `--keep-alive` sets how long the model stays in memory after it: `5m`, `1h`, `300` (seconds), or `0` to unload it
  at once.
- `--think` or `--no-think` asks a thinking model to reason first, or not. Its reasoning is printed on stderr, dimmed
  in a terminal.
- `--cloud` lets a cloud model get the prompt (see above).
- `--json` prints the reply, a thinking model's reasoning (`thinking`) and the figures (tokens, seconds, tokens per
  second, the context and `prompt_cut`) as one object once it is complete.

Piped input is read when stdin is not a terminal. With words given as well, cmds reads it only if it starts within 5
seconds: an input left open with nothing written to it is not waited for, and stderr says only the words were sent
(`cmds llm chat MODEL "question" < file` reads a file at once). In a terminal, control characters in the reply are
dropped (a model cannot set the window's title, the clipboard or links), except newlines and tabs.

### Long prompts

Ollama gives a prompt at most half of the model's context, in tokens, and leaves out the rest without an error: it
keeps the prompt's first 4 tokens and its end. A diff or a log longer than that loses its beginning, which is why the
question goes last. cmds asks the server how large the context was while the reply is written; when the prompt filled
its half, `cmds llm chat` says on stderr that it was cut and how much the model read, and `local_llm_chat` says so in
its result. Ask again with a larger `--context` (`context` for agents), or send less.

## For agents

Agents in cmds terminals get two MCP tools:
- `local_llm` lists the server's models, installed and in memory. Its `unload` argument frees a model's memory first.
- `local_llm_chat` asks a model one question and returns its whole reply, with its prompt and reply tokens and speed.
  - A thinking model's reasoning comes before the reply unless `think` is false.
  - The prompt and system text may be up to 1 MB; `context` sets the model's context (see Long prompts).
  - It waits `timeout` seconds for the reply (120 by default, at most 600). When the time runs out, it returns the
    reply so far and the model stops.
  - A reply longer than 100,000 characters is stopped there; a reasoning longer than that is cut and the reply still
    comes.
  - When the agent's user interrupts it (the client cancels the call), the model stops at once.
  - It refuses cloud models.

An agent can hand a model on your computers the work you want kept off AI services (private notes, logs with
personal data), or ask it for a second opinion. The prompt goes only to the model server, on this Mac or the computer
`OLLAMA_HOST` names:
- cloud models are refused;
- a redirect to another address is refused;
- no proxy is used.

## Agents on a local model

File › New Agent on Local Model… starts a coding agent that runs on one of the server's models instead of an AI
service, through Ollama's `ollama launch`:
- It offers the agents `ollama launch` can start whose CLI is installed: Claude Code, Codex, OpenCode and Qwen Code.
- It offers the server's installed models, those in memory first (the first one is selected); Ollama's cloud models
  are not offered.
- The agent works in the focused terminal's folder (Choose… picks another).

Start opens a new workspace and types `env 'OLLAMA_HOST=<address>' ollama launch <agent> --model <model>` into its
shell once the shell is ready. `OLLAMA_HOST` is always the server whose models were listed, also when a shell startup
file sets another one. cmds never passes `--yes`: when Ollama asks something (to download the model, or to change the
agent's own settings so that it uses the model server; `ollama launch <agent> --restore` puts them back), you answer in
the terminal. When the launch cannot be typed within 30 seconds, or the agent cannot be started, cmds says why and
shows the command to run yourself.

While that agent runs, its pane is marked local:
- The sidebar shows its model with "local", and no account button. `cmds ls` shows `local model <model>` instead of an
  account, and `cmds team` shows "local" and the model in its limits column.
- The dashboard and the console show the model with "local" instead of an account.
- Its reports carry no cost and no account limits. Its turns in the timeline cost nothing, it never moves an account
  toward its limits, a limited account never holds what is typed into it, and an account switch never moves it.
- Its conversations are never remembered for resuming: not offered after a restart, a cut-off shell or a closed and
  reopened workspace, not listed in File › Recent Agent Sessions, and a schedule that continues one is refused. A
  resume (`claude --resume`, `codex resume`) would run on an account instead of the model, so the conversation stays
  local. cmds keeps the ids of the last 200 such sessions in `local-model-sessions.json` in its support folder, so this
  holds after a restart.

`ollama launch` runs the agent as its child: cmds looks past `ollama` to the agent for what runs in the pane. The mark
ends when the launch's command finishes with no agent left on the terminal, when the terminal shows its own shell again
with no agent on it (also without shell integration), or when the shell exits. While an agent is still on the
terminal the mark stays, also when it is stopped with Ctrl-Z, or runs inside tmux or screen and is not seen ending:
the pane then keeps showing "local" and no cost until the shell exits or is restarted. That errs on the safe side (a
cloud agent's cost is not counted there for a while; a local conversation is never resumed on an account). The mark is
not kept across a restart of cmds: the agent ends with it.

Only agents started with File › New Agent on Local Model… are marked. An `ollama launch` you type yourself runs
unmarked: cmds counts it as the agent's own account (cost, limits) and may offer to resume its conversation, which
would then run on that account.

When Ollama is not installed, no agent is, the server does not answer or it has no local model, cmds says why.

## Notes

These commands talk to the server directly, so cmds itself need not run. When nothing answers at the address, they end
with exit code 3 and say how to start the server (on this Mac) or what to check (another computer). `cmds llm --json`
instead prints `"running": false` and ends with 0. A server that is there but does not answer in time, or whose
connection ends before the reply does, is an error of its own (exit code 1), not "not running". Lists and a model's
details must come within 10 seconds; a reply ends after 30 minutes at most.

A model in memory holds as much of your Mac's memory as `cmds llm ps` shows. Unload the ones you are done with before
starting a large build.

## Apple's on-device model

macOS 27 has a command, `fm`, that asks the model of Apple Intelligence on the Mac itself. Where it can be used, agents in
cmds terminals get one more MCP tool, `ask_on_device`: the agent names a text file and a request, the model reads the file,
and only its short answer enters the agent's context. A long document then costs the agent a few lines instead of its whole
text.

**When it is offered.** cmds checks each time an agent starts, and again at each call. Without one of these, the tool is not
offered and nothing else changes:
- macOS has `/usr/bin/fm`;
- its terms are agreed to, for the whole Mac (`sudo fm license` in a terminal; `fm license --status` says so);
- `fm models` shows a ✓ before `system` (Apple Intelligence is on and its model is downloaded).

**Its limits.**
- The model reads 4,096 tokens at a time, its instructions and answer included. cmds cuts a longer text at line ends and asks
  about each piece, one after the other: at most about 14,400 tokens a call. For more, the agent names `lines`.
- A call takes 3 to 30 seconds and ends after 60; what was not read is then named.
- It is a small model: it can be wrong or miss a line. The answer says so each time. For the errors of a build use
  [`cmds run`](ai-agents.md), for exact words a search.
- Only UTF-8 text files up to 1 MB, in the agent's working folder or among the logs of `cmds run`. Hidden files (`.env`, `.git`)
  and keys are refused, also through a symbolic link.

**Only on the Mac.** cmds always asks for the on-device model by name, whatever `fm config` has as its default. It never uses
Apple's cloud model (Private Cloud Compute, `pcc`): that one answers only in the Terminal app and has a small daily allowance.
