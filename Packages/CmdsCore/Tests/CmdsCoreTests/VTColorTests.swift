import XCTest
@testable import CmdsCore

/// Colours a program sets and asks for (OSC 4, 10-12, 21, 104, 110-112).
final class VTColorTests: XCTestCase {
    private typealias RGB = VTColorScheme.RGB

    private func terminal() -> VTTerminal {
        var t = VTTerminal(rows: 2, columns: 10)
        t.defaultColors = VTColorScheme(foreground: RGB(1, 2, 3), background: RGB(4, 5, 6))
        return t
    }

    private func replies(_ t: inout VTTerminal, _ text: String) -> String {
        t.feed(Array(text.utf8)).map { event in
            guard case .reply(let bytes) = event else { return "\(event)" }
            return String(decoding: bytes, as: UTF8.self)
        }.joined(separator: "|")
    }

    func testSpecs() {
        func parse(_ text: String) -> RGB? { VTColorSpec.parse(text.utf8) }
        for (text, color) in [
            "#fA0": RGB(255, 170, 0), "#ffaa00": RGB(255, 170, 0), "#fffaaa000": RGB(255, 170, 0),
            "#ffffaaaa0000": RGB(255, 170, 0), "fa0": RGB(255, 170, 0), "FFAA00": RGB(255, 170, 0),
            "rgb:f/aa/000": RGB(255, 170, 0), "rgb:7f7f/8000/1": RGB(127, 127, 17), "rgbi:1/0.5/.25": RGB(255, 127, 63),
            "rgbi:+1./-0/0": RGB(255, 0, 0), " \tred ": RGB(255, 0, 0), "Ghost White": RGB(248, 248, 255),
            "GHOSTWHITE": RGB(248, 248, 255), "grey50": RGB(127, 127, 127), "medium spring green": RGB(0, 250, 154),
        ] {
            XCTAssertEqual(parse(text), color, text)
        }
        for text in ["", " ", "#", "#12", "#12345", "#ggg", "rgb:1/2", "rgb:1/2/3/4", "rgb:/1/2", "rgb:12345/1/1",
                     "rgb:+1/1/1", "RGB:1/2/3", "rgbi:1.1/0/0", "rgbi:-0.1/0/0", "rgbi:1e0/0/0", "rgbi:./0/0",
                     "rgbi:1/0/0.0.0", "nocolor", "redd", "blac\u{212A}", String(repeating: "a", count: 5000)] {
            XCTAssertNil(parse(text), text)
        }
    }

    func testTheProgramsColoursAreAnsweredAndReset() {
        var t = terminal()
        // Answered in 16 bits, and ended as the question was.
        XCTAssertEqual(replies(&t, "\u{1B}]10;?\u{07}"), "\u{1B}]10;rgb:0101/0202/0303\u{07}")
        XCTAssertEqual(replies(&t, "\u{1B}]11;?\u{1B}\\"), "\u{1B}]11;rgb:0404/0505/0606\u{1B}\\")
        XCTAssertEqual(replies(&t, "\u{1B}]12;?\u{07}"), "\u{1B}]12;rgb:0101/0202/0303\u{07}", "the text's")
        XCTAssertEqual(replies(&t, "\u{1B}]4;1;?;255;?\u{07}"),
                       "\u{1B}]4;1;rgb:cccc/6666/6666\u{07}\u{1B}]4;255;rgb:eeee/eeee/eeee\u{07}")
        XCTAssertEqual(replies(&t, "\u{1B}]10;red;#00ff00;blue\u{07}\u{1B}]4;1;#010203;200;white\u{07}"), "")
        XCTAssertEqual(t.colors.foreground, RGB(255, 0, 0))
        XCTAssertEqual(t.colors.background, RGB(0, 255, 0))
        XCTAssertEqual(t.colors.cursor, .color(RGB(0, 0, 255)))
        XCTAssertEqual(t.colors.palette[1], RGB(1, 2, 3))
        XCTAssertEqual(t.colors.palette[200], RGB(255, 255, 255))
        XCTAssertEqual(replies(&t, "\u{1B}]10;?;?;?;?\u{07}"), "\u{1B}]10;rgb:ffff/0000/0000\u{07}"
            + "\u{1B}]11;rgb:0000/ffff/0000\u{07}\u{1B}]12;rgb:0000/0000/ffff\u{07}")
        // The user's colours change meanwhile: the program's stay.
        t.defaultColors.foreground = RGB(9, 9, 9)
        XCTAssertEqual(t.colors.foreground, RGB(255, 0, 0))
        // With and without the `;`; with a value it is no reset.
        XCTAssertEqual(replies(&t, "\u{1B}]110\u{07}\u{1B}]111;\u{07}\u{1B}]112;x\u{07}\u{1B}]104;1\u{07}"), "")
        XCTAssertEqual(t.colors.foreground, RGB(9, 9, 9))
        XCTAssertEqual(t.colors.background, RGB(4, 5, 6))
        XCTAssertEqual(t.programColors.cursor, RGB(0, 0, 255))
        XCTAssertEqual(t.programColors.palette, [200: RGB(255, 255, 255)])
        XCTAssertEqual(replies(&t, "\u{1B}]104\u{1B}\\"), "")
        XCTAssertEqual(t.programColors.palette, [:])
    }

