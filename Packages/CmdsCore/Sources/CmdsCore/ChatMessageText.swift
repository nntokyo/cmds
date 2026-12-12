import Foundation

/// A message typed in the chat view (#593), made safe to paste into the agent's CLI: the paste must stay text, so
/// control characters that a terminal would turn into keys (Esc, Ctrl+C, the end of a bracketed paste) are dropped.
public enum ChatMessageText {
    /// The text to paste, nil when there is nothing to send. Line breaks become "\n" (the paste keeps them as line
    /// breaks in the agent's input), tabs stay; other C0 and C1 controls and DEL are dropped; blank lines at the
    /// start and blanks at the end go (spaces within, such as a Markdown line break, stay).
    public static func pasteable(_ text: String) -> String? {
        var out = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            defer { previousWasCR = value == 0x0D }
            switch value {
            case 0x0D, 0x85, 0x2028, 0x2029:
                out.append("\n")
            case 0x0A:
                if !previousWasCR { out.append("\n") }
            case 0x09:
                out.append(scalar)
            case 0x00...0x1F, 0x7F...0x9F:
                continue
            default:
                out.append(scalar)
            }
        }
        let lines = String(out).components(separatedBy: "\n")
        let start = lines.drop { $0.allSatisfy { $0 == " " || $0 == "\t" } }.joined(separator: "\n")
        let result = String(start.reversed().drop { $0.isWhitespace }.reversed())
        return result.isEmpty ? nil : result
    }
}
