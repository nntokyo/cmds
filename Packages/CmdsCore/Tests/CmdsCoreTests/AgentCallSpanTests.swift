import XCTest
@testable import CmdsCore

final class AgentCallSpanTests: XCTestCase {
    func testActiveForTheWholeCallAndTwentySecondsAfter() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var span = AgentCallSpan()
        XCTAssertFalse(span.isActive(at: start))
        // The call waits for its page, or its script takes longer than the time after a call.
        span.callStarted()
        XCTAssertTrue(span.isActive(at: start))
        XCTAssertTrue(span.isActive(at: start.addingTimeInterval(300)))
        span.callEnded(at: start.addingTimeInterval(300))
        XCTAssertTrue(span.isActive(at: start.addingTimeInterval(319)))
        XCTAssertFalse(span.isActive(at: start.addingTimeInterval(320)))
    }

    func testTwoCallsAtOnce() {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        var span = AgentCallSpan()
        span.callStarted()
        span.callStarted()
        span.callEnded(at: now)
        XCTAssertTrue(span.isActive(at: now.addingTimeInterval(300)))
        span.callEnded(at: now)
        span.callEnded(at: now)
        XCTAssertFalse(span.isActive(at: now.addingTimeInterval(20)))
        span.callStarted()
        XCTAssertTrue(span.isActive(at: now.addingTimeInterval(300)), "an end too many must not hide a call")
    }
}
