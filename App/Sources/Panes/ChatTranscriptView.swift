import AppKit
import CmdsCore

/// A local Claude Code or Codex session drawn as a chat (#593): the person's prompts as bubbles, replies as text with inline
/// Markdown, tool calls folded to one line (click to see the result), commands and notes, and below them the message
/// box (`ChatComposerView`). Shown over the pane's terminal (`AppController.setChatShown`); the agent keeps running in
/// the terminal below and gets what is sent here as typed input. The transcript is read and followed on a background
/// queue; the most recent `pageSize` items are shown, "Show Earlier" adds more. At most
/// `maxDrawn` are drawn at once: past that the newest ones make way, behind "Show Later" (#1280).
@MainActor
final class ChatTranscriptView: NSView {
    private(set) var path: String
    /// Claude Code's transcript or Codex's rollout file.
    private(set) var format: ChatTranscriptReader.Format
    /// "Show CLI" in the header, and Esc.
    var onShowCLI: (() -> Void)?
    /// Esc while the agent's question is shown: the Esc goes to the CLI, which takes it as No / cancel (#1028).
    var onCancelQuestion: (() -> Void)?
    /// A click in the view (the pane becomes the focused one).
    var onFocus: (() -> Void)?
    /// The pane's session now (Claude Code: id and config folder; Codex: its session file), checked every refresh;
    /// when it is no longer `sessionKey` (`/clear`, `/new`, a new `claude`, an account switch) `onSessionChanged` is called to show the new one.
    var currentSessionKey: (() -> String?)?
    var sessionKey: String?
    var onSessionChanged: (() -> Void)?
    /// Set while the session has no file yet (Claude Code writes its transcript with the first message): checked every
    /// refresh, and once it finds the file `onSessionChanged` shows it.
    var pendingPath: (() -> String?)?
    /// What the pane allows the message box now (`ChatComposerView.State`), asked every refresh. `reusingScreen`: the
    /// once-a-second tick, which may take the agent's screen read last while it wrote nothing (#1158).
    var composerState: ((_ reusingScreen: Bool) -> ChatComposerView.State)?
    let composer = ChatComposerView()

    /// Made at one time; each message takes about 3 ms to make and lay out, in which the app does nothing else (#1280).
    static let pageSize = 60
    /// Memory, and the time it takes to show the chat again after another workspace (about 1 ms each), grow with the
    /// views drawn (#1280).
    static let maxDrawn = 180
    /// How often the transcript is checked for new lines while the view is in a window.
    static let refreshInterval: TimeInterval = 1

    private let header = NSView()
    private let scroll = NSScrollView()
    private let stack = ChatRows()
    private let earlier = NSButton()
    private let later = NSButton()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let queue = DispatchQueue(label: "tokyo.n-n.cmds.chat-transcript", qos: .utility)
    /// Used on `queue` only.
    private var reader: ChatTranscriptReader
    /// Raised by `switchSession`: a read of the session before is not shown.
    private var generation = 0
    private var items: [ChatTranscript.Item] = []
    /// When each item was written (#701).
    private var times: [Date?] = []
    /// Views of `items[firstShown..<endShown]`, in order.
    private var itemViews: [NSView] = []
    private var firstShown: Int?
    /// The first item behind "Show Later"; nil: shown to the newest, and new ones are added.
    private var endShown: Int?
    /// Tool calls opened by the person (by id), kept open when the call's view is rebuilt.
    /// Tool calls shown open (kept across refreshes; copied into `debug.chat`'s snapshot).
    var openTools: Set<String> = []
    /// Tool calls whose output was shown whole (Show All), kept when the views are made again (text size).
    var expandedTools: Set<String> = []

    /// Where the reader was (#695): kept by the pane while its CLI is shown, given to the next chat view.
    struct Position {
        var atBottom: Bool
        /// The item at the top of the view (index in the transcript) and how far down it the view starts (a share
        /// of its height): right after another width or text size too.
        var anchor: (item: Int, share: CGFloat)?
        var openTools: Set<String>
        var expandedTools: Set<String>
    }

    /// The prompts typed in this session, oldest first (repeats in a row once), for Up / Down in the message box.
    var promptHistory: [String] {
        var prompts: [String] = []
        for item in items {
            guard case .prompt(let text, _) = item else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, prompts.last != trimmed { prompts.append(trimmed) }
        }
        return prompts
    }

    var position: Position {
        Position(atBottom: isScrolledToBottom, anchor: topAnchor(),
                 openTools: openTools, expandedTools: expandedTools)
    }

    /// Set before the first read: that position again instead of the bottom.
    var restoring: Position? {
        didSet {
            guard let restoring else { return }
            openTools = restoring.openTools
            expandedTools = restoring.expandedTools
        }
    }
    private var timer: Timer?
    private var reading = false
    /// A refresh was asked for while a read ran (it may have started before the file grew): one more follows.
    private var readAgain = false
    /// Keys in this view's window: Esc (stop, answer No, back to the CLI) and typing in the conversation (#1028).
    private var keyMonitor: Any?
    /// ⌘F in the chat (#686).
    private(set) lazy var find = ChatFind(view: self)
    /// Called after the read in progress.
    private var waiting: [() -> Void] = []
    /// Done loading at least once (`debugState`).
    private(set) var loaded = false

    init(path: String, format: ChatTranscriptReader.Format = .claude) {
        self.path = path
        self.format = format
        reader = ChatTranscriptReader(path: path, format: format)
        super.init(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        NotificationCenter.default.addObserver(self, selector: #selector(zoomChanged), name: .chatZoomChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged(_:)), name: .chatTextChanged, object: nil)
        composer.agentName = Self.agentName(format)
        wantsLayer = true
        defer { buildJumpButton() }
        // A taller message box (more lines, the command list) keeps the chat at its bottom.
        composer.willResize = { [weak self] in self?.isScrolledToBottom ?? false }
        composer.didResize = { [weak self] pinned in if pinned { self?.scrollToBottom() } }
        buildHeader()
        buildScroll()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func agentName(_ format: ChatTranscriptReader.Format) -> String {
        switch format {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .claude: "Claude Code"
        }
    }

    /// Another session in the pane (`/clear`, `/new`, a new `claude`, an account switch; #1028): this view reads the
    /// new transcript from its start. The message box stays as it is (the text, its undo, an input method's
    /// composition, the not-sent note), and so does the find bar, which searches the new transcript.
    func switchSession(path: String, format: ChatTranscriptReader.Format) {
        generation += 1
        self.path = path
        self.format = format
        reader = ChatTranscriptReader(path: path, format: format)
        composer.agentName = Self.agentName(format)
        composer.sessionChanged()
        // A control or selected text in the old items had the keys: the message box gets them.
        let hadKeys = hasKeyFocus
        itemViews.forEach { stack.remove($0) }
        itemViews = []
        items = []
        times = []
        transcriptTurn = TranscriptTurn()
        firstShown = nil
        endShown = nil
        openTools = []
        expandedTools = []
        restoring = nil
        hasNew = false
        wasShown = false
        loaded = false
        updateChrome()
        updateJumpButton()
        if hadKeys, !hasKeyFocus { focusMessageBox() }
        // The old items' hits go now; the new ones are searched once they are read.
        if find.isOpen { find.search() }
        updateComposer()
        refresh()
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
    }

    // MARK: Layout

    private func buildHeader() {
        header.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: String(localized: "Chat", comment: "chat view (#593): header of an agent session (Claude Code, Codex) shown as a chat"))
        // Chrome, like the Show CLI button: not scaled with the chat's text (#687).
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cli = NSButton(title: String(localized: "Show CLI", comment: "chat view (#593): back to the agent's terminal"),
                           target: self, action: #selector(showCLI))
        cli.bezelStyle = .accessoryBarAction
        cli.controlSize = .small
        // Export the conversation as Markdown (#702).
        let export = NSButton(image: NSImage(systemSymbolName: "square.and.arrow.up",
                                             accessibilityDescription: String(localized: "Export Chat…", comment: "chat view (#702): save the conversation as Markdown"))!,
                              target: self, action: #selector(exportChat))
        export.bezelStyle = .accessoryBarAction
        export.controlSize = .small
        export.toolTip = String(localized: "Export Chat as Markdown…", comment: "chat view (#702): tooltip of the export button")
        let line = NSBox()
        line.boxType = .separator
        for view in [title, cli, export, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 30),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            cli.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            cli.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            export.trailingAnchor.constraint(equalTo: cli.leadingAnchor, constant: -6),
            export.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: export.leadingAnchor, constant: -8),
            line.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: header.bottomAnchor),
        ])
    }

    // MARK: Export (#702)

    /// The whole conversation (all items, not only those shown) as Markdown.
    func exportMarkdown() -> String {
        ChatExport.markdown(items: items, times: times, agent: composer.agentName)
    }

    // MARK: Copy across messages (#1028)

    /// The index in `items` of the message `view` is part of (nil: not in a message, e.g. Show Earlier).
    func itemIndex(of view: NSView) -> Int? {
        guard let first = firstShown else { return nil }
        var current: NSView? = view
        while let candidate = current, candidate !== stack {
            if let index = itemViews.firstIndex(where: { $0 === candidate }) { return first + index }
            current = candidate.superview
        }
        return nil
    }

    /// The messages from `index` to the newest as Markdown (as Export Chat writes them, without its title).
    func markdown(from index: Int) -> String {
        guard items.indices.contains(index) else { return "" }
        return ChatExport.markdown(items: Array(items[index...]), times: Array(times.dropFirst(index)),
                                   agent: composer.agentName, header: false)
    }

    static var copyFromHereTitle: String {
        String(localized: "Copy From Here to the End", comment: "chat view (#1028): copies this message and all after it as Markdown")
    }
    static var copyConversationTitle: String {
        String(localized: "Copy Conversation", comment: "chat view (#1028): copies the whole conversation as Markdown")
    }

