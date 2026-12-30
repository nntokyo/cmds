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
        let end = try ChildRun.run(command, output: log.handle, timeout: timeout)
        return try RunReport(end: end, seconds: 1.25, path: log.path, lines: lines, pattern: match.map { try NSRegularExpression(pattern: $0) })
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

    func testASuccessShowsNoErrorLinesUnlessAsked() throws {
        let command = ["echo 'error: old'; seq 1 3000"]
        XCTAssertFalse(try run(command).text.contains("error: old"))
        XCTAssertTrue(try run(command, match: "^err").text.contains("matching lines (1 of 1):\n1: error: old\n"))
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
        let report = try run(["sleep 20 & echo $!"])
        XCTAssertEqual(report.end, .exited(0))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        if let pid = Int32(report.whole?.split(separator: "\n").first ?? "") { kill(pid, SIGKILL) }
    }

    func testLogsArePrivateAndOldOnesGo() throws {
        let first = try RunLog.create(in: folder)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as? Int, 0o700)
        try "keep".write(toFile: folder + "/note.txt", atomically: true, encoding: .utf8)
        for _ in 0..<(RunLog.maxFiles + 5) { _ = try RunLog.create(in: folder) }
        func logs() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".log") }.count }
        XCTAssertEqual(try logs(), RunLog.maxFiles)
        _ = try RunLog.create(in: folder, now: Date().addingTimeInterval(Double(RunLog.maxDays + 1) * 86400))
        XCTAssertEqual(try logs(), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder + "/note.txt"))
        RunLog.prune(folder, now: Date(), maxTotalBytes: 10)
        XCTAssertEqual(try logs(), 1)
        try Data(count: 11).write(to: URL(fileURLWithPath: folder + "/big.log"))
        RunLog.prune(folder, now: Date(), maxTotalBytes: 10)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/big.log"))
        let link = folder + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder)
        defer { try? FileManager.default.removeItem(atPath: link) }
        XCTAssertThrowsError(try RunLog.create(in: link))
    }
}
