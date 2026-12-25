import XCTest
@testable import CmdsCore

/// #841: shell commands kept for terminal panes.
final class PaneQueueShellTests: XCTestCase {
    private func shellAtPrompt() -> ScheduleRunTiming.Observation {
        var o = ScheduleRunTiming.Observation()
        o.foreground = .shell
        o.atEmptyPrompt = true
        o.screenUnchangedFor = 1
        o.ownShell = true
        o.shellIntegration = true
        o.shellPrompt = ShellPromptState(atPrompt: true, inInput: true, inputCells: 0)
        return o
    }

    /// The review's gaps: a script or root shell in front, a prompt-looking line that is output, text a person typed.
    func testOnlyAtTheOwnShellsReportedEmptyCommandLine() {
        var o = shellAtPrompt()
        o.ownShell = false
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.notOwnShell))
        o = shellAtPrompt()
        o.shellIntegration = false
        o.shellPrompt = ShellPromptState(atPrompt: false, inInput: false, inputCells: 0)
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.noShellIntegration))
        // A script's `read` after "Continue? >": the screen looks like a prompt, the shell reported output.
        o = shellAtPrompt()
        o.shellPrompt = ShellPromptState(atPrompt: false, inInput: false, inputCells: 0)
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.notAtPrompt))
        // Text a person typed, also left of a cursor moved back with Ctrl-A.
        o = shellAtPrompt()
        o.shellPrompt = ShellPromptState(atPrompt: true, inInput: true, inputCells: 5)
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.notAtPrompt))
        o = shellAtPrompt()
        o.shellPrompt = nil
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.notAtPrompt))
        // Typing: the shell must still be the own one, in its command line.
        o = shellAtPrompt()
        o.ownShell = false
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 0.5, shell: true), .end(.failed))
        o = shellAtPrompt()
        o.shellPrompt = ShellPromptState(atPrompt: false, inInput: false, inputCells: 0)
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 0.5, shell: true), .end(.failed))
    }

    /// Review of #841: keys or an input method's composition not on the screen yet; a prompt in any character.
    func testHoldsWhileAPersonTypesAndTrustsTheReportedPrompt() {
        var o = shellAtPrompt()
        o.personTyping = true
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.typedInput))
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 0.5, shell: true), .end(.failed))
        // A prompt ending in a character the screen heuristic does not know (`→ `): the shell reported it.
        o = shellAtPrompt()
        o.atEmptyPrompt = false
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .paste)
        o.screenUnchangedFor = 0.1
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0, shell: true), .hold(.notAtPrompt))
    }

    /// macOS is late to tell what runs there (#1311): between paste and Return the line waits, with an end.
    func testReturnWaitsOutALateLook() {
        var o = shellAtPrompt()
        o.foreground = .unknown
        o.ownShell = false
        o.shellPrompt = nil
        o.lateFor = 0
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 0.5, shell: true), .wait)
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 0.5), .wait)
        o.personTyping = true
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 0.5, shell: true), .end(.failed))
        o.personTyping = false
        o.lateFor = ScheduleRunTiming.lateWait
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 61, shell: true), .end(.failed))
        XCTAssertEqual(PaneQueueTiming.step(phase: .typing, observation: o, elapsed: 61), .end(.failed))
        // Before the paste a queued line is held, however long.
        XCTAssertEqual(PaneQueueTiming.step(phase: .waiting, observation: o, elapsed: 0), .hold(.otherProgram))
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

    /// A shell command is saved under `command`, so cmds before #841 (which needs `text`) cannot read the file and
    /// never types it into an agent; this version reads both.
    func testShellCommandsAreSavedApart() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let shell = PaneQueue.Item(id: "q1", paneTag: "t1", text: "make", createdAt: Date(timeIntervalSince1970: 0), shell: true)
        let json = try JSONSerialization.jsonObject(with: encoder.encode(shell)) as? [String: Any]
        XCTAssertEqual(json?["command"] as? String, "make")
        XCTAssertNil(json?["text"])
        XCTAssertEqual(try decoder.decode(PaneQueue.Item.self, from: encoder.encode(shell)), shell)
        let instruction = PaneQueue.Item(id: "q2", paneTag: "t1", text: "hi", createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual((try JSONSerialization.jsonObject(with: encoder.encode(instruction)) as? [String: Any])?["text"] as? String, "hi")
        XCTAssertEqual(try decoder.decode(PaneQueue.Item.self, from: encoder.encode(instruction)), instruction)
        struct Before841: Decodable { var id: String; var paneTag: String; var text: String; var createdAt: Date }
        XCTAssertThrowsError(try decoder.decode(Before841.self, from: encoder.encode(shell)))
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

    func testPromptLineCheckIgnoresBlanks() {
        // A space at the wrap column is dropped from the screen's row; a trailing space is not drawn.
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["$ echo abc", "def"], cursorRow: 1, cursorCol: 3,
                                                    command: "echo abc def"), .matches)
        XCTAssertEqual(PaneReadiness.shellLineCheck(rows: ["$ make"], cursorRow: 0, cursorCol: 6, command: "make "), .matches)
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
