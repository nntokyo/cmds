import AppKit
import CmdsCore

/// The bottom of the chat view (#593): the message box with Send and Stop, and the agent's question as buttons when
/// its CLI asks one. What it sends goes to the agent's CLI in the terminal below (`AppController.chatSend`), as if
/// typed there; the conversation then shows in the chat from the agent's transcript.
@MainActor
final class ChatComposerView: NSView, NSTextViewDelegate {
    /// What the pane allows now, checked every second.
    struct State: Equatable {
        /// Why nothing can be sent (no agent in the foreground, text in the CLI's own input, a question); nil: send.
        var blocked: String?
        /// The agent's numbered question on the CLI's screen.
        var question: AgentPromptOptions?
        /// The agent works on a turn (Stop is offered).
        var working = false
    }

    /// The message to send; true when it was sent (the box is cleared).
    var onSend: ((String) -> Bool)?
    /// An option of the question picked: the question as its buttons showed it, and the option's number.
    var onPick: ((AgentPromptOptions, Int) -> Void)?
    var onStop: (() -> Void)?
    /// A person typed in the box (Japanese being composed included): the pane counts it as typing (#919).
    var onTyping: (() -> Void)?
    /// The agent's name in the placeholder and notes ("Claude Code", "Codex").
    var agentName = "Claude Code" {
        didSet { updatePlaceholder() }
    }

    let textView = ComposerTextView()
    private let textScroll = NSScrollView()
    private let placeholder = NSTextField(labelWithString: "")
    private let sendButton = NSButton()
    private let stopButton = NSButton()
    private let attachButton = NSButton()
    private let questionBox = NSStackView()
    private let blockedLabel = NSTextField(wrappingLabelWithString: "")
    private var textHeight: NSLayoutConstraint!
    private(set) var state = State()

