@testable import cmds_cli
import CmdsCore
import XCTest

final class RunCLITests: XCTestCase {
    private var folder = ""

    override func setUpWithError() throws {
        folder = NSTemporaryDirectory() + "cmds-run-\(UUID().uuidString)"
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    private func run(_ command: [String], timeout: Int? = nil, lines: Int = 15, match: String? = nil) throws -> RunReport {
        let log = try RunLog.create(in: folder)
        let end = ChildRun.run(command, output: log.handle, timeout: timeout)
        return try RunReport(end: end, seconds: 1.25, log: log, lines: lines, pattern: match.map { try NSRegularExpression(pattern: $0) })
    }

    func testAShortOutputIsPrintedWhole() throws {
        let report = try run(["sh", "-c", "echo out; echo err >&2; exit 3"])
        XCTAssertEqual(report.text, "out\nerr\nexit 3 · 1.2 s\n")
        XCTAssertEqual(report.end.exitCode, 3)
    }

    func testALongOutputIsCutToTheFailuresAndTheEnd() throws {
        let report = try run(["for i in $(seq 1 5000); do echo \"line $i some words\"; [ $i = 40 ] && echo 'x: error: broken'; done; exit 1"])
        XCTAssertLessThanOrEqual(report.text.utf8.count, RunReport.maxBytes)
        XCTAssertTrue(report.text.hasPrefix("exit 1 · "))
        XCTAssertTrue(report.text.contains("5001 lines"))
        XCTAssertTrue(report.text.contains("41: x: error: broken\n"))
        XCTAssertTrue(report.text.hasSuffix("5001: line 5000 some words\n"))
        XCTAssertEqual(try String(contentsOfFile: report.path, encoding: .utf8).split(separator: "\n").count, 5001)
    }

    func testLongLinesNeverPassTheLimitOrHideTheEnd() throws {
        let report = try run(["for i in $(seq 1 400); do printf 'error: %01000d\\n' $i; done; echo last; exit 1"], lines: 200)
        XCTAssertLessThanOrEqual(report.text.utf8.count, RunReport.maxBytes)
        XCTAssertTrue(report.text.hasSuffix("401: last\n"))
        XCTAssertTrue(report.text.contains("1: error: "))
    }

    /// The cause stands among the last lines, but they do not all fit.
    func testAFailureThatDoesNotFitIntoTheLastLinesIsStillShown() throws {
        let command = ["w=$(printf '%0290d' 0); for i in $(seq 1 100); do echo $w; done; echo 'error: THE CAUSE'; for i in $(seq 1 14); do echo $w; done; exit 1"]
        let report = try run(command)
        XCTAssertTrue(report.text.contains("101: error: THE CAUSE\n"))
        XCTAssertLessThanOrEqual(report.text.utf8.count, RunReport.maxBytes)
        XCTAssertTrue(encodeJSON(report.json, pretty: true).contains("error: THE CAUSE"))
        // Every match is in one of the two parts.
        XCTAssertTrue(try run(["seq 1 3000; echo 'error: near the end'; exit 1"]).text.contains("matching lines: 1, among the last lines\n"))
    }

    func testAMatchFarInALongLineCounts() throws {
        let report = try run(["printf '%0400d NEEDLE\\n' 0; seq 1 3000"], match: "NEEDLE")
        XCTAssertTrue(report.text.contains("matching lines: 1, the first:\n1: 000"))
        XCTAssertTrue(try run(["seq 1 3000"], match: "NEEDLE").text.contains("no matching lines\n"))
    }

    func testJSONIsCappedToo() throws {
        let report = try run(["for i in $(seq 1 400); do printf 'error: %01000d\\n' $i; done; exit 1"], lines: 200)
        XCTAssertLessThanOrEqual(encodeJSON(report.json, pretty: true).utf8.count, RunReport.maxBytes)
        let short = encodeJSON(try run(["seq 1 3000"], lines: 200).json, pretty: true)
        XCTAssertLessThanOrEqual(short.utf8.count, RunReport.maxBytes)
        XCTAssertTrue(short.contains("\"3000\""))
    }

    func testTheReportSurvivesTheRemovalOfItsFile() throws {
        let log = try RunLog.create(in: folder)
        let end = ChildRun.run(["sh", "-c", "echo result"], output: log.handle, timeout: nil)
        unlink(log.path)
        XCTAssertEqual(try RunReport(end: end, seconds: 0, log: log, lines: 15, pattern: nil).text, "result\nexit 0 · 0.0 s\n")
    }

    func testTheCommandHasNoTerminalAndIsTheLeaderOfItsSession() throws {
        let report = try run(["read x </dev/tty; echo \"status $?\"; ps -o stat= -p $$"], timeout: 10)
        XCTAssertEqual(report.end, .exited(0))
        let lines = try String(contentsOfFile: report.path, encoding: .utf8).split(separator: "\n").suffix(2)
        XCTAssertEqual(lines.first, "status 1")
        // "s": the leader of a session. Without one of its own, a test without a terminal would pass all the same.
        XCTAssertTrue(try XCTUnwrap(lines.last).contains("s"))
    }

    func testARunawayOutputIsStopped() throws {
        let log = try RunLog.create(in: folder)
        // head: an end of its own, should the limit fail.
        let end = ChildRun.run(["yes | head -c 200000000; sleep 20"], output: log.handle, timeout: 30, maxOutputBytes: 1_000_000)
        XCTAssertEqual(end, .tooMuchOutput)
        XCTAssertEqual(end.exitCode, 125)
    }

    func testTheTimeToCleanUpEndsWhenItPrintsTooMuch() throws {
        let log = try RunLog.create(in: folder)
        let started = Date()
        let end = ChildRun.run(["trap 'yes | head -c 200000000; sleep 20' TERM; sleep 20 & wait; wait"], output: log.handle, timeout: 1, maxOutputBytes: 1_000_000)
        XCTAssertEqual(end, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testTheTimeLimitLetsTheWholeGroupCleanUp() throws {
        let report = try run(["sh -c 'trap \"sleep 0.5; echo cleaned; exit\" TERM; while :; do sleep 0.1; done' & wait"], timeout: 1)
        XCTAssertEqual(report.end, .timedOut)
        XCTAssertTrue(try String(contentsOfFile: report.path, encoding: .utf8).contains("cleaned"))
    }

    func testASuccessShowsNoErrorLinesUnlessAsked() throws {
        let command = ["echo 'error: old'; seq 1 3000"]
        XCTAssertFalse(try run(command).text.contains("error: old"))
        XCTAssertTrue(try run(command, match: "^err").text.contains("matching lines: 1, the first:\n1: error: old\n"))
    }

    func testStatusesOfSignalsMissingCommandsAndTheTimeLimit() throws {
        XCTAssertEqual(try run(["sh", "-c", "kill -9 $$"]).end.exitCode, 137)
        let missing = try run(["cmds-no-such-command"])
        XCTAssertEqual(missing.end.exitCode, 127)
        XCTAssertTrue(missing.text.contains("cannot run cmds-no-such-command"))
        let started = Date()
        // The time limit also ends what the command started.
        let mark = "\(Int.random(in: 100_000...999_999))"
        let late = try run(["sleep \(mark) & echo $!; sleep \(mark)"], timeout: 1)
        XCTAssertEqual(late.end, .timedOut)
        XCTAssertEqual(late.end.exitCode, 124)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let child = try XCTUnwrap(Int32(String(contentsOfFile: late.path, encoding: .utf8).split(separator: "\n")[0]))
        let gone = expectation(description: "gone")
        DispatchQueue.global().async {
            for _ in 0..<50 where kill(child, 0) == 0 { usleep(20_000) }
            if kill(child, 0) != 0 { gone.fulfill() }
        }
        wait(for: [gone], timeout: 3)
    }

    func testACommandThatLeavesAServerBehindDoesNotHang() throws {
        let started = Date()
        let log = try RunLog.create(in: folder)
        var left = false
        let end = ChildRun.run(["sleep 20 & echo $!"], output: log.handle, timeout: nil, onLeftRunning: { left = true })
        let report = try RunReport(end: end, seconds: 0, log: log, lines: 15, pattern: nil, leftRunning: left)
        XCTAssertTrue(report.text.contains("still running"))
        ChildRun.run(["echo a | cat"], output: log.handle, timeout: nil, onLeftRunning: { XCTFail("nothing is left") })
        XCTAssertEqual(report.end, .exited(0))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        if let pid = Int32(report.whole?.split(separator: "\n").first ?? "") { kill(pid, SIGKILL) }
    }

    func testLogsArePrivateAndOldOnesGo() throws {
        let first = try RunLog.create(in: folder)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as? Int, 0o700)
        try "keep".write(toFile: folder + "/note.txt", atomically: true, encoding: .utf8)
        func logs() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".log") }.count }
        for _ in 0..<(RunLog.maxFiles + 5) { _ = try RunLog.create(in: folder) }
        XCTAssertEqual(try logs(), RunLog.maxFiles + 6, "none of the last hour goes")
        let later = Date().addingTimeInterval(RunLog.keptSeconds + 60)
        let inUse = try RunLog.create(in: folder, now: later)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path), "a run has it open")
        XCTAssertEqual(try logs(), RunLog.maxFiles + 1, "the first is open and counts beside the newest")
        _ = inUse
        withExtendedLifetime((first, inUse)) {}
    }

    func testTheSizeOfAllLogsCountsOnlyWhatIsKept() throws {
        _ = try RunLog.create(in: folder)
        try "keep".write(toFile: folder + "/note.txt", atomically: true, encoding: .utf8)
        func add(_ name: String, size: Int, age: TimeInterval) throws {
            try Data(count: size).write(to: URL(fileURLWithPath: "\(folder)/\(name).log"))
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: "\(folder)/\(name).log")
        }
        try add("huge", size: 100, age: 7200)
        try add("small", size: 5, age: 7300)
        try add("old", size: 1, age: Double(RunLog.maxDays + 1) * 86400)
        RunLog.prune(folder, now: Date(), maxTotalBytes: 10)
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: "\(folder)/\(name).log") }
        XCTAssertFalse(exists("huge"))
        XCTAssertTrue(exists("small"))
        XCTAssertFalse(exists("old"))
        try add("recent", size: 20, age: 60)
        try add("recentToo", size: 20, age: 120)
        RunLog.prune(folder, now: Date(), maxTotalBytes: 10, maxRecentBytes: 30)
        XCTAssertTrue(exists("recent"))
        XCTAssertFalse(exists("recentToo"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder + "/note.txt"))
        let link = folder + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder)
        defer { try? FileManager.default.removeItem(atPath: link) }
        XCTAssertThrowsError(try RunLog.create(in: link))
    }
}
