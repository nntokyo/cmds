#!/usr/bin/env python3
"""Keeps loops without an end out (docs/internals/architecture.md "Loops, repeats and limits", #1209).

1. Code that acts later or again (timers, delays, file watches, automatic reloads) is counted per file and compared with
   scripts/ci/repeats.tsv. More than listed fails: answer the four questions (trigger, stop, re-entrancy, limit), add the
   answer to the design's table when it can repeat, then run this script with --update and write in the file's note what
   it is ("once: …" or the table's row).
2. Each guard is still called by the app and still has its test, so a loop cannot come back by a guard being left out.

Usage: repeats_check.py [--update]
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
LEDGER = ROOT / "scripts/ci/repeats.tsv"
TESTS = "Packages/CmdsCore/Tests/CmdsCoreTests/"
SOURCES = ["App/Sources", "iOS/Sources", "Widget", "Packages/CmdsCore/Sources", "Packages/CmdsSSH/Sources"]
REPEATS = re.compile(r"\bTimer\(|\bscheduledTimer\b|\bTimer\.publish\b|\.asyncAfter\(|\bTask\.sleep\b|\bmakeTimerSource\b"
                     r"|\bCVDisplayLink|\bCADisplayLink|\bdisplayLink\(|\bFSEventStreamCreate\(|\bmakeFileSystemObjectSource\b"
                     r"|\bDirectoryWatcher\(|\bFileWatcher\(|\.reload\(\)|\.reloadFromOrigin\(\)")
# The app's call of a guard, and the test that plays the endless case.
GUARDS = [
    ("App/Sources/Browser/BrowserPane+Watch.swift", "reloadGuard.changed(at:", "testReloadsThatSetThemselvesOffEnd"),
    ("App/Sources/Browser/BrowserPane+Watch.swift", "reloadGuard.catchUp(at:", "testTheEndOfALongBuildIsShown"),
    ("App/Sources/Browser/ResponsiveView.swift", "bounce.follows(", "testFramesThatRedirectEachOtherStop"),
    ("App/Sources/Browser/BrowserPane+LoadErrors.swift", "record.value.reloads(at:", "testAPageThatCrashesIsNotReloadedForEver"),
    ("App/Sources/Stall/ContextWatchRunner.swift", "ContextWatch.shouldCompact(", "testCompactionsThatDoNotHelpEnd"),
    ("App/Sources/Stall/ContextWatchRunner.swift", "ContextWatch.attempted(", "testCompactionsThatDoNotHelpEnd"),
    ("App/Sources/Stall/RecoveryRunner.swift", "Recovery.shouldAnswer(", "testCarryOnLinesInALongOutageEnd"),
    ("App/Sources/Stall/RecoveryRunner.swift", "Recovery.answered(", "testCarryOnLinesInALongOutageEnd"),
    ("App/Sources/Panes/ChatReplyField.swift", "ChatTableWidth.redraws(", "testAChatTableAndTheScrollBarEnd"),
    ("App/Sources/Schedule/PaneQueueRunner.swift", "queue.entered(id:", "testAQueuedLineIsTypedOnceHoweverOftenCmdsQuits"),
    ("App/Sources/Schedule/PaneQueueRunner.swift", "queue.endEntered(", "testAQueuedLineIsTypedOnceHoweverOftenCmdsQuits"),
    ("App/Sources/Workspace/AppController+AgentSessions.swift", "RestartNotes.tells(", "testAnAgentWhoseWorkRestartsCmdsIsNotToldForEver"),
    ("App/Sources/Workspace/AppController+AccountSwitch.swift", "ClaudeAccountSwitchTiming.quitStep(", "testAnAccountSwitchDoesNotWaitForEver"),
]


def code(text):
    """Without comment lines."""
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("//"))


def counted():
    found = {}
    for source in SOURCES:
        for path in sorted((ROOT / source).rglob("*.swift")):
            number = len(REPEATS.findall(code(path.read_text(encoding="utf-8"))))
            if number:
                found[path.relative_to(ROOT).as_posix()] = number
    return found


def ledger():
    rows = {}
    if LEDGER.exists():
        for line in LEDGER.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#"):
                path, number, note = line.split("\t", 2)
                rows[path] = (int(number), note)
    return rows


def main():
    found, listed, problems = counted(), ledger(), []
    if sys.argv[1:] == ["--update"]:
        lines = ["# File, places that act later or again, what they are (scripts/ci/repeats_check.py).",
                 "# \"before #1209\": not looked at one by one; look at it when the file's number changes."]
        for path, number in sorted(found.items()):
            old = listed.get(path)
            note = old[1] if old and old[0] >= number else "TODO: once, or the row of the design's table"
            lines.append(f"{path}\t{number}\t{note}")
        LEDGER.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return 0
    for path, number in sorted(found.items()):
        old, note = listed.get(path, (0, ""))
        if number > old:
            problems.append(f"{path}: {number} places act later or again, {old} are listed")
        elif note.startswith("TODO") or not note.strip():
            problems.append(f"{path}: its note in scripts/ci/repeats.tsv is not written")
    tests = "\n".join(code(p.read_text(encoding="utf-8")) for p in (ROOT / TESTS).glob("*.swift"))
    for path, call, test in GUARDS:
        file = ROOT / path
        if not file.exists() or call not in code(file.read_text(encoding="utf-8")):
            problems.append(f"{path}: no longer calls {call}…), the guard of a loop")
        if f"func {test}(" not in tests:
            problems.append(f"{TESTS}: {test} is gone, the test of a loop")
    for problem in problems:
        print(problem)
    if problems:
        print('\nSee docs/internals/architecture.md "Loops, repeats and limits": trigger, stop, re-entrancy, limit.')
        return 1
    print(f"{sum(found.values())} places in {len(found)} files as listed, {len(GUARDS)} guards in use and tested")
    return 0


if __name__ == "__main__":
    sys.exit(main())