    private static let minLines: CGFloat = 1
    private static let maxLines: CGFloat = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        build()
        apply(state, force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var draft: String {
        get { textView.string }
        set {
            textView.string = newValue
            textDidChange(Notification(name: NSText.didChangeNotification))
        }
    }

    private func build() {
        let line = NSBox()
        line.boxType = .separator
        textView.delegate = self
        textView.onAttach = { [weak self] paths in self?.attach(paths) }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: ChatTranscriptView.scaled(13))
        textView.textContainerInset = NSSize(width: 4, height: 5)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.drawsBackground = false
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.setAccessibilityLabel(String(localized: "Message to the agent", comment: "chat view (#593): the message box (VoiceOver)"))
        textView.toolTip = String(localized: "Return sends; Option-Return starts a new line.", comment: "chat view (#593): the message box")
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.drawsBackground = false
        textScroll.borderType = .noBorder
        let field = FieldBackground()
        placeholder.stringValue = String(localized: "Message \(agentName)", comment: "chat view (#593): placeholder of the message box; %@ is the agent (Claude Code, Codex)")
        placeholder.textColor = .placeholderTextColor
        placeholder.font = .systemFont(ofSize: ChatTranscriptView.scaled(13))
        sendButton.image = NSImage(systemSymbolName: "arrow.up.circle.fill",
                                   accessibilityDescription: String(localized: "Send", comment: "chat view (#593): send the message"))
        sendButton.toolTip = String(localized: "Send", comment: "chat view (#593): send the message")
        stopButton.image = NSImage(systemSymbolName: "stop.circle",
                                   accessibilityDescription: String(localized: "Stop", comment: "chat view (#593): stop the agent's turn"))
        stopButton.toolTip = String(localized: "Stop the agent's turn (Esc in the CLI)", comment: "chat view (#593): Stop button")
        attachButton.image = NSImage(systemSymbolName: "paperclip",
                                     accessibilityDescription: String(localized: "Attach Files", comment: "chat view (#593): add files to the message"))
        attachButton.toolTip = String(localized: "Attach files: their paths go into the message (you can also drop files or paste an image)",
                                      comment: "chat view (#593): attach button")
        for (button, action) in [(sendButton, #selector(send)), (stopButton, #selector(stop)), (attachButton, #selector(chooseFiles))] {
            button.isBordered = false
            button.imageScaling = .scaleProportionallyUpOrDown
            button.target = self
            button.action = action
            button.symbolConfiguration = .init(pointSize: 20, weight: .regular)
        }
        sendButton.contentTintColor = .controlAccentColor
        questionBox.orientation = .vertical
        questionBox.alignment = .leading
        questionBox.spacing = 4
        blockedLabel.font = .systemFont(ofSize: ChatTranscriptView.scaled(NSFont.smallSystemFontSize))
        blockedLabel.textColor = .secondaryLabelColor
        attachButton.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        attachButton.contentTintColor = .secondaryLabelColor
        slashList.orientation = .vertical
        slashList.alignment = .leading
        slashList.spacing = 0
        slashList.setAccessibilityLabel(String(localized: "Commands", comment: "chat view (#694): the list of slash commands"))
        for view in [line, attachButton, field, textScroll, placeholder, sendButton, stopButton, questionBox, blockedLabel,
                     slashList] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        textHeight = textScroll.heightAnchor.constraint(equalToConstant: lineHeight * Self.minLines + 10)
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            questionBox.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            questionBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            questionBox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            blockedLabel.topAnchor.constraint(equalTo: questionBox.bottomAnchor, constant: 4),
            blockedLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            blockedLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            slashList.topAnchor.constraint(equalTo: blockedLabel.bottomAnchor, constant: 2),
            slashList.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            slashList.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            field.topAnchor.constraint(equalTo: slashList.bottomAnchor, constant: 2),
            attachButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            attachButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -3),
            attachButton.widthAnchor.constraint(equalToConstant: 24),
            attachButton.heightAnchor.constraint(equalToConstant: 24),
            field.leadingAnchor.constraint(equalTo: attachButton.trailingAnchor, constant: 4),
            field.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            textScroll.topAnchor.constraint(equalTo: field.topAnchor, constant: 2),
            textScroll.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -2),
            textScroll.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 4),
            textScroll.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -4),
            textHeight,
            placeholder.leadingAnchor.constraint(equalTo: textScroll.leadingAnchor, constant: 9),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: textScroll.trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: textScroll.topAnchor, constant: 5),
            stopButton.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 6),
            stopButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -3),
            stopButton.widthAnchor.constraint(equalToConstant: 24),
            stopButton.heightAnchor.constraint(equalToConstant: 24),
            sendButton.leadingAnchor.constraint(equalTo: stopButton.trailingAnchor, constant: 4),
            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            sendButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -3),
            sendButton.widthAnchor.constraint(equalToConstant: 24),
            sendButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        placeholder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        placeholder.lineBreakMode = .byTruncatingTail
    }

    private var lineHeight: CGFloat { ceil(NSLayoutManager().defaultLineHeight(for: textView.font ?? .systemFont(ofSize: 13))) }

    // MARK: State

    /// Shows what the pane allows now: the question's buttons, why Send is off, Stop while the agent works.
    func apply(_ new: State, force: Bool = false) {
        // An unsent message waits for the agent's input to be free, even in an unchanged state (`settleUnsent`).
        guard force || new != state || (unsentText != nil && new.blocked == nil) else { return }
        // A note about the question shown goes with it (the "not sent" note stays until the next send).
        if new.question != state.question {
            cannotPickNote = nil
            keyPicked = nil
        }
        if force || new.question != state.question {
            showQuestion(new.question)
            if !force, let question = new.question { announce(Self.spoken(question)) }
        }
        let workingChanged = new.working != state.working
        state = new
        settleUnsent()
        let note = unsentNote ?? cannotPickNote ?? new.blocked ?? restoredNote
        blockedLabel.stringValue = note ?? ""
        blockedLabel.isHidden = note == nil
        updatePlaceholder()
        if force || workingChanged { stopButton.isHidden = !new.working }
        updateSendEnabled()
    }

    private func showQuestion(_ question: AgentPromptOptions?) {
        questionBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let question else { return }
        if let text = question.question {
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = .systemFont(ofSize: ChatTranscriptView.scaled(13), weight: .medium)
            questionBox.addArrangedSubview(label)
        }
        for option in question.options {
            let button = NSButton(title: "\(option.number)  \(option.label)", target: self, action: #selector(pick(_:)))
            button.bezelStyle = .push
            button.controlSize = .regular
            button.alignment = .left
            button.lineBreakMode = .byTruncatingTail
            // The whole option when the pane is too narrow for it (#1028).
            button.toolTip = option.label
            button.tag = option.number
            questionBox.addArrangedSubview(button)
        }
    }

    /// The question read out (VoiceOver), with how to answer it from the keyboard.
    static func spoken(_ question: AgentPromptOptions) -> String {
        let numbers = question.options.map(\.number)
        let options = question.options.map { "\($0.number), \($0.label)" }.joined(separator: "; ")
        let keys = answerKeysHint(numbers) ?? ""
        return [question.question, options, keys].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ". ")
    }

    /// "Type 1–3 to answer" for the options a digit key picks (1 to 9); nil when there are none.
    static func answerKeysHint(_ numbers: [Int]) -> String? {
        let keys = numbers.filter { (1...9).contains($0) }.sorted()
        guard let low = keys.first, let high = keys.last else { return nil }
        let range = low == high ? "\(low)" : keys == Array(low...high) ? "\(low)–\(high)" : keys.map(String.init).joined(separator: ", ")
        return String(localized: "Type \(range) to answer",
                      comment: "chat view (#1028): placeholder of the empty message box while the agent asks a question; %@ is the option numbers (1–3)")
    }

    /// The option a key typed into the empty box answers (#1028): a digit (also full-width, from a Japanese input
    /// source) that is one of the question's numbers; nil otherwise.
    func optionKey(_ typed: String) -> Int? {
        // Once per question (it stays shown until the next poll), and not after cmds said it cannot answer it.
        guard let question = state.question, keyPicked != question, cannotPickNote == nil, textView.string.isEmpty,
              typed.unicodeScalars.count == 1, let scalar = typed.unicodeScalars.first else { return nil }
        let value: UInt32
        switch scalar.value {
        case 0x30...0x39: value = scalar.value - 0x30
        case 0xFF10...0xFF19: value = scalar.value - 0xFF10
        default: return nil
        }
        let number = Int(value)
        return question.options.contains { $0.number == number } ? number : nil
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        // Typed only: not a paste (⌘V), a yank (⌃Y), a dropped file, a message recalled with Up / Down or a held key.
        guard let text, !textView.hasMarkedText(), !settingHistory, let event = NSApp.currentEvent, event.type == .keyDown,
              !event.isARepeat, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let number = optionKey(text), let question = state.question else { return true }
        keyPicked = question
        onPick?(question, number)
        return false
    }

    /// The question last answered with a digit key, until it changes.
    private var keyPicked: AgentPromptOptions?

    private func updatePlaceholder() {
        let hint = state.question.flatMap { Self.answerKeysHint($0.options.map(\.number)) }
        placeholder.stringValue = hint ?? String(localized: "Message \(agentName)", comment: "chat view (#593): placeholder of the message box; %@ is the agent (Claude Code, Codex)")
    }

    /// Read out by VoiceOver (a question, a note under the box, a new reply): only for the chat that has the keys,
    /// so chats in other panes and windows stay quiet.
    func announce(_ text: String, priority: NSAccessibilityPriorityLevel = .high) {
        guard !text.isEmpty, NSWorkspace.shared.isVoiceOverEnabled, let window, window.isKeyWindow,
              let chat = superview, let responder = window.firstResponder as? NSView, responder.isDescendant(of: chat) else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }

    var questionButtons: [NSButton] { questionBox.arrangedSubviews.compactMap { $0 as? NSButton } }
    var stopButtonIfShown: NSButton? { stopButton.isHidden ? nil : stopButton }
    /// The note under the box (tests): why it cannot send, or what happened to the last message.
    var noteShown: String? { blockedLabel.isHidden ? nil : blockedLabel.stringValue }

    private func updateSendEnabled() {
        sendButton.isEnabled = state.blocked == nil && ChatMessageText.pasteable(textView.string) != nil
    }

    // MARK: Actions

    @objc func send() {
        guard state.blocked == nil, !textView.hasMarkedText(), ChatMessageText.pasteable(textView.string) != nil else {
            NSSound.beep()
            return
        }
        unsentNote = nil
        unsentText = nil
        restoredNote = nil
        // `／compact` typed whole (the list closes on a whole name): sent as the `/compact` Claude Code runs (#712).
        var text = textView.string
        if text.hasPrefix("\u{FF0F}") {
            if slashAll == nil { slashAll = commands?() }
            text = SlashCommands.asciiCommand(text, known: slashAll ?? [])
        }
        if onSend?(text) == true {
            draft = ""
            historyIndex = nil
        }
        apply(state, force: true)
    }

    /// Adds the files' paths to the message (`ChatAttachment.adding`) and puts the cursor after them.
    /// Typed at the end of the message, so Undo takes it back.
    func attach(_ paths: [String]) {
        let addition = ChatAttachment.addition(paths, to: textView.string)
        guard !addition.isEmpty else { NSSound.beep(); return }
        let end = NSRange(location: (textView.string as NSString).length, length: 0)
        textView.setSelectedRange(end)
        textView.insertText(addition, replacementRange: end)
        window?.makeFirstResponder(textView)
    }

    @objc private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = String(localized: "Attach", comment: "chat view (#593): open panel button that adds the files to the message")
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            self?.attach(panel.urls.map(\.path))
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    /// Esc while the agent works (#692): Stop, as the button does. False when there is nothing to stop.
    func stopIfWorking() -> Bool {
        guard state.working else { return false }
        // Already stopped this turn (the screen still says it works for a moment): a second Esc stays in the chat.
        if !stopButton.isHidden { stop() }
        return true
    }

    @objc private func stop() {
        // Once per press: hidden while the Esc takes effect. Still working a few seconds later (the Esc did not take,
        // or the next turn began within a poll): Stop again, so the chat can still stop it (#1028).
        stopButton.isHidden = true
        stopsMade += 1
        let press = stopsMade
        onStop?()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stopAgainAfter) { [weak self] in
            guard let self, self.stopsMade == press, self.state.working else { return }
            self.stopButton.isHidden = false
        }
    }

    /// How long Stop stays hidden after a press while the agent still works.
    static let stopAgainAfter: TimeInterval = 3
    private var stopsMade = 0

    @objc private func pick(_ sender: NSButton) {
        guard let question = state.question else { return }
        onPick?(question, sender.tag)
    }

    /// The message went into the agent's input but was not sent (its screen changed before Return); called with the
    /// state read from the screen since. `text`: the message, put back in the box if the agent's input turns out free
    /// without it having been sent (#1028, `settleUnsent`).
    func showUnsent(_ text: String) {
        unsentNote = String(localized: "The message is in \(agentName)'s input but was not sent. Show CLI to check it.",
                            comment: "chat view (#593): the message was typed into the agent's input but Return was not pressed; %@ is the agent (Claude Code, Codex)")
        restoredNote = nil
        unsentText = text
        unsentWasWorking = state.working
        unsentLastPrompt = history?().last
        unsentFreeSince = nil
        unsentSeenBlocked = false
        apply(state, force: true)
        if let note = unsentNote { announce(note) }
    }

    /// A picked option cmds could not press (a selector it does not recognise in full, #1028): said under the box
    /// until the question changes.
    func showCannotPick() {
        cannotPickNote = String(localized: "cmds cannot answer this question from the chat. Show CLI to answer it there.",
                                comment: "chat view (#1028): a question option was clicked but cmds could not press it")
        apply(state, force: true)
        announce(cannotPickNote ?? "")
    }

    private var cannotPickNote: String?

    /// Shown under the box until the next send, or until the agent's input is free again (`settleUnsent`).
    private var unsentNote: String?
    /// The message left unsent in the agent's input, until its input is free again (`settleUnsent`), with what was
    /// true when it was left: whether the agent worked, the session's last prompt; when its input was last seen free.
    private var unsentText: String?
    private var unsentWasWorking = false
    private var unsentLastPrompt: String?
    private var unsentFreeSince: Date?
    private var unsentSeenBlocked = false
    /// Said under the box after the message was put back in it, until it is edited or sent (after the reasons the box
    /// cannot send).
    private var restoredNote: String?
    /// The text being put back: not the person typing.
    private var restoring = false

    /// How long the agent's input must stay free before the message counts as cleared there, not sent: a Return
    /// pressed in the CLI empties the input before the agent shows it works and before the transcript has the prompt.
    static let unsentSettleAfter: TimeInterval = 2

    /// The unsent message once the agent's input is free (#1028). Sent from the CLI (the agent began to work, or the
    /// session's last prompt became the message): the note goes. Free right away (never in its input, or cleared before
    /// Return), or free for `unsentSettleAfter` after holding it: the message goes back into the box.
    private func settleUnsent() {
        guard let text = unsentText else { return }
        guard state.blocked == nil else {
            unsentSeenBlocked = true
            unsentFreeSince = nil
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = history?().last
        if (!unsentWasWorking && state.working) || (last == trimmed && unsentLastPrompt != trimmed) {
            unsentText = nil
            unsentNote = nil
            return
        }
        if unsentSeenBlocked {
            let now = Date()
            guard let since = unsentFreeSince else {
                unsentFreeSince = now
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.unsentSettleAfter + 0.1) { [weak self] in
                    guard let self, self.unsentText != nil else { return }
                    self.apply(self.state)
                }
                return
            }
            guard now.timeIntervalSince(since) >= Self.unsentSettleAfter else { return }
        }
        // Not while a word is being composed in the box: the next state tries again.
        guard !textView.hasMarkedText() else { return }
        unsentText = nil
        unsentNote = nil
        restoredNote = String(localized: "The message was not sent. It is back in the box.",
                              comment: "chat view (#1028): a message that did not reach the agent was put back in the message box")
        restoring = true
        defer { restoring = false }
        historyIndex = nil
        if textView.string.isEmpty {
            draft = text
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        } else {
            // Something typed meanwhile stays, after the message (one Undo takes the message out again).
            let start = NSRange(location: 0, length: 0)
            textView.setSelectedRange(start)
            textView.insertText(text + "\n", replacementRange: start)
        }
        announce(restoredNote ?? "")
    }

    /// The message box at the chat's text size (#687), with the typed text kept.
    func applyTextSize() {
        let font = NSFont.systemFont(ofSize: ChatTranscriptView.scaled(13))
        textView.font = font
        textView.typingAttributes[.font] = font
        placeholder.font = font
        blockedLabel.font = .systemFont(ofSize: ChatTranscriptView.scaled(NSFont.smallSystemFontSize))
        textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
    }

    func textDidChange(_ notification: Notification) {
        if !restoring {
            if !textView.string.isEmpty || textView.hasMarkedText() { onTyping?() }
            // The "back in the box" note is about the text as it was put back.
            if restoredNote != nil {
                restoredNote = nil
                apply(state, force: true)
            }
        }
        updateCommands()
        placeholder.isHidden = !textView.string.isEmpty
        updateSendEnabled()
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        layout.ensureLayout(for: container)
        let lines = max(Self.minLines, min(Self.maxLines, ceil(layout.usedRect(for: container).height / lineHeight)))
        let height = lines * lineHeight + 10
        if textHeight.constant != height {
            let pinned = willResize?() ?? false
            textHeight.constant = height
            didResize?(pinned)
        }
    }

    // MARK: Slash commands (#694)

    /// The agent's commands (`SlashCommands`), read when a `/` is typed at the start of an empty box.
    var commands: (() -> [SlashCommands.Command])?
    private let slashList = NSStackView()
    private var slashAll: [SlashCommands.Command]?
    private var slashShown: [SlashCommands.Command] = []
    private var slashSelected = 0
    static let slashRows = 8

    var isShowingCommands: Bool { !slashShown.isEmpty }

    /// The list for the text typed so far: shown while the box holds `/` and part of a name.
    private func updateCommands() {
        // A message recalled with Up / Down is not a completion (Up goes on through the history).
        guard !settingHistory, let typed = SlashCommands.typedName(in: textView.string), !textView.hasMarkedText() else {
            slashAll = nil
            return showCommands([])
        }
        if slashAll == nil { slashAll = commands?() ?? [] }
        let found = SlashCommands.matching(typed, in: slashAll ?? [])
        // Nothing more to offer once a name is typed whole (Return sends it; `/status` is not `/statusline`).
        if (slashAll ?? []).contains(where: { $0.name.lowercased() == typed.lowercased() }) { return showCommands([]) }
        showCommands(Array(found.prefix(Self.slashRows)))
    }

    /// Before the composer grows or shrinks: whether the chat above follows its bottom; after it: keep it there.
    var willResize: (() -> Bool)?
    var didResize: ((Bool) -> Void)?

    private func showCommands(_ list: [SlashCommands.Command]) {
        guard list != slashShown || slashList.arrangedSubviews.count != list.count else { return }
        let pinned = willResize?() ?? false
        defer { didResize?(pinned) }
        let keep = slashShown.indices.contains(slashSelected) ? slashShown[slashSelected].name : nil
        slashShown = list
        slashSelected = list.firstIndex { $0.name == keep } ?? 0
        slashList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, command) in list.enumerated() {
            let row = SlashCommandRow(command: command) { [weak self] in
                self?.slashSelected = index
                self?.completeCommand()
            }
            slashList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: slashList.widthAnchor).isActive = true
        }
        highlightCommand()
    }

    private func highlightCommand() {
        for (index, row) in slashList.arrangedSubviews.enumerated() {
            (row as? SlashCommandRow)?.isSelected = index == slashSelected
        }
    }

    /// The selected command into the box ("/name "), ready for its arguments.
    private func completeCommand() {
        guard slashShown.indices.contains(slashSelected) else { return }
        let text = "/" + slashShown[slashSelected].name + " "
        let whole = NSRange(location: 0, length: (textView.string as NSString).length)
        if textView.shouldChangeText(in: whole, replacementString: text) {
            textView.replaceCharacters(in: whole, with: text)
            textView.didChangeText()
        }
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        showCommands([])
        window?.makeFirstResponder(textView)
    }

    /// Keys while the list shows: Up / Down move, Tab or Return complete, Esc closes it.
    private func commandKey(_ selector: Selector) -> Bool {
        guard isShowingCommands else { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            slashSelected = (slashSelected - 1 + slashShown.count) % slashShown.count
        case #selector(NSResponder.moveDown(_:)):
            slashSelected = (slashSelected + 1) % slashShown.count
        case #selector(NSResponder.insertNewline(_:))
            where !(NSApp.currentEvent?.modifierFlags.intersection([.shift, .option, .control]).isEmpty ?? true):
            return false // a new line, as without the list
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)):
            completeCommand()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            showCommands([])
            return true
        default:
            return false
        }
        highlightCommand()
        return true
    }

    // MARK: Earlier messages (#693)

    /// This session's prompts, oldest first (Up / Down go through them, as in Claude Code's prompt).
    var history: (() -> [String])?
    /// Where Up / Down are in `history` (nil: the draft), and the draft kept meanwhile.
    private var historyIndex: Int?
    private var historyDraft = ""
    private var settingHistory = false

    /// The cursor is on the box's first (`top`) or last line as drawn (a long line wraps into several).
    private func onEdgeLine(top: Bool, at location: Int) -> Bool {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return true }
        layout.ensureLayout(for: container)
        let glyphs = layout.numberOfGlyphs
        guard glyphs > 0 else { return true }
        let length = (textView.string as NSString).length
        // At the very end the cursor sits after the last glyph: on the last line (or a new empty one after "\n").
        if location >= length { return top ? layout.lineFragmentRect(forGlyphAt: glyphs - 1, effectiveRange: nil).minY == 0
            && !textView.string.hasSuffix("\n") : true }
        let glyph = layout.glyphIndexForCharacter(at: location)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let edge = layout.lineFragmentRect(forGlyphAt: top ? 0 : glyphs - 1, effectiveRange: nil)
        return line.minY == edge.minY && (top || !textView.string.hasSuffix("\n"))
    }

    /// Up on the first line: the previous message; Down on the last line: the next one, then the draft again.
    private func recall(older: Bool) -> Bool {
        let cursor = textView.selectedRange()
        guard cursor.length == 0, !textView.hasMarkedText(), onEdgeLine(top: older, at: cursor.location) else { return false }
        let prompts = history?() ?? []
        var index = historyIndex
        if older {
            guard !prompts.isEmpty else { return false }
            if index == nil { historyDraft = textView.string }
            index = max(0, (index ?? prompts.count) - 1)
            if index == historyIndex { return true } // the oldest: stay
        } else {
            guard let current = index else { return false }
            index = current + 1 < prompts.count ? current + 1 : nil
        }
        historyIndex = index
        settingHistory = true
        // As an edit, so Undo takes it back.
        let new = index.map { prompts[$0] } ?? historyDraft
        let whole = NSRange(location: 0, length: (textView.string as NSString).length)
        if textView.shouldChangeText(in: whole, replacementString: new) {
            textView.replaceCharacters(in: whole, with: new)
            textView.didChangeText()
        }
        // Up leaves the cursor at the start (another Up goes further back), Down at the end.
        textView.setSelectedRange(NSRange(location: older ? 0 : (textView.string as NSString).length, length: 0))
        settingHistory = false
        return true
    }

    /// Return sends; Option-, Shift- or Control-Return start a new line; Up / Down at the first / last line recall
    /// earlier messages.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if commandKey(selector) { return true }
        // Esc with nothing to stop: nothing (NSTextView would open its word completion list, #1028).
        if selector == #selector(NSResponder.cancelOperation(_:)) { return true }
        if selector == #selector(NSResponder.moveUp(_:)) { return recall(older: true) }
        if selector == #selector(NSResponder.moveDown(_:)) { return recall(older: false) }
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let flags = NSApp.currentEvent?.modifierFlags.intersection([.shift, .option, .control]) ?? []
        if !flags.isEmpty {
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
        send()
        return true
    }
}