    /// The chat view `view` is in.
    static func enclosing(_ view: NSView) -> ChatTranscriptView? {
        var ancestor = view.superview
        while let candidate = ancestor, !(candidate is ChatTranscriptView) { ancestor = candidate.superview }
        return ancestor as? ChatTranscriptView
    }

    /// "Copy From Here to the End" and "Copy Conversation" for the message at `index` (right-click on it, also in its
    /// text's own menu): the messages as Markdown, so a part of the conversation goes elsewhere in one copy.
    func copyMenuItems(at index: Int?) -> [NSMenuItem] {
        var result: [NSMenuItem] = []
        if let index {
            let from = NSMenuItem(title: Self.copyFromHereTitle, action: #selector(copyFromMenu(_:)), keyEquivalent: "")
            from.representedObject = CopySource(view: self, from: index)
            from.target = self
            result.append(from)
        }
        let all = NSMenuItem(title: Self.copyConversationTitle, action: #selector(copyFromMenu(_:)), keyEquivalent: "")
        all.representedObject = CopySource(view: self, from: 0)
        all.target = self
        result.append(all)
        return result
    }

    /// What a menu item copies, taken when the menu opens: the conversation may change (a refresh, another session)
    /// while the menu is shown.
    private final class CopySource: @unchecked Sendable {  // immutable after init
        let items: [ChatTranscript.Item], times: [Date?], agent: String
        @MainActor init(view: ChatTranscriptView, from index: Int) {
            let start = min(max(0, index), view.items.count)
            items = Array(view.items[start...])
            times = Array(view.times.dropFirst(start))
            agent = view.composer.agentName
        }
    }

    @objc private func copyFromMenu(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? CopySource, !source.items.isEmpty else { return }
        // Built off the main thread (a long session is many MB), as Export Chat does.
        DispatchQueue.global(qos: .userInitiated).async {
            let markdown = ChatExport.markdown(items: source.items, times: source.times, agent: source.agent, header: false)
            DispatchQueue.main.async { MainActor.assumeIsolated { ChatCopyControls.write(markdown) } }
        }
    }

    #if DEBUG
    /// `copyFromMenu` at once (tests read the pasteboard right after).
    func debugCopy(_ item: NSMenuItem) {
        guard let source = item.representedObject as? CopySource else { return }
        ChatCopyControls.write(ChatExport.markdown(items: source.items, times: source.times, agent: source.agent, header: false))
    }
    #endif

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !items.isEmpty else { return super.menu(for: event) }
        // hitTest takes a point in the superview's coordinates (this view is flipped, its superview not).
        guard let superview, let hit = hitTest(superview.convert(event.locationInWindow, from: nil)),
              hit.isDescendant(of: scroll) else { return super.menu(for: event) }  // only over the conversation
        let menu = NSMenu()
        copyMenuItems(at: itemIndex(of: hit)).forEach(menu.addItem)
        return menu
    }

    @objc private func exportChat() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        // Today where the person is (the ISO style's default zone is UTC).
        let day = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        panel.nameFieldStringValue = "\(composer.agentName) chat \(day).md"
        // The conversation shown now: another session may come into the view while the panel is open.
        let items = items, times = times, agent = composer.agentName
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            // Built and written off the main thread (a long session is many MB).
            DispatchQueue.global(qos: .userInitiated).async {
                let markdown = ChatExport.markdown(items: items, times: times, agent: agent)
                do {
                    try Data(markdown.utf8).write(to: url, options: .atomic)
                } catch {
                    DispatchQueue.main.async { MainActor.assumeIsolated { NSAlert(error: error).beginSheetModal(for: window) } }
                }
            }
        }
    }

    // MARK: Jump to the newest (#698)

    private let jumpButton = RoundButton()
    /// "Claude Code is working · 12 s" at the bottom of the conversation while a turn runs (#1028): Claude Code writes
    /// whole messages, so without it a long turn looks the same as one that hangs.
    private let workingBadge = BadgeBackground()
    private let workingSpinner = NSProgressIndicator()
    private let workingLabel = NSTextField(labelWithString: "")
    /// What the agent was seen doing, kept by the pane (`Pane.chatTurnClock`) so another chat view goes on counting.
    var turnClock = ChatTurnClock()
    /// The running turn as the transcript tells it (`ChatTranscript.inTurn`, `turnStart`, …), read with the items.
    private var transcriptTurn = TranscriptTurn()

    struct TranscriptTurn: Equatable {
        var inTurn = false
        var start: Date?
        var marksEnds = false
        var lastPrompt: Date?
    }
    /// Items came while the reader was scrolled up.
    private var hasNew = false
    private var jumpState: (shows: Bool, new: Bool)?

    private func buildJumpButton() {
        jumpButton.isBordered = false
        jumpButton.wantsLayer = true
        jumpButton.imageScaling = .scaleProportionallyUpOrDown
        jumpButton.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        jumpButton.target = self
        jumpButton.action = #selector(jumpToNewest)
        jumpButton.isHidden = true
        jumpButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(jumpButton, positioned: .above, relativeTo: scroll)
        buildWorkingBadge()
        NSLayoutConstraint.activate([
            jumpButton.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10),
            jumpButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            jumpButton.widthAnchor.constraint(equalToConstant: 30),
            jumpButton.heightAnchor.constraint(equalToConstant: 30),
        ])
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
    }

    @objc private func scrolled() { updateJumpButton() }

    /// Shown while scrolled up from the bottom; in the accent colour once new items came meanwhile.
    private func updateJumpButton() {
        let shows = !items.isEmpty && !isScrolledToBottom
        if !shows { hasNew = false }
        // Runs on every scrolled point: only a change of state touches the button.
        guard jumpState?.shows != shows || jumpState?.new != hasNew else { return }
        jumpState = (shows, hasNew)
        jumpButton.isHidden = !shows
        let label = hasNew ? String(localized: "New Messages Below", comment: "chat view (#698): jump button when new items came")
                           : String(localized: "Jump to Newest", comment: "chat view (#698): jump button")
        jumpButton.image = NSImage(systemSymbolName: hasNew ? "arrow.down.circle.fill" : "arrow.down.circle",
                                   accessibilityDescription: label)
        jumpButton.contentTintColor = hasNew ? .controlAccentColor : .secondaryLabelColor
        jumpButton.toolTip = label
    }

    /// How long after a send Esc means Stop although the agent's screen does not say it works yet.
    static let escStopsAfterSend: TimeInterval = 3
    /// The question an Esc was last sent for, and when (system uptime).
    private var cancelledQuestion: AgentPromptOptions?
    private var cancelledQuestionAt: TimeInterval = 0
    private var pendingStop: Timer?

    /// Stops the turn once the screen says the agent works, until `deadline` (system uptime); nothing after it, or
    /// once the chat is no longer in a window.
    private func stopWhenWorking(until deadline: TimeInterval) {
        guard pendingStop == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.window != nil, ProcessInfo.processInfo.systemUptime < deadline,
                      let composerState = self.composerState else {
                    timer.invalidate()
                    self?.pendingStop = nil
                    return
                }
                self.composer.apply(composerState(false))
                if self.composer.state.working {
                    _ = self.composer.stopIfWorking()
                    timer.invalidate()
                    self.pendingStop = nil
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pendingStop = timer
    }

    /// Page Up / Page Down / Home / End typed in the message box: the transcript scrolls (#1028).
    func scrollTranscript(_ selector: Selector) -> Bool {
        guard let document = scroll.documentView else { return false }
        let visible = scroll.contentView.bounds.height
        let bottom = max(0, document.frame.height - visible)
        let y = scroll.contentView.bounds.origin.y
        switch selector {
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            if y <= 1, let first = firstShown, first > 0 {
                showEarlier()
                // On into the page just shown, which starts above the same reading position.
                return firstShown == first || scroll.contentView.bounds.origin.y <= 1 ? true : scrollTranscript(selector)
            }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, y - visible * 0.9)))
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
            let target = min(bottom, y + visible * 0.9)
            if target >= bottom, endShown == nil { jumpToNewest(); return true }
            if y >= bottom - 1 {
                let end = endShown
                showLater()
                return endShown == end ? true : scrollTranscript(selector)  // on into the page just shown
            }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: target))
        case #selector(NSResponder.scrollToBeginningOfDocument(_:)):
            scroll.contentView.scroll(to: .zero)
        case #selector(NSResponder.scrollToEndOfDocument(_:)):
            jumpToNewest()
            return true
        default:
            return false
        }
        scroll.reflectScrolledClipView(scroll.contentView)
        return true
    }

    @objc private func jumpToNewest() {
        hasNew = false
        showNewestPage()
        scrollToBottom()
        updateJumpButton()
    }

    private func buildScroll() {
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: Self.stackBottomInset, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        addSubview(scroll)
        addSubview(composer)
        earlier.title = String(localized: "Show Earlier", comment: "chat view (#593): show older messages")
        earlier.bezelStyle = .accessoryBarAction
        earlier.controlSize = .small
        earlier.target = self
        earlier.action = #selector(showEarlier)
        later.title = String(localized: "Show Later", comment: "chat view (#1280): show newer messages again, after going far back")
        later.bezelStyle = .accessoryBarAction
        later.controlSize = .small
        later.target = self
        later.action = #selector(showLater)
        emptyLabel.stringValue = String(localized: "Nothing in this conversation yet.", comment: "chat view (#593): empty transcript")
        emptyLabel.textColor = .secondaryLabelColor
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: composer.topAnchor),
            composer.leadingAnchor.constraint(equalTo: leadingAnchor),
            composer.trailingAnchor.constraint(equalTo: trailingAnchor),
            composer.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            // The clip view does not hold its document's width by itself: without this a long line widens the chat.
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
    }

    @objc private func showCLI() { onShowCLI?() }

    // Takes the keys while shown, so typing does not reach the terminal below; Esc goes back to it.
    override var acceptsFirstResponder: Bool { true }

    /// Made first responder as the pane's overlay (`Pane.focus`): the message box takes the keys.
    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.firstResponder === self else { return }
            self.focusMessageBox()
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { escape() } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { escape() }

    /// Esc: stops the agent while it works (#692), else back to the CLI (`onEscape` instead when set).
    private func escape() {
        if composer.stopIfWorking() { return }
        leave()
    }

    /// Esc with nothing to stop or answer: `onEscape` (the console's chat gives the keys back to the workspace,
    /// #1118), else back to the CLI.
    var onEscape: (() -> Void)?

    private func leave() {
        if let onEscape { onEscape() } else { onShowCLI?() }
    }

    /// Whether the keys go to this view or to one of its text fields (selected text: the field editor).
    private var hasKeyFocus: Bool {
        guard let responder = window?.firstResponder else { return false }
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field.isDescendant(of: self)
        }
        return (responder as? NSView)?.isDescendant(of: self) == true
    }

    /// Whether the keys go to the conversation: one of its texts (clicked or selected; the field editor of a text
    /// that takes no input), or this view itself before the message box takes them.
    private var conversationHasKeys: Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder === self || responder === scroll || responder === scroll.documentView { return true }
        guard let editor = responder as? NSTextView, editor.isFieldEditor, !editor.isEditable,
              let field = editor.delegate as? NSView else { return false }
        return field.isDescendant(of: scroll)
    }

    /// A key pressed while the conversation has the keys (#1028): typing or ⌘V goes to the message box instead of
    /// being lost (the texts take no input), Space with the box empty pages the conversation. A typed message stays:
    /// the key goes in after the box's selection, never over it. While the agent asks a question, an option's digit
    /// stays where it is (lost, as before): it must not answer the question from a click in the conversation.
    /// Whether the event was taken.
    private func typeIntoMessageBox(_ event: NSEvent) -> Bool {
        guard conversationHasKeys else { return false }
        let flags = event.modifierFlags
        let box = composer.textView
        if ChatTypeAhead.pagesConversation(characters: event.characters, command: flags.contains(.command),
                                           control: flags.contains(.control), option: flags.contains(.option),
                                           boxEmpty: box.string.isEmpty) {
            return scrollTranscript(flags.contains(.shift) ? #selector(NSResponder.scrollPageUp(_:))
                                                           : #selector(NSResponder.scrollPageDown(_:)))
        }
        guard ChatTypeAhead.goesToMessageBox(characters: event.characters, ignoringModifiers: event.charactersIgnoringModifiers,
                                             keyCode: event.keyCode, command: flags.contains(.command),
                                             control: flags.contains(.control)) else { return false }
        // A digit could answer a question: the shown state is up to a second old, so one that just appeared counts.
        if let typed = event.characters, typed.unicodeScalars.count == 1, let scalar = typed.unicodeScalars.first,
           (0x30...0x39).contains(scalar.value) || (0xFF10...0xFF19).contains(scalar.value) {
            if let composerState { composer.apply(composerState(false)) }
            if composer.state.question != nil, composer.optionKey(typed) != nil { return false }
        }
        guard box.isEditable, !box.isHiddenOrHasHiddenAncestor, let window, window.makeFirstResponder(box),
              window.firstResponder === box else { return false }
        let selected = box.selectedRange()
        if selected.length > 0 { box.setSelectedRange(NSRange(location: NSMaxRange(selected), length: 0)) }
        // Queued again rather than handed to the box's keyDown: the box's input context becomes the active one only
        // once it is the first responder, so an input method composes the key (Japanese) instead of dropping it.
        // Marked as moved, so it never picks an option of a question that appears before it arrives.
        composer.movedKey = event
        NSApp.postEvent(event, atStart: true)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        focusMessageBox()
        super.mouseDown(with: event)
    }

    /// The items not drawn yet, behind "Show Earlier" (ChatFind counts their hits, #1028).
    var earlierItems: ArraySlice<ChatTranscript.Item> { items[..<(firstShown ?? 0)] }

    /// The items not drawn behind "Show Later".
    var laterItems: ArraySlice<ChatTranscript.Item> { items[min(endShown ?? items.count, items.count)...] }

    /// The page to draw when the view starts at `item` of `count`: a quarter of it above, the rest fills the view.
    private func page(at item: Int, of count: Int) -> (start: Int, end: Int?) {
        let start = max(0, min(item - Self.pageSize / 4, count - Self.pageSize))
        return (start, start + Self.pageSize < count ? start + Self.pageSize : nil)
    }

    /// Draws `item` and those around it when it is not drawn (Find going to a hit behind "Show Earlier" or "Show Later").
    func showItems(around item: Int) {
        guard let first = firstShown, items.indices.contains(item), item < first || item >= endShown ?? items.count else { return }
        let start = max(0, min(item - Self.pageSize / 2, items.count - Self.pageSize))
        draw(from: start, to: start + Self.pageSize)
        if find.isOpen { find.search(keepPosition: true) }
    }

    /// The last page again when the newest items are behind "Show Later".
    func showNewestPage() {
        guard endShown != nil else { return }
        draw(from: max(0, items.count - Self.pageSize), to: nil)
        if find.isOpen { find.search(keepPosition: true) }
    }

    /// Only `items[start..<end]`, all made again; the caller scrolls.
    private func draw(from start: Int, to end: Int?) {
        let all = items, searches = searchesOnShow, hadKeys = hasKeyFocus
        itemViews.forEach { stack.remove($0) }
        itemViews = []
        firstShown = start
        endShown = end.flatMap { $0 < all.count ? $0 : nil }
        items = Array(all.prefix(start))
        redrawing = true
        searchesOnShow = false
        show(all)
        searchesOnShow = searches
        redrawing = false
        stack.layOut(in: self)
        if hadKeys { keepKeys() }
    }

    /// The view with the keys (a selected text, Show Later) may be among those just removed: the message box gets them.
    private func keepKeys() {
        if !hasKeyFocus { focusMessageBox() }
    }

    /// Off while `draw` shows a page: its caller searches.
    private var searchesOnShow = true

    /// The shown texts in reading order (ChatFind): replies, prompts, notes, commands, opened tool output.
    func findableFields() -> [NSTextField] {
        var fields: [NSTextField] = []
        func collect(_ view: NSView) {
            if let field = view as? NSTextField, field.isSelectable, !field.isEditable { fields.append(field) }
            view.subviews.forEach(collect)
        }
        itemViews.forEach(collect)
        return fields
    }

    /// The message box takes the keys (when the chat is shown in the focused pane, and on a click in the chat).
    func focusMessageBox() {
        window?.makeFirstResponder(composer.textView)
    }

    // MARK: Reading

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The pane's state first: the badge reads it (a view's own default would look like rest).
        if window != nil { updateComposer() } else { updateWorkingBadge() }
        timer?.invalidate()
        timer = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard window != nil else { return }
        updateComposer()
        refresh()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Esc also after clicking into text (the field editor would take it otherwise); typing after clicking into
        // the conversation's text goes to the message box (#1028).
        // Local monitors run on the main thread, like the main window's mouse monitor.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.keyCode != 53 { return self.typeIntoMessageBox(event) ? nil : event }
            guard self.hasKeyFocus else { return event }
            // Esc in the find bar closes it (the bar's own handling), not the chat.
            if self.find.bar?.fieldHasKeyboard == true { return event }
            // Esc in the message box cancels an input method's composition.
            if self.window?.firstResponder === self.composer.textView, self.composer.textView.hasMarkedText() { return event }
            // The command list closes first (the text view's cancelOperation).
            if self.window?.firstResponder === self.composer.textView, self.composer.isShowingCommands { return event }
            // The shown state is up to a second old: read it now (#1028).
            if let composerState = self.composerState { self.composer.apply(composerState(false)) }
            // While the agent works: Stop, as in Claude Code's terminal (a typed message stays).
            if self.composer.stopIfWorking() { return nil }
            let now = ProcessInfo.processInfo.systemUptime
            // A question on the CLI's screen: Esc answers it as the terminal does (No / cancel), the chat stays. Once
            // per question shown: a second Esc before the screen changes would reach the idle prompt (rewind menu).
            if let question = self.composer.state.question {
                if self.cancelledQuestion != question || now - self.cancelledQuestionAt > Self.escStopsAfterSend {
                    self.cancelledQuestion = question
                    self.cancelledQuestionAt = now
                    self.onCancelQuestion?()
                }
                return nil
            }
            // Just sent: the agent is starting, before its screen says it works. Stay, and stop it once it does
            // (checked every 0.2 s until the window ends; one check at a time, ended by the chat closing).
            if let sent = self.composer.lastSentAt, now - sent < Self.escStopsAfterSend {
                self.stopWhenWorking(until: sent + Self.escStopsAfterSend)
                return nil
            }
            // Typed text is left alone; else back to the CLI.
            if self.window?.firstResponder === self.composer.textView, !self.composer.textView.string.isEmpty { return event }
            self.leave()
            return nil
        }
    }

    private func tick() {
        // Not drawn (another Space, a hidden window; the console hidden or on its overview, #1118): nothing to keep
        // current; looked at again when it shows.
        if let window, !window.occlusionState.contains(.visible) { return }
        if isHiddenOrHasHiddenAncestor { return }
        if let currentSessionKey, currentSessionKey() != sessionKey {
            onSessionChanged?()
            return
        }
        if let pendingPath, pendingPath() != nil {
            onSessionChanged?()
            return
        }
        updateComposer(fromTick: true)
        refresh()
    }

    /// Shown again (the console's chat, #1118): current soon, not at the next tick. After AppKit's unhiding pass: a
    /// tick may replace this view (another session).
    override func viewDidUnhide() {
        super.viewDidUnhide()
        guard timer != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.timer != nil, !self.isHiddenOrHasHiddenAncestor else { return }
                self.tick()
            }
        }
    }

    func updateComposer(fromTick: Bool = false) {
        if let composerState { composer.apply(composerState(fromTick)) }
        updateWorkingBadge()
    }

    private func buildWorkingBadge() {
        workingBadge.isHidden = true
        workingBadge.translatesAutoresizingMaskIntoConstraints = false
        workingSpinner.style = .spinning
        workingSpinner.controlSize = .mini
        workingSpinner.isIndeterminate = true
        workingSpinner.translatesAutoresizingMaskIntoConstraints = false
        // Digits of one width: the badge does not jiggle as the seconds change.
        workingLabel.font = .monospacedDigitSystemFont(ofSize: Self.scaled(NSFont.smallSystemFontSize), weight: .regular)
        workingLabel.textColor = .secondaryLabelColor
        workingLabel.translatesAutoresizingMaskIntoConstraints = false
        // Narrow: the time at the end stays.
        workingLabel.lineBreakMode = .byTruncatingMiddle
        workingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // One element for VoiceOver: the badge, not its spinner and label as well.
        workingSpinner.setAccessibilityElement(false)
        workingLabel.setAccessibilityElement(false)
        workingBadge.addSubview(workingSpinner)
        workingBadge.addSubview(workingLabel)
        workingBadge.setAccessibilityElement(true)
        workingBadge.setAccessibilityRole(.staticText)
        addSubview(workingBadge, positioned: .above, relativeTo: scroll)
        NSLayoutConstraint.activate([
            workingBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            workingBadge.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10),
            // Clear of the jump button on the right, however narrow the pane.
            workingBadge.trailingAnchor.constraint(lessThanOrEqualTo: jumpButton.leadingAnchor, constant: -8),
            workingBadge.heightAnchor.constraint(equalTo: workingLabel.heightAnchor, constant: 8),
            workingSpinner.leadingAnchor.constraint(equalTo: workingBadge.leadingAnchor, constant: 8),
            workingSpinner.centerYAnchor.constraint(equalTo: workingBadge.centerYAnchor),

            workingLabel.leadingAnchor.constraint(equalTo: workingSpinner.trailingAnchor, constant: 6),
            workingLabel.trailingAnchor.constraint(equalTo: workingBadge.trailingAnchor, constant: -10),
            workingLabel.centerYAnchor.constraint(equalTo: workingBadge.centerYAnchor),
        ])
    }

    /// The conversation's room below its last item, without the working badge.
    private static let stackBottomInset: CGFloat = 16

    /// "12s", "2m 5s" (in the app's language).
    private static let elapsedFormatter = durationFormatter(.abbreviated)
    /// "2 minutes, 5 seconds", for VoiceOver.
    private static let spokenElapsedFormatter = durationFormatter(.full)

    private static func durationFormatter(_ style: DateComponentsFormatter.UnitsStyle) -> DateComponentsFormatter {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = style
        // "2m 0s", not "2m": the same units for the whole minute.
        formatter.zeroFormattingBehavior = .dropLeading
        // In the language the app shows, not the system's (the sentence around it is the app's).
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        formatter.calendar = calendar
        return formatter
    }

    /// Room kept below the conversation for the badge while it shows, so it never covers the newest line.
    private func keepRoomForBadge(_ shown: Bool) {
        guard window != nil else { return }  // leaving: nothing to lay out
        let bottom = Self.stackBottomInset + (shown ? ceil(workingLabel.intrinsicContentSize.height) + 8 + 10 : 0)
        guard stack.edgeInsets.bottom != bottom else { return }
        let atBottom = isScrolledToBottom
        stack.edgeInsets.bottom = bottom
        if atBottom { scrollToBottom() }
    }

    /// Shows the working badge while the composer says the agent works, with the time since the turn began
    /// (`ChatTurnClock`). Hidden out of a window.
    private func updateWorkingBadge() {
        let shown = composerState != nil && window != nil
        let state = composer.state
        let working = shown && state.working
        let turn = transcriptTurn
        let now = Date()
        if shown, !working {
            if turn.marksEnds, !turn.inTurn {
                // The transcript says the turn is over (also one that ended while nobody looked, or while the screen
                // could not tell): rest at once.
                turnClock.sawTurnEnded(at: now)
            } else if state.question == nil, !state.unsure {
                // At rest on screen: not working, no question (a permission is asked during the turn).
                turnClock.sawRest(at: now)
            }
        }
        // The screen cannot tell (scrolled back, a dialog): a badge already shown stays while the turn may still run.
        let stillRunning = turn.marksEnds ? turn.inTurn
            : turnClock.lastWorkingAt.map { now.timeIntervalSince($0) < 60 } ?? false
        let badge = working || (shown && state.unsure && !workingBadge.isHidden && stillRunning)
        guard badge else {
            if !workingBadge.isHidden {
                workingBadge.isHidden = true
                workingSpinner.stopAnimation(nil)
            }
            // Until rest is sure (a moment without the working line): the room stays, so the conversation does not
            // jump if the badge comes back.
            keepRoomForBadge(shown && !state.unsure && state.question == nil && turnClock.workingSeenAt != nil)
            return
        }
        if working { turnClock.sawWorking(at: now) }
        let start = turnClock.start(transcript: turn.start, trusted: turn.marksEnds && turn.inTurn,
                                    prompt: turn.lastPrompt, now: now)
        let seconds = max(0, now.timeIntervalSince(start)).rounded()
        let elapsed = Self.elapsedFormatter.string(from: seconds) ?? ""
        workingLabel.stringValue = String(localized: "\(composer.agentName) is working · \(elapsed)",
                                          comment: "chat view (#1028): badge while the agent works; %1$@ is the agent, %2$@ the time so far (12s, 2m 5s)")
        let spoken = Self.spokenElapsedFormatter.string(from: seconds) ?? ""
        workingBadge.setAccessibilityValue(String(localized: "\(composer.agentName) is working · \(spoken)",
                                                  comment: "chat view (#1028): badge while the agent works; %1$@ is the agent, %2$@ the time so far (12s, 2m 5s)"))
        if workingBadge.isHidden {
            workingBadge.isHidden = false
            workingSpinner.startAnimation(nil)
        }
        keepRoomForBadge(true)
    }

    #if DEBUG
    /// `debug.chat`: the working badge as shown, nil while hidden.
    var debugWorkingBadge: String? { workingBadge.isHidden ? nil : workingLabel.stringValue }
    #endif

    /// Reads what the transcript gained (off the main thread) and shows it.
    func refresh(completion: (() -> Void)? = nil) {
        if let completion { waiting.append(completion) }
        guard !reading else {
            readAgain = true
            return
        }
        reading = true
        let reader = reader, generation = generation
        queue.async { [weak self] in
            let changed = reader.read()
            let items = changed ? reader.transcript.items : nil
            let times = changed ? reader.transcript.times : nil
            // A turn's end adds no item: read every time.
            let transcript = reader.transcript
            let turn = TranscriptTurn(inTurn: transcript.inTurn, start: transcript.turnStart,
                                      marksEnds: transcript.marksTurnEnds, lastPrompt: transcript.lastPromptTime)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reading = false
                    if self.generation != generation {
                        // Read from the session before `switchSession`: read the new one instead.
                        self.readAgain = true
                    } else {
                        if let times { self.times = times }
                        self.transcriptTurn = turn
                        if let items { self.show(items) } else if !self.loaded { self.show([]) }
                        // The badge's time from what was just read, not from before the first read.
                        self.updateWorkingBadge()
                    }
                    if self.readAgain {
                        self.readAgain = false
                        self.refresh()
                        return  // the waiting ones are called after that read
                    }
                    let waiting = self.waiting
                    self.waiting = []
                    waiting.forEach { $0() }
                }
            }
        }
    }

    /// Shows `newItems`: views of unchanged items stay, changed ones are rebuilt, new ones are added.
    /// The item at the top of the view and the share of it above the view's top.
    private func topAnchor() -> (item: Int, share: CGFloat)? {
        guard let first = firstShown else { return nil }
        stack.layOut(in: self)
        let top = scroll.contentView.bounds.minY
        guard let index = itemViews.firstIndex(where: { frameInDocument($0).maxY > top }) else { return nil }
        let frame = frameInDocument(itemViews[index])
        return (first + index, frame.height > 0 ? (top - frame.minY) / frame.height : 0)
    }

    /// An item's frame as the scroll position counts, from the top.
    private func frameInDocument(_ view: NSView) -> NSRect { stack.frame(of: view) }

    private func scroll(toAnchor anchor: (item: Int, share: CGFloat)) {
        guard let first = firstShown, anchor.item >= first, anchor.item - first < itemViews.count else { return }
        stack.layOut(in: self)
        let frame = frameInDocument(itemViews[anchor.item - first])
        let end = max(0, stack.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(end, max(0, frame.minY + anchor.share * frame.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The shown items drawn again (zoom): nothing in them is new.
    private var redrawing = false

    private func show(_ newItems: [ChatTranscript.Item]) {
        let oldCount = items.count
        let oldLast = items.last
        defer {
            if wasShown, !redrawing, newItems.count > oldCount, oldCount > 0, !isScrolledToBottom { hasNew = true }
            updateJumpButton()
            // Only items added after the ones shown (not a transcript replaced by a longer one, nor the same ones
            // drawn again at a new size).
            if wasShown, !redrawing, oldCount > 0, newItems.count > oldCount, newItems[oldCount - 1] == oldLast {
                announceReply(in: newItems[oldCount...])
            }
        }
        let restoringNow = wasShown ? nil : restoring
        if let restoringNow, firstShown == nil {
            // The page around the item it was at, not everything that was drawn; at the bottom, the last page (below).
            if !restoringNow.atBottom, let item = restoringNow.anchor?.item, item < newItems.count {
                (firstShown, endShown) = page(at: item, of: newItems.count)
            }
        }
        // First read with a position to restore: not "at the bottom" (an empty document is), so nothing is trimmed.
        let atBottom = restoringNow.map(\.atBottom) ?? isScrolledToBottom
        let first = firstShown ?? max(0, newItems.count - Self.pageSize)
        // An empty first read does not fix where the shown items start.
        firstShown = newItems.isEmpty ? nil : first
        if newItems.count < items.count || first > newItems.count {
            // A replaced transcript: start again (thinking is known by its index, which now means another one).
            openTools = openTools.filter { !$0.hasPrefix("thinking-") }
            itemViews.forEach { stack.remove($0) }
            itemViews = []
            items = []
            firstShown = max(0, newItems.count - Self.pageSize)
            endShown = nil
            find.forgetHidden()
            show(newItems)
            return
        }
        if atBottom, let start = firstShown, newItems.count - start - itemViews.count > Self.pageSize {
            // More than a page came while nobody looked: only the last page is made.
            let hadKeys = hasKeyFocus
            itemViews.forEach { stack.remove($0) }
            itemViews = []
            firstShown = newItems.count - Self.pageSize
            if hadKeys { keepKeys() }
        }
        guard let firstShown else {
            items = newItems
            loaded = true
            updateChrome()
            if find.isOpen, searchesOnShow { find.search(keepPosition: true) }
            return
        }
        // Read further up while many items came: the newest wait behind "Show Later".
        let most = firstShown + max(min(Self.maxDrawn, itemViews.count + Self.pageSize), itemViews.count)
        if !atBottom, endShown == nil, newItems.count > most { endShown = most }
        let shown = Array(newItems[firstShown..<min(endShown ?? newItems.count, newItems.count)])
        let old = Array(items.dropFirst(firstShown).prefix(itemViews.count))
        for (index, item) in shown.enumerated() {
            if index < old.count {
                guard old[index] != item else { continue }
                let view = makeView(item, at: firstShown + index)
                stack.insert(view, at: stack.rows.firstIndex(of: itemViews[index]) ?? 0)
                stack.remove(itemViews[index])
                itemViews[index] = view
            } else {
                let view = makeView(item, at: firstShown + index)
                stack.insert(view, at: stack.rows.firstIndex { $0 === emptyLabel || $0 === later })
                itemViews.append(view)
            }
        }
        items = newItems
        // Followed at the bottom for long: the oldest views go, so the chat keeps about a page and a half.
        if atBottom, itemViews.count > Self.pageSize * 3 / 2 {
            var drop = itemViews.count - Self.pageSize
            // The rest would leave the view partly empty (short rows in a tall window), where Show Earlier filled it.
            if stack.bounds.height - frameInDocument(itemViews[drop]).minY <= scroll.contentView.bounds.height {
                drop = max(0, itemViews.count - Self.maxDrawn)
            }
            itemViews[..<drop].forEach { stack.remove($0) }
            itemViews.removeFirst(drop)
            self.firstShown = firstShown + drop
        }
        loaded = true
        updateChrome()
        if let restoringNow, !restoringNow.atBottom, let anchor = restoringNow.anchor {
            scroll(toAnchor: anchor)
        } else if atBottom || !wasShown {
            scrollToBottom()
        }
        // After the scroll: the search scrolls to its selected hit.
        if find.isOpen, searchesOnShow { find.search(keepPosition: wasShown) }
        if !newItems.isEmpty { wasShown = true }
    }

    private var wasShown = false

    /// A new reply read out by VoiceOver (#1028), only in the chat that has the keys: the newest one, shortened.
    private func announceReply(in added: ArraySlice<ChatTranscript.Item>) {
        guard NSWorkspace.shared.isVoiceOverEnabled, window?.isKeyWindow == true, hasKeyFocus else { return }
        let replies = added.compactMap { item -> String? in
            if case .reply(let text) = item { return text }
            return nil
        }
        guard let reply = replies.last?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty else { return }
        let short = reply.count > Self.announcedLength ? String(reply.prefix(Self.announcedLength)) + "…" : reply
        let agent = composer.agentName
        composer.announce(String(localized: "\(agent) replied: \(short)",
                                 comment: "chat view (#1028): VoiceOver announcement of a new reply; %1$@ is the agent (Claude Code), %2$@ the start of its reply"),
                          priority: .medium)
    }

    static let announcedLength = 300

    /// "Show Earlier" at the top while older items are hidden; the empty note when there is nothing.
    private func updateChrome() {
        let hasEarlier = (firstShown ?? 0) > 0
        if hasEarlier, earlier.superview == nil { stack.insert(earlier, at: 0, fills: false) }
        if !hasEarlier { stack.remove(earlier) }
        let hasLater = endShown != nil
        if hasLater, later.superview == nil { stack.insert(later, fills: false) }
        if !hasLater { stack.remove(later) }
        // Not before the first read (a session just switched to is not empty yet).
        let empty = loaded && items.isEmpty
        if empty, emptyLabel.superview == nil { stack.insert(emptyLabel, fills: false) }
        if !empty { stack.remove(emptyLabel) }
    }

    @objc private func showEarlier() {
        guard let first = firstShown, first > 0 else { return }
        let newFirst = max(0, first - Self.pageSize)
        let hadKeys = hasKeyFocus, anchor = topAnchor()
        // The newest drawn ones make way: those below what is on screen.
        let bottom = scroll.contentView.bounds.maxY
        let below = itemViews.reversed().prefix { frameInDocument($0).minY >= bottom }.count
        let over = min(itemViews.count + (first - newFirst) - Self.maxDrawn, below)
        if over > 0 {
            itemViews.suffix(over).forEach { stack.remove($0) }
            itemViews.removeLast(over)
            endShown = first + itemViews.count
        }
        let added = (newFirst..<first).map { makeView(items[$0], at: $0) }
        let insertAt = stack.rows.firstIndex(of: earlier).map { $0 + 1 } ?? 0
        for (offset, view) in added.enumerated() { stack.insert(view, at: insertAt + offset) }
        itemViews.insert(contentsOf: added, at: 0)
        firstShown = newFirst
        updateChrome()
        // The reading position stays: the document grows above it.
        if let anchor { scroll(toAnchor: anchor) }
        if hadKeys { keepKeys() }
        if find.isOpen { find.search(keepPosition: true) }
    }

    /// The next page below, the oldest drawn ones making way; the reading position stays.
    @objc private func showLater() {
        guard let first = firstShown, let end = endShown else { return }
        let hadKeys = hasKeyFocus, anchor = topAnchor()
        let newEnd = min(items.count, end + Self.pageSize)
        let over = max(0, min(itemViews.count + (newEnd - end) - Self.maxDrawn, anchor.map { $0.item - first } ?? 0))
        itemViews.prefix(over).forEach { stack.remove($0) }
        itemViews.removeFirst(over)
        firstShown = first + over
        let insertAt = stack.rows.firstIndex(of: later) ?? stack.rows.count
        let added = (end..<newEnd).map { makeView(items[$0], at: $0) }
        for (offset, view) in added.enumerated() { stack.insert(view, at: insertAt + offset) }
        itemViews.append(contentsOf: added)
        endShown = newEnd < items.count ? newEnd : nil
        updateChrome()
        if let anchor { scroll(toAnchor: anchor) }
        updateJumpButton()
        if hadKeys { keepKeys() }
        if find.isOpen { find.search(keepPosition: true) }
    }

    /// At the end of the conversation, with its newest item drawn.
    private var isScrolledToBottom: Bool {
        guard endShown == nil else { return false }
        guard let document = scroll.documentView else { return true }
        return scroll.contentView.bounds.maxY >= document.frame.height - 24
    }

    /// At its bottom before a new size (a split, a resize, also of a chat not shown now): there again once the messages
    /// are laid out for it (#1297).
    private var staysAtBottom = false

    override func setFrameSize(_ newSize: NSSize) {
        if loaded, newSize != frame.size, !staysAtBottom, isScrolledToBottom {
            staysAtBottom = true
            DispatchQueue.main.async { [weak self] in
                self?.staysAtBottom = false
                self?.scrollToBottom()
            }
        }
        super.setFrameSize(newSize)
    }

    private func scrollToBottom() {
        stack.layOut(in: self)
        guard let document = scroll.documentView else { return }
        let y = max(0, document.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Item views

    private func makeView(_ item: ChatTranscript.Item, at index: Int) -> NSView {
        let time = times.indices.contains(index) ? times[index] : nil
        switch item {
        case .prompt(let text, let images):
            var body = text
            if images > 0 {
                let note = String(localized: "Pasted images: \(images)", comment: "chat view (#593): pasted images in a prompt")
                body = body.isEmpty ? note : body + "\n" + note
            }
            return bubble(ChatStyledText.plain(body), time: time)
        case .reply(let text):
            let width = stack.rowWidth
            let field = ChatReplyField(markdown: text, width: width > 0 ? width : nil)
            // A table drawn again for a new width changes the height: the chat keeps following the bottom.
            field.willRedraw = { [weak self] in self?.isScrolledToBottom ?? false }
            field.didRedraw = { [weak self] wasAtBottom in if wasAtBottom { self?.scrollToBottom() } }
            // Copy: the reply as written (Markdown), without terminal codes (#696).
            return fullWidth(CopyRow(content: field, time: time,
                                     label: String(localized: "Copy Message", comment: "chat view (#696): copies a message")) {
                ChatStyledText.withoutEscapes(text)
            })
        case .tool(let call):
            return ToolCallRow(call: call, open: openTools.contains(call.id), expanded: expandedTools.contains(call.id),
                               onExpand: { [weak self] id in self?.expandedTools.insert(id) }) { [weak self] id, open in
                if open { self?.openTools.insert(id) } else { self?.openTools.remove(id); self?.expandedTools.remove(id) }
                if self?.find.isOpen == true { self?.find.search(keepPosition: true) }
            }
        case .command(let name, let output):
            let text = NSMutableAttributedString(string: "› " + ChatStyledText.plain(name), attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(12), weight: .medium), .foregroundColor: NSColor.secondaryLabelColor])
            let field = label(text, selectable: true)
            guard !output.isEmpty else { return fullWidth(field) }
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 2
            stack.addArrangedSubview(field)
            let outputView = OutputView(output: output, color: .secondaryLabelColor)
            stack.addArrangedSubview(outputView)
            outputView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return fullWidth(stack)
        case .compacted:
            return note(String(localized: "Conversation compacted", comment: "chat view (#593): the agent compacted the conversation"))
        case .interrupted:
            return note(String(localized: "Interrupted", comment: "chat view (#593): the person stopped the agent"))
        case .notice(let text):
            return note(ChatStyledText.plain(text))
        case .images(let pictures):
            return fullWidth(ChatImagesRow(pictures: pictures))
        case .thinking(let text):
            let id = "thinking-\(index)"
            return fullWidth(ThinkingRow(text: text, open: openTools.contains(id)) { [weak self] open in
                if open { self?.openTools.insert(id) } else { self?.openTools.remove(id) }
                if self?.find.isOpen == true { self?.find.search(keepPosition: true) }
            })
        }
    }

    private func label(_ text: NSAttributedString, selectable: Bool) -> NSTextField {
        let field = ChatReplyField(labelWithAttributedString: text)
        field.configure()
        field.isSelectable = selectable
        field.allowsEditingTextAttributes = true  // keeps link and code styling while selected
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    private func fullWidth(_ view: NSView) -> NSView {
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    private func bubble(_ text: String, time: Date? = nil) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let box = BubbleView()
        box.translatesAutoresizingMaskIntoConstraints = false
        let field = label(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: ChatTranscriptView.scaled(13)), .foregroundColor: NSColor.labelColor]),
                          selectable: true)
        box.addSubview(field)
        // As wide as the text needs (a short prompt is a small bubble); a long one wraps within the row, 48 pt kept
        // free on the left.
        let textWidth = ceil(field.attributedStringValue.boundingRect(with: NSSize(width: 100_000, height: 100_000),
                                                                      options: [.usesLineFragmentOrigin]).width)
        let fit = box.widthAnchor.constraint(equalToConstant: textWidth + 20 + 4)
        // Below the window's wish to keep its size (500): a long prompt wraps, it never widens the window.
        fit.priority = NSLayoutConstraint.Priority(450)
        fit.isActive = true
        row.addSubview(box)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            field.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
            field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            box.topAnchor.constraint(equalTo: row.topAnchor),
            box.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            box.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            box.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor, constant: 48),
        ])
        // Copy left of the bubble (#696).
        return fullWidth(CopyRow(content: row, anchor: box, time: time,
                                 label: String(localized: "Copy Message", comment: "chat view (#696): copies a message")) { text })
    }

    private func note(_ text: String) -> NSView {
        let field = label(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: ChatTranscriptView.scaled(NSFont.smallSystemFontSize)), .foregroundColor: NSColor.secondaryLabelColor]), selectable: true)
        field.alignment = .center
        return fullWidth(field)
    }

    /// A reply's Markdown: fenced code blocks in a monospaced font on a tinted background, headings in bold (larger
    /// for levels 1 and 2), tables lined up, list items with bullets and a hanging indent, and the rest with its
    /// inline Markdown (`inlineMarkdown`); quotes with a bar.
    /// `width`: what the text has to fit in (tables lined up only when they fit; nil before the first layout).
    static func markdown(_ text: String, width: CGFloat? = nil) -> NSAttributedString {
        let blocks = ChatMarkdownBlocks.split(text)
        if blocks.count == 1, case .text(let only) = blocks[0] { return inlineMarkdown(only) }
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: ChatTranscriptView.scaled(13))])) }
            switch block {
            case .text(let body):
                result.append(inlineMarkdown(body))
            case .heading(let level, let title):
                let size: CGFloat = level == 1 ? 17 : level == 2 ? 15 : 13
                let heading = NSMutableAttributedString(attributedString: inlineMarkdown(title))
                let spacing = NSMutableParagraphStyle()
                spacing.paragraphSpacingBefore = index > 0 ? 6 : 0
                let whole = NSRange(location: 0, length: heading.length)
                heading.addAttribute(.paragraphStyle, value: spacing, range: whole)
                // Bold at the heading's size, keeping inline code monospaced and emphasis italic.
                heading.enumerateAttribute(.font, in: whole) { value, range, _ in
                    let old = value as? NSFont
                    let traits = old?.fontDescriptor.symbolicTraits ?? []
                    var font = traits.contains(.monoSpace) ? NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(size - 1), weight: .bold)
                                                           : NSFont.boldSystemFont(ofSize: ChatTranscriptView.scaled(size))
                    if traits.contains(.italic) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                    heading.addAttribute(.font, value: font, range: range)
                }
                result.append(heading)
            case .listItem(let item):
                result.append(listItem(item))
            case .quote(let level, let text):
                result.append(quote(level: level, text: text))
            case .table(let header, let alignments, let rows, let source):
                result.append(table(header: header, alignments: alignments, rows: rows, source: source, width: width))
            case .code(_, let code, let inset):
                result.append(codeBlock(code, inset: inset))
            }
        }
        return result
    }

    /// The chat's text size (AppSettings.chatZoom, #687).
    static var scale: CGFloat { CGFloat(AppSettings.shared.chatZoom) }

    /// `points` at the chat's text size, rounded to half points.
    static func scaled(_ points: CGFloat) -> CGFloat { (points * scale * 2).rounded() / 2 }

    /// The attribute that says what a run copies as (ChatReplyField's field editor, VoiceOver): the Markdown a bullet,
    /// number, box, quote bar or table tab stands for ("- ", "> "), "" to leave it out.
    static let copyAs = NSAttributedString.Key("cmdsChatCopyAs")

    /// A fenced code block: monospaced on a tinted background, under the list item or quote it is in (`inset`); the
    /// colours of ANSI codes in it as in tool output (#682).
    static func codeBlock(_ code: String, inset: Int) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.headIndent = 8 + CGFloat(min(inset, 6)) * 24
        style.firstLineHeadIndent = style.headIndent
        let font = NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(12), weight: .regular)
        let block = NSMutableAttributedString(attributedString: ChatOutputText.attributed(code.isEmpty ? " " : code, font: font,
                                                                                         color: .labelColor))
        let whole = NSRange(location: 0, length: block.length)
        block.addAttribute(.paragraphStyle, value: style, range: whole)
        // What its copy button copies: the code as written, without terminal codes (#696).
        block.addAttribute(ChatCopyControls.codeText, value: ChatStyledText.withoutEscapes(code), range: whole)
        // The tint where the output did not set a background of its own.
        block.enumerateAttribute(.backgroundColor, in: whole) { value, range, _ in
            if value == nil { block.addAttribute(.backgroundColor, value: NSColor.quaternaryLabelColor, range: range) }
        }
        return block
    }

    /// A list item with a hanging indent (wrapped lines line up under its text): a bullet per level (•, ◦, ▪), the
    /// number as typed for an ordered item, ☐/☑ in the bullet's place for a task item.
    static func listItem(_ item: ChatMarkdownBlocks.ListItem) -> NSAttributedString {
        let body = NSFont.systemFont(ofSize: ChatTranscriptView.scaled(13))
        let indent = CGFloat(min(item.level, 6)) * 24
        let box = item.checked.map { $0 ? "☑" : "☐" }
        let marker = item.marker ?? box ?? ["•", "◦", "▪"][item.level % 3]
        let markerWidth = ceil((marker as NSString).size(withAttributes: [.font: body]).width)
        // Room for a two-digit number, so items 1–99, bullets, boxes, continuation paragraphs and the next level (24
        // per level) all line up.
        let textStart = indent + max(24, markerWidth + 6)
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent
        style.headIndent = textStart
        style.tabStops = [NSTextTab(textAlignment: .left, location: textStart)]
        style.defaultTabInterval = 0
        let markerColor: NSColor = item.marker != nil ? .labelColor : item.checked == true ? ChromeColors.good : .secondaryLabelColor
        // Copied as Markdown: "  - [x] " for a checked box one level in.
        // Four spaces a level: a child of "- " and of "1." alike (CommonMark wants the parent's text column).
        let nesting = String(repeating: "    ", count: item.level)
        let typed = item.continuation ? nesting + "    "
            : nesting + (item.marker ?? "-") + " " + (item.marker == nil ? item.checked.map { $0 ? "[x] " : "[ ] " } ?? "" : "")
        let line = NSMutableAttributedString(string: item.continuation ? "\t" : marker + "\t",
                                             attributes: [.font: body, .foregroundColor: markerColor, copyAs: typed])
        if item.marker != nil, let checked = item.checked { // "1. [x] …": the box after the number
            line.append(NSAttributedString(string: checked ? "☑ " : "☐ ", attributes: [
                .font: body, .foregroundColor: checked ? ChromeColors.good : NSColor.secondaryLabelColor,
                copyAs: checked ? "[x] " : "[ ] ",
            ]))
        }
        let start = line.length
        line.append(inlineMarkdown(item.text))
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        // The item's further lines (own paragraphs, so they copy as line breaks) start where its text does.
        let breakAt = (line.string as NSString).range(of: "\n", range: NSRange(location: start, length: line.length - start))
        if breakAt.location != NSNotFound {
            let more = NSMutableParagraphStyle()
            more.firstLineHeadIndent = textStart
            more.headIndent = textStart
            line.addAttribute(.paragraphStyle, value: more, range: NSRange(location: breakAt.location + 1,
                                                                           length: line.length - breakAt.location - 1))
        }
        return line
    }

    /// A block quote's line: a bar per level in the separator colour, the text in the secondary colour, wrapped
    /// lines under the text.
    static func quote(level: Int, text: String) -> NSAttributedString {
        let body = NSFont.systemFont(ofSize: ChatTranscriptView.scaled(13))
        let bars = Array(repeating: "▎", count: min(level, 4)).joined(separator: " ")
        let barAttributes: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.tertiaryLabelColor,
                                                            copyAs: String(repeating: "> ", count: level)]
        let textStart = ceil((bars as NSString).size(withAttributes: barAttributes).width) + 6
        let style = NSMutableParagraphStyle()
        style.headIndent = textStart
        style.tabStops = [NSTextTab(textAlignment: .left, location: textStart)]
        style.defaultTabInterval = 0
        let line = NSMutableAttributedString(string: bars + "\t", attributes: barAttributes)
        let quoted = NSMutableAttributedString(attributedString: inlineMarkdown(text))
        let whole = NSRange(location: 0, length: quoted.length)
        quoted.enumerateAttribute(.link, in: whole) { value, range, _ in
            if value == nil { quoted.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range) }
        }
        line.append(quoted)
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        return line
    }

    /// Widest a table may be before it stays as typed (wider ones would wrap mid-row in a usual pane). A narrower pane
    /// wraps a row rather than hiding its last columns.
    static let maxTableWidth: CGFloat = 560

    /// A pipe table as rows of tab-separated cells on tab stops sized to each column's widest cell (inline Markdown
    /// kept, so a proportional font and Japanese still line up); the header in bold with a faint underline.
    static func table(header: [String], alignments: [ChatMarkdownBlocks.Alignment], rows: [[String]],
                      source: String, width: CGFloat? = nil) -> NSAttributedString {
        let gap: CGFloat = 16
        func rendered(_ cell: String, bold: Bool) -> NSAttributedString {
            let text = NSMutableAttributedString(attributedString: inlineMarkdown(cell))
            if bold {
                let whole = NSRange(location: 0, length: text.length)
                text.enumerateAttribute(.font, in: whole) { value, range, _ in
                    let traits = (value as? NSFont)?.fontDescriptor.symbolicTraits ?? []
                    var font = traits.contains(.monoSpace) ? NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(12), weight: .bold)
                                                           : NSFont.boldSystemFont(ofSize: ChatTranscriptView.scaled(13))
                    if traits.contains(.italic) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                    text.addAttribute(.font, value: font, range: range)
                }
            }
            return text
        }
        let cells = [header.map { rendered($0, bold: true) }] + rows.map { $0.map { rendered($0, bold: false) } }
        var widths = Array(repeating: CGFloat(0), count: header.count)
        for row in cells {
            for (column, cell) in row.enumerated() { widths[column] = max(widths[column], ceil(cell.size().width)) }
        }
        let total = widths.reduce(0, +) + gap * CGFloat(widths.count)
        guard total + 8 <= (width ?? maxTableWidth) else {
            return records(header: header, rows: rows) // too wide to line up (#681)
        }
        var stops: [NSTextTab] = []
        var x: CGFloat = 8
        for (column, width) in widths.enumerated() {
            switch alignments[column] {
            case .left: stops.append(NSTextTab(textAlignment: .left, location: x))
            case .center: stops.append(NSTextTab(textAlignment: .center, location: x + width / 2))
            case .right: stops.append(NSTextTab(textAlignment: .right, location: x + width))
            }
            x += width + gap
        }
        let style = NSMutableParagraphStyle()
        style.tabStops = stops
        style.defaultTabInterval = 0
        let result = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: ChatTranscriptView.scaled(13)), .paragraphStyle: style]
        for (index, row) in cells.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: body)) }
            let line = NSMutableAttributedString()
            for (column, cell) in row.enumerated() {
                // Copied as tab-separated cells (a spreadsheet takes them), without the tab before the first.
                var tab = body
                if column == 0 { tab[copyAs] = "" }
                line.append(NSAttributedString(string: "\t", attributes: tab))
                line.append(cell)
            }
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            if index == 0 {
                // A rule under the header: an underline across the whole row in the separator colour.
                line.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: NSColor.separatorColor],
                                   range: NSRange(location: 1, length: line.length - 1))
            }
            result.append(line)
        }
        return result
    }

    /// A table too wide to line up, one record per row: its first cell in bold, then "header: value" lines under it.
    static func records(header: [String], rows: [[String]]) -> NSAttributedString {
        let body = NSFont.systemFont(ofSize: ChatTranscriptView.scaled(13))
        let first = NSMutableParagraphStyle()
        first.paragraphSpacingBefore = 4
        let detail = NSMutableParagraphStyle()
        detail.firstLineHeadIndent = 16
        detail.headIndent = 16
        let result = NSMutableAttributedString()
        for (index, row) in rows.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: [.font: body])) }
            let title = NSMutableAttributedString(attributedString: inlineMarkdown(row.first ?? ""))
            let whole = NSRange(location: 0, length: title.length)
            title.enumerateAttribute(.font, in: whole) { value, range, _ in
                let mono = (value as? NSFont)?.fontDescriptor.symbolicTraits.contains(.monoSpace) ?? false
                title.addAttribute(.font, value: mono ? NSFont.monospacedSystemFont(ofSize: ChatTranscriptView.scaled(12), weight: .bold)
                                                      : NSFont.boldSystemFont(ofSize: ChatTranscriptView.scaled(13)), range: range)
            }
            title.addAttribute(.paragraphStyle, value: first, range: whole)
            result.append(title)
            for (column, cell) in row.enumerated().dropFirst() where !cell.isEmpty {
                let line = NSMutableAttributedString(string: "\n" + header[column] + ": ", attributes: [
                    .font: body, .foregroundColor: NSColor.secondaryLabelColor])
                line.append(inlineMarkdown(cell))
                line.addAttribute(.paragraphStyle, value: detail, range: NSRange(location: 1, length: line.length - 1))
                result.append(line)
            }
        }
        return result
    }

    /// Inline Markdown (bold, italic, code, links) with the text's line breaks; ANSI codes left out (#682).
    static func inlineMarkdown(_ raw: String) -> NSAttributedString {
        let text = ChatStyledText.withoutEscapes(raw)
        let body = NSFont.systemFont(ofSize: ChatTranscriptView.scaled(13))
        guard let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                                              failurePolicy: .returnPartiallyParsedIfPossible)) else {
            return NSAttributedString(string: text, attributes: [.font: body, .foregroundColor: NSColor.labelColor])
        }
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var font = body
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) { font = .monospacedSystemFont(ofSize: ChatTranscriptView.scaled(12), weight: .regular) }
                if intent.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
                if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
            // Only web and mail links open (agent output may hold file:// or other apps' URL schemes); others stay text.
            if let link = run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                attributes[.link] = link
            }
            if run.inlinePresentationIntent?.contains(.code) == true {
                attributes[.backgroundColor] = NSColor.quaternaryLabelColor
            }
            result.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return result
    }

    // MARK: Tests
    #if DEBUG

    /// `debug.chat`: what is shown.
    func debugState() -> JSONValue {
        let kinds: [JSONValue] = items.dropFirst(firstShown ?? 0).prefix(itemViews.count).map { item in
            switch item {
            case .prompt: .string("prompt")
            case .reply: .string("reply")
            case .tool: .string("tool")
            case .command: .string("command")
            case .compacted: .string("compacted")
            case .interrupted: .string("interrupted")
            case .notice: .string("notice")
            case .images(let pictures): .string("images \(pictures.count)")
            case .thinking: .string("thinking")
            }
        }
        return .object(["loaded": .bool(loaded), "items": .number(Double(items.count)),
                        "firstShown": .number(Double(firstShown ?? 0)), "kinds": .array(kinds),
                        "views": .number(Double(itemViews.count)), "earlier": .bool(earlier.superview != nil),
                        "later": .bool(later.superview != nil),
                        "openTools": .array(openTools.sorted().map(JSONValue.string)),
                        "expandedTools": .array(expandedTools.sorted().map(JSONValue.string)),
                        "scrollY": .number(Double(scroll.contentView.bounds.minY)),
                        "jump": .string(jumpButton.isHidden ? "hidden" : hasNew ? "new" : "shown"),
                        "atBottom": .bool(isScrolledToBottom),
                        "links": .array(debugLinks().map(JSONValue.string))])
    }

    /// The links the shown text fields would open.
    private func debugLinks() -> [String] {
        findableFields().flatMap { field -> [String] in
            var links: [String] = []
            let text = field.attributedStringValue
            text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if let url = value as? URL { links.append(url.absoluteString) }
            }
            return links
        }
    }

    /// `debug.chat {click_tool}`: opens or closes the tool call with this id (`thinking`: the first thinking), as a click does.
    func debugToggleTool(_ id: String) -> Bool {
        // "thinking": the first thinking shown.
        if id == "thinking", let row = itemViews.compactMap({ $0 as? ThinkingRow }).first {
            row.toggle()
            return true
        }
        guard let row = itemViews.compactMap({ $0 as? ToolCallRow }).first(where: { $0.call.id == id }) else { return false }
        row.toggle()
        return true
    }

    func debugShowEarlier() { showEarlier() }
    func debugShowLater() { showLater() }

    /// A right-click in the middle of the `shown`th shown message, as `menu(for:)` gets it: the menu's titles, and
    /// with `pick` that item chosen and what it put on `ChatCopyControls.board`.
    func debugContextMenu(shown: Int, pick: String?) -> (titles: [String], copied: String?) {
        guard itemViews.indices.contains(shown), let window else { return ([], nil) }
        stack.layOut(in: self)
        let target = itemViews[shown]
        target.scrollToVisible(target.bounds)
        stack.layOut(in: self)
        // The middle of the part of it in the scroll view's view (a message taller than the view: its visible part);
        // visibleRect is not clipped to it (views do not clip to their bounds).
        let clip = scroll.contentView
        let shownPart = target.convert(target.bounds, to: clip).intersection(clip.bounds)
        guard !shownPart.isEmpty else { return ([], nil) }
        let point = clip.convert(NSPoint(x: shownPart.midX, y: shownPart.midY), to: nil)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                             pressure: 1),
              let content = window.contentView,
              // hitTest takes a point in the superview's coordinates.
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return ([], nil) }
        // As AppKit asks: the view under the pointer first (a message's text: its field editor's menu), else up the
        // chain of views to this one.
        var menu: NSMenu?
        if let field = hit as? ChatReplyField ?? hit.superview as? ChatReplyField, field.isSelectable {
            window.makeFirstResponder(field)
            menu = field.currentEditor()?.menu(for: event)
        }
        var view: NSView? = hit
        while menu == nil, let current = view {
            menu = current.menu(for: event)
            if current === self { break }
            view = current.superview
        }
        guard let menu else { return ([], nil) }
        let titles = menu.items.map(\.title)
        guard let pick, let item = menu.items.first(where: { $0.title == pick }) else { return (titles, nil) }
        ChatCopyControls.board.clearContents()
        if item.action == #selector(copyFromMenu(_:)) { debugCopy(item) } else { menu.performActionForItem(at: menu.index(of: item)) }
        return (titles, ChatCopyControls.board.string(forType: .string))
    }

    /// The copy rows shown, in order (`debug.chat {copy_buttons, hover}`).
    func debugCopyRows() -> [CopyRow] {
        var rows: [CopyRow] = []
        func collect(_ view: NSView) {
            if let row = view as? CopyRow { rows.append(row) } else { view.subviews.forEach(collect) }
        }
        itemViews.forEach(collect)
        return rows
    }

    /// A key pressed in this view's window as the keyboard does (`debug.chat {keys}`): the event is queued
    /// (NSApp.postEvent), so local monitors and the first responder see it when the run loop takes it.
    func debugPressKey(_ name: String) {
        if name == "top" { return debugScrollToTop() } // not a key: the reader scrolled to the top
        if name == "jump" { return jumpButton.isHidden ? () : jumpToNewest() } // a click on the jump button
        if name == "select" { return debugSelectText() } // not a key: the last text's first 4 characters selected, as a drag does
        // #1028: ⌘A (stays in a selected text) and letters (go to the message box from a selected text).
        if name == "cmd-a" { return debugPost(code: 0, characters: "a", flags: .command) }
        if name == "shift-space" { return debugPost(code: 49, characters: " ", flags: .shift) }
        let letterCodes: [Character: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
                                                "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31,
                                                "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46]
        if name.count == 1, let letter = name.first, let code = letterCodes[letter] {
            return debugPost(code: code, characters: name, flags: [])
        }
        let (code, characters): (UInt16, String) = switch name {
        case "esc": (53, "\u{1b}")
        case "up": (126, String(UnicodeScalar(NSUpArrowFunctionKey)!))
        case "down": (125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
        case "tab": (48, "\t")
        case "space": (49, " ")
        case "left": (123, String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        case "right": (124, String(UnicodeScalar(NSRightArrowFunctionKey)!))
        // #1028: the transcript's scroll keys, typed in the message box.
        case "pageup": (116, String(UnicodeScalar(NSPageUpFunctionKey)!))
        case "pagedown": (121, String(UnicodeScalar(NSPageDownFunctionKey)!))
        case "home": (115, String(UnicodeScalar(NSHomeFunctionKey)!))
        case "end": (119, String(UnicodeScalar(NSEndFunctionKey)!))
        // A digit key (#1028: answers the question from the empty box).
        case "1", "2", "3", "4", "5", "6", "7", "8", "9":
            ([18, 19, 20, 21, 23, 22, 26, 28, 25][Int(name)! - 1], name)
        default: (0, "")
        }
        debugPost(code: code, characters: characters, flags: [])
    }

    private func debugPost(code: UInt16, characters: String, flags: NSEvent.ModifierFlags) {
        guard !characters.isEmpty, let window,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// The last shown text's first characters selected in its field editor, as a drag over them leaves them (#1028).
    private func debugSelectText() {
        guard let field = findableFields().last, let window, let cell = field.cell,
              let editor = cell.fieldEditor(for: field) else { return }
        cell.select(withFrame: field.bounds, in: field, editor: editor, delegate: field, start: 0,
                    length: min(4, (field.stringValue as NSString).length))
        _ = window.makeFirstResponder(editor)
    }

    /// Whether the conversation's texts have the keys (`debug.chat`, #1028).
    var debugConversationHasKeys: Bool { conversationHasKeys }

    /// ⌘+ / ⌘− / ⌘0 as the menu items send them: up the responder chain from the window's first responder (the
    /// message box, the find field…), as in a key window. Whether something took it.
    func debugTextSize(_ step: String) -> Bool {
        let action = switch step {
        case "bigger": #selector(TextSizeActions.cmdsTextBigger(_:))
        case "smaller": #selector(TextSizeActions.cmdsTextSmaller(_:))
        default: #selector(TextSizeActions.cmdsTextActualSize(_:))
        }
        return window?.firstResponder?.tryToPerform(action, with: nil) == true
    }

    func debugScrollToBottom() { scrollToBottom() }

    /// Presses every "Show All" of the transcript's outputs; how many there were.
    func debugPressShowAll() -> Int {
        var pressed = 0
        func visit(_ view: NSView) {
            if let output = view as? OutputView, output.debugPressShowAll() { pressed += 1 }
            view.subviews.forEach(visit)
        }
        visit(stack)
        return pressed
    }

    func debugScrollToTop() {
        stack.layOut(in: self)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Every selectable text of the transcript as ⌘C copies it whole: its text in the chat's field editor
    /// (ChatCopyEditor), all selected, written to a private pasteboard (the clipboard stays as it is).
    func debugCopyAll() -> [String] {
        var texts: [String] = []
        let board = NSPasteboard(name: .init("cmds.debug.copy.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let editor = ChatCopyEditor()
        editor.isFieldEditor = true
        func collect(_ view: NSView) {
            if let field = view as? NSTextField, field.isSelectable {
                editor.textStorage?.setAttributedString(field.attributedStringValue)
                editor.selectAll(nil)
                board.clearContents()
                _ = editor.writeSelection(to: board, types: editor.writablePasteboardTypes) // as ⌘C asks
                texts.append(board.string(forType: .string) ?? "")
            }
            view.subviews.forEach(collect)
        }
        collect(stack)
        return texts
    }
    #endif
}

/// View › Bigger / Smaller / Actual Size while the chat view (its message box or a selected text) has the keyboard:
/// the chat's text size, in the browser's zoom steps, for all chat views (#687).
extension ChatTranscriptView: TextSizeActions {
    @objc func cmdsTextBigger(_ sender: Any?) { AppSettings.shared.chatZoom = PageZoomSteps.bigger(AppSettings.shared.chatZoom) }
    @objc func cmdsTextSmaller(_ sender: Any?) { AppSettings.shared.chatZoom = PageZoomSteps.smaller(AppSettings.shared.chatZoom) }
    @objc func cmdsTextActualSize(_ sender: Any?) { AppSettings.shared.chatZoom = 1 }

    /// Every shown item drawn again at the new size; a chat at its bottom stays there, else the item at the top of
    /// the view stays at the top (at the same share of its height).
    @objc func zoomChanged() {
        workingLabel.font = .monospacedDigitSystemFont(ofSize: Self.scaled(NSFont.smallSystemFontSize), weight: .regular)
        // Not read yet (a session just switched to): the first read draws at the new size.
        guard loaded else { return composer.applyTextSize() }
        let atBottom = isScrolledToBottom
        let anchor = atBottom ? nil : topAnchor()
        let all = items, hadKeys = hasKeyFocus, hit = find.selectedPlace
        // Only a page is drawn again, not every item Show Earlier drew (#1028, #1280).
        if let anchor, itemViews.count > Self.pageSize {
            (firstShown, endShown) = page(at: anchor.item, of: all.count)
        } else if atBottom, let first = firstShown {
            firstShown = max(first, all.count - Self.pageSize)
        }
        itemViews.forEach { stack.remove($0) }
        itemViews = []
        items = Array(all.prefix(firstShown ?? 0))
        redrawing = true
        show(all)
        redrawing = false
        composer.applyTextSize()
        if let anchor { scroll(toAnchor: anchor) }
        if hadKeys { keepKeys() }
        if let hit { find.select(hit) }
    }

    /// A text changed in place (a table at a new width, Show All): an open find searches again.
    @objc private func textChanged(_ note: Notification) {
        guard find.isOpen, let changed = note.object as? NSView, changed.isDescendant(of: self) else { return }
        find.search(keepPosition: true)
    }
}

/// The working badge's background: the control background with a hairline border, drawn in the view's own appearance.
private final class BadgeBackground: NSView {
    /// Only shows: clicks and scrolling go to the conversation under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2 - 0.5
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The person's prompt: a rounded, tinted box on the right.
private final class BubbleView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
    }
}
