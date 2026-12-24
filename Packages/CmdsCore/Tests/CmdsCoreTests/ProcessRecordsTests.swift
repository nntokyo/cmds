#if os(macOS)
import Darwin
import XCTest
@testable import CmdsCore

final class ProcessRecordsTests: XCTestCase {
    private let records = ProcessRecords(limit: 5)

    func testItsOwnRecord() throws {
        guard case .found(let own) = records.program(getpid()) else { return XCTFail("no record of this process") }
        XCTAssertEqual(own.pid, getpid())
        XCTAssertEqual(own.parent, getppid())
        XCTAssertEqual(own.group, getpgrp())
        XCTAssertFalse(own.isZombie)
        XCTAssertLessThan(own.startedAt, Date())
        XCTAssertEqual(records.program(-1), .none)
        XCTAssertEqual(records.program(99_999_999), .none)
        XCTAssertEqual(records.onTerminal(ProcessRecord.noTerminal), [])
    }

    /// `launchd` runs as root: its record is told too.
    func testAnotherUsersProgram() {
        guard case .found(let launchd) = records.program(1) else { return XCTFail("no record of launchd") }
        XCTAssertEqual(launchd.name, "launchd")
    }

    /// Everything on a terminal in one answer, the same records as asked one by one; nothing of other terminals.
    func testProgramsOnATerminal() throws {
        // `script` gives its command a terminal of its own.
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", "/bin/sh", "-c", "sleep 30 & echo pids $$ $!; wait"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        var said = ""
        while !said.contains("\n"), case let data = out.fileHandleForReading.availableData, !data.isEmpty { said += String(decoding: data, as: UTF8.self) }
        let pids = said.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        defer { pids.forEach { kill($0, SIGTERM) } }
        XCTAssertEqual(pids.count, 2, said)
        guard case .found(let shell) = records.program(pids[0]) else { return XCTFail("no record of the shell") }
        XCTAssertNotEqual(shell.tty, ProcessRecord.noTerminal)
        let there = try XCTUnwrap(records.onTerminal(shell.tty))
        XCTAssertEqual(Set(there.map(\.pid)), Set(pids))
        for record in there { XCTAssertEqual(records.program(record.pid), .found(record)) }
    }

    /// macOS does not answer: the main thread goes on after the limit, and late is not "none".
    @MainActor
    func testLateIsNotNone() {
        let release = DispatchSemaphore(value: 0)
        let slow = ProcessRecords(limit: 0.2) { _ in release.wait(); release.signal(); return [] }
        let start = Date()
        XCTAssertEqual(slow.program(1), .late)
        XCTAssertNil(slow.onTerminal(1))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        release.signal()
        let deadline = Date().addingTimeInterval(5)
        while slow.program(1) == .late, Date() < deadline { usleep(1000) }
        XCTAssertEqual(slow.program(1), .none)
    }

    /// No answer at all (an error) counts as late.
    func testAnErrorIsLate() {
        let failing = ProcessRecords(limit: 5) { _ in nil }
        XCTAssertEqual(failing.program(1), .late)
        XCTAssertNil(failing.onTerminal(1))
    }

    /// Another thread waits as long as macOS takes.
    func testAnotherThreadWaits() {
        let slow = ProcessRecords(limit: 0.01) { _ in Thread.sleep(forTimeInterval: 0.2); return [] }
        let done = expectation(description: "answered")
        DispatchQueue.global().async {
            XCTAssertEqual(slow.program(1), .none)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
    }
}
#endif
