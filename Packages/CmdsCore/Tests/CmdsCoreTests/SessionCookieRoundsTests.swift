import XCTest
@testable import CmdsCore

final class SessionCookieRoundsTests: XCTestCase {
    /// The first copy's time limit comes due at the dialog and fires while the second copy is made (#1463).
    func testTheLimitOfTheFirstCopyDoesNotEndTheSecond() {
        var rounds = SessionCookieRounds()
        let first = rounds.begin()
        XCTAssertTrue(rounds.end(first))
        let second = rounds.begin()
        XCTAssertFalse(rounds.end(first))
        XCTAssertTrue(rounds.isRunning(second))
        XCTAssertTrue(rounds.end(second))
        XCTAssertFalse(rounds.isRunning)
    }

    /// WebKit answers the first copy only after its time was over.
    func testALateAnswerToTheFirstCopyIsDropped() {
        var rounds = SessionCookieRounds()
        let first = rounds.begin()
        XCTAssertTrue(rounds.isRunning(first))
        XCTAssertTrue(rounds.end(first))
        XCTAssertFalse(rounds.isRunning(first))
        _ = rounds.begin()
        XCTAssertFalse(rounds.isRunning(first))
    }

    func testACopyEndsOnce() {
        var rounds = SessionCookieRounds()
        let round = rounds.begin()
        XCTAssertTrue(rounds.end(round))
        XCTAssertFalse(rounds.end(round))
    }
}
