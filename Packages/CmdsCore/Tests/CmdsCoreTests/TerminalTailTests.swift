import XCTest
@testable import CmdsCore

final class TerminalTailTests: XCTestCase {
    /// Rows of a screen; `wraps`: goes on in the next row.
    private struct Screen {
        var rows: [(text: String, wraps: Bool)]
        func text(_ range: ClosedRange<Int>) -> String {
            var out = ""
            for index in range { out += rows[index].text + (index < range.upperBound && !rows[index].wraps ? "\n" : "") }
            return out
        }
        /// What was read before: everything, then cut.
        func old(_ maxLines: Int) -> String {
            var lines = text(0...rows.count - 1).components(separatedBy: "\n")
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            return lines.suffix(maxLines).joined(separator: "\n")
        }
    }

    func testTheSameTextAsReadingEverything() {
        let screens: [Screen] = [
            Screen(rows: [("", false)]),
            Screen(rows: Array(repeating: ("", false), count: 50)),
            Screen(rows: [("only", false)] + Array(repeating: ("  ", false), count: 60)),
            Screen(rows: (0..<500).map { ("line \($0)", false) }),
            Screen(rows: (0..<500).map { ("part \($0) ", $0 % 7 != 0) }),
            Screen(rows: (0..<500).map { ("x\($0)", $0 != 499) }),
            Screen(rows: (0..<500).map { ($0 % 3 == 0 ? "" : "l\($0)", false) } + Array(repeating: ("", false), count: 40))
        ]
        for (number, screen) in screens.enumerated() {
            for maxLines in [1, 2, 5, 49, 50, 51, 200, 499, 500, 501, 10_000, Int.max] {
                XCTAssertEqual(TerminalTail.text(maxLines: maxLines, total: screen.rows.count) { screen.text($0) }, screen.old(maxLines),
                               "screen \(number), \(maxLines) lines")
            }
        }
        XCTAssertEqual(TerminalTail.text(maxLines: 0, total: 5) { _ in XCTFail("read"); return nil }, "")
        XCTAssertEqual(TerminalTail.text(maxLines: 5, total: 0) { _ in XCTFail("read"); return nil }, "")
        XCTAssertNil(TerminalTail.text(maxLines: 5, total: 9) { _ in nil })
    }

    func testReadsOnlyTheRowsNeeded() {
        let screen = Screen(rows: (0..<100_000).map { ("line \($0)", false) } + Array(repeating: ("", false), count: 40))
        var read = 0
        let text = TerminalTail.text(maxLines: 200, total: screen.rows.count) { read += $0.count; return screen.text($0) }
        XCTAssertEqual(text, screen.old(200))
        XCTAssertLessThan(read, 1_100)
    }
}
