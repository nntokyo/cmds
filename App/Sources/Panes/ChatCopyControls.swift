import AppKit
import CmdsCore

/// Copy buttons in the chat view (#696): one per message, shown while the pointer is over it, and one per code block
/// of a reply (at the block's top right, shown with the message's). A click copies the text as written (Markdown for
/// a reply, the code for a block) and shows a check mark for a moment.
@MainActor
enum ChatCopyControls {
    /// The attribute over a code block's characters: the code to copy (without terminal codes).
    static let codeText = NSAttributedString.Key("cmdsChatCodeText")

    static func button(label: String, copy: @escaping () -> String) -> CopyButton {
        CopyButton(label: label, copy: copy)
    }

    /// Where copies go: the clipboard (tests: a private pasteboard, so the user's clipboard is never touched).
    static var board: NSPasteboard = .general

    static func write(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

/// A small borderless copy button with a rounded background (readable over text).
@MainActor
final class CopyButton: NSButton {
    private let copy: () -> String
    private var resetWork: DispatchWorkItem?

    init(label: String, copy: @escaping () -> String) {
        self.copy = copy
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 20))
        isBordered = false
        image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: label)
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 11, weight: .regular)
        contentTintColor = .secondaryLabelColor
        toolTip = label
        setAccessibilityLabel(label)
        target = self
        action = #selector(clicked)
        wantsLayer = true
        layer?.cornerRadius = 5
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.9).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
    }

    @objc private func clicked() {
        ChatCopyControls.write(copy())
        image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: toolTip)
        contentTintColor = .systemGreen
        resetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: self.toolTip)
            self.contentTintColor = .secondaryLabelColor
        }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}

/// A message with a copy button over its top right (or left of `anchor`, a prompt's bubble), shown while the pointer
/// is over the message; a reply's code block buttons show with it. VoiceOver: a Copy action on the message.
@MainActor
final class CopyRow: NSView {
    let content: NSView
    private let button: CopyButton
    private let copy: () -> String

    /// When the message was written (#701): beside the copy button while shown, and the message's tooltip.
    private let timeLabel = NSTextField(labelWithString: "")

    init(content: NSView, anchor: NSView? = nil, time: Date? = nil, label: String, copy: @escaping () -> String) {
        self.content = content
        self.copy = copy
        button = ChatCopyControls.button(label: label, copy: copy)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        addSubview(button)
        button.isHidden = true
        if let time {
            timeLabel.stringValue = Self.format(time)
            timeLabel.font = .systemFont(ofSize: ChatTranscriptView.scaled(NSFont.smallSystemFontSize))
            timeLabel.textColor = .secondaryLabelColor
            timeLabel.isHidden = true
            timeLabel.translatesAutoresizingMaskIntoConstraints = false
            timeLabel.toolTip = DateFormatter.localizedString(from: time, dateStyle: .full, timeStyle: .medium)
            addSubview(timeLabel)
            NSLayoutConstraint.activate([
                timeLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                timeLabel.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -6),
            ])
        }
        let target = anchor ?? self
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: target.topAnchor, constant: anchor == nil ? -2 : 2),
            anchor == nil ? button.trailingAnchor.constraint(equalTo: trailingAnchor)
                          : button.trailingAnchor.constraint(equalTo: target.leadingAnchor, constant: -4),
        ])
        setAccessibilityElement(false)
        // VoiceOver: Copy on the message's text (a prompt's field inside its bubble), and Copy Code per block.
        let field = content as? NSTextField ?? Self.firstField(in: content)
        var actions = [NSAccessibilityCustomAction(name: label) { [copy] in
            ChatCopyControls.write(copy())
            return true
        }]
        if let reply = content as? ChatReplyField {
            for index in reply.codeBlocks().indices {
                let name = String(localized: "Copy Code \(index + 1)", comment: "chat view (#696): VoiceOver action copying a reply's code block; %lld is its number")
                actions.append(NSAccessibilityCustomAction(name: name) { [weak reply] in
                    guard let codes = reply?.codeBlocks(), codes.indices.contains(index) else { return false }
                    ChatCopyControls.write(codes[index])
                    return true
                })
            }
        }
        field?.setAccessibilityCustomActions(actions)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func firstField(in view: NSView) -> NSTextField? {
        for sub in view.subviews {
            if let field = sub as? NSTextField { return field }
            if let field = firstField(in: sub) { return field }
        }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
        // A view made again under the pointer (a reply that grew, a new text size) gets no mouseEntered.
        if let window, window.isKeyWindow {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            setHovered(visibleRect.contains(point))
        }
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    /// "14:05" today, "12/14 14:05" another day this year, with the year before that.
    static func format(_ time: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let template = calendar.isDate(time, inSameDayAs: now) ? "jjmm"
            : calendar.isDate(time, equalTo: now, toGranularity: .year) ? "MMMdjjmm" : "yMMMdjjmm"
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: time)
    }

    func setHovered(_ hovered: Bool) {
        button.isHidden = !hovered
        timeLabel.isHidden = !hovered || timeLabel.stringValue.isEmpty
        (content as? ChatReplyField)?.showsCodeButtons = hovered
    }

    #if DEBUG
    /// Every copy button of this message (its own, then its code blocks') clicked in turn; what each put on `board`.
    func debugPressCopyButtons() -> [String] {
        var copied: [String] = []
        let field = content as? ChatReplyField
        field?.layoutSubtreeIfNeeded()
        for button in [button] + (field?.codeButtons ?? []) {
            button.performClick(nil)
            copied.append(ChatCopyControls.board.string(forType: .string) ?? "")
        }
        return copied
    }
    #endif
}

