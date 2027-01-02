import AppKit
import CmdsCore
import ImageIO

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
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
    }

    @objc private func clicked() {
        ChatCopyControls.write(copy())
        image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: toolTip)
        contentTintColor = ChromeColors.done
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

    /// When the message was written (#701): beside the copy button while shown (its tooltip the full date).
    private let timeLabel = NSTextField(labelWithString: "")
    private let timeBox = TimeCapsule()
    private var time: Date?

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
            self.time = time
            timeLabel.font = .systemFont(ofSize: ChatTranscriptView.scaled(NSFont.smallSystemFontSize))
            timeLabel.textColor = .secondaryLabelColor
            timeLabel.translatesAutoresizingMaskIntoConstraints = false
            timeLabel.toolTip = DateFormatter.localizedString(from: time, dateStyle: .full, timeStyle: .medium)
            // On a capsule like the button's, so it reads over the text under it.
            timeBox.wantsLayer = true
            timeBox.isHidden = true
            timeBox.translatesAutoresizingMaskIntoConstraints = false
            timeBox.addSubview(timeLabel)
            addSubview(timeBox)
            NSLayoutConstraint.activate([
                timeLabel.leadingAnchor.constraint(equalTo: timeBox.leadingAnchor, constant: 5),
                timeLabel.trailingAnchor.constraint(equalTo: timeBox.trailingAnchor, constant: -5),
                timeLabel.topAnchor.constraint(equalTo: timeBox.topAnchor, constant: 2),
                timeLabel.bottomAnchor.constraint(equalTo: timeBox.bottomAnchor, constant: -2),
                timeBox.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            ])
            if anchor == nil {
                // A reply: left of the button.
                NSLayoutConstraint.activate([
                    timeBox.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                    timeBox.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -4),
                ])
            } else {
                // A prompt: under the button, in the room left of the bubble.
                NSLayoutConstraint.activate([
                    timeBox.topAnchor.constraint(equalTo: button.bottomAnchor, constant: 3),
                    timeBox.trailingAnchor.constraint(equalTo: button.trailingAnchor).with(priority: .defaultHigh),
                ])
            }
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
        // The chat's copies of several messages (#1028), as on a right-click: the chat found when used.
        for (title, fromHere) in [(ChatTranscriptView.copyFromHereTitle, true), (ChatTranscriptView.copyConversationTitle, false)] {
            actions.append(NSAccessibilityCustomAction(name: title) { [weak self] in
                guard let self, let chat = ChatTranscriptView.enclosing(self) else { return false }
                let index = fromHere ? chat.itemIndex(of: self) : 0
                guard let index else { return false }
                ChatCopyControls.write(chat.markdown(from: index))
                return true
            })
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

    /// "14:05" today, "12/14" another day this year, "2025/12/14" before (the full date is the tooltip); worked out
    /// each time it shows, so "today" stays right past midnight.
    static func format(_ time: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(time, inSameDayAs: now) { return timeOnly.string(from: time) }
        return (calendar.isDate(time, equalTo: now, toGranularity: .year) ? dayOnly : dayAndYear).string(from: time)
    }

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    private static let timeOnly = formatter("jjmm"), dayOnly = formatter("Md"), dayAndYear = formatter("yMd")

    func setHovered(_ hovered: Bool) {
        button.isHidden = !hovered
        if let time {
            if hovered { timeLabel.stringValue = Self.format(time) }
            timeBox.isHidden = !hovered
        }
        (content as? ChatReplyField)?.showsCodeButtons = hovered
    }

    #if DEBUG
    /// Every copy button of this message (its own, then its code blocks') clicked in turn; what each put on `board`.
    func debugPressCopyButtons() -> [String] {
        var copied: [String] = []
        let field = content as? ChatReplyField
        field?.layoutSubtreeIfNeeded()
        let shown = field?.showsCodeButtons ?? false
        field?.showsCodeButtons = true
        for button in [button] + (field?.codeButtons ?? []) {
            button.performClick(nil)
            copied.append(ChatCopyControls.board.string(forType: .string) ?? "")
        }
        field?.showsCodeButtons = shown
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
        // Hidden ones wait until they show (setHovered): where they go needs the text laid out once more.
        guard showsCodeButtons else { return codeButtons.forEach { $0.isHidden = true } }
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

/// Images pasted into a prompt (#699), at the right like the prompt: up to 240 × 180 points each. Thumbnails are made
/// off the main thread from the image's header and a downsampled decode (an image of huge pixel size in a small file
/// must not take the memory of its full size); images over `maxPixels` show as a plain frame.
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
            guard let size = ChatImage.pixelSize(data) else { continue }
            let scale = min(1, 240 / size.width, 180 / size.height)
            let view = ChatImageButton(data: data)
            view.setAccessibilityLabel(String(localized: "Pasted image \(index + 1)", comment: "chat view (#699): an image pasted into a prompt (VoiceOver); %lld is its number"))
            let width = max(24, (size.width * scale).rounded()), height = max(24, (size.height * scale).rounded())
            // Smaller in a chat too narrow for it (the console's, #1118), keeping its shape: below the console's hold
            // on its width (480), so a picture never widens the console.
            let preferred = view.widthAnchor.constraint(equalToConstant: width)
            preferred.priority = .init(470)
            for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
                view.setContentCompressionResistancePriority(.init(250), for: orientation)
            }
            NSLayoutConstraint.activate([
                preferred,
                view.widthAnchor.constraint(lessThanOrEqualToConstant: width),
                view.widthAnchor.constraint(greaterThanOrEqualToConstant: min(width, 24)),
                view.heightAnchor.constraint(equalTo: view.widthAnchor, multiplier: height / width),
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

/// Image decoding for the chat (ImageIO): the size from the header, downsampled images, a cache of thumbnails.
enum ChatImage {
    /// Largest image shown (pixels); a 5K screenshot is about 15 million.
    static let maxPixels: CGFloat = 25_000_000
    nonisolated(unsafe) static let thumbnails = NSCache<NSData, NSImage>()
    static let queue = DispatchQueue(label: "cmds.chat.images", qos: .userInitiated)

    /// The image's size in pixels (its header only), nil when it is not an image.
    static func pixelSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// The first frame, at most `maxSide` pixels on its longer side; nil when it is too large or not an image.
    static func downsampled(_ data: Data, maxSide: CGFloat) -> NSImage? {
        guard let size = pixelSize(data), size.width * size.height <= maxPixels,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxSide, max(size.width, size.height)),
                kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// One pasted image: rounded, with a thin border; a click opens it larger in a window of its own.
@MainActor
final class ChatImageButton: NSImageView {
    private let data: Data

    init(data: Data) {
        self.data = data
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        animates = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        updateBorder()
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = String(localized: "Click to view larger", comment: "chat view (#699): tooltip of a pasted image")
        setAccessibilityRole(.button)
        let key = data as NSData
        if let cached = ChatImage.thumbnails.object(forKey: key) {
            image = cached
        } else {
            ChatImage.queue.async { [weak self] in
                // 2× the largest thumbnail side, for Retina screens.
                guard let thumbnail = ChatImage.downsampled(data, maxSide: 480) else { return }
                ChatImage.thumbnails.setObject(thumbnail, forKey: key)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.image = thumbnail } }
            }
        }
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

    /// The image, downsampled to the screen, in a plain resizable window as large as fits.
    private func showLarge() {
        let screen = window?.screen ?? NSScreen.main
        let room = screen?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        let pixels = max(room.width, room.height) * (screen?.backingScaleFactor ?? 2)
        let data = data
        ChatImage.queue.async {
            guard let image = ChatImage.downsampled(data, maxSide: pixels) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { Self.present(image, room: room) } }
        }
    }

    private static func present(_ image: NSImage, room: NSSize) {
        let scale = min(1, room.width * 0.8 / image.size.width, room.height * 0.8 / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: true)
        panel.title = String(localized: "Pasted Image", comment: "chat view (#699): window showing a pasted image")
        panel.isReleasedWhenClosed = false
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = false
        panel.contentView = view
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        open.append(panel)
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { _ in
            MainActor.assumeIsolated {
                open.removeAll { $0 === panel }
                if let token { NotificationCenter.default.removeObserver(token) }
            }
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

/// The time's capsule: the window's colour and a thin border, like the copy button.
@MainActor
final class TimeCapsule: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 5
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
    }
}

extension NSLayoutConstraint {
    func with(priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
