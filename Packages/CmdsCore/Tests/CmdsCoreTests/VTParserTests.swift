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
        XCTAssertEqual(parse("\u{1B}]0;title\u{07}x"), [.osc(Array("0;title".utf8), bell: true), .print("x")])
        XCTAssertEqual(parse("\u{1B}]7;file:///tmp\u{1B}\\x"), [.osc(Array("7;file:///tmp".utf8), bell: false), .print("x")])
        // UTF-8 inside an OSC is kept as bytes.
        XCTAssertEqual(parse("\u{1B}]2;日本\u{07}"), [.osc(Array("2;日本".utf8), bell: true)])
    }

    func testOSCEndedByAnotherEscapeSequence() {
        // ESC not followed by \ ends the string and starts a new sequence.
        XCTAssertEqual(parse("\u{1B}]0;t\u{1B}[1A"), [.osc(Array("0;t".utf8), bell: false), .csi(parameters: [[1]], marker: nil, intermediates: [], final: 0x41)])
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
        XCTAssertEqual(parse("\u{1B}_f=100;AAAA\u{1B}\\ok"), [.print("o"), .print("k")])
    }

    func testLongStringIsBounded() {
        var parser = VTParser()
        var out: [VTAction] = []
        parser.feed(Array("\u{1B}]52;c;".utf8)) { out.append($0) }
        parser.feed(repeatElement(UInt8(ascii: "A"), count: VTParser.maxStringLength + 10)) { out.append($0) }
        parser.feed([0x07]) { out.append($0) }
        guard case .osc(let bytes, _)? = out.first else { return XCTFail("no OSC") }
        XCTAssertEqual(bytes.count, VTParser.maxStringLength)
    }

    func testTooManyParametersAreIgnoredNotCrashing() {
        let many = Array(repeating: "1", count: 100).joined(separator: ";")
        guard case .csi(let params, _, _, _)? = parse("\u{1B}[\(many)m").first else { return XCTFail("no CSI") }
        XCTAssertEqual(params.count, VTParser.maxParameters)
    }

    func testMaximalSubpartReplacement() {
        let fffd: VTAction = .print("\u{FFFD}")
        // Overlong E0 80 80 and surrogate ED A0 80: three replacements each (the second byte is not allowed).
        XCTAssertEqual(VTParserTests.parseBytes([0xE0, 0x80, 0x80]), [fffd, fffd, fffd])
        XCTAssertEqual(VTParserTests.parseBytes([0xED, 0xA0, 0x80]), [fffd, fffd, fffd])
        // Past U+10FFFF and an overlong four-byte form.
        XCTAssertEqual(VTParserTests.parseBytes([0xF4, 0x90, 0x80, 0x80]), [fffd, fffd, fffd, fffd])
        XCTAssertEqual(VTParserTests.parseBytes([0xF0, 0x80, 0x80, 0x80]), [fffd, fffd, fffd, fffd])
        // A valid prefix cut short is one replacement: E3 81 then "A".
        XCTAssertEqual(VTParserTests.parseBytes([0xE3, 0x81, 0x41]), [fffd, .print("A")])
        // F5…FF and C0/C1 lead bytes.
        XCTAssertEqual(VTParserTests.parseBytes([0xF5, 0xC1, 0xFF]), [fffd, fffd, fffd])
        // Edges that are valid.
        XCTAssertEqual(VTParserTests.parseBytes([0xED, 0x9F, 0xBF, 0xF4, 0x8F, 0xBF, 0xBF]),
                       [.print("\u{D7FF}"), .print("\u{10FFFF}")])
        // Cut short by ESC: the replacement comes before the sequence.
        XCTAssertEqual(VTParserTests.parseBytes([0xE3, 0x1B, 0x37]), [fffd, .esc(intermediates: [], final: 0x37)])
    }

    func testDELIgnoredInEscapeAndDCSStates() {
        XCTAssertEqual(parse("\u{1B}\u{7F}7"), [.esc(intermediates: [], final: 0x37)])
        XCTAssertEqual(parse("\u{1B}(\u{7F}B"), [.esc(intermediates: [0x28], final: 0x42)])
        XCTAssertEqual(parse("\u{1B}[1\u{7F}A"), [.csi(parameters: [[1]], marker: nil, intermediates: [], final: 0x41)])
        XCTAssertEqual(parse("\u{1B}P1\u{7F}$\u{7F}qm\u{7F}\u{1B}\\"),
                       [.dcs(parameters: [[1]], marker: nil, intermediates: [0x24], final: 0x71, data: [0x6D])])
        // DEL in ground prints nothing.
        XCTAssertEqual(parse("a\u{7F}b"), [.print("a"), .print("b")])
    }

    func testC0InsideOSCIsIgnored() {
        XCTAssertEqual(parse("\u{1B}]0;a\tb\nc\rd\u{00}e\u{07}"), [.osc(Array("0;abcde".utf8), bell: true)])
        // CAN still aborts, ESC still ends.
        XCTAssertEqual(parse("\u{1B}]0;a\u{1A}x"), [.execute(0x1A), .print("x")])
    }

    func testSubParametersAreBounded() {
        let subs = Array(repeating: "1", count: 40).joined(separator: ":")
        guard case .csi(let params, _, _, _)? = parse("\u{1B}[4:\(subs);5m").first else { return XCTFail("no CSI") }
        XCTAssertEqual(params.count, 2)
        XCTAssertEqual(params[0].count, 1 + VTParser.maxSubParameters)
        XCTAssertEqual(params[1], [5])
    }

    func testTooManyIntermediatesDropTheSequence() {
        // Four are kept; a fifth drops the sequence and the following text prints normally.
        XCTAssertEqual(parse("\u{1B}[    q"), [.csi(parameters: [], marker: nil, intermediates: [0x20, 0x20, 0x20, 0x20], final: 0x71)])
        XCTAssertEqual(parse("\u{1B}[     qx"), [.print("x")])
        XCTAssertEqual(parse("\u{1B}(((((Bx"), [.print("x")])
        XCTAssertEqual(parse("\u{1B}P$$$$$qm\u{1B}\\x"), [.print("x")])
    }

    func testRandomInputStaysBounded() {
        // A fixed seed so a failure can be repeated.
        var rng = SeededGenerator(seed: 1047)
        var parser = VTParser()
        // Bytes biased toward the ones that change state.
        let interesting: [UInt8] = [0x1B, 0x5B, 0x5D, 0x50, 0x5C, 0x07, 0x18, 0x1A, 0x3A, 0x3B, 0x3F, 0x20, 0x24, 0x7F,
                                    0x30, 0x39, 0x6D, 0xE0, 0xED, 0xF0, 0xF4, 0x80, 0xBF, 0xC2]
        var count = 0
        for _ in 0..<200 {
            var chunk: [UInt8] = []
            for _ in 0..<Int(rng.next() % 4096) {
                let r = rng.next()
                chunk.append(r % 3 == 0 ? interesting[Int(r >> 8) % interesting.count] : UInt8(truncatingIfNeeded: r >> 16))
            }
            parser.feed(chunk) { action in
                count += 1
                switch action {
                case .csi(let params, _, let inter, _), .dcs(let params, _, let inter, _, _):
                    XCTAssertLessThanOrEqual(params.count, VTParser.maxParameters)
                    XCTAssertTrue(params.allSatisfy { $0.count <= 1 + VTParser.maxSubParameters && !$0.isEmpty })
                    XCTAssertLessThanOrEqual(inter.count, VTParser.maxIntermediates)
                case .esc(let inter, _):
                    XCTAssertLessThanOrEqual(inter.count, VTParser.maxIntermediates)
                case .osc(let bytes, _):
                    XCTAssertLessThanOrEqual(bytes.count, VTParser.maxStringLength)
                    XCTAssertFalse(bytes.contains { $0 < 0x20 })
                case .print, .execute, .graphics:
                    break
                }
            }
        }
        XCTAssertGreaterThan(count, 0)
    }

    func testUTF8RightAfterESCStaysWhole() {
        XCTAssertEqual(VTParserTests.parseBytes([0x1B, 0xC3, 0xA9]), [.print("é")])
        XCTAssertEqual(VTParserTests.parseBytes([0x1B, 0xF0, 0x9F, 0x98, 0x80]), [.print("😀")])
        XCTAssertEqual(VTParserTests.parseBytes([0x1B, 0x28, 0xC3, 0xA9]), [.print("é")])
        XCTAssertEqual(VTParserTests.parseBytes([0x1B, 0x80]), [.print("\u{FFFD}")])
    }

    func testDELBetweenESCAndBackslashStillEndsString() {
        XCTAssertEqual(parse("\u{1B}]0;ab\u{1B}\u{7F}\\x"), [.osc(Array("0;ab".utf8), bell: false), .print("x")])
        XCTAssertEqual(parse("\u{1B}Pqab\u{1B}\u{7F}\\"),
                       [.dcs(parameters: [], marker: nil, intermediates: [], final: 0x71, data: Array("ab".utf8))])
    }

    func testBytesPastASCIIInDCSHeaderAreIgnored() {
        XCTAssertEqual(VTParserTests.parseBytes([0x1B, 0x50, 0x31, 0x80, 0x71, 0x61, 0x1B, 0x5C]),
                       [.dcs(parameters: [[1]], marker: nil, intermediates: [], final: 0x71, data: [0x61])])
        // A marker after parameters still drops it.
        XCTAssertEqual(parse("\u{1B}P1?qa\u{1B}\\x"), [.print("x")])
    }

    private static func parseBytes(_ bytes: [UInt8]) -> [VTAction] {
        var parser = VTParser()
        return parser.actions(bytes)
    }
}

