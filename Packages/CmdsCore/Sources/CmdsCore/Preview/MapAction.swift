import Foundation

/// A map label that names a pane by its tag (`@t1a2b3c4d`, #852 phase 4): the preview draws it as a
/// `cmds-map-action:N` link, and clicking it asks before keeping the label as an instruction for that pane
/// (docs/internals/maps-detail.md, "Phase 4"). N indexes the actions of the page the preview shows, in the order it drew
/// them; the link carries nothing else, so a file cannot name a pane or text that is not on the page.
public struct MapAction: Equatable, Sendable {
    /// The label as drawn (cleaned like every map label).
    public var label: String
    /// The instruction: the label without the tag, spaces collapsed.
    public var text: String
    /// The pane's tag (`t` + 8 lowercase hex digits).
    public var tag: String
    /// The line of the file it was read from.
    public var line: Int

    public static let scheme = "cmds-map-action"

    /// `@t` followed by 8 lowercase hex digits, not inside a longer word; a valid pane tag.
    static func tag(in label: String) -> String? {
        guard let match = label.range(of: #"(?<![\w@])@t[0-9a-f]{8}(?![\w])"#, options: .regularExpression) else { return nil }
        let tag = String(label[match].dropFirst())
        return ScheduleIDs.isValid(tag, prefix: ScheduleIDs.paneTagPrefix) ? tag : nil
    }

    /// The action for a label, if it names a pane and leaves something to send.
    static func make(label: String, line: Int) -> MapAction? {
        guard let tag = tag(in: label) else { return nil }
        let text = label.replacingOccurrences(of: "@" + tag, with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return MapAction(label: label, text: text, tag: tag, line: line)
    }

    /// The link for the action at `index` of a page.
    static func href(_ index: Int) -> String { scheme + ":" + String(index) }

    /// The index a `cmds-map-action:N` link points at (nil: another link, or not a plain number).
    public static func index(of url: URL) -> Int? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let rest = url.absoluteString.dropFirst(scheme.count + 1)
        guard !rest.isEmpty, rest.count <= 6, rest.allSatisfy(\.isASCII), rest.allSatisfy(\.isNumber) else { return nil }
        return Int(rest)
    }
}
