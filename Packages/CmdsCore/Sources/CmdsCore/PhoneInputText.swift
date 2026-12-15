import Foundation

/// Text the phone sends to a terminal pane (#767).
public enum PhoneInputText {
    /// Multi-line text as one paste plus what follows it as keys: line breaks inside the text become "\n" (inside the
    /// paste), tabs stay; line breaks at its end stay keys (Return), so a lone Return from the phone's keyboard is still
    /// Return. nil when no line break is followed by more text, or the text has another control character (a key from
    /// the key bar, such as Esc or Ctrl+C): it is typed as keys as before.
    public static func multiLinePaste(_ text: String) -> (paste: String, keys: String)? {
        let body = String(text.reversed().drop(while: \.isNewline).reversed())
        guard body.contains(where: \.isNewline), let paste = normalized(body) else { return nil }
        return (paste, String(text.dropFirst(body.count)))
    }

    static func normalized(_ text: String) -> String? {
        var out = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            defer { previousWasCR = value == 0x0D }
            switch value {
            case 0x0D, 0x2028, 0x2029: out.append("\n")
            case 0x0A: if !previousWasCR { out.append("\n") }
            case 0x09: out.append(scalar)
            case 0x00...0x1F, 0x7F...0x9F: return nil
            default: out.append(scalar)
            }
        }
        return String(out)
    }
}
