/// Text cmds sends into a pane (`TerminalSurface.sendText`: an agent's instruction, keys the phone forwards) split
/// into what the own engine sends: printable runs, key presses the terminal's modes encode, and raw sequences. The
/// same split as `GhosttySendText` makes for libghostty (#1047 stage 4 step 2), except that escape sequences are
/// sent as they are (stage 4 step 5 turns cursor and function keys into key presses).
public enum VTTextInput {
    public enum Piece: Equatable, Sendable {
        /// Printable text (pasted or typed, as the caller decides).
        case text(String)
        /// A key press: `key` with `mods`, `unshifted` its character without modifiers.
        case key(VTKey, VTKeyMods, unshifted: UInt32)
        /// Bytes written as they are.
        case raw([UInt8])
    }

    public static func pieces(_ text: String) -> [Piece] {
        let scalars = Array(text.unicodeScalars)
        var result: [Piece] = []
        var buffer = String.UnicodeScalarView()
        func flush() {
            guard !buffer.isEmpty else { return }
            result.append(.text(String(buffer)))
            buffer = String.UnicodeScalarView()
        }
        var i = 0
        while i < scalars.count {
            let v = scalars[i].value
            switch v {
            case 0x0D, 0x0A:
                flush()
                result.append(.key(.enter, [], unshifted: 0x0D))
                // CR LF is one Return.
                if v == 0x0D, i + 1 < scalars.count, scalars[i + 1].value == 0x0A { i += 1 }
            case 0x09:
                flush()
                result.append(.key(.tab, [], unshifted: 0x09))
            case 0x7F:
                flush()
                result.append(.key(.backspace, [], unshifted: 0x7F))
            case 0x1B:
                flush()
                let end = escapeEnd(scalars, at: i)
                if end == i {
                    result.append(.key(.escape, [], unshifted: 0x1B))
                } else {
                    result.append(.raw(Array(String(String.UnicodeScalarView(scalars[i...end])).utf8)))
                }
                i = end
            case 0x01...0x1A:
                // Ctrl+A…Z (0x08 is Ctrl+H; Tab, LF and CR are taken above).
                flush()
                let letter = UInt32(0x61) + v - 1
                if let key = VTKey(rawValue: "key_" + String(UnicodeScalar(UInt8(letter)))) {
                    result.append(.key(key, .ctrl, unshifted: letter))
                } else {
                    result.append(.raw([UInt8(v)]))
                }
            case 0x00, 0x1C...0x1F:
                flush()
                result.append(.raw([UInt8(v)]))
            default:
                buffer.append(scalars[i])
            }
            i += 1
        }
        flush()
        return result
    }

    /// The last scalar of the escape sequence starting at `start` (an ESC); `start` itself for a lone ESC (at the end
    /// or before another ESC).
    static func escapeEnd(_ s: [Unicode.Scalar], at start: Int) -> Int {
        guard start + 1 < s.count, s[start + 1].value != 0x1B else { return start }
        switch s[start + 1].value {
        case 0x5B: // CSI: parameters, intermediates, a final byte.
            var j = start + 2
            while j < s.count, (0x20...0x3F).contains(s[j].value) { j += 1 }
            return j < s.count && (0x40...0x7E).contains(s[j].value) ? j : j - 1
        case 0x4F: // SS3 and one character.
            return min(start + 2, s.count - 1)
        default: // Alt+character.
            return start + 1
        }
    }
}
