"""Reads a Claude Code PostToolUse hook's JSON (Bash) on stdin and prints what scripts/track-issue.sh --hook should do,
one line each: "new N", "Done N", "In progress N" or "pr N".

Only real gh commands count: the command line is tokenized like a shell (quotes, here-documents), so text inside a
commit message, a comment or an issue body is never read as a command. A command counts only when it names this
repository (-R/--repo or a URL of it) or runs in this repository's folder without a cd before it. The caller still
checks each issue's state on GitHub before changing the project.
"""
import json
import os
import re
import shlex
import sys

REPO = "nntokyo/cmds"
ROOT = os.path.realpath(sys.argv[1]) if len(sys.argv) > 1 else ""

# Options of gh issue close/reopen/create and gh pr merge that take a value (the value is not the number).
VALUED = {"-c", "--comment", "-r", "--reason", "-R", "--repo", "-b", "--body", "-F", "--body-file", "-t", "--subject",
          "--title", "-A", "--author-email", "--match-head-commit", "--duplicate-of", "-T", "--template", "-l", "--label",
          "-a", "--assignee", "-m", "--milestone", "-p", "--project", "-q", "--jq", "--json", "-e", "--editor"}
# Words that may stand before a command in a segment.
PREFIX = {"do", "then", "else", "elif", "time", "!", "{", "}", "$", "`", "command", "builtin", "exec", "nohup", "env"}
OPERATORS = set(";&|()<>\n")


def without_heredocs(command):
    """The command with the bodies of here-documents removed (their text is data, not commands)."""
    lines, out, ends = command.split("\n"), [], []
    for line in lines:
        if ends:
            if line.strip() == ends[0] or (line.lstrip("\t") == ends[0]):
                ends.pop(0)
            continue
        out.append(line)
        ends = [m.group(2) for m in re.finditer(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1", line)]
    return "\n".join(out)


def segments(command):
    lexer = shlex.shlex(without_heredocs(command), posix=True, punctuation_chars=";&|()<>\n")
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    lexer.commenters = ""
    words = []
    try:
        for token in lexer:
            if token and all(c in OPERATORS for c in token):
                if words:
                    yield words
                words = []
            else:
                words.append(token)
    except ValueError:  # unbalanced quotes: nothing is trusted
        return
    if words:
        yield words


def repo_of(value):
    value = value.lower().rstrip("/")
    for prefix in ("https://github.com/", "http://github.com/", "github.com/"):
        if value.startswith(prefix):
            value = value[len(prefix):]
    return value


def main():
    try:
        hook = json.load(sys.stdin)
    except ValueError:
        return
    command = (hook.get("tool_input") or {}).get("command") or ""
    response = hook.get("tool_response")
    text = response if isinstance(response, str) else json.dumps(response)
    cwd = os.path.realpath(hook.get("cwd") or os.getcwd())
    here = bool(ROOT) and (cwd == ROOT or cwd.startswith(ROOT + os.sep))
    moved = False  # a cd/pushd earlier in the line: the folder gh runs in is unknown
    plan, creates, loop = [], 0, False
    for words in segments(command):
        loop = loop or (bool(words) and words[0] in ("for", "while", "until", "xargs"))
        while words and (words[0] in PREFIX or re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*=.*", words[0])):
            words = words[1:]
        if not words:
            continue
        if words[0] in ("cd", "pushd", "popd"):
            moved = True
            continue
        if words[0] != "gh" or len(words) < 3:
            continue
        verb = (words[1], words[2])
        repo, positional, i = None, [], 3
        while i < len(words):
            w = words[i]
            if w in ("-R", "--repo") and i + 1 < len(words):
                repo, i = words[i + 1], i + 2
                continue
            if w.startswith("--repo="):
                repo = w.split("=", 1)[1]
            elif w.startswith("-R") and len(w) > 2:
                repo = w[2:]
            elif w in VALUED:
                i += 2
                continue
            elif w.startswith("-"):
                pass
            else:
                positional.append(w)
            i += 1
        number = None
        if positional:
            m = re.fullmatch(r"#?(\d+)", positional[0])
            url = re.fullmatch(r"https://github\.com/([^/]+/[^/]+)/(?:issues|pull)/(\d+)(?:[#?].*)?", positional[0])
            if m:
                number = m.group(1)
            elif url:
                if repo_of(url.group(1)) != REPO:
                    continue
                number, repo = url.group(2), repo or REPO
        if repo is not None:
            if repo_of(repo) != REPO:
                continue
        elif moved or not here:
            continue
        if verb == ("issue", "create"):
            creates += 1
        elif number and verb == ("issue", "close"):
            plan.append("Done " + number)
        elif number and verb == ("issue", "reopen"):
            plan.append("In progress " + number)
        elif number and verb == ("pr", "merge"):
            plan.append("pr " + number)
    if creates:
        # The issues gh made are the last URLs it printed (one per create), not URLs other commands printed before.
        found = []
        for n in re.findall(r"github\.com/nntokyo/cmds/issues/(\d+)", text):
            if n in found:
                found.remove(n)
            found.append(n)
        # In a loop one create makes several: then every URL it printed.
        plan = ["new " + n for n in (found if loop else found[-creates:])] + plan
    print("\n".join(plan))


main()
