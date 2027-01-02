import AppKit
import CmdsCore

/// The sheet of "Carry On Anew…" (#1434): the text a new Claude Code session gets as its first prompt, to read and change. Nothing is
/// sent before Start.
@MainActor
final class SessionHandoverController: NSWindowController, NSTextViewDelegate {
    private static var open: [SessionHandoverController] = []

    private let text = NSTextView()
    private let problem = NSTextField(wrappingLabelWithString: "")
    private lazy var start = NSButton(title: String(localized: "Start", comment: "handover sheet (#1434)"), target: self, action: #selector(startClicked))
    /// Returns why it cannot start.
    private let onStart: (String) -> String?
    private var hasStarted = false

    static func show(on parent: NSWindow, text: String, masked: Int, account: String, onStart: @escaping (String) -> String?) {
        let sheet = SessionHandoverController(text: text, masked: masked, account: account, onStart: onStart)
        guard let window = sheet.window else { return }
        open.append(sheet)
        parent.beginSheet(window) { _ in open.removeAll { $0 === sheet } }
        window.makeFirstResponder(sheet.text)
    }

    private init(text content: String, masked: Int, account: String, onStart: @escaping (String) -> String?) {
        self.onStart = onStart
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 480), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 420, height: 320)
        super.init(window: window)

        let title = NSTextField(labelWithString: String(localized: "Carry on in a new session with “\(account)”", comment: "handover sheet (#1434)"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.lineBreakMode = .byTruncatingTail
        let note = NSTextField(wrappingLabelWithString: String(localized: "Claude Code starts in a new pane under “\(account)”. This text is its first prompt: read it, and change what should not go there. This pane keeps its conversation, its queue and its schedules.", comment: "handover sheet (#1434)"))
        let hidden = NSTextField(wrappingLabelWithString: masked == 0
            ? String(localized: "Nothing that looks like a key, a password or an e-mail address was found. Check it yourself too.", comment: "handover sheet (#1434)")
            : String(localized: "Places masked because they look like a key, a password or an e-mail address: \(masked). Check the rest yourself.", comment: "handover sheet (#1434)"))
        for label in [note, hidden] { label.textColor = .secondaryLabelColor }
        problem.textColor = ChromeColors.failed
        problem.isHidden = true

        text.string = content
        text.delegate = self
        text.isRichText = false
        text.allowsUndo = true
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.isVerticallyResizable = true
        text.autoresizingMask = .width
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel(String(localized: "Text for the new session", comment: "handover sheet (#1434): accessibility"))
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        // Command-Return: Return belongs to the text.
        start.keyEquivalent = "\r"
        start.keyEquivalentModifierMask = .command
        start.bezelColor = .controlAccentColor
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [space, cancel, start])
        let stack = NSStackView(views: [title, note, scroll, hidden, problem, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        window.contentView = stack
        for view in [note, scroll, hidden, problem, buttons] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true }
        title.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -32).isActive = true
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        textDidChange(Notification(name: NSText.didChangeNotification))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func textDidChange(_ notification: Notification) {
        let content = text.string
        let tooLong = content.utf8.count > ScheduleLimits.maxPromptBytes
        start.isEnabled = !tooLong && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        show(tooLong ? String(localized: "The text is too long: shorten it.", comment: "handover sheet (#1434)") : nil)
    }

    private func show(_ message: String?) {
        problem.stringValue = message ?? ""
        problem.isHidden = message == nil
    }

    @objc private func startClicked() {
        // A second click that was under way already must not open a second pane.
        guard !hasStarted else { return }
        if let message = onStart(text.string) { return show(message) }
        hasStarted = true
        close(.OK)
    }

    #if DEBUG
    var debugTexts: [String] {
        func texts(_ view: NSView) -> [String] {
            ((view as? NSTextField).map { $0.isHidden ? [] : [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
        }
        return (window?.contentView.map(texts) ?? []) + [text.string, start.isEnabled ? "can start" : "cannot start"]
    }

    func debugType(_ content: String) {
        text.string = content
        textDidChange(Notification(name: NSText.didChangeNotification))
    }

    func debugClick(start: Bool) { start ? self.start.performClick(nil) : cancelClicked() }
    #endif

    @objc private func cancelClicked() { close(.cancel) }

    private func close(_ response: NSApplication.ModalResponse) {
        guard let window, let parent = window.sheetParent else { return }
        parent.endSheet(window, returnCode: response)
    }
}
