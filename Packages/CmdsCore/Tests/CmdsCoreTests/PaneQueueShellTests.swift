import XCTest
@testable import CmdsCore

/// #841: shell commands kept for terminal panes.
final class PaneQueueShellTests: XCTestCase {
    private func shellAtPrompt() -> ScheduleRunTiming.Observation {
        var o = ScheduleRunTiming.Observation()
        o.foreground = .shell
        o.atEmptyPrompt = true
        o.screenUnchangedFor = 1
        return o
    }

    func testOnlyOneLineCommands() throws {
        XCTAssertNil(PaneQueue.shellProblem(of: "npm test -- --watch=false"))
        XCTAssertEqual(PaneQueue.shellProblem(of: "ls\nrm -rf x"), .shellLineBreak)
        XCTAssertEqual(PaneQueue.shellProblem(of: "a\rb"), .shellLineBreak)
        XCTAssertEqual(PaneQueue.shellProblem(of: "a\tb"), .shellLineBreak)
        XCTAssertEqual(PaneQueue.shellProblem(of: "echo \u{1B}[31m"), .controlCharacters)
        XCTAssertEqual(PaneQueue.shellProblem(of: "   "), .emptyText)
        XCTAssertEqual(PaneQueue.shellProblem(of: String(repeating: "a", count: 2_001)), .shellTooLong)
        var queue = PaneQueue()
        let item = try queue.add(text: "make", paneTag: "t1", shell: true, now: Date())
        XCTAssertTrue(item.isShellCommand)
        XCTAssertThrowsError(try queue.add(text: "a\nb", paneTag: "t1", shell: true, now: Date()))
        XCTAssertFalse(try queue.add(text: "hello", paneTag: "t1", now: Date()).isShellCommand)
    }

    func testOldFilesReadAsInstructions() throws {
        let json = #"{"id":"q1","paneTag":"t1","text":"hi","createdAt":"2026-12-17T00:00:00Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertFalse(try decoder.decode(PaneQueue.Item.self, from: Data(json.utf8)).isShellCommand)
    }

    func testTypedOnlyAtASettledEmptyPrompt() {
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: shellAtPrompt(), elapsed: 0, shell: true), .paste)
        var o = shellAtPrompt()
        o.screenUnchangedFor = 0.1
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.notAtPrompt))
        o = shellAtPrompt()
        o.atEmptyPrompt = false
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.notAtPrompt))
        o = shellAtPrompt()
        o.agentOnTerminal = true
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.agentInPane))
        o = shellAtPrompt()
        o.foreground = .agent
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.agentInPane))
        o = shellAtPrompt()
        o.foreground = .other
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.otherProgram))
        o = shellAtPrompt()
        o.foreground = .unknown
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.notAtPrompt))
        for flag in [\ScheduleRunTiming.Observation.otherInputInProgress, \.accountSwitchInProgress, \.resumeQueued] {
            o = shellAtPrompt()
            o[keyPath: flag] = true
            XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.otherInput))
        }
        o = shellAtPrompt()
        o.paneExists = false
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.paneNotFound))
    }

    func testAnInstructionNeverGoesIntoAShell() {
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: shellAtPrompt(), elapsed: 0), .hold(.agentNotRunning))
    }

    func testReturnAndConfirmation() {
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: shellAtPrompt(), elapsed: 0.1, shell: true), .wait)
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: shellAtPrompt(), elapsed: 0.5, shell: true), .enter)
        var o = shellAtPrompt()
        o.foreground = .agent
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 0.5, shell: true), .end(.failed))
        o = shellAtPrompt()
        o.shellCommandSeen = true
        XCTAssertEqual(PaneQueueTiming.step(phase: .confirming, observation: o, elapsed: 1, shell: true), .end(.delivered))
        o = shellAtPrompt()
        o.foreground = .other
        XCTAssertEqual(PaneQueueTiming.step(phase: .confirming, observation: o, elapsed: 1, shell: true), .end(.delivered))
        XCTAssertEqual(PaneQueueTiming.step(phase: .confirming, observation: shellAtPrompt(), elapsed: 1, shell: true), .wait)
        XCTAssertEqual(PaneQueueTiming.step(phase: .confirming, observation: shellAtPrompt(), elapsed: 21, shell: true), .end(.unconfirmed))
    }

    func testPromptLineCheck() {
        // The cursor sits after the command; a suggestion drawn after it does not count.
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["out", "~/x % make test  [suggest]"], cursorRow: 1, cursorCol: 15,
                                                    command: "make test"), .matches)
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["~/x % "], cursorRow: 0, cursorCol: 6, command: "make"), .empty)
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["~/x % maek"], cursorRow: 0, cursorCol: 10, command: "make"), .differs)
        // Wrapped over two rows of 10 cells.
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["$ echo abc", "defgh"], cursorRow: 1, cursorCol: 5,
                                                    command: "echo abcdefgh"), .matches)
        // Wide characters take two cells.
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["$ echo 日本"], cursorRow: 0, cursorCol: 11, command: "echo 日本"), .matches)
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["$ make"], cursorRow: 3, cursorCol: 0, command: "make"), .differs)
        // An earlier run of the same command above a bare prompt is not this paste.
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["$ make", "$ "], cursorRow: 1, cursorCol: 2, command: "make"), .empty)
    }
}
