#!/usr/bin/env python3
"""Compares what the own terminal engine shows for random output with libghostty-vt (#1193), cell by cell.

    python3 -I scripts/vt/compare-printing.py [--count 20000] [--update]

Needs libghostty-vt built from vendor/ghostty (`zig build -Demit-lib-vt` there: zig-out/lib and include); GHOSTTY names
another checkout of it, as a worktree's is empty. The inputs
come from `VTPrintingTests.testWriteInputs`: text with characters that join or are wide, cursor movement, margins, modes,
editing, both screens. Prints the shortest inputs that differ; exits 1 when there are any. --update writes the first 400
with libghostty's answers to Tests/CmdsCoreTests/VTPrinting/cases.txt, which the unit tests check without libghostty.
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
                              env={**os.environ, "VT_PRINTING": folder, "VT_PRINTING_COUNT": str(count)},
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
        rows, columns, length = struct.unpack_from("<III", data, at)
        inputs.append((rows, columns, data[at + 12:at + 12 + length]))
        at += 12 + length
    if len(inputs) != count or len(answers) != count + 1 or len(shown) != count + 1:
        raise SystemExit("the engines did not answer every input")
    differ = [i for i in range(count) if answers[i] != shown[i]]
    print(f"{count} inputs, {len(differ)} differ")
    for i in sorted(differ, key=lambda i: len(inputs[i][2]))[:5]:
        rows, columns, text = inputs[i]
        print(f"{rows}x{columns} {text.decode(errors='replace')!a}\n  libghostty {answers[i]}\n  own engine {shown[i]}")
    if update and count < 400:
        raise SystemExit("--update needs 400 inputs")
    if update:
        path = os.path.join(CORE, "Tests", "CmdsCoreTests", "VTPrinting", "cases.txt")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            for (rows, columns, text), answer in list(zip(inputs, answers))[:400]:
                f.write(f"{rows}|{columns}|{text.hex()}|{answer}\n")
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main())
