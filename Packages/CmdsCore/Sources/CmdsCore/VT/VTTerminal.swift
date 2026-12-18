import Foundation

/// What the program asked of the host, besides drawing (#1047): the `TerminalSurfaceDelegate` reports.
public enum VTEvent: Equatable, Sendable {
    case title(String)
    case workingDirectory(String)
    case bell
    /// OSC 9 / OSC 777;notify.
    case notification(title: String, body: String)
    /// OSC 9;4: state 0 removes it.
    case progress(state: Int, percent: Int?)
    /// OSC 133: A prompt start, B input start, C output start, D end (with the exit code, if given).
    case promptMark(Character, exitCode: Int?)
    /// OSC 52: the program wants to set the clipboard (the host asks the person first).
    case clipboardWrite(String)
    /// Bytes to send back to the program (device attributes, cursor position, mode reports).
    case reply([UInt8])
}

/// A terminal: `VTParser` feeding `VTScreen`, with the modes the input side needs and the events the host reports.
public struct VTTerminal: Sendable {
    public private(set) var screen: VTScreen
    private var parser = VTParser()
    /// Grapheme being built from scalars (a base and its combining marks, ZWJ sequences, flags).
    private var pending: [Unicode.Scalar] = []

    // Modes the input encoder reads.
    public private(set) var applicationCursorKeys = false
    public private(set) var applicationKeypad = false
    public private(set) var bracketedPaste = false
    public private(set) var focusReporting = false
    /// 1000 press/release, 1002 with drags, 1003 any motion; nil: off.
    public private(set) var mouseTracking: Int?
    public private(set) var sgrMouse = false
    /// Kitty keyboard protocol flags (CSI > u pushes, CSI < u pops).
    public private(set) var kittyKeyboard: [Int] = []
    public private(set) var cursorShape = 0
    public private(set) var title = ""

    public init(rows: Int, columns: Int, scrollbackLimit: Int = 10_000) {
        screen = VTScreen(rows: rows, columns: columns, scrollbackLimit: scrollbackLimit)
    }

    public mutating func resize(rows: Int, columns: Int) {
        flushGrapheme()
        screen.resize(rows: rows, columns: columns)
    }

    /// Feeds program output; returns the events it raised, in order.
    @discardableResult
    public mutating func feed<S: Sequence>(_ bytes: S) -> [VTEvent] where S.Element == UInt8 {
        var events: [VTEvent] = []
        var parser = self.parser
        parser.feed(bytes) { action in handle(action, &events) }
        self.parser = parser
        flushGrapheme()
        return events
    }

    // MARK: Dispatch

    private mutating func handle(_ action: VTAction, _ events: inout [VTEvent]) {
        if case .print(let scalar) = action {
            // A combining mark, a variation selector or a joiner (or what follows a joiner) stays with the grapheme.
            if let last = pending.last, VTWidth.extends(scalar, after: last) {
                pending.append(scalar)
            } else {
                flushGrapheme()
                pending.append(scalar)
            }
            return
        }
        flushGrapheme()
        switch action {
        case .print: break
        case .execute(let byte): execute(byte, &events)
        case .csi(let params, let marker, let intermediates, let final): csi(params, marker, intermediates, final, &events)
        case .esc(let intermediates, let final): esc(intermediates, final)
        case .osc(let bytes): osc(bytes, &events)
        case .dcs: break // DECRQSS, sixel, tmux passthrough: not yet
        }
    }

    private mutating func flushGrapheme() {
        guard !pending.isEmpty else { return }
        var text = ""
        text.unicodeScalars.append(contentsOf: pending)
        screen.print(text, width: VTWidth.width(of: pending))
        pending.removeAll(keepingCapacity: true)
    }

    private mutating func execute(_ byte: UInt8, _ events: inout [VTEvent]) {
        switch byte {
        case 0x07: events.append(.bell)
        case 0x08: screen.backspace()
        case 0x09: screen.tab()
        case 0x0A, 0x0B, 0x0C: screen.newLine()
        case 0x0D: screen.carriageReturn()
        default: break
        }
    }

    private static func value(_ params: [[Int]], _ index: Int, default fallback: Int) -> Int {
        guard index < params.count, let first = params[index].first, first >= 0 else { return fallback }
        return first
    }

