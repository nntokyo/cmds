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

    /// Many slow programs in one look: the first costs the limit, the others a tenth of it.
    func testManyLateOnesTogether() {
        let read = BoundedRead<Int, Int>(label: "test", limit: 1)
        let release = DispatchSemaphore(value: 0)
        let start = Date()
        for key in 0..<8 { XCTAssertNil(read(key) { release.wait(); return key }) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        for _ in 0..<8 { release.signal() }
    }

    func testOpenQuestionsAreLimited() {
        let read = BoundedRead<Int, Int>(label: "test", limit: 0.01, maxPending: 3)
        let release = DispatchSemaphore(value: 0)
        for key in 0..<3 { XCTAssertNil(read(key) { release.wait(); return key }) }
        XCTAssertNil(read(9) { XCTFail("a fourth thread"); return 9 })
        for _ in 0..<3 { release.signal() }
    }

    /// A key that answered at once is asked on the caller's thread for a while: only that is remembered, not its answer.
    func testAPromptKeyIsAskedDirectly() {
        let read = BoundedRead<Int, (Int, Bool)>(label: "test", limit: 5, trust: 0.3)
        func ask(_ value: Int, slow: Bool = false) -> (Int, Bool)? {
            read(1) {
                if slow { Thread.sleep(forTimeInterval: 0.02) }
                return (value, Thread.isMainThread)
            }
        }
        XCTAssertEqual(ask(1)?.1, false)
        // Prompt answers follow each other within `trust`, unless the Mac is very busy.
        var direct = false
        for value in 2..<200 where !direct {
            let answer = ask(value)
            XCTAssertEqual(answer?.0, value)
            direct = answer?.1 == true
        }
        XCTAssertTrue(direct)
        // A slow answer takes the trust away, and so does time.
        _ = ask(0, slow: true)
        XCTAssertEqual(ask(0)?.1, false)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(ask(0)?.1, false)
    }
}
