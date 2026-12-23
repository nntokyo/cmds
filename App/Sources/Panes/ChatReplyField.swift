import AppKit
import CmdsCore

/// A text of the chat view (an agent reply, a prompt, a note, output). Copied text is the Markdown its decoration
/// stands for (#684): a bullet copies as "- ", a box as "- [x] ", a quote bar as "> ", via `ChatTranscriptView.copyAs`.
/// A reply with a table is drawn at the chat's width and again when the width changes, so the table is lined up while
/// it fits and shown as records when it does not (#681).
final class ChatReplyField: NSTextField {
    override class var cellClass: AnyClass? {
        get { ChatReplyCell.self }
        set {}
    }

    /// The reply's Markdown, when it has a table (only tables depend on the width).
    private(set) var markdown: String?
    private var renderedWidth: CGFloat = 0
    private var redrawQueued = false
    /// Copy buttons over the code blocks (#696), shown while the pointer is over the message (CopyRow).
    var codeButtons: [CopyButton] = []
    /// The code blocks' line tops for a text and width (layoutCodeButtons).
    var codeTops: (key: CodeLayoutKey?, tops: [CGFloat]) = (nil, [])
    var showsCodeButtons = false {
        didSet {
            codeButtons.forEach { $0.isHidden = !showsCodeButtons }
            // Laid out only while shown (#1028): a resize does not lay out every reply's text a second time.
            if showsCodeButtons, showsCodeButtons != oldValue { layoutCodeButtons() }
        }
    }

    override var attributedStringValue: NSAttributedString {
        didSet { needsLayout = true }
    }

    override func layout() {
        super.layout()
        layoutCodeButtons()
    }

    /// Before a redraw for a new width: whether the chat follows its bottom; after it, that answer.
    var willRedraw: (() -> Bool)?
    var didRedraw: ((Bool) -> Void)?

    /// `width`: the chat's text width when known, so a table is laid out for it from the start.
    convenience init(markdown: String, width: CGFloat?) {
        self.init(labelWithAttributedString: ChatTranscriptView.markdown(markdown, width: width.map { $0 - 4 }))
        if markdown.contains("|"), ChatMarkdownBlocks.split(markdown).contains(where: { if case .table = $0 { true } else { false } }) {
            self.markdown = markdown
            renderedWidth = width ?? 0
        }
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
        guard markdown != nil, ChatTableWidth.redraws(drawn: renderedWidth, width: newSize.width), !redrawQueued else { return }
        // After this layout pass: a new text changes the height, which is laid out again.
        redrawQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let markdown = self.markdown else { return }
            self.redrawQueued = false
            let width = self.bounds.width
            guard ChatTableWidth.redraws(drawn: self.renderedWidth, width: width) else { return }
            self.renderedWidth = width
            let rendered = ChatTranscriptView.markdown(markdown, width: width - 4)
            guard !rendered.isEqual(to: self.attributedStringValue) else { return }
            let atBottom = self.willRedraw?() ?? false
            self.attributedStringValue = rendered
            self.invalidateIntrinsicContentSize()
            self.didRedraw?(atBottom)
            NotificationCenter.default.post(name: .chatTextChanged, object: self)
        }
    }
}

/// Gives ChatReplyField's text the field editor that copies Markdown, one per window (a shared one would drop a
/// selection in one window when text is selected in another).
final class ChatReplyCell: NSTextFieldCell {
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        guard let window = controlView.window else { return nil }
        if let editor = ChatCopyEditor.editors.object(forKey: window) { return editor }
        let editor = ChatCopyEditor()
        editor.isFieldEditor = true
        ChatCopyEditor.editors.setObject(editor, forKey: window)
        return editor
    }
}

/// The field editor of chat texts: plain text on the pasteboard as `ChatCopy.plain`, the styled copy as it is.
final class ChatCopyEditor: NSTextView {
    /// Each window's editor, gone with its window.
    @MainActor static let editors = NSMapTable<NSWindow, ChatCopyEditor>.weakToStrongObjects()