    private mutating func csi(_ params: [[Int]], _ marker: UInt8?, _ intermediates: [UInt8], _ final: UInt8,
                              _ events: inout [VTEvent]) {
        let p0 = Self.value(params, 0, default: 1)
        if marker == UInt8(ascii: "?") {
            if final == UInt8(ascii: "h") || final == UInt8(ascii: "l") {
                for param in params { setPrivateMode(param.first ?? -1, final == UInt8(ascii: "h")) }
            }
            return
        }
        if marker == UInt8(ascii: ">") {
            switch final {
            case UInt8(ascii: "c"): events.append(.reply(Array("\u{1B}[>1;10;0c".utf8))) // secondary DA
            case UInt8(ascii: "u"): kittyKeyboard.append(Self.value(params, 0, default: 0))
            default: break
            }
            return
        }
        if marker == UInt8(ascii: "<"), final == UInt8(ascii: "u") {
            let n = min(Self.value(params, 0, default: 1), kittyKeyboard.count)
            kittyKeyboard.removeLast(n)
            return
        }
        if marker != nil { return }
        if intermediates == [UInt8(ascii: " ")], final == UInt8(ascii: "q") { cursorShape = Self.value(params, 0, default: 0); return }
        if !intermediates.isEmpty { return }
        switch final {
        case UInt8(ascii: "@"): screen.insertBlanks(p0)
        case UInt8(ascii: "A"): screen.moveRelative(rows: -p0, columns: 0)
        case UInt8(ascii: "B"), UInt8(ascii: "e"): screen.moveRelative(rows: p0, columns: 0)
        case UInt8(ascii: "C"), UInt8(ascii: "a"): screen.moveRelative(rows: 0, columns: p0)
        case UInt8(ascii: "D"): screen.moveRelative(rows: 0, columns: -p0)
        case UInt8(ascii: "E"): screen.moveRelative(rows: p0, columns: 0); screen.carriageReturn()
        case UInt8(ascii: "F"): screen.moveRelative(rows: -p0, columns: 0); screen.carriageReturn()
        case UInt8(ascii: "G"), UInt8(ascii: "`"): screen.moveTo(row: screen.cursorRow - (screen.originMode ? screen.scrollTop : 0), column: p0 - 1)
        case UInt8(ascii: "H"), UInt8(ascii: "f"): screen.moveTo(row: p0 - 1, column: Self.value(params, 1, default: 1) - 1)
        case UInt8(ascii: "I"): screen.tab(p0)
        case UInt8(ascii: "J"): screen.eraseDisplay(Self.value(params, 0, default: 0))
        case UInt8(ascii: "K"): screen.eraseLine(Self.value(params, 0, default: 0))
        case UInt8(ascii: "L"): screen.insertLines(p0)
        case UInt8(ascii: "M"): screen.deleteLines(p0)
        case UInt8(ascii: "P"): screen.deleteCharacters(p0)
        case UInt8(ascii: "S"): screen.scrollUp(p0)
        case UInt8(ascii: "T"): screen.scrollDown(p0)
        case UInt8(ascii: "X"): screen.eraseCharacters(p0)
        case UInt8(ascii: "Z"): screen.backTab(p0)
        case UInt8(ascii: "b"):
            if let last = screen.lastPrinted {
                for _ in 0..<min(p0, 65_535) { screen.print(last, width: VTWidth.width(of: Array(last.unicodeScalars))) }
            }
        case UInt8(ascii: "c"): events.append(.reply(Array("\u{1B}[?62;22c".utf8))) // primary DA: VT220 with ANSI colour
        case UInt8(ascii: "d"): screen.moveTo(row: p0 - 1, column: screen.cursorColumn)
        case UInt8(ascii: "g"):
            let mode = Self.value(params, 0, default: 0)
            if mode == 0 { screen.clearTabStops(all: false) } else if mode == 3 { screen.clearTabStops(all: true) }
        case UInt8(ascii: "h"), UInt8(ascii: "l"):
            if Self.value(params, 0, default: 0) == 4 { screen.setInsert(final == UInt8(ascii: "h")) }
        case UInt8(ascii: "m"): sgr(params)
        case UInt8(ascii: "n"):
            switch Self.value(params, 0, default: 0) {
            case 5: events.append(.reply(Array("\u{1B}[0n".utf8)))
            case 6: events.append(.reply(Array("\u{1B}[\(screen.cursorRow + 1);\(screen.cursorColumn + 1)R".utf8)))
            default: break
            }
        case UInt8(ascii: "r"):
            screen.setScrollRegion(top: Self.value(params, 0, default: 1), bottom: Self.value(params, 1, default: screen.rows))
        case UInt8(ascii: "s"): screen.saveCursor()
        case UInt8(ascii: "u"): screen.restoreCursor()
        default: break
        }
    }

