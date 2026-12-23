@testable import CmdsCore
import XCTest

/// Columns inserted, deleted and scrolled (DECIC, DECDC, DECBI, DECFI): libghostty's Terminal.zig tests, driven through
/// the escape sequences, and a few more.
final class VTColumnTests: XCTestCase {
    private let e = "\u{1B}"
    private let three = "abcdefg\r\nABCDEFG\r\nzyxwvut"
    private var four: String { three + "\r\nZYXWVUT" }
    private let five = " abcde\r\n fghij\r\n klmno\r\n pqrst\r\n uvwxy"

    private func check(_ rows: Int, _ input: String, _ expected: String?, cursor: [Int]? = nil, columns: Int = 8,
                       file: StaticString = #filePath, line: UInt = #line) {
        var terminal = VTTerminal(rows: rows, columns: columns)
        _ = terminal.feed(Array(input.utf8))
        var text = terminal.screen.text
        while text.hasSuffix("\n") { text.removeLast() }
        if let expected { XCTAssertEqual(text, expected, file: file, line: line) }
        guard let cursor else { return }
        XCTAssertEqual([terminal.screen.cursorRow, terminal.screen.cursorColumn], cursor, file: file, line: line)
        XCTAssertFalse(terminal.screen.pendingWrap, file: file, line: line)
    }

    private func margins(_ left: Int, _ right: Int) -> String { "\(e)[?69h\(e)[\(left);\(right)s" }

    func testInsertColumns() {
        check(3, three + "\(e)[2;2H\(e)[2'}", "a  bcdef\nA  BCDEF\nz  yxwvu", cursor: [1, 1])
        for one in ["", "0", "1"] { check(3, three + "\(e)[2;2H\(e)[\(one)'}", "a bcdefg\nA BCDEFG\nz yxwvut") }
        check(4, four + margins(2, 5) + "\(e)[2;3r\(e)[2;3H\(e)['}", "abcdefg\nAB CDFG\nzy xwut\nZYXWVUT", cursor: [1, 2])
    }

    func testDeleteColumns() {
        check(3, three + "\(e)[2;2H\(e)[2'~", "adefg\nADEFG\nzwvut", cursor: [1, 1])
        for one in ["", "0", "1"] { check(3, three + "\(e)[2;2H\(e)[\(one)'~", "acdefg\nACDEFG\nzxwvut") }
        check(4, four + margins(2, 5) + "\(e)[2;3r\(e)[2;3H\(e)[99'~", "abcdefg\nAB   FG\nzy   ut\nZYXWVUT", cursor: [1, 2])
    }

    func testOutsideTheRegionNothingMoves() {
        for change in ["\(e)[9'}", "\(e)[9'~"] {
            check(4, four + margins(2, 5) + "\(e)[1;1H" + change, four.replacingOccurrences(of: "\r", with: ""))
            check(4, four + margins(2, 5) + "\(e)[1;6H" + change, four.replacingOccurrences(of: "\r", with: ""))
            check(4, four + "\(e)[2;3r\(e)[1;3H" + change, four.replacingOccurrences(of: "\r", with: ""))
            check(4, four + "\(e)[2;3r\(e)[4;3H" + change, four.replacingOccurrences(of: "\r", with: ""))
        }
        // Outside the margins a pending wrap stays.
        check(3, margins(2, 5) + "\(e)[1;8Hh\(e)['}x", "       h\n x")
    }

    func testOtherSequencesDoNothing() {
        for other in ["[1;2'}", "[1;2'~", "[2}", "[2~", "[?2'}", "[?2'~"] {
            check(3, three + "\(e)[2;2H\(e)" + other, three.replacingOccurrences(of: "\r", with: ""), cursor: [1, 1])
        }
    }

    func testBackIndex() {
        check(3, "\(e)[2;5H\(e)6", nil, cursor: [1, 3])
        // Left of the left margin it still moves, to the edge.
        check(3, margins(3, 5) + "\(e)[1;2H\(e)6", nil, cursor: [0, 0])
        check(3, "ab" + margins(3, 5) + "\(e)[1;1H\(e)6", "ab", cursor: [0, 0])
        let region = five + margins(3, 5) + "\(e)[2;4r"
        check(5, region + "\(e)[3;3H\(e)6", " abcde\n f ghj\n k lmo\n p qrt\n uvwxy", cursor: [2, 2])
        // At the margin but above the region.
        check(5, region + "\(e)[1;3H\(e)6", five.replacingOccurrences(of: "\r", with: ""), cursor: [0, 2])
        check(3, "abcdefgh\(e)6", "abcdefgh", cursor: [0, 6])
        // It never wraps back.
        check(3, "\(e)[?1045h" + margins(3, 5) + "\(e)[2;1H\(e)6", nil, cursor: [1, 0])
    }

    func testForwardIndex() {
        check(3, "\(e)[2;5H\(e)9", nil, cursor: [1, 5])
        check(3, margins(3, 5) + "\(e)[1;7H\(e)9", nil, cursor: [0, 7])
        check(3, "abcdefgh" + margins(3, 5) + "\(e)[1;8H\(e)9", "abcdefgh", cursor: [0, 7])
        let region = five + margins(3, 5) + "\(e)[2;4r"
        check(5, region + "\(e)[3;5H\(e)9", " abcde\n fhi j\n kmn o\n prs t\n uvwxy", cursor: [2, 4])
        check(5, region + "\(e)[1;5H\(e)9", five.replacingOccurrences(of: "\r", with: ""), cursor: [0, 4])
        check(3, margins(3, 5) + "\(e)[1;8Hh\(e)9", "       h", cursor: [0, 7])
        check(2, "abcd\(e)9", "bcd", cursor: [0, 3], columns: 4)
    }
}
