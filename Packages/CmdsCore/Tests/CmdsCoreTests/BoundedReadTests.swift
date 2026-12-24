import XCTest
@testable import CmdsCore

final class BoundedReadTests: XCTestCase {
    func testAnswersAndLateOnes() {
        let read = BoundedRead<Int, String>(label: "test", limit: 0.2)
        XCTAssertEqual(read(1) { "one" }, "one")
        // A slow one: given up after the limit, and late at once while it is still open; others go on.
        let release = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
        var start = Date()
        XCTAssertNil(read(2) { release.wait(); defer { ended.signal() }; return "two" })
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.19)
        start = Date()
        for _ in 0..<50 { XCTAssertNil(read(2) { XCTFail("asked again"); return "" }) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.15)
        XCTAssertEqual(read(1) { "one again" }, "one again")
        // Once it has its answer, it may be asked again.
        release.signal()
        ended.wait()
        let deadline = Date().addingTimeInterval(5)
        var answer: String?
        while answer == nil, Date() < deadline { answer = read(2) { "two" } }
        XCTAssertEqual(answer, "two")
    }

    func testOpenQuestionsAreLimited() {
        let read = BoundedRead<Int, Int>(label: "test", limit: 0.01, maxPending: 3)
        let release = DispatchSemaphore(value: 0)
        for key in 0..<3 { XCTAssertNil(read(key) { release.wait(); return key }) }
        XCTAssertNil(read(9) { XCTFail("a fourth thread"); return 9 })
        for _ in 0..<3 { release.signal() }
    }
}
