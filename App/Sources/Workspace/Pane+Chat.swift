import AppKit
import CmdsCore

/// The chat view of a local Claude Code pane (#593): `ChatTranscriptView` over the terminal, which keeps running
/// below. What is sent from the chat is pasted into Claude Code's own input there and Return pressed, as a person
/// typing would; the turn then shows in the chat from the transcript. Not saved in the session.
extension Pane {
    /// The session whose transcript a chat view would show: a local Claude Code session remembered here.
    var chatSession: AgentSession? {
        guard kind == .terminal, ssh == nil, let session = agentSession, session.agent == .claude, session.host == nil else { return nil }
        return session
    }

    var chatView: ChatTranscriptView? { container.overlay as? ChatTranscriptView }

    /// Which session a chat view shows: its id and config folder.
    var chatSessionKey: String? { chatSession.map { "\($0.sessionID)|\($0.configDir ?? "")" } }

    /// Claude Code runs in the foreground of this pane's terminal now (not the shell after it quit, nor another
    /// program it started): only then does the chat type into it.
    var claudeInForeground: Bool {
        guard let terminal else { return false }
        let (foreground, group) = inputForeground(terminal, now: Date())
        return foreground == .agent && group.flatMap(PaneProcessProbe.agentKind(of:)) == .claude
    }

    /// The verdict on Claude Code's screen now (`ChatSendGate`), nil when it is not in the foreground. A terminal
    /// scrolled back shows old rows, so nothing is decided on them (`.notAtPrompt`).
    var chatGateVerdict: ChatSendGate.Verdict? {
        guard let terminal, claudeInForeground else { return nil }
        if let bar = terminal.scrollbar(), bar.offset + bar.rows < bar.total { return .notAtPrompt }
        if let styled = terminal.visibleStyledRows() {
            return ChatSendGate.verdict(rows: styled.map(\.text), runs: styled.map(\.runs))
        }
        return ChatSendGate.verdict(rows: terminal.visibleText().components(separatedBy: "\n"))
    }

    /// What the chat's message box may do now: send only at Claude Code's idle prompt (`ChatSendGate`); its question
    /// as buttons; Stop while it works.
    var chatComposerState: ChatComposerView.State {
        var state = ChatComposerView.State()
        guard let verdict = chatGateVerdict else {
            state.blocked = String(localized: "Claude Code is not running in this pane. Show CLI to start it.",
                                   comment: "chat view (#593): why the message box cannot send")
            return state
        }
        state.working = agentActivity == .busy
        switch verdict {
        case .ready:
            break
        case .question(let question):
            state.question = question
            state.blocked = String(localized: "Answer the agent's question first.", comment: "chat view (#593): why the message box cannot send")
        case .typed:
            state.blocked = String(localized: "Claude Code's own input has text. Show CLI to send or clear it.",
                                   comment: "chat view (#593): why the message box cannot send")
        case .otherMode:
            state.blocked = String(localized: "Claude Code's input is in another mode (such as ! for shell commands). Show CLI to leave it.",
                                   comment: "chat view (#593): why the message box cannot send")
        case .notAtPrompt:
            state.blocked = String(localized: "Claude Code is not at its prompt. Show CLI to see what it shows.",
                                   comment: "chat view (#593): why the message box cannot send (a dialog, a menu, starting up)")
        }
        return state
    }
}

