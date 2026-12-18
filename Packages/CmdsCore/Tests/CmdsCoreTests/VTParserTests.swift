import XCTest
@testable import CmdsCore

final class VTParserTests: XCTestCase {
    private func parse(_ text: String) -> [VTAction] {
        var parser = VTParser()
        return parser.actions(Array(text.utf8))
    }

    func testPrintableAndControls() {
        XCTAssertEqual(parse("a\r\n"), [.print("a"), .execute(0x0D), .execute(0x0A)])
    }

    func testUTF8IncludingWideAndSplitAcrossFeeds() {
        var parser = VTParser()
        let bytes = Array("日本🙂".utf8)
        var out: [VTAction] = []
        // One byte at a time: state carries over.
        for byte in bytes { parser.feed([byte]) { out.append($0) } }
        XCTAssertEqual(out, [.print("日"), .print("本"), .print("🙂")])
    }

    func testInvalidUTF8GivesReplacement() {
        var parser = VTParser()
        // A lead byte cut short by ASCII, an overlong encoding, a stray continuation byte.
        let out = parser.actions([0xE3, 0x41, 0xC0, 0x80, 0x80])
        XCTAssertEqual(out, [.print("\u{FFFD}"), .print("A"), .print("\u{FFFD}"), .print("\u{FFFD}"), .print("\u{FFFD}")])
    }

    func testCSIParametersDefaultsAndMarker() {
        XCTAssertEqual(parse("\u{1B}[1;31m"), [.csi(parameters: [[1], [31]], marker: nil, intermediates: [], final: 0x6D)])
        XCTAssertEqual(parse("\u{1B}[m"), [.csi(parameters: [], marker: nil, intermediates: [], final: 0x6D)])
        XCTAssertEqual(parse("\u{1B}[;5H"), [.csi(parameters: [[-1], [5]], marker: nil, intermediates: [], final: 0x48)])
        XCTAssertEqual(parse("\u{1B}[?1049h"), [.csi(parameters: [[1049]], marker: 0x3F, intermediates: [], final: 0x68)])
        XCTAssertEqual(parse("\u{1B}[2 q"), [.csi(parameters: [[2]], marker: nil, intermediates: [0x20], final: 0x71)])
    }

    func testSubParameters() {
        // Curly underline and a true colour with the colour space omitted.
        XCTAssertEqual(parse("\u{1B}[4:3m"), [.csi(parameters: [[4, 3]], marker: nil, intermediates: [], final: 0x6D)])
        XCTAssertEqual(parse("\u{1B}[38:2::10:20:30m"),
                       [.csi(parameters: [[38, 2, -1, 10, 20, 30]], marker: nil, intermediates: [], final: 0x6D)])
    }

    func testHugeNumberIsCapped() {
        XCTAssertEqual(parse("\u{1B}[99999999999999999999A"), [.csi(parameters: [[65_535]], marker: nil, intermediates: [], final: 0x41)])
    }

    func testControlInsideCSIExecutes() {
        XCTAssertEqual(parse("\u{1B}[1\n2A"), [.execute(0x0A), .csi(parameters: [[12]], marker: nil, intermediates: [], final: 0x41)])
    }

    func testOSCWithBELAndST() {
        XCTAssertEqual(parse("\u{1B}]0;title\u{07}x"), [.osc(Array("0;title".utf8)), .print("x")])
        XCTAssertEqual(parse("\u{1B}]7;file:///tmp\u{1B}\\x"), [.osc(Array("7;file:///tmp".utf8)), .print("x")])
        // UTF-8 inside an OSC is kept as bytes.
        XCTAssertEqual(parse("\u{1B}]2;日本\u{07}"), [.osc(Array("2;日本".utf8))])
    }

    func testOSCEndedByAnotherEscapeSequence() {
        // ESC not followed by \ ends the string and starts a new sequence.
        XCTAssertEqual(parse("\u{1B}]0;t\u{1B}[1A"), [.osc(Array("0;t".utf8)), .csi(parameters: [[1]], marker: nil, intermediates: [], final: 0x41)])
    }

    func testCancelAbortsSequence() {
        XCTAssertEqual(parse("\u{1B}[12\u{18}A"), [.execute(0x18), .print("A")])
        XCTAssertEqual(parse("\u{1B}]0;t\u{18}A"), [.execute(0x18), .print("A")])
    }

    func testESCDispatch() {
        XCTAssertEqual(parse("\u{1B}7\u{1B}(B\u{1B}M"),
                       [.esc(intermediates: [], final: 0x37), .esc(intermediates: [0x28], final: 0x42), .esc(intermediates: [], final: 0x4D)])
    }

    func testDCS() {
        // DECRQSS for SGR.
        XCTAssertEqual(parse("\u{1B}P$qm\u{1B}\\"), [.dcs(parameters: [], marker: nil, intermediates: [0x24], final: 0x71, data: [0x6D])])
        XCTAssertEqual(parse("\u{1B}P1;2|data\u{1B}\\"), [.dcs(parameters: [[1], [2]], marker: nil, intermediates: [], final: 0x7C, data: Array("data".utf8))])
    }

    func testAPCIsSwallowed() {
        XCTAssertEqual(parse("\u{1B}_Gf=100;AAAA\u{1B}\\ok"), [.print("o"), .print("k")])
    }

    func testLongStringIsBounded() {
        var parser = VTParser()
        var out: [VTAction] = []
        parser.feed(Array("\u{1B}]52;c;".utf8)) { out.append($0) }
        parser.feed(repeatElement(UInt8(ascii: "A"), count: VTParser.maxStringLength + 10)) { out.append($0) }
        parser.feed([0x07]) { out.append($0) }
        guard case .osc(let bytes)? = out.first else { return XCTFail("no OSC") }
        XCTAssertEqual(bytes.count, VTParser.maxStringLength)
    }

    func testTooManyParametersAreIgnoredNotCrashing() {
        let many = Array(repeating: "1", count: 100).joined(separator: ";")
        guard case .csi(let params, _, _, _)? = parse("\u{1B}[\(many)m").first else { return XCTFail("no CSI") }
        XCTAssertEqual(params.count, VTParser.maxParameters)
    }
}