    private mutating func setPrivateMode(_ mode: Int, _ on: Bool) {
        switch mode {
        case 1: applicationCursorKeys = on
        case 6: screen.setOrigin(on)
        case 7: screen.setAutowrap(on)
        case 25: screen.setCursorVisible(on)
        case 47, 1047: screen.setAlternateScreen(on)
        case 1048: if on { screen.saveCursor() } else { screen.restoreCursor() }
        case 1049: screen.setAlternateScreen(on)
        case 1000, 1002, 1003: mouseTracking = on ? mode : nil
        case 1004: focusReporting = on
        case 1006: sgrMouse = on
        case 2004: bracketedPaste = on
        default: break
        }
    }

    private mutating func esc(_ intermediates: [UInt8], _ final: UInt8) {
        guard intermediates.isEmpty else { return } // charset designations (ESC ( B): UTF-8 only
        switch final {
        case UInt8(ascii: "7"): screen.saveCursor()
        case UInt8(ascii: "8"): screen.restoreCursor()
        case UInt8(ascii: "D"): screen.newLine()
        case UInt8(ascii: "E"): screen.newLine(); screen.carriageReturn()
        case UInt8(ascii: "H"): screen.setTabStop()
        case UInt8(ascii: "M"): screen.reverseIndex()
        case UInt8(ascii: "c"):
            screen.reset()
            applicationCursorKeys = false; applicationKeypad = false; bracketedPaste = false
            mouseTracking = nil; sgrMouse = false; focusReporting = false; kittyKeyboard = []
        case UInt8(ascii: "="): applicationKeypad = true
        case UInt8(ascii: ">"): applicationKeypad = false
        default: break
        }
    }

    // MARK: SGR

    private mutating func sgr(_ params: [[Int]]) {
        if params.isEmpty { screen.style = VTStyle(); return }
        var i = 0
        func color(_ group: [Int], _ rest: inout Int) -> VTColor? {
            // Colon form in one group (38:5:n, 38:2::r:g:b or 38:2:r:g:b), else the following ; parameters.
            if group.count > 1 {
                if group[1] == 5, group.count > 2 { return .indexed(UInt8(clamping: max(group[2], 0))) }
                if group[1] == 2 {
                    let rgb = group.count >= 6 ? Array(group[3...5]) : Array(group.dropFirst(2))
                    guard rgb.count >= 3 else { return nil }
                    return .rgb(UInt8(clamping: max(rgb[0], 0)), UInt8(clamping: max(rgb[1], 0)), UInt8(clamping: max(rgb[2], 0)))
                }
                return nil
            }
            guard rest + 1 < params.count else { return nil }
            let kind = params[rest + 1].first ?? -1
            if kind == 5, rest + 2 < params.count {
                rest += 2
                return .indexed(UInt8(clamping: max(params[rest].first ?? 0, 0)))
            }
            if kind == 2, rest + 4 < params.count {
                let r = params[rest + 2].first ?? 0, g = params[rest + 3].first ?? 0, b = params[rest + 4].first ?? 0
                rest += 4
                return .rgb(UInt8(clamping: max(r, 0)), UInt8(clamping: max(g, 0)), UInt8(clamping: max(b, 0)))
            }
            return nil
        }
        while i < params.count {
            let group = params[i]
            let code = max(group.first ?? 0, 0)
            var style = screen.style
            switch code {
            case 0: style = VTStyle()
            case 1: style.bold = true
            case 2: style.faint = true
            case 3: style.italic = true
            case 4:
                let kind = group.count > 1 ? group[1] : 1
                style.underline = VTStyle.Underline(rawValue: UInt8(clamping: max(kind, 0))) ?? .single
            case 5, 6: style.blink = true
            case 7: style.inverse = true
            case 8: style.invisible = true
            case 9: style.strikethrough = true
            case 21: style.underline = .double
            case 22: style.bold = false; style.faint = false
            case 23: style.italic = false
            case 24: style.underline = .none
            case 25: style.blink = false
            case 27: style.inverse = false
            case 28: style.invisible = false
            case 29: style.strikethrough = false
            case 30...37: style.foreground = .indexed(UInt8(code - 30))
            case 38: if let c = color(group, &i) { style.foreground = c }
            case 39: style.foreground = .default
            case 40...47: style.background = .indexed(UInt8(code - 40))
            case 48: if let c = color(group, &i) { style.background = c }
            case 49: style.background = .default
            case 53: style.overline = true
            case 55: style.overline = false
            case 58: if let c = color(group, &i) { style.underlineColor = c }
            case 59: style.underlineColor = .default
            case 90...97: style.foreground = .indexed(UInt8(code - 90 + 8))
            case 100...107: style.background = .indexed(UInt8(code - 100 + 8))
            default: break
            }
            screen.style = style
            i += 1
        }
    }

