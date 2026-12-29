#!/usr/bin/env python3
"""Keeps loops without an end out (docs/internals/architecture.md "Loops, repeats and limits", #1209).

1. Code that acts later or again (timers, delays, file watches, automatic reloads) is counted per file and compared with
   scripts/ci/repeats.tsv. A number that differs fails: answer the four questions (trigger, stop, re-entrancy, limit), add the
   answer to the design's table when it can repeat, then run this script with --update and write in the file's note what
   it is ("once: …" or the table's row).
2. No page of a browser pane loads before the sign-ins kept over a restart are back (#1314): the browser's sources make
   `PaneWebView`, never a plain `WKWebView`.
3. No AppleScript runs inside cmds: it runs on the main thread, and its password dialog stopped every pane (#1360).
4. Each guard is still called by the app and still has its test, so a loop cannot come back by a guard being left out.

Usage: repeats_check.py [--update]
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
LEDGER = ROOT / "scripts/ci/repeats.tsv"
TESTS = "Packages/CmdsCore/Tests/CmdsCoreTests/"
SOURCES = ["App/Sources", "iOS/Sources", "Widget", "Shared", "App/WakeHelper", "App/WakeHelperShared",
           "Packages/CmdsCore/Sources", "Packages/CmdsSSH/Sources"]
REPEATS = re.compile(r"\bTimer(?:\.init)?\(|\bscheduledTimer\b|\bTimer\.publish\b|\.asyncAfter\(|\bTask(?:<Never, ?Never>)?\.sleep\b|\bThread\.sleep\b|\bu?sleep\(|\bclock\.sleep\b|\bafterDelay:|\bTimelineView\(|\bmakeTimerSource\b"
                     r"|\bCVDisplayLink|\bCADisplayLink|\bdisplayLink\(|\bFSEventStreamCreate\(|\bmakeFileSystemObjectSource\b"
                     r"|\bDirectoryWatcher\(|\bFileWatcher\("
                     r"|\brepeatCount = \.infinity\b|\brepeatForever\b|\bAVAudioEngineConfigurationChange\b|\.debounce\(|\.throttle\(")
IN_PROCESS_SCRIPT = re.compile(r"\b(?:NSAppleScript|OSAScript)\b|\bimport (?:OSAKit|AppleScriptKit)\b")
# A web page loaded again (elsewhere `reload()` is mostly a list drawn again).
PAGES = re.compile(r"(?<!func )\breload(?:All|Ended|ForWatch|FromOrigin)?\(\)|\b[wW]ebView\.load\(")
PAGE_FILES = re.compile(r"/Browser/|WebPageView")
# The app's call of a guard, and the test that plays the endless case.
GUARDS = [
    ("App/Sources/Browser/BrowserPane+Watch.swift", "reloadGuard.changed(at:", "testReloadsThatSetThemselvesOffEnd"),
    ("App/Sources/Browser/BrowserPane+Watch.swift", "reloadGuard.catchUp(at:", "testTheEndOfALongBuildIsShown"),
    ("App/Sources/Browser/ResponsiveView.swift", "bounce.follows(", "testFramesThatRedirectEachOtherStop"),
    ("App/Sources/Browser/BrowserPane+LoadErrors.swift", "record.value.reloads(at:", "testAPageThatCrashesIsNotReloadedForEver"),
    ("App/Sources/Devices/DeviceService.swift", "failedShutdowns.triesAgain(", "testADeviceThatCannotBeShutDownIsLeftAlone"),
    ("App/Sources/Devices/DeviceService.swift", "self.shutdown(id, used: false)", "testADeviceThatCannotBeShutDownIsLeftAlone"),
    ("App/Sources/Browser/BrowserPageDelegate.swift", "rule.opens()", "testAPageThatOpensItselfStops"),
    ("App/Sources/Assistant/AssistantListener.swift", "guard restarts.allow(at:", "testAMicrophoneThatKeepsStoppingIsNotRestartedForEver"),
    ("Packages/CmdsCore/Sources/CmdsCore/Files/S3/S3Client.swift", "pages.next(after:", "testAListThatNeverEndsStops"),
    ("Packages/CmdsCore/Sources/CmdsCore/VT/VTScreenRenderer.swift", "guard let time else { return }", "testAnAnimationPlaysAndEnds"),
    ("App/Sources/Stall/ContextWatchRunner.swift", "ContextWatch.shouldCompact(", "testCompactionsThatDoNotHelpEnd"),
    ("App/Sources/Stall/ContextWatchRunner.swift", "ContextWatch.attempted(", "testCompactionsThatDoNotHelpEnd"),
    ("App/Sources/Stall/RecoveryRunner.swift", "Recovery.shouldAnswer(", "testCarryOnLinesInALongOutageEnd"),
    ("App/Sources/Stall/RecoveryRunner.swift", "Recovery.answered(", "testCarryOnLinesInALongOutageEnd"),
    ("App/Sources/Panes/ChatReplyField.swift", "ChatTableWidth.redraws(", "testAChatTableAndTheScrollBarEnd"),
    ("App/Sources/Schedule/PaneQueueRunner.swift", "queue.entered(id:", "testAQueuedLineIsTypedOnceHoweverOftenCmdsQuits"),
    ("App/Sources/Schedule/PaneQueueRunner.swift", "queue.endEntered(", "testAQueuedLineIsTypedOnceHoweverOftenCmdsQuits"),
    ("App/Sources/Workspace/AppController+AgentSessions.swift", "restartNotes.tell(", "testAnAgentWhoseWorkRestartsCmdsIsNotToldForEver"),
    ("App/Sources/Workspace/AppController+AgentSessions.swift", "RestartNotes(inARow: entry.restartNotes", "testAnAgentWhoseWorkRestartsCmdsIsNotToldForEver"),
    ("App/Sources/Workspace/AppController.swift", "restartNotes: pane.restartNotes.inARow", "testAnAgentWhoseWorkRestartsCmdsIsNotToldForEver"),
    ("App/Sources/Workspace/AppController+ShellRestart.swift", "shellRestarts.resumes(at:", "testAShellCutOffAgainAndAgainIsNotResumedForEver"),
    ("App/Sources/Workspace/AppController+Accounts.swift", "pane.seenLimitLines.look(at:", "testAnOldLimitLineOnScreenIsNoNewLimit"),
    ("App/Sources/Workspace/AppController+Accounts.swift", "guard pane.seenLimitLines.isNew(", "testAnOldLimitLineOnScreenIsNoNewLimit"),
    ("App/Sources/Workspace/AppController+AccountSwitch.swift", "ClaudeAccountSwitchTiming.quitStep(", "testAnAccountSwitchDoesNotWaitForEver"),
]


def code(text):
    """Without // comments (not the // of an address)."""
    return "\n".join(re.sub(r"(?<![:\"])//.*$", "", line) for line in text.splitlines())


