import AppKit
import CmdsCore

/// Shortening long outputs for the chat view.
enum TranscriptPreview {
    /// Lines of output shown before "Show All"; the most shown after it (a huge output would stall the view). Results
    /// have at most `ChatTranscript.resultLimit` characters (8,000) when read; diffs are cut in `OutputView`.
    static let shownLines = 40
    static let maxShownLines = 1000
    /// Characters an output may have in the chat (a diff is not cut when read), and in its first 40 lines.
    static let maxShownCharacters = 100_000
    static let maxPreviewCharacters = 10_000

    /// The lines of `text`; a CRLF ends a line too (one Character in Swift, so not "\n").
    static func lines(_ text: String) -> [Substring] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
    }

    /// At most `lines` lines of `text` (and "…" when cut).
    static func cut(_ text: String, lines: Int = shownLines) -> String {
        let all = Self.lines(text)
        guard all.count > lines else { return text }
        return all.prefix(lines).joined(separator: "\n") + "\n…"
    }

    /// At most `lines` lines of `text`: a quarter from the start, the rest from the end (where errors and results
    /// are), and a line between them saying how many are not shown (#1028).
    static func keepingEnds(_ text: String, lines: Int) -> String {
        let all = Self.lines(text)
        guard all.count > lines, lines > 2 else { return text }
        let head = lines / 4, tail = lines - head - 1 // the note is a line too
        let left = number(all.count - head - tail)
        let note = String(localized: "… \(left) lines not shown here …",
                          comment: "chat view (#1028): in place of the middle of a very long output; %@ is how many lines")
        return (all.prefix(head) + [Substring(note)] + all.suffix(tail)).joined(separator: "\n")
    }

    /// `text` with each line where the chat left characters out (`OutputCut.marker`) said in the reader's language;
    /// the rest as it is (line breaks too, so a copy keeps CRLF).
    static func localizingMarkers(_ text: String) -> String {
        OutputCut.replacingMarkers(in: text, markerText)
    }

    /// What a marker line says: how much is missing and that only the start and end are kept.
    static func markerText(_ omitted: Int) -> String {
        String(localized: "… \(number(omitted)) characters not kept: the chat keeps the start and end of long output …",
               comment: "chat view (#1028): in place of the middle of a long tool or command output; %@ is how many characters")
    }

    static func number(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }
}

/// A tool call in one line ("▸ Bash  swift test"); a click shows its result below.
@MainActor
final class ToolCallRow: NSStackView {
    let call: ChatTranscript.ToolCall
    private let button = NSButton()
    private var result: NSView?
    private let onToggle: (String, Bool) -> Void
    private(set) var isOpen = false

    private let expanded: Bool
    private let onExpand: (String) -> Void

    init(call: ChatTranscript.ToolCall, open: Bool, expanded: Bool = false, onExpand: @escaping (String) -> Void = { _ in },
         onToggle: @escaping (String, Bool) -> Void) {
        self.call = call
        self.expanded = expanded
        self.onExpand = onExpand
        self.onToggle = onToggle
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.target = self
        button.action = #selector(clicked)
        button.setButtonType(.momentaryChange)
        button.alignment = .left
        button.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addArrangedSubview(button)
        if open { toggle(notify: false) } else { updateTitle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateTitle() {
        let mark = call.result == nil ? "…" : (call.failed ? "✕" : (isOpen ? "▾" : "▸"))
        let title = NSMutableAttributedString(string: "\(mark) ", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(11), weight: .regular),
            .foregroundColor: call.failed ? NSColor.systemRed : NSColor.tertiaryLabelColor])
        title.append(NSAttributedString(string: call.name, attributes: [
            .font: NSFont.systemFont(ofSize: ChatTranscriptView.scaled(12), weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]))
        if !call.summary.isEmpty {
            title.append(NSAttributedString(string: "  " + ChatStyledText.plain(call.summary), attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(11), weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        // A file change: how many lines it adds and removes (#697).
        if let diff = call.diff, !call.failed { // a failed change changed nothing
            let added = diff.added, removed = diff.removed
            let font = NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(11), weight: .medium)
            if added > 0 { title.append(NSAttributedString(string: "  +\(added)", attributes: [.font: font, .foregroundColor: NSColor.systemGreen])) }
            if removed > 0 { title.append(NSAttributedString(string: " −\(removed)", attributes: [.font: font, .foregroundColor: NSColor.systemRed])) }
        }
        button.attributedTitle = title
        button.toolTip = call.summary.isEmpty ? call.name : call.summary
    }

    @objc private func clicked() { toggle() }

    func toggle(notify: Bool = true) {
        isOpen.toggle()
        if isOpen {
            var text = call.result.map { $0.isEmpty ? String(localized: "(no output)", comment: "chat view (#593): a tool call that printed nothing") : $0 }
                ?? String(localized: "Running…", comment: "chat view (#593): a tool call without its result yet")
            // A file change shows as its diff (#697); the result only when it failed (else "The file … has been updated").
            if let diff = call.diff {
                text = call.failed ? diff.coloredText + "\n\n" + text : diff.coloredText
            }
            let output = OutputView(output: text, color: call.failed ? .systemRed : .secondaryLabelColor)
            if expanded, output.isCut { output.showAll() }
            output.onShowAll = { [onExpand, id = call.id] in onExpand(id) }
            addArrangedSubview(output)
            output.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            result = output
        } else {
            result?.removeFromSuperview()
            result = nil
        }
        updateTitle()
        if notify { onToggle(call.id, isOpen) }
    }
}
