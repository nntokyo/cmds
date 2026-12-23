@testable import CmdsCore
import XCTest

/// SGR read without arrays (#1047) does what the parser and `VTSGR` do with it.
final class VTPlainSGRTests: XCTestCase {
    /// Which sequences are read so, and where they end.
    func testWhatIsPlain() {
        var t = VTTerminal(rows: 2, columns: 9)
        func end(_ text: String) -> Int? { Array(text.utf8).withUnsafeBufferPointer { t.plainSGR($0, 0) } }
        XCTAssertEqual(end("\u{1B}[mx"), 3)
        XCTAssertEqual(end("\u{1B}[1;38;5;9mx"), 11)
        XCTAssertEqual(t.screen.style.foreground, .indexed(9))
        for other in ["\u{1B}[1", "\u{1B}[", "\u{1B}", "\u{1B}[1H", "\u{1B}[4:3m", "\u{1B}[?1m", "\u{1B}]1m", "\u{1B}[" + String(repeating: "1;", count: 17) + "m"] {
            XCTAssertNil(end(other), other.debugDescription)
        }
        // It ends the character before it: the selector after it joins nothing.
        t.feed(Array("\r\u{2764}\u{1B}[m\u{FE0F}".utf8))
        XCTAssertEqual(t.screen.grid[0].cells[0].text, "\u{2764}")
    }

    func testPlainSequencesAsTheParserReadsThem() {
        var bodies = ["", ";", ";;", "0", "1;", ";1", "1;;4", "38;5;200", "38;5", "38;5;;1", "38;2;1;2;3;1", "38;2;1;2", "38;2;300;1;2;4",
                      "48;5;300;1", "58;2;9;8;7", "38;9;1", "38", "99999999999999999999;1", "1;2;3;4;5;6;7;8;9;21;53;31;42;93;104;22",
                      "1;2;3;4;5;6;7;8;9;21;53;31;42;93;104;22;23", "4:3", "38:2::1:2:3;1", "?1", ">4;2", "1 "]
        bodies += (0...110).map(String.init)
        for body in bodies {
            let bytes = Array("\u{1B}[1;3;38;5;9;44mx\u{1B}[\(body)my".utf8)
            var whole = VTTerminal(rows: 2, columns: 9), single = whole
            whole.feed(bytes)
            // Byte by byte no sequence is whole: the parser reads them all.
            for byte in bytes { single.feed([byte]) }
            XCTAssertEqual(whole.screen.grid, single.screen.grid, body)
            XCTAssertEqual(whole.screen.style, single.screen.style, body)
        }
    }
}
