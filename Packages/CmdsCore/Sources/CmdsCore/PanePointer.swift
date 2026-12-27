import Foundation

/// An agent pointing the user to another pane (#1385, `agent.notify_user` with `show`, MCP `notify_user` `show_pane`):
/// a notification whose click shows that pane. Nothing is selected, focused or typed before the click.
public enum PanePointer {
    /// One per asking pane in this time: a looping agent must not keep pulling the user around.
    public static let interval: TimeInterval = 60

    /// When each pane last pointed somewhere.
    public struct Limit: Sendable {
        private var last: [String: Date] = [:]

        public init() {}

        /// Whether `pane` may point now; true counts as done. Forgets what is older than `interval`.
        public mutating func take(_ pane: String, now: Date = Date()) -> Bool {
            last = last.filter { (0..<PanePointer.interval).contains(now.timeIntervalSince($0.value)) }
            guard last[pane] == nil else { return false }
            last[pane] = now
            return true
        }
    }

    /// `text` (an agent's words, a workspace's title) to put between quotation marks: on one line, without control and
    /// format characters (bidi overrides, zero-width), at most `limit` characters, and with its own double quotation
    /// marks as `'`, so that it cannot end the quotation and go on as if cmds or another agent spoke. Only the joiner
    /// inside an emoji (👩‍💻) stays.
    public static func quotable(_ text: String, limit: Int) -> String {
        let scalars = Array(text.unicodeScalars)
        var plain = String.UnicodeScalarView()
        var joined = 0
        for (index, scalar) in scalars.enumerated() {
            if joinsEmoji(scalars, at: index), joined < maxJoins {
                joined += 1
                plain.append(scalar)
                continue
            }
            // Counted per emoji: what no kept joiner leads to starts anew.
            if !isEmojiAttachment(scalar), plain.last != joiner { joined = 0 }
            if quotationMarks.contains(scalar) {
                plain.append("'")
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: plain.append(" ")
            default: plain.append(scalar)
            }
        }
        let line = String(plain).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    private static let quotationMarks: Set<Unicode.Scalar> = [
        "\"", "“", "”", "„", "‟", "«", "»", "「", "」", "『", "』", "＂", "｢", "｣", "〝", "〞", "〟", "❝", "❞",
        "\u{1F676}", "\u{1F677}", "\u{1F678}",
    ]

    private static let joiner: Unicode.Scalar = "\u{200D}"
    /// The most joiners in one emoji (a family of four). A longer chain is no emoji: shown as many, counted as one
    /// character, it would go around `limit`.
    private static let maxJoins = 3

    /// The scalar is a joiner between two emoji; anywhere else it is an invisible character like the others.
    private static func joinsEmoji(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        guard scalars[index] == joiner, index + 1 < scalars.count, isPicture(scalars[index + 1]) else { return false }
        var before = index - 1
        while before >= 0, isEmojiAttachment(scalars[before]) { before -= 1 }
        return before >= 0 && isPicture(scalars[before])
    }

    /// An emoji by itself: not the digits, `#`, `*`, © and ™, which are letters and signs of a text too.
    private static func isPicture(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmoji && scalar.value >= 0x2190 && !scalar.properties.isEmojiModifier
    }

    /// A skin tone or the "as an emoji" selector after a picture.
    private static func isEmojiAttachment(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmojiModifier || scalar == "\u{FE0F}"
    }
}
