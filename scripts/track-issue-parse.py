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
import subprocess
import sys

REPO = "nntokyo/cmds"
ROOT = os.path.realpath(sys.argv[1]) if len(sys.argv) > 1 else ""

# Options of gh issue close/reopen/create and gh pr merge that take a value (the value is not the number).
VALUED = {"-c", "--comment", "-r", "--reason", "-R", "--repo", "-b", "--body", "-F", "--body-file", "-t", "--subject",
          "--title", "-A", "--author-email", "--match-head-commit", "--duplicate-of", "-T", "--template", "-l", "--label",
          "-a", "--assignee", "-m", "--milestone", "-p", "--project", "-q", "--jq", "--json", "-e", "--editor"}
# Words that may stand before a command in a segment.
PREFIX = {"do", "then", "else", "elif", "time", "!", "{", "}", "$", "`", "command", "builtin", "exec", "nohup", "env"}
SEPARATORS = set(";&|()\n")
REDIRECTS = set("<>")


class Unsure(Exception):
    """The line has shell the parser does not follow: nothing in it is trusted."""


def heredoc_ends(line):
    """The delimiters of the here-documents a line starts (<<WORD, <<-WORD, quoted or escaped), with whether tabs
    may stand before them; a << whose word cannot be read makes the line Unsure."""
    ends = []
    for m in re.finditer(r"<<(?!<)(-?)[ \t]*([^\s;&|()<>]*)", line):
        if m.start() > 0 and line[m.start() - 1] == "<":
            continue  # part of <<<
        word = re.sub(r"[\\'\"]", "", m.group(2))
        if not word:
            raise Unsure()
        ends.append((word, m.group(1) == "-"))
    return ends


def without_heredocs(command):
    """The command with the bodies of here-documents removed (their text is data, not commands). Like bash, a body
    ends at a line that is exactly the delimiter (after leading tabs with <<-)."""
    out, ends = [], []
    for line in command.split("\n"):
        if ends:
            word, tabs = ends[0]
            if line == word or (tabs and line.lstrip("\t") == word):
                ends.pop(0)
            continue
        out.append(line)
        ends = heredoc_ends(line)
    if ends:
        raise Unsure()  # a body that never ends
    return "\n".join(out)


def segments(command):
    """The simple commands of the line, each a list of words; redirections and their targets left out."""
    lexer = shlex.shlex(without_heredocs(command), posix=True, punctuation_chars=";&|()<>\n")
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    lexer.commenters = "#"
    words, redirect = [], False
    try:
        tokens = list(lexer)
    except ValueError:  # unbalanced quotes: nothing is trusted
        raise Unsure()
    for token in tokens:
        if token and all(c in SEPARATORS | REDIRECTS for c in token):
            if all(c in REDIRECTS for c in token) or token in (">&", "<&", "&>", "&>>", ">|"):
                redirect = True  # the next word is a file or descriptor, never a command word
                continue
            if words:
                yield words
            words, redirect = [], False
        elif redirect:
            redirect = False
        else:
            words.append(token)
    if words:
        yield words


def toplevel(folder):
    """The git repository a folder is in (its real path), or None."""
    try:
        out = subprocess.run(["git", "-C", folder, "rev-parse", "--show-toplevel"], capture_output=True, text=True,
                             timeout=3)
    except (OSError, subprocess.SubprocessError):
        return None
    return os.path.realpath(out.stdout.strip()) if out.returncode == 0 and out.stdout.strip() else None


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
    try:
        simple = list(segments(command))
        # Shell functions run later or never: a line that defines one is not followed.
        if re.search(r"(^|[\s;&|{(])(function\s+\S+|[A-Za-z0-9_.:-]+\s*\(\s*\))", without_heredocs(command)):
            return
    except Unsure:
        return
    # gh picks the repository from the folder (its git repository must be this one) unless GH_REPO says otherwise.
    here = toplevel(hook.get("cwd") or os.getcwd()) == ROOT
    env_repo = any(k in command for k in ("GH_REPO", "GH_HOST")) or any(k in os.environ for k in ("GH_REPO", "GH_HOST"))
    moved = False  # a cd/pushd earlier in the line: the folder gh runs in is unknown
    plan, creates, loop = [], 0, False
    for words in simple:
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
            m = re.fullmatch(r"#?([0-9]+)", positional[0])
            url = re.fullmatch(r"https://github\.com/([^/]+/[^/]+)/(?:issues|pull)/([0-9]+)(?:[#?].*)?", positional[0])
            if m:
                number = m.group(1)
            elif url:
                if repo_of(url.group(1)) != REPO:
                    continue
                number, repo = url.group(2), repo or REPO
        if repo is not None:
            if repo_of(repo) != REPO:
                continue
        elif moved or not here or env_repo:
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
        for n in re.findall(r"github\.com/nntokyo/cmds/issues/([0-9]+)", text):
            if n in found:
                found.remove(n)
            found.append(n)
        # In a loop one create makes several: then every URL it printed.
        plan = ["new " + n for n in (found if loop else found[-creates:])] + plan
    print("\n".join(plan))


main()
