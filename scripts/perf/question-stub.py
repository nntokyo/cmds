#!/usr/bin/env python3
"""A stand-in for Claude Code asking two questions one after the other (SyncOwnAnswerE2ETests, #1282).

Run as `claude` (a symlink of that name) with a file: each answer is appended to it as a line. It draws the question
selector as Claude Code does ("Type something else" takes text) and, like a busy one, each change 0.4 s late.
"""
import os
import select
import shutil
import sys
import termios
import time
import tty
import unicodedata

OWN = "Type something else"


def width(text):
    return sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in text)


def wrap(text, cells):
    rows, row = [], ""
    for c in text:
        if width(row + c) > cells:
            rows, row = rows + [row], ""
        row += c
    return rows + [row]


def draw(question, cursor, text):
    columns = shutil.get_terminal_size().columns
    out = ["─" * columns, "  Ask · Test", "", "  " + question, ""]
    for i, label in enumerate(["Red", "Green", text or OWN]):
        first, *more = wrap(label, columns - 10)
        out += [f"  {'❯' if i == cursor else ' '} {i + 1}. {first}"] + ["       " + r for r in more]
    out += ["", f"  ↑/↓ to navigate · enter to {'submit' if cursor == 2 else 'select'} · esc to cancel"]
    sys.stdout.write("\033[2J\033[H" + "\r\n".join(out))
    sys.stdout.flush()


def ask(question):
    cursor, text = 0, ""
    draw(question, cursor, text)
    while True:
        data = os.read(0, 65536)
        while select.select([0], [], [], 0.05)[0]:
            data += os.read(0, 65536)
        keys, done = data.decode(), False
        while keys:
            if keys.startswith(("\033[A", "\033[B")):
                cursor, keys = max(0, min(2, cursor + (1 if keys[2] == "B" else -1))), keys[3:]
            elif keys[0] == "\r":
                done, keys = True, keys[1:]
            else:
                text, keys = text + (keys[0] if cursor == 2 else ""), keys[1:]
        if done:
            return text if cursor == 2 else f"option {cursor + 1}"
        time.sleep(0.4)
        draw(question, cursor, text)


saved = termios.tcgetattr(0)
tty.setraw(0)
try:
    for number in (1, 2):
        answer = ask(f"Question number {number}?")
        with open(sys.argv[1], "a") as f:
            f.write(answer + "\n")
    time.sleep(5)
finally:
    termios.tcsetattr(0, termios.TCSADRAIN, saved)