    func testWrongOnesEndTheListOrAreLeftOut() {
        var t = terminal()
        XCTAssertEqual(replies(&t, "\u{1B}]4;1;red;256;red;2;red;x;red;3;red\u{07}"), "")
        XCTAssertEqual(Set(t.programColors.palette.keys), [1, 2], "a special colour is passed over, a wrong index ends it")
        XCTAssertEqual(replies(&t, "\u{1B}]4;4;nocolor;5;red\u{07}\u{1B}]4;6\u{07}\u{1B}]4;+7;red\u{07}"), "")
        XCTAssertEqual(Set(t.programColors.palette.keys), [1, 2])
        _ = replies(&t, "\u{1B}]104;256;x;1\u{07}")
        XCTAssertEqual(Set(t.programColors.palette.keys), [2])
        _ = replies(&t, "\u{1B}]104;256\u{07}")
        XCTAssertEqual(Set(t.programColors.palette.keys), [2], "only a special colour")
        _ = replies(&t, "\u{1B}]104;x;300\u{07}")
        XCTAssertEqual(t.programColors.palette, [:], "none that counts: all")
        // The first colour that is wrong ends it.
        _ = replies(&t, "\u{1B}]10;red;nocolor;blue\u{07}")
        XCTAssertEqual(t.programColors.foreground, RGB(255, 0, 0))
        XCTAssertNil(t.programColors.cursor)
        XCTAssertEqual(replies(&t, "\u{1B}]010;?\u{07}\u{1B}]0104\u{07}"), "", "no commands")
        // Other colours do nothing.
        XCTAssertEqual(replies(&t, "\u{1B}]5;0;?\u{07}\u{1B}]13;?\u{07}\u{1B}]17;?\u{07}\u{1B}]4;256;?\u{07}\u{1B}]105\u{07}"), "")
        t.colorReplies = .narrow
        XCTAssertEqual(replies(&t, "\u{1B}]11;?\u{07}"), "\u{1B}]11;rgb:04/05/06\u{07}")
        t.colorReplies = .none
        XCTAssertEqual(replies(&t, "\u{1B}c\u{1B}]11;?\u{07}"), "", "the user's setting, also after a reset")
        t.colorReplies = .wide
        // A sequence does not make a flood of replies.
        let flood = replies(&t, "\u{1B}]4" + String(repeating: ";0;?", count: 5000) + "\u{07}")
        XCTAssertEqual(flood.components(separatedBy: "rgb:").count - 1, VTTerminal.maxColorReplies)
    }