    // MARK: OSC

    private mutating func osc(_ bytes: [UInt8], _ events: inout [VTEvent]) {
        let text = String(decoding: bytes, as: UTF8.self)
        let parts = text.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        guard let command = parts.first.flatMap({ Int($0) }) else { return }
        let rest = parts.count > 1 ? String(parts[1]) : ""
        switch command {
        case 0, 2:
            title = String(rest.prefix(1024))
            events.append(.title(title))
        case 7:
            // file://host/path: the path, percent-decoded.
            if let url = URL(string: rest), url.scheme == "file" { events.append(.workingDirectory(url.path)) }
        case 8:
            // OSC 8 ; params ; URI
            let fields = rest.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            screen.setLink(fields.count > 1 ? String(fields[1]) : nil)
        case 9:
            if rest.hasPrefix("4;") {
                let f = rest.split(separator: ";").compactMap { Int($0) }
                events.append(.progress(state: f.count > 1 ? f[1] : 0, percent: f.count > 2 ? f[2] : nil))
            } else {
                events.append(.notification(title: "", body: rest))
            }
        case 52:
            // OSC 52 ; selection ; base64 — "?" (a read) is never answered.
            let fields = rest.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            if fields.count > 1, fields[1] != "?", let data = Data(base64Encoded: String(fields[1])),
               let string = String(data: data, encoding: .utf8) {
                events.append(.clipboardWrite(string))
            }
        case 133:
            let f = rest.split(separator: ";")
            guard let kind = f.first?.first, "ABCD".contains(kind) else { return }
            events.append(.promptMark(kind, exitCode: kind == "D" && f.count > 1 ? Int(f[1]) : nil))
        case 777:
            let f = rest.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
            if f.first == "notify", f.count >= 2 {
                events.append(.notification(title: String(f[1]), body: f.count > 2 ? String(f[2]) : ""))
            }
        default: break
        }
    }
}

/// Cell widths (#1047): East Asian wide and fullwidth characters and emoji take two cells; combining marks, joiners
/// and variation selectors none (they join the grapheme before them).
public enum VTWidth {
    /// Whether `scalar` continues the grapheme that ends with `last`.
    public static func extends(_ scalar: Unicode.Scalar, after last: Unicode.Scalar) -> Bool {
        if last.value == 0x200D { return true } // what follows a ZWJ
        if isZeroWidth(scalar) { return true }
        // A second regional indicator makes a flag.
        if isRegional(scalar), isRegional(last) { return true }
        // Emoji modifiers (skin tones).
        if (0x1F3FB...0x1F3FF).contains(scalar.value) { return true }
        return false
    }

    public static func width(of grapheme: [Unicode.Scalar]) -> Int {
        guard let first = grapheme.first else { return 0 }
        if isZeroWidth(first) { return 0 }
        // VS16 makes a text-default emoji wide.
        if grapheme.contains(where: { $0.value == 0xFE0F }) { return 2 }
        if grapheme.count > 1, grapheme.contains(where: { $0.value == 0x200D }) { return 2 }
        return isWide(first) ? 2 : 1
    }

    static func isRegional(_ s: Unicode.Scalar) -> Bool { (0x1F1E6...0x1F1FF).contains(s.value) }

    static func isZeroWidth(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return s.value != 0x00AD
        default: break
        }
        return (0xFE00...0xFE0F).contains(s.value) || (0xE0100...0xE01EF).contains(s.value) || s.value == 0x200B
    }

    static func isWide(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        if s.properties.isEmojiPresentation { return true }
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
             0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x2FFFD, 0x30000...0x3FFFD:
            return true
        default:
            return false
        }
    }
}
