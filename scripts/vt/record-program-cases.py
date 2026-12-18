#!/usr/bin/env python3
"""Records terminal corpus cases from real programs (#1047, docs/internals/terminal-engine.md "Corpus").

    python3 -I scripts/vt/record-program-cases.py [CASE ...]

Each program runs under `script -q -r` (macOS) in a pty set to the case's size with `stty`, in a scratch folder made
for it (neutral file names, a git repository with a fixed author and dates), with no user configuration (`vim -u NONE`,
`LESS` unset, `TERM=xterm-256color`). less and vim stay on the primary screen (`less -X`, vim's `t_ti`/`t_te` empty), so
the screen they drew is still there when the recording ends. Keys are typed with pauses so the program has drawn before the next one. Read
the recordings before keeping them: nothing of the machine or the user may be in them.

Writes `output.rec` and `case.json` of each case in Packages/CmdsCore/Tests/CmdsCoreTests/VTCorpus/; libghostty's
screen is read afterwards with scripts/vt/read-libghostty-screens.py.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

CORPUS = os.path.join("Packages", "CmdsCore", "Tests", "CmdsCoreTests", "VTCorpus")
COLUMNS, ROWS = 80, 24

# name: (shell command, keys as (pause seconds, bytes) typed after it starts)
CASES = {
    "program-ls-color": ("CLICOLOR_FORCE=1 ls -G; ls -G -1 src", []),
    "program-git-log": ("git --no-pager log --graph --color=always --decorate --stat -n 6", []),
    "program-less": ("less -R -X notes.txt", [(0.8, b" "), (0.5, b"G"), (0.5, b"g"), (0.5, b"/line 3\r"), (0.5, b"q")]),
    "program-vim": ("vim -u NONE -N -n --cmd 'set t_ti= t_te=' notes.txt",
                    [(1.0, b"5G"), (0.3, b"Ainserted text \xe6\x97\xa5\xe6\x9c\xac\x1b"), (0.3, b":split\r"),
                     (0.4, b"\x17w"), (0.3, b"G"), (0.3, b":set number\r"), (0.4, b":qa!\r")]),
    "program-tput": ("sh tput-demo.sh", []),
    "program-seq-scroll": ("seq 1 200", []),
    # An interactive shell with a coloured prompt marked by OSC 133, commands typed and run.
    "program-shell": ("PS1='\\[\\033]133;A\\007\\033[1;34m\\]corpus\\[\\033[0m\\] \\$ \\[\\033]133;B\\007\\]' "
                      "BASH_SILENCE_DEPRECATION_WARNING=1 /bin/bash --noprofile --norc -i",
                      [(0.8, b"echo '\xe6\x97\xa5\xe6\x9c\xac\xe8\xaa\x9e'; printf 'tabs:\\tx\\ty\\n'\r"), (0.5, b"ls src\r"),
                       (0.5, b"printf '\\033[31mred\\033[0m\\n'\r"), (0.5, b"exit\r")]),
    # Synchronized output (mode 2026) around a full redraw, as agents draw.
    "program-sync-output": ("sh sync-demo.sh", []),
    # Graphemes whose width terminals disagree on: ZWJ sequences, flags, keycaps, VS16/VS15, modifiers.
    "program-emoji": ("sh emoji-demo.sh", []),
}

TPUT_DEMO = r"""
tput clear
tput cup 2 4; tput bold; printf 'bold at 2,4'; tput sgr0
tput cup 4 0; tput setaf 2; printf 'green'; tput sgr0; printf ' plain'
tput cup 6 10; tput rev; printf ' reversed '; tput sgr0
tput csr 8 12; tput cup 12 0
for i in 1 2 3 4 5 6 7; do printf 'region line %s\n' "$i"; done
tput csr 0 23
tput cup 14 0; printf 'wide: \346\227\245\346\234\254\350\252\236 \360\237\221\215\360\237\217\275 end'
tput cup 16 70; printf 'wraps at the edge of the screen'
tput cup 20 0; tput el; printf 'erase'; tput cup 20 2; tput el
tput cup 22 0
"""


SYNC_DEMO = r"""
for frame in 1 2 3; do
  printf '\033[?2026h\033[H\033[2J'
  i=1; while [ $i -le 10 ]; do printf 'frame %s row %s\033[K\r\n' "$frame" "$i"; i=$((i + 1)); done
  printf '\033[7m status: frame %s \033[0m\033[?2026l' "$frame"
