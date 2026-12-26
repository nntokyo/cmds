import Foundation
import XCTest
@testable import CmdsCore

/// When a hung main thread is sampled.
final class HangWatchdogPolicyTests: XCTestCase {
    func testOneSamplePerHangAndNotTooOften() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(HangWatchdogPolicy.shouldRecord(blockedFor: 29, recordedThisHang: false, lastRecordAt: nil, now: now))
        XCTAssertTrue(HangWatchdogPolicy.shouldRecord(blockedFor: 30, recordedThisHang: false, lastRecordAt: nil, now: now))
        XCTAssertFalse(HangWatchdogPolicy.shouldRecord(blockedFor: 600, recordedThisHang: true, lastRecordAt: nil, now: now))
        XCTAssertFalse(HangWatchdogPolicy.shouldRecord(blockedFor: 40, recordedThisHang: false,
                                                       lastRecordAt: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(HangWatchdogPolicy.shouldRecord(blockedFor: 40, recordedThisHang: false,
                                                      lastRecordAt: now.addingTimeInterval(-601), now: now))
    }

    func testFilesAndLog() {
        let date = Date(timeIntervalSince1970: 1_794_000_000)
        XCTAssertEqual(HangWatchdogPolicy.fileName(at: date, timeZone: TimeZone(identifier: "Asia/Tokyo")!), "hang-20261107-062000.txt")
        XCTAssertEqual(HangWatchdogPolicy.stallFileName(at: date, timeZone: TimeZone(identifier: "Asia/Tokyo")!), "stall-20261107-062000.txt")
        // Short stalls never push out the sample of a hang (#1353).
        let names = (1...7).map { "hang-2026111\($0)-000000.txt" } + (1...6).map { "stall-2026121\($0)-000000.txt" } + ["hangs.log", "notes.txt"]
        XCTAssertEqual(HangWatchdogPolicy.filesToDelete(names),
                       ["hang-20261111-000000.txt", "hang-20261112-000000.txt", "stall-20261211-000000.txt"])
        XCTAssertTrue(HangWatchdogPolicy.logLine(startedAt: date, file: "hang-x.txt").hasSuffix("\tnot over\thang-x.txt\n"))
    }

    func testAStallIsSampledFromFiveSeconds() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func sampled(_ blocked: TimeInterval, done: Bool = false, last: TimeInterval? = nil) -> Bool {
            HangWatchdogPolicy.shouldSampleStall(blockedFor: blocked, sampledThisHang: done, lastSampleAt: last.map { now.addingTimeInterval(-$0) }, now: now)
        }
        XCTAssertFalse(sampled(4.9))
        XCTAssertTrue(sampled(5))
        XCTAssertFalse(sampled(6, done: true))
        XCTAssertFalse(sampled(6, last: 599))
        XCTAssertTrue(sampled(6, last: 600))
        // A hang is recorded all the same, however lately a stall was sampled.
        XCTAssertTrue(HangWatchdogPolicy.shouldRecord(blockedFor: 30, recordedThisHang: false, lastRecordAt: nil, now: now))
    }
}
