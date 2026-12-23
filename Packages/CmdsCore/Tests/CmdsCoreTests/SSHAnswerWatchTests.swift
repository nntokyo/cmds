import XCTest
@testable import CmdsCore

final class SSHAnswerWatchTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000)

    func testUnchangedScreenAfterTheLimitIsNoAnswer() {
        var watch = SSHAnswerWatch()
        watch.keyPressed(screen: "a", at: t0)
        XCTAssertEqual(watch.check(screen: "a", at: t0.addingTimeInterval(5)), .waiting)
        // A later key does not move the start.
        watch.keyPressed(screen: "a", at: t0.addingTimeInterval(6))
        XCTAssertEqual(watch.check(screen: "a", at: t0.addingTimeInterval(10)), .noAnswer)
    }

    func testAChangeIsAnAnswerAndEndsTheWatch() {
        var watch = SSHAnswerWatch()
        watch.keyPressed(screen: "a", at: t0)
        XCTAssertEqual(watch.check(screen: "ab", at: t0.addingTimeInterval(30)), .answered)
        XCTAssertNil(watch.since)
        XCTAssertEqual(watch.check(screen: "ab", at: t0.addingTimeInterval(60)), .waiting)
    }

    func testNothingWatchedWithoutAKey() {
        var watch = SSHAnswerWatch()
        XCTAssertEqual(watch.check(screen: "a", at: t0), .waiting)
    }

    func testAHostThatDoesNotAnswerIsLookedAtLessOften() {
        XCTAssertEqual(SSHAnswerWatch.lookInterval(after: .waiting), 1)
        XCTAssertEqual(SSHAnswerWatch.lookInterval(after: .noAnswer), 5)
    }
}
