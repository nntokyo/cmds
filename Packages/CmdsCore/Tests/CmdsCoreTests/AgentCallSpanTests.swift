import XCTest
@testable import CmdsCore

final class AgentCallSpanTests: XCTestCase {
    func testActiveForTheWholeCallAndTwentySecondsAfter() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var span = AgentCallSpan()
        XCTAssertFalse(span.isActive(at: start))
        // The call waits for its page: nothing is extended yet, and it counts already.
        span.callStarted()
        XCTAssertTrue(span.isActive(at: start))
        span.extend(from: start.addingTimeInterval(5))
        // A script or a snapshot that takes longer than the time after a call.
        XCTAssertTrue(span.isActive(at: start.addingTimeInterval(300)))
        // The rendering ended meanwhile (a timer, another page): the call still runs.
        span.end()
        XCTAssertTrue(span.isActive(at: start.addingTimeInterval(300)))
        span.callEnded()
        span.extend(from: start.addingTimeInterval(300))
        XCTAssertTrue(span.isActive(at: start.addingTimeInterval(319)))
        XCTAssertFalse(span.isActive(at: start.addingTimeInterval(320)))
    }

    func testTwoCallsAtOnce() {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        var span = AgentCallSpan()
        span.callStarted()
        span.callStarted()
        span.callEnded()
        XCTAssertTrue(span.isActive(at: now))
        span.callEnded()
        span.callEnded()
        XCTAssertFalse(span.isActive(at: now))
        span.callStarted()
        XCTAssertTrue(span.isActive(at: now), "an end too many must not hide a call")
    }
}