extension AppController {
    /// View › Show as Chat / Show CLI, `debug.chat {show}`: shows or hides `pane`'s chat view. Throws when there is
    /// no local Claude Code session here or its transcript cannot be found.
    func setChatShown(_ pane: Pane, _ shown: Bool) throws {
        guard shown else {
            if pane.chatView != nil {
                pane.container.setOverlay(nil)
                if pane.id == focusedPane?.id, let view = pane.terminal?.view { view.window?.makeFirstResponder(view) }
            }
            return
        }
        guard pane.chatView == nil else { return }
        guard let session = pane.chatSession else {
            throw RPCError.invalidParams("no local Claude Code session in pane \(pane.id)")
        }
        guard let path = ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir) else {
            throw RPCError.notFound("the transcript of session \(session.sessionID) was not found")
        }
        showChat(pane, path: path)
    }

    private func showChat(_ pane: Pane, path: String) {
        let draft = pane.chatView?.composer.draft ?? ""
        let view = ChatTranscriptView(path: path)
        view.composer.draft = draft
        view.sessionKey = pane.chatSessionKey
        view.composerState = { [weak pane] in pane?.chatComposerState ?? ChatComposerView.State() }
        view.composer.onSend = { [weak self, weak pane] text in
            guard let self, let pane else { return false }
            return self.chatSend(pane, text)
        }
        view.composer.onPick = { [weak self, weak pane] question, number in
            guard let self, let pane else { return }
            self.chatPick(pane, question, number)
        }
        view.composer.onStop = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.chatStop(pane)
        }
        view.currentSessionKey = { [weak pane] in pane?.chatSessionKey }
        // Another session here now (`/clear`, a new `claude`, an account switch): its transcript once it exists; the
        // old one stays until then. No local Claude Code session any more: back to the terminal.
        view.onSessionChanged = { [weak self, weak pane] in
            guard let self, let pane, pane.chatView != nil else { return }
            guard let session = pane.chatSession else {
                try? self.setChatShown(pane, false)
                return
            }
            guard let path = ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir) else { return }
            let hadFocus = pane.id == self.focusedPane?.id
            self.showChat(pane, path: path)
            if hadFocus { pane.chatView?.focusMessageBox() }
        }
        view.onShowCLI = { [weak self, weak pane] in
            guard let self, let pane else { return }
            try? self.setChatShown(pane, false)
        }
        view.onFocus = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.paneDidBecomeFocused(pane)
        }
        pane.container.setOverlay(view)
        // Keys no longer reach the terminal below while the chat covers it.
        if pane.id == focusedPane?.id { view.focusMessageBox() }
    }

    /// The chat's message, pasted into Claude Code's input (one paste: line breaks stay in the message) and Return
    /// pressed after `ScheduleRunTiming.enterDelay`, as a schedule's prompt is. Only at its idle prompt
    /// (`chatComposerState`); Return only if the box then holds the text, still in its normal mode with no question
    /// (a permission dialog that came up meanwhile would take Return as Yes). Otherwise the text stays in Claude Code's
    /// input, unsent, and the chat says so.
    func chatSend(_ pane: Pane, _ text: String) -> Bool {
        guard pane.chatComposerState.blocked == nil, let terminal = pane.terminal,
              let message = ChatMessageText.pasteable(text) else { return false }
        terminal.pasteText(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + ScheduleRunTiming.enterDelay) { [weak pane] in
            guard let pane else { return }
            if pane.chatGateVerdict == .typed {
                pane.terminal?.sendText("\r")
            } else {
                pane.chatView?.composer.showUnsent()
            }
            pane.chatView?.updateComposer()
        }
        return true
    }

    /// An option of the agent's question: its digit, as the menu bar's reply panel types it, only while the question
    /// on screen is still the one whose button was clicked.
    func chatPick(_ pane: Pane, _ question: AgentPromptOptions, _ number: Int) {
        guard case .question(let current)? = pane.chatGateVerdict, current == question,
              current.options.contains(where: { $0.number == number }) else {
            pane.chatView?.updateComposer()
            return
        }
        pane.terminal?.typeText("\(number)")
        pane.chatView?.updateComposer()
    }

    /// Stop: Esc, which ends Claude Code's turn, only while it works (Esc twice at rest opens its rewind menu), and
    /// once: the button waits for the next state.
    func chatStop(_ pane: Pane) {
        guard pane.claudeInForeground, pane.agentActivity == .busy else { return }
        pane.terminal?.typeText("\u{1B}")
    }

    #if DEBUG
    /// `debug.chat {pane, show?, click_tool?, earlier?, snapshot?, dark?}` (DEBUG builds): shows or hides the chat
    /// view, opens a tool call as a click does, shows earlier items, and returns what the view shows after it read the
    /// transcript. `snapshot`: a copy of the view drawn off screen (700×900, `dark`: in the dark appearance) as PNG.
    func debugChat(paneID: String?, show: Bool?, clickTool: String?, earlier: Bool, type: String?, send: Bool,
                   pick: Int?, stop: Bool, snapshot: Bool, dark: Bool) async throws -> JSONValue {
        let pane = try resolvePane(paneID)
        if let show { try setChatShown(pane, show) }
        guard let view = pane.chatView else { return .object(["shown": .bool(false)]) }
        view.updateComposer()
        // The message box's own paths: text as typed, Send as Return in the box, the question's and Stop's buttons.
        if let type { view.composer.draft = type }
        var sent: Bool?
        if send {
            let before = view.composer.draft
            view.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            sent = view.composer.draft.isEmpty && !before.isEmpty
        }
        if let pick { view.composer.debugPick(pick) }
        if stop { view.composer.debugStop() }
        await withCheckedContinuation { continuation in view.refresh { continuation.resume() } }
        if earlier { view.debugShowEarlier() }
        if let clickTool, !view.debugToggleTool(clickTool) { throw RPCError.notFound("no tool call \(clickTool) shown") }
        guard case .object(var state) = view.debugState() else { return .null }
        state["shown"] = .bool(true)
        state["path"] = .string(view.path)
        let composer = view.composer.state
        state["composer"] = .object([
            "blocked": composer.blocked.map(JSONValue.string) ?? .null, "working": .bool(composer.working),
            "question": composer.question.map { question in .array(question.options.map { .string("\($0.number) \($0.label)") }) } ?? .null,
            "draft": .string(view.composer.draft), "focused": .bool(view.window?.firstResponder === view.composer.textView),
        ])
        if let sent { state["sent"] = .bool(sent) }
        if snapshot {
            // In a window that is never shown, so the copy has a fixed size as in a pane.
            let copy = ChatTranscriptView(path: view.path)
            copy.composerState = view.composerState
            copy.composer.draft = view.composer.draft
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 900), styleMask: [.borderless],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = copy
            await withCheckedContinuation { continuation in copy.refresh { continuation.resume() } }
            if let clickTool { _ = copy.debugToggleTool(clickTool) }
            copy.debugScrollToBottom()
            if let png = OffscreenSnapshot.png(of: copy, dark: dark) { state["png_base64"] = .string(png.base64EncodedString()) }
            window.contentView = nil
        }
        return .object(state)
    }
    #endif
}