    func testKittysColours() {
        var t = terminal()
        XCTAssertEqual(replies(&t, "\u{1B}]21;foreground=?;cursor=?;1=?;selection_background=?;x=?\u{1B}\\"),
                       "\u{1B}]21;foreground=rgb:01/02/03;cursor=;1=rgb:cc/66/66\u{1B}\\")
        XCTAssertEqual(replies(&t, "\u{1B}]21;background=red;cursor= #00f ;7=rgb:1/2/3;8=nocolor;foreground\u{07}"), "")
        XCTAssertEqual(t.programColors.background, RGB(255, 0, 0))
        XCTAssertEqual(t.programColors.cursor, RGB(0, 0, 255))
        XCTAssertEqual(t.programColors.palette, [7: RGB(17, 34, 51)])
        XCTAssertEqual(replies(&t, "\u{1B}]21;background=;cursor;7=;cursor=?\u{07}"), "\u{1B}]21;cursor=\u{07}")
        XCTAssertEqual(t.programColors, VTProgramColors())
        // The number is written anew; a colour that is not kept is answered without a value.
        XCTAssertEqual(replies(&t, "\u{1B}]21;0005=?\u{07}"), "\u{1B}]21;5=rgb:b2/94/bb\u{07}")
        XCTAssertEqual(replies(&t, "\u{1B}]21;visual_bell=?;cursor_text=red\u{07}"), "\u{1B}]21\u{07}")
        XCTAssertEqual(replies(&t, "\u{1B}]21;x=?;cursor_text=red\u{07}"), "")
        // Unknown names do not count, too many known ones make it do nothing.
        let limit = VTTerminal.maxKittyRequests
        _ = replies(&t, "\u{1B}]21;" + String(repeating: "x=red;", count: 1000) + "1=red\u{07}")
        XCTAssertEqual(t.programColors.palette, [1: RGB(255, 0, 0)])
        _ = replies(&t, "\u{1B}]21;" + String(repeating: "2=red;", count: limit) + "\u{07}")
        _ = replies(&t, "\u{1B}]21;" + String(repeating: "3=red;", count: limit + 1) + "\u{07}")
        XCTAssertEqual(Set(t.programColors.palette.keys), [1, 2])
    }

    func testResets() {
        for reset in ["\u{1B}c", "\u{1B}[!p"] {
            var t = terminal()
            _ = replies(&t, "\u{1B}]10;red;blue;white\u{07}\u{1B}]4;1;red\u{07}\(reset)")
            XCTAssertEqual(t.programColors.palette, [:])
            XCTAssertEqual(t.programColors.foreground, RGB(255, 0, 0), "stays, as in libghostty")
            XCTAssertEqual(t.programColors.background, RGB(0, 0, 255))
            XCTAssertEqual(t.programColors.cursor, RGB(255, 255, 255))
            XCTAssertEqual(t.defaultColors.background, RGB(4, 5, 6))
        }
    }

    func testTheUsersCursorColour() {
        var t = terminal()
        t.defaultColors.cursor = .color(RGB(7, 8, 9))
        XCTAssertEqual(replies(&t, "\u{1B}]12;?\u{07}"), "\u{1B}]12;rgb:0707/0808/0909\u{07}")
        t.defaultColors.cursor = .cellForeground
        XCTAssertEqual(replies(&t, "\u{1B}]12;?\u{07}"), "\u{1B}]12;rgb:0101/0202/0303\u{07}")
    }

    func testTheAppearanceIsReported() throws {
        var t = terminal()
        XCTAssertEqual(replies(&t, "\u{1B}[?996n"), "\u{1B}[?997;2n")
        t.isDark = true
        XCTAssertEqual(replies(&t, "\u{1B}[?996n\u{1B}[?2031h\u{1B}[?2031$p"), "\u{1B}[?997;1n|\u{1B}[?2031;1$y")
        XCTAssertTrue(t.reportsColorScheme)
        _ = replies(&t, "\u{1B}c")
        XCTAssertFalse(t.reportsColorScheme)
        XCTAssertTrue(t.isDark, "the view's, not the program's")
    }
}