    /// The text's own menu (Copy, Look Up, …) and the chat's copies of several messages (#1028).
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let field = delegate as? NSView, let chat = ChatTranscriptView.enclosing(field) else { return menu }
        let items = chat.copyMenuItems(at: chat.itemIndex(of: field))
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        items.forEach(menu.addItem)
        return menu
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard super.writeSelection(to: pboard, types: types) else { return false }
        // Find tints (ChatFind) stay out of the copy: RTF from the text before them (same characters).
        if let field = delegate as? NSTextField, let original = ChatFind.originals.object(forKey: field),
           original.string == textStorage?.string, pboard.availableType(from: [.rtf]) != nil {
            let pieces = NSMutableAttributedString()
            for (number, range) in selectedRanges.map(\.rangeValue).enumerated() {
                if number > 0 { pieces.append(NSAttributedString(string: "\n")) }
                pieces.append(original.attributedSubstring(from: range))
            }
            if let rtf = pieces.rtf(from: NSRange(location: 0, length: pieces.length), documentAttributes: [:]) {
                pboard.setData(rtf, forType: .rtf)
            }
        }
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
/// that shows the rest (#685) up to `TranscriptPreview.maxShownLines` lines and `maxShownCharacters` (a text field
/// lays its whole text out on every draw: 5,000 long lines took a quarter second per scroll step); past those, the
/// first and last lines (characters) are shown (#1028). An output the chat itself kept only the start and end of (`OutputCut`) says
/// so in its middle line, and its button says it shows the kept lines, not all. A copy button (shown while the
/// pointer is over the output, a Copy action for VoiceOver) copies the output as the chat holds it.
final class OutputView: NSStackView {
    private let output: String
    private let color: NSColor
    private let field = ChatReplyField(labelWithAttributedString: NSAttributedString())
    private var more: NSButton?
    /// Characters the chat did not keep (0: the output is whole).
    let omitted: Int
    /// Show All was pressed (the chat keeps it across a text size change).
    var onShowAll: (() -> Void)?

    init(output whole: String, color: NSColor) {
        // A file change's diff (#697) is not cut when read (a MultiEdit can be megabytes): its start and end here.
        let output = OutputCut.keepingEnds(whole, TranscriptPreview.maxShownCharacters)
        omitted = OutputCut.omitted(in: output)
        self.output = TranscriptPreview.localizingMarkers(output)
        self.color = color
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 2
        translatesAutoresizingMaskIntoConstraints = false
        field.configure()
        // The first lines, and of very long lines only the start (the button then shows them all).
        let preview = OutputPreview(self.output, omitted: omitted, shownLines: TranscriptPreview.shownLines,
                                    maxLines: TranscriptPreview.maxShownLines, maxCharacters: TranscriptPreview.maxPreviewCharacters)
        show(preview.text)
        let copyLabel = omitted > 0
            ? String(localized: "Copy Output (Start and End Only)",
                     comment: "chat view (#1028): copies a long output of which the chat keeps only the start and end")
            : String(localized: "Copy Output", comment: "chat view (#1028): copies a tool's or command's output")
        // As wide as the output's place (the button at its right, as a reply's), the text wrapping in it.
        let row = CopyRow(content: field, label: copyLabel) { [text = self.output] in ChatStyledText.withoutEscapes(text) }
        addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        if let title = Self.title(preview.more) {
            let button = NSButton(title: title, target: self, action: #selector(showAll))
            button.isBordered = false
            button.contentTintColor = .linkColor
            button.font = .systemFont(ofSize: ChatTranscriptView.scaled(NSFont.smallSystemFontSize))
            if omitted > 0 { button.toolTip = TranscriptPreview.markerText(omitted) }
            addArrangedSubview(button)
            more = button
        }
    }

    /// The Show All button's title (nil: no button).
    static func title(_ more: OutputPreview.More) -> String? {
        switch more {
        case .none: nil
        case .all(let lines):
            String(localized: "Show All \(lines) Lines", comment: "chat view (#685): shows a tool's whole output")
        case .kept(let lines):
            String(localized: "Show \(lines) Kept Lines",
                   comment: "chat view (#1028): shows the lines the chat kept of a long output (its start and end)")
        case .some(let shown, let lines, false):
            String(localized: "Show \(shown) of \(lines) Lines",
                   comment: "chat view (#685): shows as much of a very long output as the chat holds")
        case .some(let shown, let lines, true):
            String(localized: "Show \(shown) of \(lines) Kept Lines",
                   comment: "chat view (#1143): shows as much as it can of the lines the chat kept of a long output (its start and end)")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func show(_ text: String) {
        field.attributedStringValue = ChatOutputText.attributed(text, font: .monospacedSystemFont(ofSize: ChatTranscriptView.scaled(11), weight: .regular),
                                                                color: color)
    }

    @objc func showAll() {
        show(TranscriptPreview.keepingEnds(output, lines: TranscriptPreview.maxShownLines))
        more?.removeFromSuperview()
        more = nil
        onShowAll?()
        NotificationCenter.default.post(name: .chatTextChanged, object: self)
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

extension Notification.Name {
    /// A chat text changed in place (a table drawn for a new width, Show All): an open find searches again.
    static let chatTextChanged = Notification.Name("cmdsChatTextChanged")
}
