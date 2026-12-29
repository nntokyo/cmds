@testable import CmdsCore
import XCTest

final class CheckRunTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func command(_ code: Int?, at seconds: TimeInterval, exited: Bool? = nil) -> FinishedCommand {
        FinishedCommand(seq: 1, exitCode: code, seconds: 2, finishedAt: start + seconds, shellExited: exited)
    }

    func testCommand() throws {
        XCTAssertEqual(try CheckRun.command("  npm test && echo ok \n"), "npm test && echo ok")
        XCTAssertNil(try CheckRun.command(" \n"))
        XCTAssertThrowsError(try CheckRun.command("npm test\nrm x")) { XCTAssertEqual($0 as? PaneQueue.Problem, .shellLineBreak) }
        XCTAssertThrowsError(try CheckRun.command("npm\u{1B}[A")) { XCTAssertEqual($0 as? PaneQueue.Problem, .controlCharacters) }
    }

    func testResultOfARun() {
        var run = CheckRun.typed(.delivered, at: start, last: command(1, at: -5))
        XCTAssertEqual(run, .running(since: start), "the command before says nothing")
        XCTAssertTrue(run.isActive)
        XCTAssertEqual(run.finished(command(1, at: -1)), run)
        run = run.finished(command(0, at: 3))
        XCTAssertEqual(run, .passed(seconds: 2))
        XCTAssertFalse(run.isActive)
        XCTAssertEqual(run.finished(command(1, at: 9)), run, "what the person runs there later says nothing either")
        XCTAssertEqual(CheckRun.running(since: start).finished(command(3, at: 1)), .failed(exitCode: 3, seconds: 2))
        XCTAssertEqual(CheckRun.running(since: start).finished(command(nil, at: 1)), .noResult)
        XCTAssertEqual(CheckRun.running(since: start).finished(command(0, at: 1, exited: true)), .noResult)
        XCTAssertEqual(CheckRun.waiting.finished(command(0, at: 1)), .waiting)
    }

    func testTheNewerLineIsShown() {
        let run = CheckRun.passed(seconds: 1)
        XCTAssertTrue(run.isShown(since: start, notice: nil, asks: false))
        XCTAssertTrue(run.isShown(since: start, notice: start - 1, asks: false))
        XCTAssertFalse(run.isShown(since: start, notice: start + 1, asks: false))
        XCTAssertFalse(run.isShown(since: start, notice: start - 1, asks: true), "a question waits for the person")
        XCTAssertTrue(run.isShown(since: start, notice: nil, asks: true))
    }

    func testTypingThatEnded() {
        XCTAssertEqual(CheckRun.typed(.delivered, at: start, last: command(1, at: 0.1)), .failed(exitCode: 1, seconds: 2), "over before its typing was told")
        XCTAssertEqual(CheckRun.typed(.unconfirmed, at: start, last: nil), .running(since: start))
        XCTAssertEqual(CheckRun.typed(.failed, at: nil, last: command(0, at: 1)), .notRun, "pasted, not sent")
        XCTAssertEqual(CheckRun.typed(.failed, at: start, last: command(0, at: 1)), .notRun)
        XCTAssertEqual(CheckRun.typed(.cancelled, at: nil, last: nil), .notRun)
    }

    /// An agent in front, a half-typed line, the last run still going on: the queue's rules for a shell command hold it, and nothing is typed.
    func testNothingIsTypedUnlessThePromptIsEmpty() {
        func step(_ change: (inout ScheduleRunTiming.Observation) -> Void) -> PaneQueueTiming.Step {
            var seen = ScheduleRunTiming.Observation()
            (seen.foreground, seen.atEmptyPrompt, seen.screenUnchangedFor, seen.ownShell, seen.shellIntegration) = (.shell, true, 1, true, true)
            seen.shellPrompt = ShellPromptState(atPrompt: true, inInput: true, inputCells: 0)
            change(&seen)
            return PaneQueueTiming.step(phase: .waiting, observation: seen, elapsed: 60, shell: true)
        }
        XCTAssertEqual(step { _ in }, .paste)
        for change: (inout ScheduleRunTiming.Observation) -> Void in [
            { $0.foreground = .agent; $0.agent = .claude },
            { $0.shellPrompt = ShellPromptState(atPrompt: true, inInput: true, inputCells: 3) },
            { $0.foreground = .other },
            { $0.shellPrompt = ShellPromptState(atPrompt: false, inInput: false, inputCells: 0) },
        ] {
            guard case .hold = step(change) else { return XCTFail("\(step(change))") }
        }
    }

    /// Only the app's own editor sets the command: no method, CLI command or MCP tool names it.
    func testOnlyTheAppSetsTheCommand() throws {
        let top = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var users: Set<String> = []
        for folder in ["App/Sources", "Packages/CmdsCore/Sources"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: top.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                if text.range(of: "checkCommand|check_command|runCheck\\(|debug\\.check\"", options: .regularExpression) != nil { users.insert(file.lastPathComponent) }
            }
        }
        // The Debug build's test method is the one exception; the session file and its restore keep it.
        XCTAssertEqual(users, ["AppController+Check.swift", "AppController.swift", "SessionStore.swift", "Workspace.swift", "APIServer+Debug.swift", "CommandRouter.swift", "MainMenu.swift"])
    }
}
