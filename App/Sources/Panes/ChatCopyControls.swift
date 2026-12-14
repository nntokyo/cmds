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

    init(content: NSView, anchor: NSView? = nil, label: String, copy: @escaping () -> String) {
        self.content = content
        self.copy = copy
        button = ChatCopyControls.button(label: label, copy: copy)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        addSubview(button)
        button.isHidden = true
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

    func setHovered(_ hovered: Bool) {
        button.isHidden = !hovered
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
