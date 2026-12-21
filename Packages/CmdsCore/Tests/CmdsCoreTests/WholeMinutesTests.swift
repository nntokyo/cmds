import CmdsCore
import Foundation
import XCTest

/// The dashboard's times in whole minutes (#1156).
final class WholeMinutesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testSinceRoundsDown() {
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now, now: now), 0)
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now.addingTimeInterval(-2), now: now), 0)
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now.addingTimeInterval(-59), now: now), 0)
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now.addingTimeInterval(-60), now: now), 1)
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now.addingTimeInterval(-119), now: now), 1)
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now.addingTimeInterval(-65 * 60), now: now), 65)
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now.addingTimeInterval(-(65 * 60 + 59)), now: now), 65)
    }

    func testSinceClampsAFutureDate() {
        // A date read a moment after `now` (another read): never a time the other way round.
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now.addingTimeInterval(2), now: now), 0)
        XCTAssertEqual(AgentFormat.wholeMinutes(since: now.addingTimeInterval(600), now: now), 0)
    }

    func testUntilRoundsUp() {
        XCTAssertEqual(AgentFormat.wholeMinutes(until: now.addingTimeInterval(30), now: now), 0)
        XCTAssertEqual(AgentFormat.wholeMinutes(until: now.addingTimeInterval(59), now: now), 0)
        XCTAssertEqual(AgentFormat.wholeMinutes(until: now.addingTimeInterval(60), now: now), 1)
        XCTAssertEqual(AgentFormat.wholeMinutes(until: now.addingTimeInterval(61), now: now), 2)
        XCTAssertEqual(AgentFormat.wholeMinutes(until: now.addingTimeInterval(65 * 60), now: now), 65)
        XCTAssertEqual(AgentFormat.wholeMinutes(until: now.addingTimeInterval(64 * 60 + 1), now: now), 65)
    }

    func testUntilClampsAPastDate() {
        XCTAssertEqual(AgentFormat.wholeMinutes(until: now.addingTimeInterval(-1), now: now), 0)
        XCTAssertEqual(AgentFormat.wholeMinutes(until: now.addingTimeInterval(-3600), now: now), 0)
    }

    func testNotANumber() {
        for bad in [Date(timeIntervalSinceReferenceDate: .nan), Date(timeIntervalSinceReferenceDate: .infinity),
                    Date(timeIntervalSinceReferenceDate: -.infinity)] {
            XCTAssertEqual(AgentFormat.wholeMinutes(since: bad, now: now), 0)
            XCTAssertEqual(AgentFormat.wholeMinutes(until: bad, now: now), 0)
        }
        // Far off: capped, never a trap converting to Int.
        XCTAssertEqual(AgentFormat.wholeMinutes(since: .distantPast, now: now), 1_000_000_000)
        XCTAssertEqual(AgentFormat.wholeMinutes(until: .distantFuture, now: now), 1_000_000_000)
    }
}
