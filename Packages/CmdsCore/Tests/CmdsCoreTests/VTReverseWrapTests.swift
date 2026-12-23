@testable import CmdsCore
import XCTest

/// Reverse wrap (mode 45) and the extended one (mode 1045) for BS and CUB: libghostty's Terminal.zig tests of
/// `cursorLeft`, driven through the escape sequences.
final class VTReverseWrapTests: XCTestCase {
    private let e = "\u{1B}"
    private var on: String { "\(e)[?45h" }
    private var extended: String { "\(e)[?1045h" }

    private func run(_ rows: Int, _ text: String) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: 5)
        _ = terminal.feed(Array(text.utf8))
        return terminal
    }

    private func check(_ rows: Int, _ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        var text = run(rows, input).screen.text
        while text.hasSuffix("\n") { text.removeLast() }
        XCTAssertEqual(text, expected, file: file, line: line)
    }

    private func cursor(_ rows: Int, _ input: String, _ row: Int, _ column: Int, file: StaticString = #filePath, line: UInt = #line) {
        let screen = run(rows, input).screen
        XCTAssertEqual([screen.cursorRow, screen.cursorColumn], [row, column], file: file, line: line)
        XCTAssertFalse(screen.pendingWrap, file: file, line: line)
    }

    func testOffTheCursorStaysInItsRow() {
        check(5, "ABCDE1\(e)[2DX", "ABCDE\nX")
        check(5, "ABCDE\u{8}X", "ABCXE")
        check(5, "\(on)\(e)[?45lABCDE1\(e)[2DX", "ABCDE\nX")
        check(5, "\(extended)\(e)[?1045lABCDE1\(e)[2DX", "ABCDE\nX")
    }

    func testOnlyWithAutowrap() {
        check(5, "\(on)\(extended)ABCDE1\(e)[?7l\(e)[2DX", "ABCDE\nX")
    }

    func testAPendingWrapIsTheFirstStep() {
        for mode in [on, extended] {
            check(5, "\(mode)ABCDE\(e)[DX", "ABCDX")
            check(5, "\(mode)ABCDE\u{8}X", "ABCDX")
            cursor(5, "\(mode)ABCDE\(e)[D", 0, 4)
        }
        // Restored at the left margin, above the top margin.
        let restored = "\(on)\(e)[?69h\(e)[1;2sAB\(e)7\(e)[2;5s\(e)[3;5r\(e)8"
        XCTAssertTrue(run(5, restored).screen.pendingWrap)
        cursor(5, restored + "\(e)[D", 0, 1)
        check(5, restored + "\(e)[DX", "AX")
    }

    func testAWrappedRowIsGoneBackInto() {
        check(5, "\(on)ABCDE1\(e)[2DX", "ABCDX\n1")
        check(5, "\(on)ABCDE1\u{8}\u{8}X", "ABCDX\n1")
        XCTAssertTrue(run(5, "\(on)ABCDE1\(e)[2DX").screen.pendingWrap)
        cursor(5, "\(on)ABCDEFGHIJK\(e)[9D", 0, 2)
    }

    func testARowThatDidNotWrap() {
        check(5, "\(on)ABCDE\r\n1\(e)[2DX", "ABCDE\nX")
        check(5, "\(extended)ABCDE\r\n1\(e)[2DX", "ABCDX\n1")
    }

    func testTheTopMargin() {
        check(5, "\(on)\(e)[3r\(e)[DX", "\n\nX")
        cursor(5, "\(on)\(e)[3r\(e)[1;2H\(e)[1000D", 0, 0)
        cursor(5, "\(extended)\(e)[3r\(e)[2;1H\(e)[1000D", 0, 0)
    }

    func testAtTheStartOfARowAboveTheTopMargin() {
        cursor(5, "\(e)[3r\(e)[D", 0, 0)
        cursor(5, "\(on)\(extended)\(e)[3r\(e)[2;1H\(e)[D", 0, 4)
        // The start is the left margin, or the first column when the cursor is left of that.
        let margins = "\(e)[?69h\(e)[2;4s\(e)[3r"
        cursor(5, "\(on)\(margins)\(e)[1;2H\(e)[D", 2, 1)
        cursor(5, "\(on)\(margins)\(e)[D", 2, 0)
    }

    func testMode45EndsAtTheTopMargin() {
        cursor(3, "\(on)ABCDEFGH\(e)[2r\(e)[2;3H\(e)[9D", 1, 0)
    }

    func testExtendedGoesOnAtTheBottom() {
        cursor(5, "\(extended)\(e)[2;4r\(e)[2;1H\(e)[D", 3, 4)
        for modes in [extended, on + extended] {
            check(3, "\(modes)ABCDE\r\n1\(e)[7DX", "ABCDE\n1\n    X")
        }
        // The largest count ends, after going round the screen: 65535 = 4369 × 15.
        cursor(3, "\(extended)\(e)[2;3H\(e)[99999D", 1, 2)
    }

    func testBetweenTheSideMargins() {
        let margins = "\(e)[?69h\(e)[2;4s"
        cursor(3, "\(extended)\(margins)\(e)[2;2H\(e)[D", 0, 3)
        // Left of the left margin the first column is the end of the row.
        cursor(3, "\(extended)\(margins)\(e)[2;1H\(e)[2D", 0, 2)
        cursor(3, "\(extended)\(margins)\(e)[2;1H\(e)[4D", 0, 0)
    }

    func testModesAreReportedAndReset() {
        var terminal = run(3, "\(on)\(extended)")
        func reply(_ mode: Int) -> [VTEvent] { terminal.feed(Array("\(e)[?\(mode)$p".utf8)) }
        for (state, input) in [(1, ""), (2, "\(e)[!p"), (1, on + extended), (2, "\(e)c")] {
            _ = terminal.feed(Array(input.utf8))
            for mode in [45, 1045] { XCTAssertEqual(reply(mode), [.reply(Array("\(e)[?\(mode);\(state)$y".utf8))], input) }
        }
        _ = terminal.feed(Array(on.utf8))
        XCTAssertEqual(reply(45) + reply(1045), [.reply(Array("\(e)[?45;1$y".utf8)), .reply(Array("\(e)[?1045;2$y".utf8))])
    }
}
