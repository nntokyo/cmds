import Foundation

/// The device control strings a program asks with (#1047): DECRQSS and XTGETTCAP, answered as libghostty does. Sixel and
/// tmux's are ignored.
extension VTTerminal {
    func dcs(_ marker: UInt8?, _ intermediates: [UInt8], _ final: UInt8, _ data: [UInt8], _ events: inout [VTEvent]) {
        guard marker == nil, final == UInt8(ascii: "q") else { return }
        switch intermediates {
        case [UInt8(ascii: "$")]:
            // No setting has a longer name.
            if data.count <= 2 { events.append(.reply(settingReport(data))) }
        case [UInt8(ascii: "+")]:
            // All the names there are take less than 4 KB. More would be answered with up to 30 times as much.
            let replies = data.count <= 16_384 ? VTTerminfo.replies(to: data) : []
            if !replies.isEmpty { events.append(.reply(replies)) }
        default: break
        }
    }

    /// DECSCUSR's number for the shape when it blinks; the steady one is the next.
    private var blinkingShape: Int {
        if cursorShape > 0 { return (cursorShape - 1) / 2 * 2 + 1 }
        return switch cursorStyleDefault {
        case .underline: 3
        case .bar: 5
        default: 1
        }
    }

    /// DECRQSS: the setting as the sequence that would set it, or that there is none.
    private func settingReport(_ name: [UInt8]) -> [UInt8] {
        let value: String? = switch String(decoding: name, as: UTF8.self) {
        case "m": VTSGR.parameters(of: screen.style) + "m"
        case "r": "\(screen.scrollTop + 1);\(screen.scrollBottom + 1)r"
        case "s": screen.horizontalMarginsEnabled ? "\(screen.leftMargin + 1);\(screen.rightMargin + 1)s" : nil
        case " q": "\(blinkingShape + (cursorBlinking ? 0 : 1)) q"
        default: nil
        }
        return Array("\u{1B}P\(value == nil ? 0 : 1)$r\(value ?? "")\u{1B}\\".utf8)
    }
}

extension VTSGR {
    /// The parameters that set `style`, from the default one. The colour of the underline is not among them, as in
    /// libghostty.
    static func parameters(of style: VTStyle) -> String {
        var codes = ["0"]
        if style.bold { codes.append("1") }
        if style.faint { codes.append("2") }
        if style.italic { codes.append("3") }
        if style.underline != .none { codes.append(style.underline == .single ? "4" : "4:\(style.underline.rawValue)") }
        if style.overline { codes.append("53") }
        if style.blink { codes.append("5") }
        if style.inverse { codes.append("7") }
        if style.invisible { codes.append("8") }
        if style.strikethrough { codes.append("9") }
        func append(_ color: VTColor, base: Int, bright: Int) {
            switch color {
            case .default: break
            case .indexed(let index) where index < 8: codes.append("\(base + Int(index))")
            case .indexed(let index) where index < 16: codes.append("\(bright + Int(index) - 8)")
            case .indexed(let index): codes.append("\(base + 8):5:\(index)")
            case .rgb(let r, let g, let b): codes.append("\(base + 8):2::\(r):\(g):\(b)")
            }
        }
        append(style.foreground, base: 30, bright: 90)
        append(style.background, base: 40, bright: 100)
        return codes.joined(separator: ";")
    }
}

/// XTGETTCAP: what the terminal can do, by the names of terminfo.
enum VTTerminfo {
    /// `request`: names in hex, `;` between them. One reply for each that is known, in the order asked; none for others.
    static func replies(to request: [UInt8]) -> [UInt8] {
        request.split(separator: UInt8(ascii: ";")).flatMap { name in
            answers[String(decoding: name, as: UTF8.self).uppercased()] ?? []
        }
    }

    /// The whole reply by the name in hex.
    private static let answers: [String: [UInt8]] = {
        func hex(_ text: String) -> String { text.utf8.map { String(format: "%02X", $0) }.joined() }
        var answers: [String: [UInt8]] = [:]
        for line in VTTerminfoTable.table.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1), name = hex(String(parts[0]))
            let value = parts.count > 1 ? "=" + hex(plain(String(parts[1]))) : ""
            answers[name] = Array("\u{1B}P1+r\(name)\(value)\u{1B}\\".utf8)
        }
        return answers
    }()

    /// A value with parameters is given as terminfo source has it, another as the bytes it stands for (libghostty's
    /// `xtgettcapMap`, which knows `\E` and a leading `^`).
    private static func plain(_ value: String) -> String {
        if value.contains("%") { return value }
        let text = value.replacingOccurrences(of: "\\E", with: "\u{1B}")
        guard text.first == "^", let letter = text.utf8.dropFirst().first else { return text }
        let control = letter == UInt8(ascii: "?") ? 0x7F : letter & 0x1F
        return String(UnicodeScalar(control)) + text.dropFirst(2)
    }
}
