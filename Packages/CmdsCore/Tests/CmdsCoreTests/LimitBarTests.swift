import XCTest
@testable import CmdsCore

/// The bar "“work” hit its limit" goes when the limit has ended (#1434).
final class LimitBarTests: XCTestCase {
    private let reset = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { reset.addingTimeInterval(seconds) }
    private func limit(estimated: Bool = false) -> ClaudeAccountLimit {
        ClaudeAccountLimit(kind: .usageLimit, resetsAt: reset, estimated: estimated, detectedAt: at(-3600))
    }

    func testItGoesAMinuteAfterTheReset() {
        let bar = LimitBar(since: at(-3000))
        XCTAssertFalse(bar.isOver(stored: limit(), now: at(-1)))
        XCTAssertFalse(bar.isOver(stored: limit(), now: at(59)))
        XCTAssertTrue(bar.isOver(stored: limit(), now: at(60)))
        XCTAssertFalse(bar.isOver(stored: nil, now: at(60)), "no limit known")
        XCTAssertFalse(bar.isOver(stored: limit(estimated: true), now: at(60)), "a guess")
    }

    func testAnOldLimitIsNotWhatANewBarIsAbout() {
        XCTAssertFalse(LimitBar(since: at(7200)).isOver(stored: limit(), now: at(9000)))
    }

    func testTheLimitOfAnUnknownAccountIsItsOwn() {
        XCTAssertTrue(LimitBar(since: at(-3000), limit: limit()).isOver(stored: nil, now: at(60)))
    }

    /// The account it offers is limited too in the minute after the reset: made again then, it would stay for good.
    func testMadeAgainAfterTheResetItStillGoes() {
        let again = LimitBar(since: at(-3000)).madeAgain(sameAccount: true, now: at(30))
        XCTAssertTrue(again.isOver(stored: limit(), now: at(60)))
        XCTAssertFalse(LimitBar(since: at(-3000)).madeAgain(sameAccount: false, now: at(30)).isOver(stored: limit(), now: at(60)))
    }

    func testWhatMakesItTheWayBack() {
        let bar = LimitBar(since: at(0))
        XCTAssertFalse(bar.keepsWayBack(quitAttempts: 0, resuming: false, offersResume: false))
        XCTAssertTrue(bar.keepsWayBack(quitAttempts: 1, resuming: false, offersResume: false))
        XCTAssertTrue(bar.keepsWayBack(quitAttempts: 0, resuming: true, offersResume: false))
        XCTAssertTrue(bar.keepsWayBack(quitAttempts: 0, resuming: false, offersResume: true))
        XCTAssertTrue(LimitBar(since: at(0), isWayBack: true).keepsWayBack(quitAttempts: 0, resuming: false, offersResume: false))
    }

    /// Claude Code was quit for the switch, then the account it went to is limited: the bar made again is still the only button back.
    func testTheWayBackStaysAlsoWhenMadeAgain() {
        for same in [true, false] {
            let again = LimitBar(since: at(-3000), isWayBack: true).madeAgain(sameAccount: same, now: at(-60))
            XCTAssertFalse(again.isOver(stored: limit(), now: at(9000)), "\(same)")
        }
    }
}
