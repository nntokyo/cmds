import Foundation

/// The colours the program set (OSC 4, 10, 11, 12 and 21); the others are the user's.
public struct VTProgramColors: Equatable, Sendable {
    public typealias RGB = VTColorScheme.RGB

    public internal(set) var foreground: RGB?
    public internal(set) var background: RGB?
    public internal(set) var cursor: RGB?
    public internal(set) var palette: [UInt8: RGB] = [:]
}

extension VTColorScheme {
    /// These with the program's in their place.
    public func with(_ program: VTProgramColors) -> VTColorScheme {
        var colors = self
        colors.foreground = program.foreground ?? foreground
        colors.background = program.background ?? background
        if let cursor = program.cursor { colors.cursor = .color(cursor) }
        for (index, color) in program.palette where colors.palette.indices.contains(Int(index)) {
            colors.palette[Int(index)] = color
        }
        return colors
    }
}

/// Colours a program asks for or sets, as `osc/parsers/color.zig`, `kitty/color.zig` and `stream_handler.zig` do it.
extension VTTerminal {
    /// Most colours one sequence is told: all of them twice. (libghostty stops at a reply of 1024 bytes and then sends
    /// none.)
    static let maxColorReplies = 512

    private enum Key: Equatable {
        case foreground, background, cursor, palette(UInt8)
    }

    /// OSC 4, 10 to 12, 104, 110 to 112. The special colours (5, 105, 256 and up in 4) and those of the pointer, of
    /// Tektronix and of the highlight (13 to 19) are read and do nothing, as there.
    mutating func colors(_ command: Int, _ rest: ArraySlice<UInt8>, bell: Bool, _ events: inout [VTEvent]) {
        var fields = rest.split(separator: UInt8(ascii: ";"))[...]
        var reply = "", replies = 0
        func answer(_ key: Key, _ prefix: String) {
            guard replies < Self.maxColorReplies else { return }
            replies += 1
            // The cursor has the text's colour when it has none.
            let color = color(key) ?? colors.foreground
            let parts = [color.r, color.g, color.b].map { String(format: "%04x", Int($0) * 257) }
            reply += "\u{1B}]\(prefix);rgb:\(parts.joined(separator: "/"))" + (bell ? "\u{07}" : "\u{1B}\\")
        }
        switch command {
        case 4:
            // Pairs of an index and a colour; the first one that is wrong ends it.
            while fields.count >= 2, let index = Self.colorIndex(fields.removeFirst()), index < 261 {
                let spec = fields.removeFirst()
                let isQuery = spec.elementsEqual("?".utf8), color = isQuery ? nil : VTColorSpec.parse(spec)
                guard isQuery || color != nil else { break }
                guard index < 256 else { continue }
                if let color { set(.palette(UInt8(index)), color) } else { answer(.palette(UInt8(index)), "4;\(index)") }
            }
        case 10...12:
            // More colours are those of the next commands.
            for (key, spec) in zip([Key.foreground, .background, .cursor].dropFirst(command - 10), fields) {
                if spec.elementsEqual("?".utf8) {
                    answer(key, String(key == .foreground ? 10 : key == .background ? 11 : 12))
                } else if let color = VTColorSpec.parse(spec) {
                    set(key, color)
                } else {
                    break
                }
            }
        case 104:
            // Those that are wrong are left out; without any, all are reset.
            let indexes = fields.compactMap(Self.colorIndex).filter { $0 < 261 }
            if indexes.isEmpty { programColors.palette = [:] }
            for index in indexes where index < 256 { set(.palette(UInt8(index)), nil) }
        case 110...112 where fields.isEmpty:
            set([Key.foreground, .background, .cursor][command - 110], nil)
        default:
            break
        }
        if !reply.isEmpty { events.append(.reply(Array(reply.utf8))) }
    }

    /// OSC 21, kitty's colours: `key=colour`, `key=?` or `key=` (reset), answered in one reply.
    mutating func kittyColors(_ rest: ArraySlice<UInt8>, bell: Bool, _ events: inout [VTEvent]) {
        let fields = rest.split(separator: UInt8(ascii: ";"))
        guard fields.count <= Self.maxColorReplies else { return }
        var reply = ""
        for field in fields {
            let parts = field.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(decoding: parts[0], as: UTF8.self)
            let value = parts.count > 1 ? String(decoding: parts[1], as: UTF8.self).trimmingCharacters(in: [" "]) : ""
            let key: Key
            switch name {
            case "foreground": key = .foreground
            case "background": key = .background
            case "cursor": key = .cursor
            default:
                guard let index = Self.colorIndex(parts[0]), index < 256 else { continue }
                key = .palette(UInt8(index))
            }
            if value.isEmpty {
                set(key, nil)
            } else if value == "?" {
                let color = color(key).map { String(format: "rgb:%02x/%02x/%02x", Int($0.r), Int($0.g), Int($0.b)) }
                reply += ";\(name)=\(color ?? "")"
            } else if let color = VTColorSpec.parse(value.utf8) {
                set(key, color)
            }
        }
        if !reply.isEmpty {
            events.append(.reply(Array("\u{1B}]21\(reply)\(bell ? "\u{07}" : "\u{1B}\\")".utf8)))
        }
    }

    /// The colours it is drawn with.
    public var colors: VTColorScheme { defaultColors.with(programColors) }

    /// Nil: a cursor without a colour of its own.
    private func color(_ key: Key) -> VTColorScheme.RGB? {
        switch key {
        case .foreground: return programColors.foreground ?? defaultColors.foreground
        case .background: return programColors.background ?? defaultColors.background
        case .cursor:
            if case .color(let color) = defaultColors.cursor { return programColors.cursor ?? color }
            return programColors.cursor
        case .palette(let index): return programColors.palette[index] ?? defaultColors.indexed(index)
        }
    }

    /// `color` nil: the user's again.
    private mutating func set(_ key: Key, _ color: VTColorScheme.RGB?) {
        switch key {
        case .foreground: programColors.foreground = color
        case .background: programColors.background = color
        case .cursor: programColors.cursor = color
        case .palette(let index): programColors.palette[index] = color
        }
    }

    /// Up to 511; digits only.
    private static func colorIndex(_ text: ArraySlice<UInt8>) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        let value = text.reduce(0) { min($0 * 10 + Int($1 - 0x30), 512) }
        return value < 512 ? value : nil
    }
}
