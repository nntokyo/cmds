#!/usr/bin/env python3
"""Compares what the own terminal engine shows for random output with libghostty-vt (#1193), cell by cell.

    python3 -I scripts/vt/compare-printing.py [--count 20000] [--resizes] [--show 5] [--update]

Needs libghostty-vt built from vendor/ghostty (`zig build -Demit-lib-vt` there: zig-out/lib and include); GHOSTTY names
another checkout of it, as a worktree's is empty. The inputs come from `VTPrintingTests.testWriteInputs`: text with
characters that join or are wide, cursor movement, margins, modes, editing, both screens; with --resizes the terminal
changes its size up to four times. Compared are the cells with their styles, links and protection, the rows' wrap and prompt marks,
the history and the cursor. Prints the shortest inputs that differ (--show); exits 1 when there are any. --update writes
the first 400 with libghostty's answers to Tests/CmdsCoreTests/VTPrinting/cases.txt, with --resizes to resizes.txt, which
the unit tests check without libghostty.

Four rare differences are left as they are. A wide character that wraps from past the right margin into margins two
columns apart ends with a pending wrap in libghostty when it prints runs, not when it prints one by one, as here. libghostty
blanks the empty cell at the end of a row that is already in the history when the wide character after it goes, which changes
its style. And ED 22 counts here a cell a wide character had no room in before a right margin when it has a background.
Of a character that got its second column after the protection changed, libghostty may erase one half and
leave the other; here its first cell decides for both.

Of the inputs with resizes only those both engines agree on are recorded, for two differences are wanted: libghostty keeps
what ED 22 erased on the alternate screen in a history nobody sees and shows it again on a higher screen, and it joins the
next line to one that is as wide as the screen when the cursor went on after it. So look at what differs before --update.
"""
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
CORE = os.path.join(ROOT, "Packages", "CmdsCore")
GHOSTTY = os.environ.get("GHOSTTY", os.path.join(ROOT, "vendor", "ghostty"))


def main():
    args = sys.argv[1:]
    update = "--update" in args
    count = int(args[args.index("--count") + 1]) if "--count" in args else 20000
    with tempfile.TemporaryDirectory(prefix="cmds-vt-print-") as folder:
        library = os.path.join(GHOSTTY, "zig-out", "lib")
        reference = os.path.join(folder, "reference")
        subprocess.run(["clang", "-O1", "-I", os.path.join(GHOSTTY, "include"),
                        os.path.join(ROOT, "scripts", "vt", "print-reference.c"), os.path.join(library, "libghostty-vt.dylib"),
                        "-Wl,-rpath," + library, "-o", reference], check=True)
        made = subprocess.run(["swift", "test", "--filter", "VTPrintingTests/testWriteInputs"], cwd=CORE, text=True,
                              env={**os.environ, "VT_PRINTING": folder, "VT_PRINTING_COUNT": str(count),
                                   **({"VT_PRINTING_RESIZES": "1"} if "--resizes" in args else {})},
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if made.returncode != 0:
            raise SystemExit(made.stdout[-4000:])
        with open(os.path.join(folder, "inputs"), "rb") as f:
            data = f.read()
        answers = subprocess.run([reference], input=data, capture_output=True, check=True).stdout.decode().split("\n")
        with open(os.path.join(folder, "shown")) as f:
            shown = f.read().split("\n")
    inputs, at = [], 0
    while at < len(data):
        rows, columns, count_of_parts = struct.unpack_from("<III", data, at)
        at += 12
        parts = []
        for _ in range(count_of_parts):
            length, = struct.unpack_from("<I", data, at)
            text = data[at + 4:at + 4 + length]
            at += 4 + length
            parts.append((text, *struct.unpack_from("<II", data, at)))
            at += 8
        inputs.append((rows, columns, parts))
    if len(inputs) != count or len(answers) != count + 1 or len(shown) != count + 1:
        raise SystemExit("the engines did not answer every input")
    differ = [i for i in range(count) if answers[i] != shown[i]]
    print(f"{count} inputs, {len(differ)} differ")
    for i in sorted(differ, key=lambda i: sum(len(p[0]) for p in inputs[i][2]))[:int(args[args.index("--show") + 1]) if "--show" in args else 5]:
        rows, columns, parts = inputs[i]
        shown_parts = " ".join(f"{text.decode(errors='replace')!a}" + (f" -> {r}x{c}" if r else "") for text, r, c in parts)
        print(f"{rows}x{columns} {shown_parts}\n  libghostty {answers[i]}\n  own engine {shown[i]}")
    if update and count < 400:
        raise SystemExit("--update needs 400 inputs")
    if update:
        path = os.path.join(CORE, "Tests", "CmdsCoreTests", "VTPrinting", "resizes.txt" if "--resizes" in args else "cases.txt")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            recorded = [(i, a) for i, a, own in zip(inputs, answers, shown) if "--resizes" not in args or a == own]
            for (rows, columns, parts), answer in recorded[:400]:
                f.write(f"{rows}|{columns}|{','.join(f'{text.hex()};{r};{c}' for text, r, c in parts)}|{answer}\n")
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main())
