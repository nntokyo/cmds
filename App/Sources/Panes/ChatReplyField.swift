import AppKit
import CmdsCore

/// A text of the chat view (an agent reply, a prompt, a note, output). Copied text and what VoiceOver reads are the
/// Markdown its decoration stands for (#684): a bullet copies as "- ", a box as "- [x] ", a quote bar as "> ", via
/// `ChatTranscriptView.copyAs`. A reply with a table is drawn again when its width changes, so the table is lined
/// up while it fits and shown as records when it does not (#681).
final class ChatReplyField: NSTextField {
    override class var cellClass: AnyClass? {
        get { ChatReplyCell.self }
        set {}
    }

    /// The reply's Markdown, when the field shows one.
    private(set) var markdown: String?
    private var renderedWidth: CGFloat = 0
    private var redrawQueued = false

    convenience init(markdown: String) {
        self.init(labelWithAttributedString: ChatTranscriptView.markdown(markdown))
        self.markdown = markdown.contains("|") ? markdown : nil // only tables depend on the width
        configure()
    }

    func configure() {
        isSelectable = true
        allowsEditingTextAttributes = true  // keeps link, code and colour styling while selected
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = 0
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        translatesAutoresizingMaskIntoConstraints = false
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard markdown != nil, newSize.width > 0, abs(newSize.width - renderedWidth) >= 1, !redrawQueued else { return }
        // After this layout pass: a new text changes the height, which is laid out again.
        redrawQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let markdown = self.markdown else { return }
            self.redrawQueued = false
            let width = self.bounds.width
            guard abs(width - self.renderedWidth) >= 1 else { return }
            self.renderedWidth = width
            self.attributedStringValue = ChatTranscriptView.markdown(markdown, width: width - 4)
            self.invalidateIntrinsicContentSize()
        }
    }

    override func accessibilityValue() -> String? { ChatCopy.plain(attributedStringValue) }
}

/// Gives ChatReplyField's text the field editor that copies Markdown.
final class ChatReplyCell: NSTextFieldCell {
    override func fieldEditor(for controlView: NSView) -> NSTextView? { ChatCopyEditor.shared }
}

/// The field editor of chat texts: plain text on the pasteboard as `ChatCopy.plain`, the styled copy as it is.
final class ChatCopyEditor: NSTextView {
    @MainActor static let shared: ChatCopyEditor = {
        let editor = ChatCopyEditor()
        editor.isFieldEditor = true
        return editor
    }()

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard super.writeSelection(to: pboard, types: types) else { return false }
        // ⌘C asks for the text view's own types (RTF, NSStringPboardType); the plain text is replaced either way.
        if pboard.availableType(from: [.string]) != nil, let storage = textStorage {
            let pieces = selectedRanges.map { storage.attributedSubstring(from: $0.rangeValue) }
            pboard.addTypes([.string], owner: nil)
            pboard.setString(pieces.map(ChatCopy.plain).joined(separator: "\n"), forType: .string)
        }
        return true
    }
}

enum ChatCopy {
    /// The text with each run marked `copyAs` replaced by its Markdown ("" drops it).
    static func plain(_ text: NSAttributedString) -> String {
        var result = ""
        let string = text.string as NSString
        text.enumerateAttribute(ChatTranscriptView.copyAs, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            result += (value as? String) ?? string.substring(with: range)
        }
        return result
    }
}

/// Program output (a tool's result, a command's): its colours (ChatOutputText), the first 40 lines, and a button
/// that shows the rest (#685, up to `TranscriptPreview.maxShownLines`).
final class OutputView: NSStackView {
    private let output: String
    private let color: NSColor
    private let field = ChatReplyField(labelWithAttributedString: NSAttributedString())
    private var more: NSButton?

    init(output: String, color: NSColor) {
        self.output = output
        self.color = color
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 2
        translatesAutoresizingMaskIntoConstraints = false
        field.configure()
        show(TranscriptPreview.cut(output))
        addArrangedSubview(field)
        let lines = output.reduce(into: 1) { count, character in if character == "\n" { count += 1 } }
        if lines > TranscriptPreview.shownLines {
            let title = String(localized: "Show All \(lines) Lines", comment: "chat view (#685): shows a tool's whole output")
            let button = NSButton(title: title, target: self, action: #selector(showAll))
            button.isBordered = false
            button.contentTintColor = .linkColor
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            addArrangedSubview(button)
            more = button
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func show(_ text: String) {
        field.attributedStringValue = ChatOutputText.attributed(text, font: .monospacedSystemFont(ofSize: 11, weight: .regular),
                                                                color: color)
    }

    @objc func showAll() {
        show(TranscriptPreview.cut(output, lines: TranscriptPreview.maxShownLines))
        more?.removeFromSuperview()
        more = nil
    }

    var isCut: Bool { more != nil }

    #if DEBUG
    /// Presses "Show All" as a click does; false when the output is not cut.
    func debugPressShowAll() -> Bool {
        guard let more else { return false }
        more.performClick(nil)
        return true
    }
    #endif
}
