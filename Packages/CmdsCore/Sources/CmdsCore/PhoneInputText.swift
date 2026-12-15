import Foundation

/// Text the phone sends to a terminal pane (#767).
public enum PhoneInputText {
    /// Multi-line text to paste as one piece: line breaks become "\n" (inside the paste), tabs stay. nil when the text
    /// has no line break, or has another control character (a key from the key bar, such as Esc or Ctrl+C), so it is
    /// typed as keys as before.
    public static func multiLinePaste(_ text: String) -> String? {
        guard text.contains(where: \.isNewline) else { return nil }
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
