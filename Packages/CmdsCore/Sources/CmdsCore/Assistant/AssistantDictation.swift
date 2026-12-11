import Foundation

/// Dictation into a pane (#607): what was said while the dictation shortcut was held, made ready to paste. It is
/// pasted without Return, so the text itself must never act as a key: every control character (a line break would be
/// Return, ESC a key sequence) becomes a space. Fillers said while thinking (えーと, um) are dropped when they stand
/// alone, never inside a word (あの本 stays).
public enum AssistantDictation {
    /// Fillers dropped when they stand alone (between the start, the end, spaces or punctuation).
    static let fillers = [
        "えーっと", "えーと", "えっと", "えー", "ええと", "あのー", "あのう", "うーん", "うーんと", "んー", "んーと",
        "um", "umm", "uh", "uhm", "er", "erm", "hmm",
    ]

    /// The text to paste after `previous` (the last dictation into the same pane, moments ago): a space between them
    /// when both sides are Latin letters, digits or punctuation (English words), none for Japanese.
    public static func joined(_ text: String, after previous: String?) -> String {
        guard let last = previous?.unicodeScalars.last, let first = text.unicodeScalars.first,
              last.isASCII, first.isASCII, last != " ", first != " " else { return text }
        return " " + text
    }

    public static func clean(_ text: String) -> String {
        // Control characters (C0, DEL, C1, line and paragraph separators) as spaces.
        let scalars = text.unicodeScalars.map { scalar -> Character in
            let v = scalar.value
            if v < 0x20 || (0x7F...0x9F).contains(v) || v == 0x2028 || v == 0x2029 { return " " }
            return Character(scalar)
        }
        var result = String(scalars)
        let filler = fillers.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        // A filler with the punctuation or space after it, where it stands alone.
        let pattern = "(?i)(^|(?<=[\\s、。，,.!?！？]))(?:\(filler))ー*(?:[、，,]\\s*|\\s+|(?=[。.!?！？])|$)"
        if let regex = try? NSRegularExpression(pattern: pattern) {
            var previous = ""
            while previous != result {
                previous = result
                result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                        withTemplate: "")
            }
        }
        result = result.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        result = result.trimmingCharacters(in: .whitespaces)
        // Punctuation left alone at the start by a dropped filler.
        while let first = result.first, "、，,。.".contains(first) { result = String(result.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return result
    }
}