done
printf '\r\n'
"""

EMOJI_DEMO = r"""
printf 'zwj  [\360\237\221\250\342\200\215\360\237\221\251\342\200\215\360\237\221\247]|\r\n'
printf 'flag [\360\237\207\257\360\237\207\265\360\237\207\272\360\237\207\270]|\r\n'
printf 'key  [1\357\270\217\342\203\243#\342\203\243]|\r\n'
printf 'vs16 [\342\235\244\357\270\217\342\230\272\357\270\217]|\r\n'
printf 'vs15 [\360\237\230\200\357\270\216]|\r\n'
printf 'tone [\360\237\221\213\360\237\217\277]|\r\n'
printf 'mark [e\314\201\314\202 a\314\210]|\r\n'
printf 'cjk  [\357\274\241\357\274\242 \357\275\261 \352\260\200]|\r\n'
"""


def make_scratch():
    root = tempfile.mkdtemp(prefix="vt-corpus-")
    os.makedirs(os.path.join(root, "src"))
    for name in ("alpha.txt", "beta.md", "gamma.sh", "delta"):
        open(os.path.join(root, name), "w").write("x\n")
    for name in ("main.swift", "util.swift"):
        open(os.path.join(root, "src", name), "w").write("// x\n")
    os.chmod(os.path.join(root, "gamma.sh"), 0o755)
    with open(os.path.join(root, "notes.txt"), "w") as f:
        for i in range(1, 61):
            f.write(f"line {i}: the quick brown fox jumps over the lazy dog" + (" 日本語" if i % 7 == 0 else "") + "\n")
    open(os.path.join(root, "tput-demo.sh"), "w").write(TPUT_DEMO)
    open(os.path.join(root, "sync-demo.sh"), "w").write(SYNC_DEMO)
    open(os.path.join(root, "emoji-demo.sh"), "w").write(EMOJI_DEMO)
    env = dict(os.environ, GIT_AUTHOR_NAME="Corpus", GIT_AUTHOR_EMAIL="corpus@example.com",
               GIT_COMMITTER_NAME="Corpus", GIT_COMMITTER_EMAIL="corpus@example.com")
    git = lambda *a, **k: subprocess.run(["git", "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false", *a],
                                         cwd=root, check=True, stdout=subprocess.DEVNULL, **k)
    git("init", "-q")
    for i, name in enumerate(["alpha.txt", "beta.md", "gamma.sh", "delta", "src/main.swift", "src/util.swift"]):
        date = f"2026-01-0{i + 1}T12:00:00+0000"
        with open(os.path.join(root, name), "a") as f:
            f.write(f"change {i}\n")
        git("add", name)
        git("commit", "-q", "-m", f"Change {i}: {name}", env=dict(env, GIT_AUTHOR_DATE=date, GIT_COMMITTER_DATE=date))
        if i == 2:
            git("tag", "v0.1")
    return root


def output_length(path):
    data, i, total = open(path, "rb").read(), 0, 0
    while i + 24 <= len(data):
        length = int.from_bytes(data[i:i + 8], "little")
        if data[i + 20] == ord("o"):
            total += length
        i += 24 + length
    return total


def record(name, command, keys, scratch):
    folder = os.path.join(CORPUS, name)
    os.makedirs(folder, exist_ok=True)
    rec = os.path.abspath(os.path.join(folder, "output.rec"))
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "xterm-256color", "LANG": "en_US.UTF-8",
           "HOME": scratch, "GIT_CONFIG_NOSYSTEM": "1", "PS1": "$ "}
    shell = f"stty cols {COLUMNS} rows {ROWS}; {command}"
    process = subprocess.Popen(["script", "-q", "-r", rec, "/bin/sh", "-c", shell], cwd=scratch, env=env,
                               stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
    for pause, data in keys:
        time.sleep(pause)
        process.stdin.write(data)
        process.stdin.flush()
    try:
        process.wait(timeout=20)
    except subprocess.TimeoutExpired:
        process.kill()
        raise SystemExit(f"{name}: did not finish")
    process.stdin.close()
    with open(os.path.join(folder, "case.json"), "w") as f:
        json.dump({"columns": COLUMNS, "rows": ROWS}, f, indent=2)
        f.write("\n")
    print(name, output_length(rec), "bytes")


def main():
    if not os.path.isdir(os.path.dirname(CORPUS)):
        print("run from the repository root", file=sys.stderr)
        return 2
    names = sys.argv[1:] or list(CASES)
    scratch = make_scratch()
    try:
        for name in names:
            command, keys = CASES[name]
            record(name, command, keys, scratch)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