extension ChatReplyField {
    /// Places a copy button at the top right of each code block (`ChatCopyControls.codeText` runs), laid out as the
    /// field draws its text.
    func layoutCodeButtons() {
        var blocks: [(range: NSRange, code: String)] = []
        let text = attributedStringValue
        text.enumerateAttribute(ChatCopyControls.codeText, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let code = value as? String { blocks.append((range, code)) }
        }
        // Buttons for the blocks there are; none to place without blocks.
        while codeButtons.count > blocks.count { codeButtons.removeLast().removeFromSuperview() }
        guard !blocks.isEmpty, bounds.width > 4 else { return }
        // The blocks' tops, laid out as the cell wraps (width − 4 for its insets); kept until the text or width changes.
        let key = CodeLayoutKey(text: text.string, width: bounds.width)
        if codeTops.key != key {
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: bounds.width - 4, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            let tops = blocks.map { block -> CGFloat in
                let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: block.range.location, length: 1), actualCharacterRange: nil)
                return layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            }
            codeTops = (key, tops)
        }
        for (index, _) in blocks.enumerated() {
            if index >= codeButtons.count {
                let button = CopyButton(label: String(localized: "Copy Code", comment: "chat view (#696): copies a code block")) {
                    [weak self] in
                    guard let self else { return "" }
                    return self.codeBlocks().indices.contains(index) ? self.codeBlocks()[index] : ""
                }
                button.translatesAutoresizingMaskIntoConstraints = true
                addSubview(button)
                codeButtons.append(button)
            }
            // Below the message's own copy button when the block starts the reply.
            let lineTop = codeTops.tops.indices.contains(index) ? codeTops.tops[index] : 0
            let y = lineTop < 22 ? lineTop + 22 : lineTop
            let top = isFlipped ? y : bounds.height - y - 20
            codeButtons[index].frame = NSRect(x: bounds.width - 24, y: top, width: 22, height: 20)
            codeButtons[index].isHidden = !showsCodeButtons
        }
    }

    /// The code of each block, in order.
    func codeBlocks() -> [String] {
        var codes: [String] = []
        let text = attributedStringValue
        text.enumerateAttribute(ChatCopyControls.codeText, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let code = value as? String { codes.append(code) }
        }
        return codes
    }
}

/// A borderless symbol button on a round, window-coloured background (readable over the text below it).
@MainActor
final class RoundButton: NSButton {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}

struct CodeLayoutKey: Equatable {
    var text: String
    var width: CGFloat
}

