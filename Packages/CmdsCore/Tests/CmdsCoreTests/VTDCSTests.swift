@testable import CmdsCore
import XCTest

/// DECRQSS and XTGETTCAP: the answers of libghostty's dcs.zig and terminfo/Source.zig.
final class VTDCSTests: XCTestCase {
    private let e = "\u{1B}"

    private func reply(_ input: String, columns: Int = 20) -> String {
        var terminal = VTTerminal(rows: 5, columns: columns)
        return terminal.feed(Array(input.utf8)).map { event in
            guard case .reply(let bytes) = event else { return "<\(event)>" }
            return String(decoding: bytes, as: UTF8.self)
        }.joined()
    }

    private func setting(_ name: String, after input: String = "") -> String { reply("\(input)\(e)P$q\(name)\(e)\\") }

    private func valid(_ value: String) -> String { "\(e)P1$r\(value)\(e)\\" }

    func testAttributes() {
        XCTAssertEqual(setting("m"), valid("0m"))
        XCTAssertEqual(setting("m", after: "\(e)[1;2;3;4;5;7;8;9;53m"), valid("0;1;2;3;4;53;5;7;8;9m"))
        for (code, shown) in [("4:1", "4"), ("4:2", "4:2"), ("4:3", "4:3"), ("4:4", "4:4"), ("4:5", "4:5")] {
            XCTAssertEqual(setting("m", after: "\(e)[\(code)m"), valid("0;\(shown)m"))
        }
        for code in [1, 2, 3, 5, 7, 8, 9, 53, 30, 97] { XCTAssertEqual(setting("m", after: "\(e)[\(code)m"), valid("0;\(code)m")) }
        XCTAssertEqual(setting("m", after: "\(e)[1;44m"), valid("0;1;44m"))
        XCTAssertEqual(setting("m", after: "\(e)[4;58;5;1m"), valid("0;4m"), "not the underline's colour")
        XCTAssertEqual(setting("m", after: "\(e)[31;42m"), valid("0;31;42m"))
        XCTAssertEqual(setting("m", after: "\(e)[37;40m"), valid("0;37;40m"))
        XCTAssertEqual(setting("m", after: "\(e)[90;107m"), valid("0;90;107m"))
        XCTAssertEqual(setting("m", after: "\(e)[38;5;16;48;5;255m"), valid("0;38:5:16;48:5:255m"))
        XCTAssertEqual(setting("m", after: "\(e)[38;2;1;2;3;48;2;4;5;6m"), valid("0;38:2::1:2:3;48:2::4:5:6m"))
    }

    /// What is reported sets the same style again.
    func testTheReportedAttributesSetTheStyle() {
        var style = VTStyle()
        (style.bold, style.faint, style.italic, style.blink) = (true, true, true, true)
        (style.inverse, style.invisible, style.strikethrough, style.overline) = (true, true, true, true)
        style.underline = .curly
        for color in (0...255).map(VTColor.indexed) + [.default, .rgb(1, 20, 255)] {
            (style.foreground, style.background) = (color, color)
            var terminal = VTTerminal(rows: 2, columns: 4)
            _ = terminal.feed(Array("\(e)[\(VTSGR.parameters(of: style))m".utf8))
            XCTAssertEqual(terminal.screen.style, style)
        }
    }

    func testMargins() {
        XCTAssertEqual(setting("r"), valid("1;5r"))
        XCTAssertEqual(setting("r", after: "\(e)[2;4r"), valid("2;4r"))
        XCTAssertEqual(setting("s"), "\(e)P0$r\(e)\\", "no side margins without mode 69")
        XCTAssertEqual(setting("s", after: "\(e)[?69h"), valid("1;20s"))
        XCTAssertEqual(setting("s", after: "\(e)[?69h\(e)[3;8s"), valid("3;8s"))
    }

    func testCursorStyle() {
        XCTAssertEqual(setting(" q"), valid("1 q"))
        XCTAssertEqual(setting(" q", after: "\(e)[?12l"), valid("2 q"))
        // Shape 0 is the user's, also after a reset.
        for (style, number) in [(VTCursorStyle.block, 1), (.underline, 3), (.bar, 5)] {
            var terminal = VTTerminal(rows: 5, columns: 20)
            terminal.cursorStyleDefault = style
            for input in ["", "\(e)[2 q\(e)[0 q", "\(e)c"] {
                XCTAssertEqual(terminal.feed(Array("\(input)\(e)P$q q\(e)\\".utf8)), [.reply(Array(valid("\(number) q").utf8))])
            }
        }
        for shape in 1...6 { XCTAssertEqual(setting(" q", after: "\(e)[\(shape) q"), valid("\(shape) q")) }
        XCTAssertEqual(setting(" q", after: "\(e)[3 q\(e)[?12l"), valid("4 q"))
        XCTAssertEqual(setting(" q", after: "\(e)[6 q\(e)[?12h"), valid("5 q"))
    }

    func testUnknownSettings() {
        for name in ["", "x", "\"p"] { XCTAssertEqual(setting(name), "\(e)P0$r\(e)\\", name) }
        XCTAssertEqual(setting("abc"), "", "too long to be one")
        XCTAssertEqual(setting("m", after: "\(e)P$qfoo\(e)\\"), valid("0m"), "the next is answered")
        XCTAssertEqual(reply("\(e)P$+qm\(e)\\"), "")
        XCTAssertEqual(reply("\(e)P?$qm\(e)\\\(e)P$xm\(e)\\\(e)Pqm\(e)\\\(e)P1000p\(e)\\"), "")
    }

    func testCapabilities() {
        func hex(_ text: String) -> String { text.utf8.map { String(format: "%02X", $0) }.joined() }
        func answer(_ name: String, _ value: String?) -> String { "\(e)P1+r\(hex(name))\(value.map { "=" + hex($0) } ?? "")\(e)\\" }
        func ask(_ names: String) -> String { reply("\(e)P+q\(names)\(e)\\") }
        for (name, value) in [("TN", "xterm-ghostty"), ("Co", "256"), ("RGB", "8"), ("am", nil), ("colors", "256"), ("kbs", "\u{7F}"),
                              ("bel", "\u{7}"), ("kf1", "\(e)OP"), ("Smulx", "\\E[4:%p1%dm"),
                              ("Se", "\(e)[0 q"), ("clear", "\(e)[H\(e)[2J"), ("cr", "\\r")] {
            XCTAssertEqual(ask(hex(name)), answer(name, value), name)
        }
        // Several, in small letters, unknown ones left out.
        XCTAssertEqual(ask("544e;\(hex("nothing"));;who;\(hex("am"))"), answer("TN", "xterm-ghostty") + answer("am", nil))
        XCTAssertEqual(ask(""), "")
        var terminal = VTTerminal(rows: 5, columns: 20)
        XCTAssertEqual(terminal.feed(Array("\(e)P+q\(e)\\".utf8)), [], "no empty reply")
        // Every name at once; far more than that is no request.
        let all = VTTerminfoTable.table.split(separator: "\n").map { hex(String($0.prefix { $0 != " " })) }
        XCTAssertEqual(all.count, 273)
        XCTAssertEqual(ask(all.joined(separator: ";")).components(separatedBy: "P1+r").count, 274)
        XCTAssertLessThan(all.joined(separator: ";").count, 4096)
        XCTAssertEqual(ask(String(repeating: "616D;", count: 4000)), "")
    }
}
