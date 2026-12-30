@testable import CmdsCore
import XCTest

final class OutputDigestTests: XCTestCase {
    private func digest(_ chunks: [String], tail: Int = 3, matches: Int = 2) -> OutputDigest {
        var digest = OutputDigest(tailLimit: tail, matchLimit: matches)
        chunks.forEach { digest.append(Data($0.utf8)) }
        digest.finish()
        return digest
    }

    func testKeepsTheLastLinesAndTheFirstFailuresWithTheirNumbers() {
        let result = digest(["one\nerror: a\ntwo\nerr", "or: b\nerror: c\nthree\nfour"])
        XCTAssertEqual(result.lineCount, 7)
        XCTAssertEqual(result.tail, [.init(number: 5, text: "error: c"), .init(number: 6, text: "three"), .init(number: 7, text: "four")])
        XCTAssertEqual(result.matches, [.init(number: 2, text: "error: a"), .init(number: 4, text: "error: b")])
        XCTAssertEqual(result.matchCount, 3)
    }

    func testAProgressBarIsItsLastState() {
        XCTAssertEqual(digest(["10%\r50%\r100%\r\ndone\r\n"]).tail.map(\.text), ["100%", "done"])
        XCTAssertEqual(digest(["10%\r", "50%", "\r", "\n", "a\rb", "c\n", "d\r", "\r\n"]).tail.map(\.text), ["50%", "bc", "d"])
        let long = String(repeating: "x", count: 5000)
        XCTAssertEqual(digest([long + "\rdone\n"]).tail.map(\.text), ["done"])
    }

    func testColoursAreRemovedAndLongLinesCutBetweenCharacters() {
        XCTAssertEqual(digest(["\u{1B}[1;31merror\u{1B}[0m \u{1B}]0;title\u{07}x\u{08}\n"]).tail.map(\.text), ["error x"])
        let text = digest(["a" + String(repeating: "あ", count: 500_000) + "\n"]).tail[0].text
        XCTAssertLessThanOrEqual(text.utf8.count, OutputDigest.maxLineBytes + 3)
        XCTAssertFalse(text.contains("\u{FFFD}"))
        XCTAssertTrue(text.hasSuffix("あ…"))
    }

    func testEmptyOutputHasNoLines() {
        XCTAssertEqual(digest([]).lineCount, 0)
        XCTAssertEqual(digest(["\n"]).lineCount, 1)
    }

    func testWhatLooksLikeAFailure() {
        for line in ["a.swift:3:5: error: no", "FAIL src/a.test.ts", "--- FAIL: TestX (0.00s)", "✗ adds", "TypeError: x is undefined", "Tests: 2 failed, 3 passed",
                     "not ok 3 - x", "thread 'main' panicked at", "ld: Undefined symbols:", "0 errors, 1 failure"] {
            XCTAssertTrue(OutputDigest.looksLikeFailure(line), line)
        }
        for line in ["Executed 3 tests, with 0 failures (0 unexpected)", "0 errors", "no errors", "Compiling ErrorView.swift", "ok"] {
            XCTAssertFalse(OutputDigest.looksLikeFailure(line), line)
        }
    }
}