/// Images pasted into a prompt (#699), at the right like the prompt: up to 240 × 180 points each, wrapping into rows; a
/// click shows one at full size in Quick Look-like window of its own.
@MainActor
final class ChatImagesRow: NSView {
    init(pictures: [Data]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .top
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for (index, data) in pictures.enumerated() {
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { continue }
            let scale = min(1, 240 / image.size.width, 180 / image.size.height)
            let view = ChatImageButton(image: image, data: data)
            view.setAccessibilityLabel(String(localized: "Pasted image \(index + 1)", comment: "chat view (#699): an image pasted into a prompt (VoiceOver); %lld is its number"))
            NSLayoutConstraint.activate([
                view.widthAnchor.constraint(equalToConstant: max(24, (image.size.width * scale).rounded())),
                view.heightAnchor.constraint(equalToConstant: max(24, (image.size.height * scale).rounded())),
            ])
            stack.addArrangedSubview(view)
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 48),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// One pasted image: rounded, with a thin border; a click opens it larger in a window of its own.
@MainActor
final class ChatImageButton: NSImageView {
    private let data: Data

    init(image: NSImage, data: Data) {
        self.data = data
        super.init(frame: .zero)
        self.image = image
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        updateBorder()
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = String(localized: "Click to view larger", comment: "chat view (#699): tooltip of a pasted image")
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func mouseDown(with event: NSEvent) { showLarge() }

    override func accessibilityPerformPress() -> Bool {
        showLarge()
        return true
    }

    /// The image in a plain resizable window, as large as fits on the screen.
    private func showLarge() {
        guard let image else { return }
        let screen = window?.screen?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        let scale = min(1, screen.width * 0.8 / image.size.width, screen.height * 0.8 / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: true)
        panel.title = String(localized: "Pasted Image", comment: "chat view (#699): window showing a pasted image")
        panel.isReleasedWhenClosed = false
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        panel.contentView = view
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        ChatImageButton.open.append(panel)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { note in
            MainActor.assumeIsolated { ChatImageButton.open.removeAll { $0 === note.object as? NSPanel } }
        }
    }

    /// The windows shown, kept until closed.
    static var open: [NSPanel] = []
}

/// The agent's thinking (#700): "Thinking" folded, opened to the text in secondary colour; find searches it while open.
@MainActor
final class ThinkingRow: NSStackView {
    private let button = NSButton()
    private let text: String
    private var body: NSTextField?
    private var isOpen: Bool
    private let onToggle: (Bool) -> Void

    init(text: String, open: Bool, onToggle: @escaping (Bool) -> Void) {
        self.text = text
        isOpen = open
        self.onToggle = onToggle
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 2
        button.isBordered = false
        button.target = self
        button.action = #selector(clicked)
        button.setButtonType(.momentaryChange)
        addArrangedSubview(button)
        updateTitle()
        if open { showBody() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateTitle() {
        let title = NSMutableAttributedString(string: (isOpen ? "▾" : "▸") + " ", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(11), weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor])
        title.append(NSAttributedString(string: String(localized: "Thought Process", comment: "chat view (#700): the agent's thinking, folded"), attributes: [
            .font: NSFont.systemFont(ofSize: ChatTranscriptView.scaled(12), weight: .medium).withTraits(.italic),
            .foregroundColor: NSColor.secondaryLabelColor]))
        button.attributedTitle = title
        button.setAccessibilityLabel(String(localized: "Thought Process", comment: "chat view (#700): the agent's thinking, folded"))
        button.setAccessibilityValue(isOpen ? String(localized: "Expanded", comment: "chat view (#700): VoiceOver state")
                                            : String(localized: "Collapsed", comment: "chat view (#700): VoiceOver state"))
    }

    private func showBody() {
        let field = ChatReplyField(labelWithString: text)
        field.configure()
        field.font = .systemFont(ofSize: ChatTranscriptView.scaled(12)).withTraits(.italic)
        field.textColor = .secondaryLabelColor
        field.isSelectable = true
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: widthAnchor, constant: -14).isActive = true
        setCustomSpacing(4, after: button)
        body = field
    }

    @objc private func clicked() { toggle() }

    func toggle() {
        isOpen.toggle()
        if isOpen { showBody() } else { body?.removeFromSuperview(); body = nil }
        updateTitle()
        onToggle(isOpen)
    }
}

extension NSFont {
    func withTraits(_ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
        NSFont(descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits)), size: pointSize) ?? self
    }
}
