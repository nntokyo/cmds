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
        // The line breaks at the cuts are not shown (the marker's own are) and count as left out.
        XCTAssertEqual(head.count + omitted + tail.count, text.count)
        let left = lines[headLines.count..<(lines.count - tailLines.count)].joined(separator: "\n")
        XCTAssertEqual(left.count + 2, omitted)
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
        XCTAssertEqual(head.count + omitted + tail.count, text.count)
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
        let m = OutputCut.marker
        XCTAssertEqual(OutputCut.count(inMarker: Substring(m(12345))), 12345)
        XCTAssertNil(OutputCut.count(inMarker: "… 5 characters not shown …"), "without the sentinels: real output")
        XCTAssertNil(OutputCut.count(inMarker: "\u{2063}… many characters not shown …\u{2063}"))
        XCTAssertNil(OutputCut.count(inMarker: "\u{2063}… ١٢ characters not shown …\u{2063}"), "ASCII digits only")
        XCTAssertNil(OutputCut.count(inMarker: "\u{2063}… 99999999999999999999 characters not shown …\u{2063}"))
        XCTAssertEqual(OutputCut.omitted(in: "a\n" + m(3) + "\nb\n" + m(4) + "\r\nc"), 7)
        XCTAssertEqual(OutputCut.omitted(in: "x " + m(5) + " y"), 0, "only a line of its own")
        XCTAssertEqual(OutputCut.omitted(in: "… 5 characters not shown …"), 0, "a `cat` of an exported chat")
    }

    func testReplacingMarkersKeepsTheRest() {
        let text = "a\r\n" + OutputCut.marker(42) + "\r\nb\n… 1 characters not shown …\nc"
        XCTAssertEqual(OutputCut.replacingMarkers(in: text) { "<\($0)>" },
                       "a\r\n<42>\r\nb\n… 1 characters not shown …\nc", "line breaks and look-alikes as they were")
        XCTAssertEqual(OutputCut.plainMarkers(OutputCut.marker(7)), "… 7 characters not shown …")
        XCTAssertEqual(OutputCut.replacingMarkers(in: "plain\r\ntext") { _ in "x" }, "plain\r\ntext")
    }

    func testTinyLimits() {
        let text = String(repeating: "x", count: 50)
        for limit in [0, 1, 5, 20, 37] {
            let cut = OutputCut.keepingEnds(text, limit)
            XCTAssertEqual(cut, OutputCut.marker(50), "limit \(limit): only the marker")
            XCTAssertEqual(OutputCut.omitted(in: cut), 50)
        }
        let roomy = OutputCut.keepingEnds(text, 45)
        XCTAssertLessThanOrEqual(roomy.count, 45)
        XCTAssertEqual(OutputCut.omitted(in: roomy) + roomy.filter { $0 == "x" }.count, 50)
    }

    /// A cut never splits a terminal escape sequence, so drawing or copying (escapes taken out) keeps the marker
    /// and the end: an unfinished link (OSC 8) or colour (CSI) at the cut would otherwise take them.
    func testCutKeepsEscapeSequencesWhole() {
        let link = "\u{1b}]8;;https://example.com/" + String(repeating: "p", count: 300) + "\u{1b}\\"
        let color = "\u{1b}[38;2;255;128;0m"
        // One long line (no line break to move a cut to), full of links and colours.
        let text = String(repeating: link + "link" + "\u{1b}]8;;\u{1b}\\ " + color + "word\u{1b}[0m ", count: 60) + "THE END"
        for limit in [1_000, 2_000, 3_333, 8_000] {
            let cut = OutputCut.keepingEnds(text, limit)
            XCTAssertLessThanOrEqual(cut.count, limit)
            let plain = ChatStyledText.withoutEscapes(cut)
            XCTAssertEqual(OutputCut.omitted(in: plain), OutputCut.omitted(in: cut), "limit \(limit): the marker survives")
            XCTAssertGreaterThan(OutputCut.omitted(in: plain), 0)
            XCTAssertTrue(plain.hasSuffix("THE END"), "limit \(limit): the end survives")
            XCTAssertFalse(plain.contains("8;;"), "limit \(limit): no half sequence left as text")
            guard let (head, omitted, tail) = parts(cut) else { return }
            XCTAssertEqual(head.count + omitted + tail.count, text.count)
            XCTAssertTrue(ChatStyledText.withoutEscapes(head + "X").hasSuffix("X"), "limit \(limit): the start ends no sequence half")
            XCTAssertTrue(["l", " ", "w", "T"].contains(ChatStyledText.withoutEscapes(tail).first),
                          "limit \(limit): the end begins after a sequence, not in it")
        }
    }

    /// Escapes are taken out without ever taking a line break: an unfinished sequence ends at one.
    func testUnfinishedEscapesStopAtLineBreaks() {
        XCTAssertEqual(ChatStyledText.withoutEscapes("a\u{1b}]8;;https://x\nnext\u{07}line"), "a\nnext\u{07}line".replacingOccurrences(of: "\u{07}", with: ""))
        XCTAssertEqual(ChatStyledText.withoutEscapes("a\u{1b}[31\nb"), "a\nb", "a CSI never ends at LF")
        XCTAssertEqual(ChatStyledText.withoutEscapes("a\u{1b}\nb"), "a\nb")
        XCTAssertEqual(ChatStyledText.withoutEscapes("a\u{1b}[31mred\u{1b}[0m\n"), "ared\n")
    }

    /// A text cut again (the phone, an export) says how much is missing in all.
    func testCuttingAgainKeepsTheTotal() {
        let text = (1...5000).map { "row \($0)" }.joined(separator: "\n")
        let once = OutputCut.keepingEnds(text, 8_000)
        let twice = OutputCut.keepingEnds(once, 2_000)
        XCTAssertLessThanOrEqual(twice.count, 2_000)
        guard let (head, omitted, tail) = parts(twice) else { return }
        XCTAssertTrue(text.hasPrefix(head))
        XCTAssertTrue(text.hasSuffix(tail))
        XCTAssertEqual(head.count + omitted + tail.count, text.count, "the first cut's characters are counted too")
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

    /// Two parts of 20,000 characters, each cut on its own then joined and cut again: about 40,000 reported missing.
    func testCommandOutputInPartsCountsAll() {
        func user(_ content: String) -> String {
            #"{"type":"user","uuid":"\#(UUID().uuidString)","message":{"role":"user","content":\#(content)}}"#
        }
        let part = String(repeating: "y", count: 20_000)
        let transcript = ChatTranscript(lines: [
            user(#""<bash-input>make</bash-input>""#),
            user(#""<bash-stdout>\#(part)</bash-stdout>""#),
            user(#""<bash-stderr>\#(part)</bash-stderr>""#),
        ])
        guard case .command(_, let output) = transcript.items.first else { return XCTFail() }
        XCTAssertLessThanOrEqual(output.count, ChatTranscript.resultLimit)
        let shown = output.filter { $0 == "y" }.count
        XCTAssertEqual(OutputCut.omitted(in: output) + shown, 40_001, "every character shown or counted (the joining line break too)")
    }

    // MARK: Long and unfinished escape sequences (#1143)

    /// Limit 4,039: 4,000 kept, the first 1,000 from the start and 3,000 from the end.
    private let limit = 4_039

    /// An OSC 52 copy longer than a link (base64 on one line) cut on the end's side: the end begins after it, not
    /// in its base64.
    func testTailInsideLongClipboardSequence() {
        let base64 = String(repeating: "Q", count: 10_000)
        let ends = String(repeating: "t", count: 2_000)
        for terminator in ["\u{07}", "\u{1b}\\", ""] {
            let text = String(repeating: "h", count: 1_500) + "\n\u{1b}]52;c;" + base64 + terminator + "after\n" + ends
            let cut = OutputCut.keepingEnds(text, limit)
            XCTAssertLessThanOrEqual(cut.count, limit)
            guard let (head, omitted, tail) = parts(cut) else { return }
            XCTAssertFalse(tail.contains("Q"), "no base64 shown as text (terminator \(terminator.debugDescription))")
            XCTAssertEqual(tail, terminator.isEmpty ? ends : "after\n" + ends)
            XCTAssertEqual(head.count + omitted + tail.count, text.count)
        }
    }

    /// A start cut between an ST's ESC and its backslash ends before the link's opener, not inside the link.
    func testHeadCutOnStringTerminator() {
        let opener = "\u{1b}]8;;https://example.com/page"
        let prefix = String(repeating: "x", count: 999 - opener.count)
        // The ST's ESC is character 999, its backslash character 1,000: where the start is cut.
        let text = prefix + opener + "\u{1b}\\" + "link\u{1b}]8;;\u{1b}\\ " + String(repeating: "y", count: 20_000) + " END"
        XCTAssertEqual(Array(text)[999], "\u{1b}")
        let cut = OutputCut.keepingEnds(text, limit)
        guard let (head, omitted, tail) = parts(cut) else { return }
        XCTAssertEqual(head, prefix, "the start ends before the link it would cut")
        XCTAssertTrue(tail.hasSuffix(" END"))
        XCTAssertEqual(head.count + omitted + tail.count, text.count)
    }

    /// Progress output (lines ended by CR only) after an unfinished title: the end begins at most one CR on, not at
    /// the next LF thousands of characters later.
    func testTailNeverPassesTheNextLineBreak() {
        let steps = (0..<300).map { "\rprogress \(String(format: "%05d", $0))%" }.joined() // 16 characters each
        let text = String(repeating: "h", count: 1_500) + "\n\u{1b}]0;title" + steps + "\nDONE"
        let cut = OutputCut.keepingEnds(text, limit)
        guard let (head, omitted, tail) = parts(cut) else { return }
        XCTAssertTrue(tail.hasSuffix("\nDONE"))
        XCTAssertGreaterThan(tail.count, 3_000 - 2 * 16 - 1, "the end moves to a CR near the cut, no further")
        XCTAssertTrue(tail.hasPrefix("progress "))
        XCTAssertEqual(head.count + omitted + tail.count, text.count)
    }

    /// A run of ESCs (binary output) or of unfinished OSCs: the start moves back at most twice, quickly.
    func testEscapeRunsStayQuick() {
        for unit in ["\u{1b}]x", "\u{1b}"] {
            let text = String(repeating: unit, count: 20_000)
            let started = Date()
            let cut = OutputCut.keepingEnds(text, limit)
            XCTAssertLessThan(Date().timeIntervalSince(started), 2)
            XCTAssertLessThanOrEqual(cut.count, limit)
            guard let (head, omitted, tail) = parts(cut) else { return }
            XCTAssertGreaterThan(head.count, 900, "the start is kept, not walked back to nothing")
            XCTAssertEqual(head.count + omitted + tail.count, text.count)
        }
    }

    // MARK: What the chat view shows before Show All (#1143)

    private func preview(_ output: String, omitted: Int = 0) -> OutputPreview {
        OutputPreview(output, omitted: omitted, shownLines: 40, maxLines: 1_000, maxCharacters: 10_000)
    }

    private func numbered(_ count: Int) -> String { (1...count).map { "line \($0)" }.joined(separator: "\n") }

    func testPreviewOfShortOutputHasNoButton() {
        XCTAssertEqual(preview("a\nb\nc").more, .none)
        XCTAssertEqual(preview("a\nb\nc").text, "a\nb\nc")
        XCTAssertEqual(preview(numbered(40)).more, .none, "40 lines: all shown")
        XCTAssertEqual(preview(numbered(40) + "\n").lines, 40, "a final line break adds no line")
        XCTAssertEqual(preview("a\r\nb\r\n").lines, 2, "CRLF counts once, the final one adds no line")
        let forty = (1...40).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n"
        XCTAssertEqual(preview(forty).more, .none)
        XCTAssertEqual(preview(forty).text, forty, "40 lines and a final CRLF: shown whole, no \"…\"")
        XCTAssertEqual(preview(numbered(40) + "\n").text, numbered(40) + "\n")
    }

    func testPreviewOfLongOutputShowsFirstLines() {
        let p = preview(numbered(41))
        XCTAssertEqual(p.more, .all(lines: 41))
        XCTAssertEqual(p.text, numbered(40) + "\n…")
        XCTAssertEqual(preview(numbered(100), omitted: 7).more, .kept(lines: 100), "a cut output says its lines are the kept ones")
    }

    func testPreviewOfLongLinesIsCutByCharacters() {
        let p = preview(String(repeating: "w", count: 20_000) + "\nshort")
        XCTAssertEqual(p.lines, 2)
        XCTAssertEqual(p.more, .all(lines: 2), "few lines, but too long to show at once")
        XCTAssertEqual(p.text.count, 10_000 + 2)
        XCTAssertTrue(p.text.hasSuffix("\n…"))
    }

    func testPreviewOfVeryLongOutputSaysHowMuchItShows() {
        XCTAssertEqual(preview(numbered(1_500)).more, .some(shown: 1_000, lines: 1_500, kept: false))
        XCTAssertEqual(preview(numbered(1_500), omitted: 9).more, .some(shown: 1_000, lines: 1_500, kept: true),
                       "over 1,000 kept lines: the label says both")
    }

    /// The chat view holds at most 100,000 characters of an output (a diff is not cut when read).
    func testChatViewCapKeepsStartAndEnd() {
        let diff = (1...20_000).map { "+ added line \($0)" }.joined(separator: "\n")
        let cut = OutputCut.keepingEnds(diff, 100_000)
        XCTAssertLessThanOrEqual(cut.count, 100_000)
        XCTAssertTrue(cut.hasPrefix("+ added line 1\n"))
        XCTAssertTrue(cut.hasSuffix("+ added line 20000"))
        XCTAssertEqual(OutputCut.omitted(in: cut) + cut.count - OutputCut.marker(OutputCut.omitted(in: cut)).count - 2, diff.count)
    }
}
