import Foundation

/// A map label that names a pane by its tag (`@t1a2b3c4d`, #852 phase 4): the preview draws it as a
/// `cmds-map-action:NONCE-N` link, and clicking it asks before keeping the label as an instruction for that pane
/// (docs/internals/maps-detail.md, "Phase 4"). N indexes the actions of the page the preview shows, in the order it drew
/// them; NONCE is drawn at random for each render, so a link written in the file cannot point at an action. The link
/// carries nothing else: a file cannot name a pane or text that is not on the page.
///
/// The file is not trusted (a cloned repository, another agent's notes), and its text becomes an agent's instruction,
/// so only labels whose whole text the confirmation sheet can show become actions: one tag, at most `maxText`
/// characters, no invisible characters (tag characters, zero-width and other format characters, variation selectors
/// outside an emoji, private-use or unassigned code points), and not starting with `!` (a shell command in Claude
/// Code) or `/` (a slash command).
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
    /// The longest instruction a label may give (characters), so the sheet shows all of it.
    public static let maxText = 500

    private static let tagPattern = #"(?<![\w@])@t[0-9a-f]{8}(?![\w])"#

    /// The one tag in `label` (nil: none, or several: nothing is guessed), with its range.
    static func tag(in label: String) -> (tag: String, range: Range<String.Index>)? {
        guard let match = label.range(of: tagPattern, options: .regularExpression),
              label[match.upperBound...].range(of: tagPattern, options: .regularExpression) == nil,
              // A second `@t…` that is not a valid tag (nine digits) still makes the label ambiguous.
              !label[match.upperBound...].contains("@t") else { return nil }
        let tag = String(label[match].dropFirst())
        return ScheduleIDs.isValid(tag, prefix: ScheduleIDs.paneTagPrefix) ? (tag, match) : nil
    }

    /// The action for a label, if it names one pane and gives an instruction the sheet can show in full.
    static func make(label: String, line: Int) -> MapAction? {
        guard let (tag, range) = tag(in: label), !hasHiddenCharacters(label) else { return nil }
        var rest = label
        rest.replaceSubrange(range, with: " ")
        let text = rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, text.count <= maxText, let first = text.first, first != "!", first != "/" else { return nil }
        return MapAction(label: label, text: text, tag: tag, line: line)
    }

    /// Characters a reader does not see but an agent reads: format characters (zero-width, bidi marks, the BOM), tag
    /// characters, variation selectors and the zero-width joiner outside an emoji sequence, private-use and unassigned
    /// code points.
    static func hasHiddenCharacters(_ text: String) -> Bool {
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            defer { previous = scalar }
            let value = scalar.value
            let afterEmoji = previous.map { $0.properties.isEmoji || $0.properties.isEmojiPresentation } ?? false
            // VS15/VS16 and the joiner are part of emoji such as ❤️ or 👩‍💻.
            if value == 0xFE0E || value == 0xFE0F || value == 0x200D {
                if afterEmoji { continue }
                return true
            }
            if (0xE0000...0xE007F).contains(value) || (0xFE00...0xFE0F).contains(value) || (0xE0100...0xE01EF).contains(value) {
                return true
            }
            switch scalar.properties.generalCategory {
            case .format, .privateUse, .unassigned, .control, .surrogate: return true
            default: continue
            }
        }
        return false
    }

    /// The order a team map node shows (`cmds team map`: `q1a2b3c4d · waiting`, #852 phase 4): its link opens the
    /// order's record, read only.
    static func orderID(in label: String) -> String? {
        guard let match = label.range(of: #"^q[0-9a-f]{8}(?= · )"#, options: .regularExpression) else { return nil }
        let id = String(label[match])
        return ScheduleIDs.isValid(id, prefix: PaneQueue.idPrefix) ? id : nil
    }

    /// The link for the order at `index` of a page's `orderLinks`.
    static func orderHref(_ index: Int, nonce: String) -> String { scheme + ":" + nonce + "-o" + String(index) }

    /// The index an order link points at, when its nonce is the shown page's.
    public static func orderIndex(of url: URL, nonce: String) -> Int? {
        guard url.scheme?.lowercased() == scheme, !nonce.isEmpty else { return nil }
        let rest = url.absoluteString.dropFirst(scheme.count + 1)
        guard rest.hasPrefix(nonce + "-o") else { return nil }
        let digits = rest.dropFirst(nonce.count + 2)
        guard !digits.isEmpty, digits.count <= 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// A random value for one render's links.
    public static func makeNonce() -> String { String(format: "%08x", UInt32.random(in: 0...UInt32.max)) }

    /// The link for the action at `index` of a page rendered with `nonce`.
    static func href(_ index: Int, nonce: String) -> String { scheme + ":" + nonce + "-" + String(index) }

    /// The index a `cmds-map-action:NONCE-N` link points at, when NONCE is the shown page's (nil: another link, a link
    /// of another render or one written in the file, or not that form).
    public static func index(of url: URL, nonce: String) -> Int? {
        guard url.scheme?.lowercased() == scheme, !nonce.isEmpty else { return nil }
        let rest = url.absoluteString.dropFirst(scheme.count + 1)
        guard rest.hasPrefix(nonce + "-") else { return nil }
        let digits = rest.dropFirst(nonce.count + 1)
        guard !digits.isEmpty, digits.count <= 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }
}
