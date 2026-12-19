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

### Cloud models

Ollama also runs some models in its cloud service and forwards their prompts there through the same local server:
- any model whose tag is `cloud` or ends in `-cloud` (`gpt-oss:120b-cloud`, `glm-4.6:cloud`);
- a model made from one of them.

Those prompts leave your computers. cmds marks such models "cloud" in its lists and does not send them a prompt:
- `cmds llm chat` refuses unless you add `--cloud`;
- `local_llm_chat` always refuses.

It checks the name first, then the model's details on the server, before anything is sent. A reply that says it comes
from elsewhere is stopped at its first line. The same applies when the server itself is `ollama.com`.

## From the command line

| Command | What it does |
|---|---|
| `cmds llm` | The server's version, the models in memory (memory they take, when they unload) and the models installed |
| `cmds llm list` | The installed models: name, size on disk, parameters, quantization |
| `cmds llm ps` | The models in memory now |
| `cmds llm chat <model> [prompt…]` | One question to a model; the reply is printed as it is written. The prompt is the words after the model, then what is piped in (`git diff \| cmds llm chat qwen2.5:7b "Review this diff"`) |
| `cmds llm unload <model>` | Frees the memory a model takes now; the server loads it again when it is next used |

`cmds llm chat` options:
- `--system TEXT` replaces the model's own instructions for this question.
- `--keep-alive` sets how long the model stays in memory after it: `5m`, `1h`, `300` (seconds), or `0` to unload it
  at once.
- `--think` or `--no-think` asks a thinking model to reason first, or not. Its reasoning is printed on stderr, dimmed
  in a terminal.
- `--cloud` lets a cloud model get the prompt (see above).
- `--json` prints the reply and its figures (tokens, seconds, tokens per second) as one object once it is complete.

Piped input is read when stdin is not a terminal. With words given as well, cmds reads it only if it starts within 5
seconds: an input left open with nothing written to it is not waited for. In a terminal, control characters in the
reply are dropped (a model cannot set the window's title, the clipboard or links), except newlines and tabs.

## For agents

Agents in cmds terminals get two MCP tools:
- `local_llm` lists the server's models, installed and in memory. Its `unload` argument frees a model's memory first.
- `local_llm_chat` asks a model one question and returns its whole reply, with its token count and speed. A thinking
  model's reasoning comes before the reply unless `think` is false. The prompt and system text may be up to 1 MB. A
  reply longer than 100,000 characters is stopped there, and a call ends after 10 minutes. It refuses cloud models.

An agent can hand a model on your Mac the work you want kept local (private notes, logs with personal data), or ask it
for a second opinion. The prompt never leaves the Mac, or the computer `OLLAMA_HOST` names:
- cloud models are refused;
- a redirect to another address is refused;
- no proxy is used.

## Notes

These commands talk to the server directly, so cmds itself need not run. When nothing answers at the address, they end
with exit code 3 and say how to start the server. `cmds llm --json` instead prints `"running": false` and ends with
0. A server that is there but does not answer in time, or whose connection ends before the reply does, is an error of
its own (exit code 1), not "not running". Lists and details must come within 10 seconds; a reply ends after 30
minutes at most.

A model in memory holds as much of your Mac's memory as `cmds llm ps` shows. Unload the ones you are done with before
starting a large build.