def counted():
    found = {}
    for source in SOURCES:
        for path in sorted((ROOT / source).rglob("*.swift")):
            text = code(path.read_text(encoding="utf-8"))
            number = len(REPEATS.findall(text))
            if PAGE_FILES.search(path.as_posix()):
                number += len(PAGES.findall(text))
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
    if sys.argv[1:] not in ([], ["--update"]):
        print(__doc__)
        return 2
    if sys.argv[1:]:
        lines = ["# File, places that act later or again, what they are (scripts/ci/repeats_check.py).",
                 "# Each was looked at (#1209, #1229): what starts it, what ends it. Look again when a file's number changes."]
        for path, number in sorted(found.items()):
            old = listed.get(path)
            note = old[1] if old and old[0] == number else "TODO: once, or the row of the design's table"
            lines.append(f"{path}\t{number}\t{note}")
        LEDGER.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return 0
    for path in sorted(listed.keys() - found.keys()):
        problems.append(f"{path}: listed, but nothing there acts later or again")
    for path, number in sorted(found.items()):
        old, note = listed.get(path, (0, ""))
        if number != old:
            problems.append(f"{path}: {number} places act later or again, {old} are listed")
        elif note.startswith("TODO") or not note.strip():
            problems.append(f"{path}: its note in scripts/ci/repeats.tsv is not written")
    for path in sorted((ROOT / "App/Sources/Browser").rglob("*.swift")):
        if re.search(r"\bWKWebView(?:\.init)?\(", code(path.read_text(encoding="utf-8"))):
            problems.append(f"{path.relative_to(ROOT)}: makes a WKWebView; use PaneWebView, which waits for the kept sign-ins (#1314)")
    for source in SOURCES:
        for path in sorted((ROOT / source).rglob("*.swift")):
            if IN_PROCESS_SCRIPT.search(code(path.read_text(encoding="utf-8"))):
                problems.append(f"{path.relative_to(ROOT)}: runs an AppleScript inside cmds, which stops the window until it ends; use AdministratorScript, a process of its own (#1360)")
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
