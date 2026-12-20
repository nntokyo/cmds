import Foundation
import XCTest
@testable import CmdsCore

/// Long outputs kept as their start and end with a line saying how much is left out (#1028).
final class OutputCutTests: XCTestCase {
    /// The parts around the marker line; fails when there is not exactly one.
    private func parts(_ cut: String, file: StaticString = #filePath, line: UInt = #line) -> (head: String, omitted: Int, tail: String)? {
        let lines = cut.split(separator: "\n", omittingEmptySubsequences: false)
        let markers = lines.indices.filter { OutputCut.count(inMarker: lines[$0]) != nil }
        guard markers.count == 1, let index = markers.first, let omitted = OutputCut.count(inMarker: lines[index]) else {
            XCTFail("expected one marker line in \(cut.prefix(200))…", file: file, line: line)
            return nil
        }
        return (lines[..<index].joined(separator: "\n"), omitted, lines[(index + 1)...].joined(separator: "\n"))
    }

    func testShortTextIsKeptWhole() {
        XCTAssertEqual(OutputCut.keepingEnds("", 10), "")
        XCTAssertEqual(OutputCut.keepingEnds("abc", 10), "abc")
        let exact = String(repeating: "x", count: 100)
        XCTAssertEqual(OutputCut.keepingEnds(exact, 100), exact, "at the limit: whole")
        XCTAssertEqual(OutputCut.omitted(in: exact), 0)
    }

    func testOneOverTheLimitKeepsStartAndEnd() {
        let text = (0..<1001).map { String($0 % 10) }.joined()
        let cut = OutputCut.keepingEnds(text, 1000)
        XCTAssertLessThanOrEqual(cut.count, 1000)
        guard let (head, omitted, tail) = parts(cut) else { return }
        XCTAssertTrue(text.hasPrefix(head))
        XCTAssertTrue(text.hasSuffix(tail))
        XCTAssertEqual(head.count + omitted + tail.count, text.count, "every character is shown or counted")
        XCTAssertGreaterThan(tail.count, head.count, "the end gets the larger share")
        XCTAssertEqual(OutputCut.omitted(in: cut), omitted)
    }

    func testCutsFallOnLineBreaks() {
        let lines = (1...2000).map { "line \($0) of the build log" }
        let text = lines.joined(separator: "\n")
        let cut = OutputCut.keepingEnds(text, 8_000)
        XCTAssertLessThanOrEqual(cut.count, 8_000)
        guard let (head, omitted, tail) = parts(cut) else { return }
        let headLines = head.split(separator: "\n").map(String.init)
        let tailLines = tail.split(separator: "\n").map(String.init)
        XCTAssertEqual(headLines, Array(lines.prefix(headLines.count)), "whole lines from the start")
        XCTAssertEqual(tailLines, Array(lines.suffix(tailLines.count)), "whole lines up to the last")
        XCTAssertEqual(tailLines.last, "line 2000 of the build log")
        // The two line breaks around the gap are the marker's own.
        XCTAssertEqual(head.count + omitted + tail.count + 2, text.count)
        let left = lines[headLines.count..<(lines.count - tailLines.count)].joined(separator: "\n")
        XCTAssertEqual(left.count, omitted)
    }

    func testCRLFStaysWhole() {
        let lines = (1...1500).map { "row \($0)" }
        let text = lines.joined(separator: "\r\n") + "\r\n"
        let cut = OutputCut.keepingEnds(text, 2_000)
        XCTAssertLessThanOrEqual(cut.count, 2_000)
        guard let (head, omitted, tail) = parts(cut) else { return }
        XCTAssertFalse(head.hasSuffix("\r"), "no half CRLF before the marker")
        XCTAssertFalse(tail.hasPrefix("\n"), "no half CRLF after it")
        XCTAssertTrue(text.hasPrefix(head))
        XCTAssertTrue(text.hasSuffix(tail))
        XCTAssertTrue(tail.hasPrefix("row "), "the end starts at a line")
        XCTAssertEqual(head.count + omitted + tail.count + 2, text.count)
    }

    func testEmojiAndMultiByteStayWhole() {
        let family = "👨‍👩‍👧"  // one character, several scalars
        let text = String(repeating: family + "日本", count: 3000)
        let cut = OutputCut.keepingEnds(text, 1_000)
        XCTAssertLessThanOrEqual(cut.count, 1_000)
        guard let (head, omitted, tail) = parts(cut) else { return }
        XCTAssertTrue(text.hasPrefix(head))
        XCTAssertTrue(text.hasSuffix(tail))
        for character in head + tail { XCTAssertTrue([Character(family), "日", "本"].contains(character)) }
        XCTAssertEqual(head.count + omitted + tail.count, text.count)
        XCTAssertTrue(head.unicodeScalars.last.map { $0 != "\u{200D}" } ?? true, "no zero-width joiner left dangling")
    }

    func testMarkerParsing() {
        XCTAssertEqual(OutputCut.count(inMarker: Substring(OutputCut.marker(12345))), 12345)
        XCTAssertNil(OutputCut.count(inMarker: "… many characters not shown …"))
        XCTAssertNil(OutputCut.count(inMarker: "… ١٢ characters not shown …"), "ASCII digits only")
        XCTAssertNil(OutputCut.count(inMarker: "say … 5 characters not shown …"))
        XCTAssertEqual(OutputCut.omitted(in: "a\n" + OutputCut.marker(3) + "\nb\n" + OutputCut.marker(4) + "\r\nc"), 7)
        XCTAssertEqual(OutputCut.omitted(in: "x … 5 characters not shown … y"), 0, "only a line of its own")
    }

    func testTinyLimits() {
        let text = String(repeating: "x", count: 50)
        for limit in [0, 1, 5, 20] {
            let cut = OutputCut.keepingEnds(text, limit)
            XCTAssertTrue(cut.contains(" characters not shown …"), "limit \(limit): still says it is cut")
            XCTAssertEqual(OutputCut.omitted(in: cut), text.count - cut.filter { $0 == "x" }.count)
        }
    }

    /// A command's output that comes in several lines is joined and stays bounded (#1028).
    func testCommandOutputIsBounded() {
        func user(_ content: String) -> String {
            #"{"type":"user","uuid":"\#(UUID().uuidString)","message":{"role":"user","content":\#(content)}}"#
        }
        let big = (1...3000).map { "out \($0)" }.joined(separator: "\\n")
        let transcript = ChatTranscript(lines: [
            user(#""<bash-input>cat big</bash-input>""#),
            user(#""<bash-stdout>\#(big)</bash-stdout><bash-stderr></bash-stderr>""#),
        ])
        guard case .command(let name, let output) = transcript.items.first else { return XCTFail() }
        XCTAssertEqual(name, "! cat big")
        XCTAssertLessThanOrEqual(output.count, ChatTranscript.resultLimit)
        XCTAssertTrue(output.hasPrefix("out 1\n"))
        XCTAssertTrue(output.hasSuffix("out 3000"), "the end of the output is kept")
        XCTAssertGreaterThan(OutputCut.omitted(in: output), 0)
    }
}