#if DEBUG
extension ChatComposerView {
    /// `debug.chat {pick}`: the option's button, as a click does.
    func debugPick(_ number: Int) {
        questionButtons.first { $0.tag == number }?.performClick(nil)
    }

    /// The command list as shown ("> " before the selected one).
    var debugCommands: [String] {
        slashShown.enumerated().map { ($0.offset == slashSelected ? "> /" : "  /") + $0.element.name }
    }

    /// `debug.chat {stop}`: Stop, as a click does (only while shown).
    func debugStop() { stopButtonIfShown?.performClick(nil) }
}
#endif

/// The message box's text view: pastes stay plain text; files pasted or dropped, and a pasted image (saved as a PNG
/// first, `ChatAttachment.savePastedImage`), go in as their paths (`onAttach`).
final class ComposerTextView: NSTextView {
    var onAttach: (([String]) -> Void)?

    override func paste(_ sender: Any?) { paste(from: .general, sender: sender) }

    /// A paste from `board` (the general pasteboard; a private one in tests, so they never touch the clipboard).
    func paste(from board: NSPasteboard, sender: Any?) {
        if let paths = Self.filePaths(on: board) {
            onAttach?(paths)
        } else if board.string(forType: .string) == nil, let image = Self.imageData(on: board) {
            // Converting and writing a large screenshot takes a while: off the main thread.
            let folder = ChatAttachment.folder(supportDirectory: CmdsEnv.supportDirectoryURL())
            Task { @MainActor [weak self] in
                let url = await Task.detached(priority: .userInitiated) {
                    image.png().flatMap { try? ChatAttachment.savePastedImage($0, in: folder) }
                }.value
                guard let url else { NSSound.beep(); return }
                self?.onAttach?([url.path])
            }
        } else if let text = board.string(forType: .string) {
            insertText(text, replacementRange: selectedRange())
        } else {
            NSSound.beep()
        }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + [.fileURL, .png, .tiff]
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) {
            let board = NSPasteboard.general
            return isEditable && (board.string(forType: .string) != nil || Self.filePaths(on: board) != nil || Self.imageData(on: board) != nil)
        }
        return super.validateUserInterfaceItem(item)
    }

    // Files dropped on the box: their paths, at the end of the message.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.filePaths(on: sender.draggingPasteboard) != nil ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.filePaths(on: sender.draggingPasteboard) != nil ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let paths = Self.filePaths(on: sender.draggingPasteboard) else { return super.performDragOperation(sender) }
        onAttach?(paths)
        return true
    }

    /// Local files on the pasteboard (Finder's copy or drag), nil when there are none.
    static func filePaths(on board: NSPasteboard) -> [String]? {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.isEmpty ? nil : urls.map(\.path)
    }

    /// An image on the pasteboard (a screenshot copied with ⌃⇧⌘4): PNG as is, TIFF converted later (`png()`).
    enum PastedImage: Sendable {
        case png(Data), tiff(Data)

        func png() -> Data? {
            switch self {
            case .png(let data): data
            case .tiff(let data): NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
            }
        }
    }

    static func imageData(on board: NSPasteboard) -> PastedImage? {
        if let png = board.data(forType: .png) { return .png(png) }
        return board.data(forType: .tiff).map(PastedImage.tiff)
    }
}

/// The rounded field behind the message box.
private final class FieldBackground: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

/// One command in the message box's list: "/name" and its description; a click completes it.
@MainActor
final class SlashCommandRow: NSView {
    private let action: () -> Void
    var isSelected = false {
        didSet { needsDisplay = true; updateLayer() }
    }

    init(command: SlashCommands.Command, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        translatesAutoresizingMaskIntoConstraints = false
        let name = NSTextField(labelWithString: "/" + command.name)
        name.font = .monospacedSystemFont(ofSize: ChatTranscriptView.scaled(12), weight: .medium)
        let detail = NSTextField(labelWithString: command.description)
        detail.font = .systemFont(ofSize: ChatTranscriptView.scaled(11))
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [name, detail] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            name.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            detail.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 10),
            detail.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("/" + command.name + ", " + command.description)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).cgColor : nil
    }

    override func mouseDown(with event: NSEvent) { action() }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}
