@testable import CmdsCore
import XCTest

/// Text, what moves and changes it, and resizes, against libghostty (#1193, #1205): `VTPrinting/cases.txt` and, with
/// resizes, `resizes.txt` have random inputs with what libghostty-vt showed for them. `scripts/vt/compare-printing.py` makes many more and compares them.
final class VTPrintingTests: XCTestCase {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("VTPrinting")

    /// Output, and the size the terminal gets after it (nil: it keeps its own).
    private struct Part {
        var bytes: [UInt8]
        var size: (rows: Int, columns: Int)?
    }

    func testAsLibghosttyShowsIt() throws { try check("cases.txt") }

    func testResizesAsInLibghostty() throws { try check("resizes.txt") }

    private func check(_ file: String) throws {
        let lines = try String(contentsOf: Self.folder.appendingPathComponent(file), encoding: .utf8).split(separator: "\n")
        XCTAssertGreaterThan(lines.count, 300)
        for line in lines {
            let fields = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            let parts = fields[2].split(separator: ",").map { part -> Part in
                let values = part.split(separator: ";", omittingEmptySubsequences: false)
                let hex = values[0], rows = Int(values[1]) ?? 0, columns = Int(values[2]) ?? 0
                let bytes = stride(from: 0, to: hex.utf8.count, by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) }
                return Part(bytes: bytes, size: rows > 0 ? (rows, columns) : nil)
            }
            XCTAssertEqual(Self.shown(parts, rows: Int(fields[0])!, columns: Int(fields[1])!), fields[3], fields[2])
        }
    }

    /// For the script: writes VT_PRINTING_COUNT inputs and what this engine shows to the folder VT_PRINTING, with
    /// VT_PRINTING_RESIZES also resizes.
    func testWriteInputs() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["VT_PRINTING"], let count = environment["VT_PRINTING_COUNT"].flatMap(Int.init) else {
            throw XCTSkip("only for scripts/vt/compare-printing.py")
        }
        let resizes = environment["VT_PRINTING_RESIZES"] != nil
        var input = Data(), shown = ""
        for seed in 0..<count {
            var random = Random(seed: UInt64(seed))
            let rows = 1 + random.next(6), columns = 2 + random.next(12)
            let parts = (0..<(resizes ? 1 + random.next(4) : 1)).map { _ in
                Part(bytes: Array(random.text().utf8), size: resizes ? (1 + random.next(7), 2 + random.next(14)) : nil)
            }
            func write(_ numbers: Int...) { for n in numbers { withUnsafeBytes(of: UInt32(n)) { input.append(contentsOf: $0) } } }
            write(rows, columns, parts.count)
            for part in parts {
                write(part.bytes.count)
                input.append(contentsOf: part.bytes)
                write(part.size?.rows ?? 0, part.size?.columns ?? 0)
            }
            shown += Self.shown(parts, rows: rows, columns: columns) + "\n"
        }
        try input.write(to: URL(fileURLWithPath: folder + "/inputs"))
        try shown.write(toFile: folder + "/shown", atomically: false, encoding: .utf8)
    }

    /// As `scripts/vt/print-reference.c` writes it.
    private static func shown(_ parts: [Part], rows: Int, columns: Int) -> String {
        var terminal = VTTerminal(rows: rows, columns: columns)
        // The library, unlike the app, leaves a prompt as it is unless the shell says it draws it anew.
        terminal.screen.shellRedrawsPrompt = .none
        for part in parts {
            terminal.feed(part.bytes)
            if let size = part.size { terminal.resize(rows: size.rows, columns: size.columns) }
        }
        let screen = terminal.screen
        let history = screen.onAlternateScreen ? "" : screen.scrollback.map(Self.shown).joined()
        return history + "|" + screen.grid.map(Self.shown).joined()
            + " \(screen.cursorRow),\(screen.cursorColumn),\(screen.pendingWrap ? 1 : 0)"
    }

    private static func shown(_ row: VTRow) -> String {
        row.cells.map { cell in
            let style = shown(cell.style) + (cell.link == 0 ? "" : "L") + (cell.isProtected ? "P" : "")
            return ["t", "", "W"][Int(cell.width)] + cell.text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "+")
                + (style.isEmpty ? "" : "~" + style) + ","
        }.joined() + (row.wrapped ? "w" : "") + ["", "p", "c"][Int(row.prompt.rawValue)] + "/"
    }

    private static func shown(_ style: VTStyle) -> String {
        func color(_ name: String, _ color: VTColor) -> String {
            switch color {
            case .default: ""
            case .indexed(let index): name + "\(index)"
            case .rgb(let r, let g, let b): name + String(format: "%02x%02x%02x", r, g, b)
            }
        }
        let flags: [(Bool, String)] = [(style.bold, "B"), (style.faint, "F"), (style.italic, "I"), (style.blink, "K"),
                                       (style.inverse, "V"), (style.invisible, "H"), (style.strikethrough, "S"), (style.overline, "O")]
        return color("f", style.foreground) + color("b", style.background) + color("u", style.underlineColor)
            + (style.underline == .none ? "" : "U\(style.underline.rawValue)") + flags.map { $0.0 ? $0.1 : "" }.joined()
    }

    private struct Random {
        private var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }

        mutating func next(_ n: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(n))
        }

        mutating func pick(_ from: [String]) -> String { from[next(from.count)] }

        /// Characters that join, are wide or have a width of their own, one of each kind the tables know.
        private static let characters: [UInt32] = [
            0x41, 0x31, 0x23, 0x2A, 0xE9, 0xA9, 0x301, 0x308, 0x600, 0x605, 0x6DD, 0x70F, 0x890, 0x8E2, 0x93E, 0x940, 0x94D, 0x915,
            0x937, 0x903, 0xE33, 0xE01, 0x1000, 0x102B, 0x1039, 0x1100, 0x1161, 0x11A8, 0x115F, 0x1160, 0x3164, 0xAC00, 0xAC01, 0xA960,
            0xD7B0, 0xD7CB, 0x200B, 0x200C, 0x200D, 0x200E, 0x2028, 0x2060, 0xFEFF, 0xAD, 0x20E3, 0x261D, 0x2764, 0x2695, 0x231A,
            0x2E3A, 0x1ADE, 0x3042, 0x65E5, 0x3099, 0x309B, 0xFF76, 0xFF9E, 0xFE0E, 0xFE0F, 0xFE00, 0xFFFD, 0xE000, 0x1F468, 0x1F469,
            0x1F467, 0x1F525, 0x1F44D, 0x1F3FB, 0x1F3FF, 0x1F600, 0x1F1EF, 0x1F1F5, 0x1F3F4, 0xE0067, 0xE007F, 0xE0100, 0x110BD,
            0x110CD, 0x11A3A, 0x1CF5, 0x1D165, 0x6D1, 0x302E, 0x1F02C, 0x20000, 0x10FFFD, 0x85, 0x9B,
        ]

        private mutating func character() -> String {
            if next(12) == 0, let scalar = Unicode.Scalar(UInt32(0xA0 + next(0x1FF60))) { return String(Character(scalar)) }
            return Unicode.Scalar(Self.characters[next(Self.characters.count)]).map { String(Character($0)) } ?? ""
        }

        mutating func text() -> String {
            var text = ""
            for _ in 0..<(4 + next(40)) {
                switch next(24) {
                case 0...7: text += character()
                case 8: text += pick(["a", "xyz", " ", "日本"])
                case 9: text += pick(["\u{1B}[1m", "\u{1B}[m", "\u{1B}[41m", "\u{1B}[4:3;7;38;2;1;2;3m", "\u{1B}[49m",
                                      "\u{1B}]8;;http://a/\u{7}", "\u{1B}]8;;\u{7}", "\r\n", "\r\n", "\r\n", "\u{1B}[C", "\u{1B}[D", "\u{1B}[2D",
                                      "\u{1B}[\(1 + next(40))D", "\r"])
                case 10: text += "\u{1B}[\(1 + next(6));\(1 + next(13))H"
                case 11: text += pick(["\t", "\u{8}", "\u{1B}M", "\u{1B}D", "\u{1B}E", "\n", "\u{1B}6", "\u{1B}9",
                                       "\u{1B}[" + pick(["", "0", "1", "2", "3", "9", "1;2"]) + pick(["'}", "'~"])])
                case 12: text += "\u{1B}[\(next(5))b"
                case 13: text += pick(["\u{1B}[?7l", "\u{1B}[?7h", "\u{1B}[?7h", "\u{1B}[?45h", "\u{1B}[?1045h", "\u{1B}[?45l", "\u{1B}[?1045l",
                                       "\u{1B}[?" + pick(["6", "7", "45", "69", "1045", "6;7;45;69;1045"]) + pick(["s", "r", "r"])])
                case 14: text += pick(["\u{1B}[4h", "\u{1B}[4l", "\u{1B}[4l", "\u{1B}V", "\u{1B}W", "\u{1B}[1\"q", "\u{1B}[" + pick(["", "0", "2", "3"]) + "\"q"])
                case 15: text += "\u{1B}[?69h\u{1B}[\(1 + next(4));\(4 + next(8))s"
                case 16: text += "\u{1B}[\(next(4))" + pick(["X", "P", "@", "K", "J", "L", "M", "S", "T", "I", "Z"])
                case 17: text += pick(["\u{1B}7", "\u{1B}8", "\u{1B}(0q\u{1B}(B", "\u{1B}*0\u{1B}N"])
                case 18: text += "\u{1B}[\(1 + next(3));\(2 + next(5))r"
                case 19: text += pick(["\u{1B}[?6h", "\u{1B}[?6l", "\u{1B}[?1049h", "\u{1B}[?1049l"])
                case 20: text += "\u{1B}[?" + pick(["47", "1047", "1048"]) + pick(["h", "l"])
                case 21: text += "\u{1B}[" + pick(["", "0", "1", "2", "5", "1;2", "2;3;4", ";", "0;2", "2;", "1;2;", ";1", "2:1", "1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1;1"])
                    + pick("aedGEFABCDkjHfWgrsu`XPKJbILMSTZ@m".map(String.init))
                case 22: text += pick(["\u{1B}#8", "\u{1B}[!p", "\u{1B}[?2027l", "\u{1B}[?2027l", "\u{1B}[?2027h", "\u{1B}[1$}", "\u{1B}[0$}", "\u{1B}[$}", "\u{1B}H", "\u{1B}[3g", "\u{1B}[g", "\u{1B}[?5W", "\u{1B}[?69l", "\u{1B}[20h", "\u{1B}[20l",
                                       "\u{1B}]133;A\u{7}", "\u{1B}]133;A;redraw=1\u{7}", "\u{1B}]133;B\u{7}", "\u{1B}]133;C\u{7}", "\u{1B}]133;C\u{7}",
                                       "\u{1B}]133;A;k=c\u{7}", "\u{1B}]133;A;redraw=last\u{7}", "\u{1B}]133;A;redraw=0\u{7}"])
                default: text += pick(["\u{1B}[1J", "\u{1B}[2J", "\u{1B}[J", "\u{1B}[3J", "\u{1B}[22J", "\u{1B}[K", "\u{1B}[3K",
                                       "\u{1B}[?" + pick(["", "1", "2", "3", "22", "1;2"]) + pick(["J", "K"])])
                }
            }
            return text
        }
    }
}
