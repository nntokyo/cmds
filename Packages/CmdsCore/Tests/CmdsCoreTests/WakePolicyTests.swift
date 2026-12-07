import XCTest
@testable import CmdsCore

final class WakePolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }

    func testWakesTwoMinutesBeforeEachFiring() {
        let wakes = WakePolicy.wakeTimes(fireTimes: [at(60), at(30)], now: now)
        XCTAssertEqual(wakes, [at(28), at(58)])
    }

    func testSkipsFiringsTooSoonOrTooFar() {
        // 2.5 minutes ahead: the wake would be 30 s from now, the Mac is awake anyway.
        let wakes = WakePolicy.wakeTimes(fireTimes: [at(2.5), at(-10), at(9 * 24 * 60), at(10)], now: now)
        XCTAssertEqual(wakes, [at(8)])
    }

    func testFiringsCloserThanTheGapShareOneWake() {
        let wakes = WakePolicy.wakeTimes(fireTimes: [at(30), at(30.5), at(31), at(44), at(45)], now: now)
        XCTAssertEqual(wakes, [at(28), at(43)])
    }

    func testRoundsToWholeSecondsAndCaps() {
        let fires = (1...40).map { at(Double($0) * 20).addingTimeInterval(0.7) }
        let wakes = WakePolicy.wakeTimes(fireTimes: fires, now: now)
        XCTAssertEqual(wakes.count, WakePolicy.maxWakes)
        XCTAssertEqual(wakes.first, at(18))
        XCTAssertTrue(wakes.allSatisfy { $0.timeIntervalSince1970 == $0.timeIntervalSince1970.rounded() })
    }

    func testValidateAcceptsWakesAhead() throws {
        let dates = try WakePolicy.validate([at(30).timeIntervalSince1970 + 0.4, at(5).timeIntervalSince1970], now: now)
        XCTAssertEqual(dates, [at(5), at(30)])
        XCTAssertEqual(try WakePolicy.validate([], now: now), [])
    }

    func testValidateRefusesBadRequests() {
        XCTAssertThrowsError(try WakePolicy.validate((1...21).map { at(Double($0) * 20).timeIntervalSince1970 }, now: now)) {
            XCTAssertEqual($0 as? WakePolicy.Rejection, .tooMany(21))
        }
        XCTAssertThrowsError(try WakePolicy.validate([now.timeIntervalSince1970], now: now)) {
            XCTAssertEqual($0 as? WakePolicy.Rejection, .notAhead)
        }
        XCTAssertThrowsError(try WakePolicy.validate([at(9 * 24 * 60).timeIntervalSince1970], now: now)) {
            XCTAssertEqual($0 as? WakePolicy.Rejection, .tooFar)
        }
        // Too soon: the Mac is awake; and packed wakes (one a second) would keep waking it.
        XCTAssertThrowsError(try WakePolicy.validate([at(0.5).timeIntervalSince1970], now: now)) {
            XCTAssertEqual($0 as? WakePolicy.Rejection, .notAhead)
        }
        XCTAssertThrowsError(try WakePolicy.validate([at(10).timeIntervalSince1970, at(10).timeIntervalSince1970 + 1], now: now)) {
            XCTAssertEqual($0 as? WakePolicy.Rejection, .tooClose)
        }
        XCTAssertThrowsError(try WakePolicy.validate([.nan], now: now)) {
            XCTAssertEqual($0 as? WakePolicy.Rejection, .invalid)
        }
        XCTAssertThrowsError(try WakePolicy.validate([.infinity], now: now))
    }

    func testWhatCmdsAsksForPassesTheHelpersCheck() throws {
        let fires = (1...60).map { at(Double($0) * 7) }
        let wakes = WakePolicy.wakeTimes(fireTimes: fires, now: now)
        XCTAssertEqual(try WakePolicy.validate(wakes.map(\.timeIntervalSince1970), now: now), wakes)
    }
}
