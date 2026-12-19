# Local models

cmds works with models that run on your Mac, or on another computer on your network, through
[Ollama](https://ollama.com) (#1121). Your prompts and their replies stay on that computer: nothing is sent to an AI
service.

## The model server

cmds talks to Ollama's server, at `http://127.0.0.1:11434` unless you set another address:

- `--host` on the command line (a host, `host:port`, `:port`, an IPv6 address such as `::1` or `[::1]:11434`, or a
  URL);
- else `OLLAMA_HOST`, as Ollama itself reads it (`0.0.0.0` or `::`, Ollama listening on every address, is reached at
  `127.0.0.1`).

Start the server with `ollama serve`, or open the Ollama app. Install a model with `ollama pull <model>`. A model you
made yourself with `ollama create <name> -f Modelfile` (your own system prompt, template and parameters) is used the
same way as a downloaded one, by its name.

A server on another computer is reached over plain HTTP unless its address starts with `https://`: use it only on a
network you trust.

## From the command line

| Command | What it does |
|---|---|
| `cmds llm` | The server's version, the models in memory (memory they take, when they unload) and the models installed |
| `cmds llm list` | The installed models: name, size on disk, parameters, quantization |
| `cmds llm ps` | The models in memory now |
| `cmds llm chat <model> [prompt…]` | One question to a model; the reply is printed as it is written. The prompt comes from the arguments, else from stdin (`git diff \| cmds llm chat qwen2.5:7b "Review this diff"`) |
| `cmds llm unload <model>` | Frees the memory a model takes now; the server loads it again when it is next used |

`cmds llm chat` options:
- `--system TEXT` replaces the model's own instructions for this question.
- `--keep-alive` sets how long the model stays in memory after it: `5m`, `1h`, or `0` to unload it at once.
- `--think` or `--no-think` asks a thinking model to reason first, or not. Its reasoning is printed on stderr, dimmed
  in a terminal.
- `--json` prints the reply and its figures (tokens, seconds, tokens per second) as one object once it is complete.

## For agents

Agents in cmds terminals get two MCP tools:
- `local_llm` lists the server's models, installed and in memory. Its `unload` argument frees a model's memory first.
- `local_llm_chat` asks a model one question and returns its whole reply, with its token count and speed. A thinking
  model's reasoning comes before the reply unless `think` is false. A reply longer than 400,000 characters is
  stopped there.

An agent can hand a model on your Mac the work you want kept local (private notes, logs with personal data), or ask it
for a second opinion. The prompt never leaves the Mac, or the computer `OLLAMA_HOST` names: a redirect to another
address is refused, and no proxy is used.

## Notes

These commands talk to the server directly, so cmds itself need not run. When nothing answers at the address, they end
with exit code 3 and say how to start the server. A server that is there but does not answer in time, or whose
connection ends before the reply does, is an error of its own (exit code 1), not "not running"; a request ends after
30 minutes at most.

A model in memory holds as much of your Mac's memory as `cmds llm ps` shows. Unload the ones you are done with before
starting a large build.
