#if os(macOS)
import Foundation
import XCTest
@testable import CmdsCore

/// Short commands run by `/bin/sh` (no files touched).
final class CommandOutputTests: XCTestCase {
    private func sh(_ script: String, timeout: TimeInterval = 5, drainTimeout: TimeInterval = 2) -> Data? {
        CommandOutput.run("/bin/sh", ["-c", script], timeout: timeout, drainTimeout: drainTimeout)
    }

    func testStdoutOfASuccessfulRun() {
        XCTAssertEqual(sh("printf 'a\\0b'"), Data("a\0b".utf8))
        XCTAssertEqual(sh("true"), Data())
    }

    func testOutputLargerThanThePipeBuffer() {
        // 1 MB: blocks unless read while it runs.
        XCTAssertEqual(sh("head -c 1048576 /dev/zero")?.count, 1_048_576)
    }

    func testFailureAndMissingExecutable() {
        XCTAssertNil(sh("echo partial; exit 3"))
        XCTAssertNil(CommandOutput.run("/nonexistent/tool", [], timeout: 1))
    }

    // MARK: outcome

    private func outcome(_ script: String, timeout: TimeInterval = 5, max: Int? = nil,
                         cancellation: CommandOutput.Cancellation? = nil) -> CommandOutput.Outcome {
        CommandOutput.outcome("/bin/sh", ["-c", script], timeout: timeout, maxOutputBytes: max, cancellation: cancellation)
    }

    func testOutcomeOfAFinishedRun() {
        guard case .finished(let completion) = outcome("echo out; echo err >&2; exit 4") else { return XCTFail() }
        XCTAssertEqual(completion.status, 4)
        XCTAssertEqual(completion.stdout, Data("out\n".utf8))
        XCTAssertEqual(completion.stderr, Data("err\n".utf8))
        // Exactly at the limit is not too large.
        guard case .finished(let exact) = outcome("printf 12345", max: 5) else { return XCTFail() }
        XCTAssertEqual(exact.stdout, Data("12345".utf8))
    }

    func testOutcomeTellsNotStartedFromTooSlow() {
        guard case .notStarted = CommandOutput.outcome("/nonexistent/tool", [], timeout: 5) else { return XCTFail() }
        let start = Date()
        guard case .timedOut = outcome("sleep 30", timeout: 0.5) else { return XCTFail() }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testOutcomeStopsATooLargeAnswerAtOnce() {
        // Endless output: stopped when it passes the limit, not at the time limit.
        let start = Date()
        guard case .tooLarge(let read) = outcome("yes", timeout: 20, max: 100_000) else { return XCTFail() }
        XCTAssertEqual(read.count, 100_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testOutcomeCancelled() {
        let cancellation = CommandOutput.Cancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancellation.cancel() }
        let start = Date()
        guard case .cancelled = outcome("sleep 30", timeout: 20, cancellation: cancellation) else { return XCTFail() }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        // Cancelled before it starts: never run.
        let early = CommandOutput.Cancellation()
        early.cancel()
        guard case .cancelled = outcome("echo ran", cancellation: early) else { return XCTFail() }
    }

    func testTooSlowIsTerminated() {
        let start = Date()
        XCTAssertNil(sh("sleep 30", timeout: 0.5))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testAChildKeepingStdoutOpenDoesNotHang() {
        // The background sleep inherits stdout and keeps the pipe open after sh exits.
        let start = Date()
        let output = sh("echo done; sleep 4 &", drainTimeout: 0.5)
        XCTAssertEqual(output, Data("done\n".utf8))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "not held until the child exits")
    }

    func testEnvironment() {
        let output = CommandOutput.run("/bin/sh", ["-c", "printf %s \"$CMDS_TEST_VALUE\""],
                                       environment: ["CMDS_TEST_VALUE": "x y"], timeout: 5)
        XCTAssertEqual(output, Data("x y".utf8))
    }
}
#endif
