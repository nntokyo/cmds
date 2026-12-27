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
    /// marks as `'`, so that it cannot end the quotation and go on as if cmds or another agent spoke.
    public static func quotable(_ text: String, limit: Int) -> String {
        let marks: Set<Unicode.Scalar> = ["\"", "“", "”", "„", "‟", "«", "»", "「", "」", "『", "』", "＂", "｢", "｣", "〝", "〞", "〟"]
        let plain = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            if marks.contains(scalar) { return "'" }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return " "
            default: return scalar
            }
        })).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return plain.count > limit ? String(plain.prefix(limit - 1)) + "…" : plain
    }
}
