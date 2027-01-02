import AppKit
import CmdsCore

/// The chat view of a local Claude Code or Codex pane (#593): `ChatTranscriptView` over the terminal, which keeps
/// running below. What is sent from the chat is pasted into the agent's own input there and Return pressed, as a
/// person typing would; the turn then shows in the chat from the agent's session file. Not saved in the session.
enum ChatSource: Equatable {
    /// A local Claude Code session remembered in the pane: its transcript (`ClaudeTurnState.transcriptPath`).
    case claude(AgentSession)
    /// The session file of the Codex running in the pane (`Pane.codexRolloutPath`); nil while it is not known yet (a
    /// session the shared app-server writes is matched after its first answer).
    case codex(path: String?)
    /// The Antigravity (agy) conversation in the pane, by the id its status line reported (or remembered here); nil
    /// for a new agy before its first turn (it reports the id with its first answer).
    case antigravity(conversationID: String?)

    var agent: AgentKind {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .antigravity: .antigravity
        }
    }

    var name: String {
        switch agent {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        default: "Claude Code"
        }
    }

    /// Which session a chat view shows; another key means another session (`/clear`, `/new`, an account switch).
    var key: String {
        switch self {
        case .claude(let session): "claude|\(session.sessionID)|\(session.configDir ?? "")"
        case .codex(let path): "codex|\(path ?? "")"
        case .antigravity(let id): "agy|\(id?.lowercased() ?? "")"
        }
    }

    /// The file to read; nil while Claude Code's transcript is not found.
    var path: String? {
        switch self {
        case .claude(let session): ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir)
        case .codex(let path): path
        case .antigravity(let id):
            // agy writes the file with the conversation's first step.
            id.flatMap { AntigravityConversationReader.path(conversationID: $0) }
                .flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        }
    }

    var format: ChatTranscriptReader.Format {
        switch agent {
        case .codex: .codex
        case .antigravity: .antigravity
        default: .claude
        }
    }
}

extension Pane {
    /// What a chat view would show here: the Codex running in the pane now, else a local Claude Code session
    /// remembered here. Not a Codex that Claude Code runs (`codex exec` from its Bash tool): while Claude Code is in
    /// the foreground, its own session.
    var chatSource: ChatSource? {
        guard kind == .terminal, ssh == nil else { return nil }
        let foreground = foregroundAgent
        if let path = codexRolloutPath, foreground != .claude { return .codex(path: codexSessionInDoubt || codexSessionIsOlder ? nil : path) }
        if foreground == .codex { return .codex(path: nil) }
        // The agy running here now: the conversation its status line reports.
        if foreground == .antigravity {
            let usage = agentUsage?.agent == .antigravity ? agentUsage : nil
            return .antigravity(conversationID: usage?.sessionID)
        }
        guard let session = agentSession, session.host == nil else { return nil }
        switch session.agent {
        case .claude: return .claude(session)
        case .antigravity: return .antigravity(conversationID: session.sessionID)
        default: return nil
        }
    }

    var chatView: ChatTranscriptView? { container.overlay as? ChatTranscriptView }

    /// A local Claude Code with no session yet (before its first message): its chat comes once it has one. Other
    /// agents without a `chatSource` (one over SSH, an agent CLI the chat does not read) never have one here.
    var chatComesLater: Bool {
        kind == .terminal && ssh == nil && chatSource == nil && foregroundAgent == .claude
    }

    /// The coding agent in the foreground of this pane's terminal now, if any.
    private var foregroundAgent: AgentKind? {
        terminal.flatMap { agentInFront($0, now: Date()) }
    }

    /// The chat's agent when it runs in the foreground of this pane's terminal now (not the shell after it quit, nor
    /// another program it started): only then does the chat type into it.
    var chatAgentInForeground: AgentKind? {
        guard let agent = foregroundAgent, agent == chatSource?.agent else { return nil }
        return agent
    }

    /// The agent's screen as the chat decides on it, nil when it is not in the foreground. A terminal scrolled back
    /// shows old rows: then `scrolled` (nothing is decided on them).
    typealias ChatScreen = (agent: AgentKind, rows: [String], runs: [[StyleRun]]?, scrolled: Bool)

    /// The agent's live rows. `reusingScreen`: the chat view's tick, which may take the rows read last while the agent
    /// wrote nothing to its terminal (`chatScreenCache`, #1158).
    private func chatScreen(reusingScreen: Bool = false) -> ChatScreen? {
        guard let terminal, let agent = chatAgentInForeground else { return nil }
        if let bar = terminal.scrollbar(), bar.offset + bar.rows < bar.total { return (agent, [], nil, true) }
        let styled = reusingScreen ? chatScreenCache.value(terminal) { terminal.visibleStyledRows() } : terminal.visibleStyledRows()
        if let styled { return (agent, styled.map(\.text), styled.map(\.runs), false) }
        return (agent, terminal.visibleText().components(separatedBy: "\n"), nil, false)
    }

    /// The verdict on the agent's screen now (`ChatSendGate`), nil when it is not in the foreground.
    var chatGateVerdict: ChatSendGate.Verdict? { chatGateVerdict(on: chatScreen()) }

    private func chatGateVerdict(on screen: ChatScreen?) -> ChatSendGate.Verdict? {
        guard let screen else { return nil }
        if screen.scrolled { return .notAtPrompt }
        return ChatSendGate.verdict(rows: screen.rows, runs: screen.runs, agent: screen.agent, columns: terminal?.gridSize?.cols)
    }

    /// The agent works on a turn now: its state says so and its screen shows "esc to interrupt" (the state alone can
    /// stay busy for a while after a turn was stopped, and Esc at rest opens Claude Code's rewind menu). Codex (0.165.0)
    /// takes that line away while it writes its answer: then the spinner in its title tells.
    var chatAgentWorking: Bool { chatAgentWorking(on: chatScreen()) }

    private func chatAgentWorking(on screen: ChatScreen?) -> Bool {
        guard let screen, !screen.scrolled else { return false }
        // agy's last line says "esc to cancel" while it works ("? for shortcuts" at rest).
        if screen.agent == .antigravity { return ChatSendGate.antigravityWorking(rows: screen.rows) }
        guard agentActivity == .busy else { return false }
        if PaneReadiness.showsWorking(screen: screen.rows.joined(separator: "\n")) { return true }
        return screen.agent == .codex && agentSignals.titleSaysWorking(at: Date())
    }

    /// After the paste: whether Return may send `message` (`ChatSendGate.mayPressReturn`).
    func chatMayPressReturn(_ message: String) -> Bool {
        guard let screen = chatScreen(), !screen.scrolled else { return false }
        return ChatSendGate.mayPressReturn(rows: screen.rows, runs: screen.runs, agent: screen.agent, message: message,
                                           columns: terminal?.gridSize?.cols)
    }

    /// The chat cannot show this Codex's conversation (`codexSessionInDoubt`), so it does not write into it either.
    var chatSessionInDoubt: Bool { codexSessionInDoubt && chatSource?.agent == .codex }

    /// What the chat's message box may do now: send only at the agent's idle prompt (`ChatSendGate`); its question
    /// as buttons; Stop while it works. One read of the screen; `reusingScreen` as `chatScreen`.
    func chatComposerState(reusingScreen: Bool = false) -> ChatComposerView.State {
        let screen = chatScreen(reusingScreen: reusingScreen)
        var state = ChatComposerView.State()
        let name = chatSource?.name ?? chatView?.composer.agentName ?? "Claude Code"
        guard let verdict = chatGateVerdict(on: screen) else {
            state.blocked = String(localized: "\(name) is not running in this pane. Show CLI to start it.",
                                   comment: "chat view (#593): why the message box cannot send; %@ is the agent (Claude Code, Codex)")
            return state
        }
        state.working = chatAgentWorking(on: screen)
        switch verdict {
        case .ready where state.working && chatSource?.agent == .antigravity:
            // A question it asks during the turn would take the Return (Claude Code and Codex queue the message).
            state.blocked = String(localized: "\(name) is working. Wait for it, or Stop it.",
                                   comment: "chat view (#593): why the message box cannot send while Antigravity works; %@ is the agent")
        case .ready where chatSessionInDoubt:
            state.blocked = String(localized: "Another Codex runs or ran in the same folder, so cmds cannot tell which conversation is the one in this pane. Show CLI to go on with it.",
                                   comment: "chat view (#593): why the message box cannot send and the chat is empty; Codex is OpenAI's agent")
        case .ready:
            break
        case .question(let question):
            state.question = question
            state.blocked = String(localized: "Answer the agent's question first.", comment: "chat view (#593): why the message box cannot send")
        case .typed:
            state.blocked = String(localized: "\(name)'s own input has text. Show CLI to send or clear it.",
                                   comment: "chat view (#593): why the message box cannot send; %@ is the agent (Claude Code, Codex)")
        case .otherMode:
            state.blocked = String(localized: "Claude Code's input is in another mode (such as ! for shell commands). Show CLI to leave it.",
                                   comment: "chat view (#593): why the message box cannot send")
        case .notAtPrompt:
            state.unsure = !state.working
            state.blocked = String(localized: "\(name) is not at its prompt. Show CLI to see what it shows.",
                                   comment: "chat view (#593): why the message box cannot send (a dialog, a menu, starting up); %@ is the agent (Claude Code, Codex)")
        }
        return state
    }
}

extension AppController {
    /// View › Show as Chat / Show CLI, `debug.chat {show}`: shows or hides `pane`'s chat view. Throws when there is
    /// no local Claude Code or Codex session here or its file cannot be found.
    func setChatShown(_ pane: Pane, _ shown: Bool) throws {
        defer { scheduleSave() }
        pane.chatWanted = nil
        guard shown else {
            if let view = pane.chatView {
                pane.chatPosition = (view.sessionKey ?? "", view.position)
                // A half-written message waits for the chat to come back (#1028).
                pane.chatDraft = view.composer.draft.isEmpty ? nil : view.composer.draft
                pane.container.setOverlay(nil)
                if pane.id == focusedPane?.id, let view = pane.terminal?.view { view.window?.makeFirstResponder(view) }
            }
            return
        }
        guard pane.chatView == nil else { return }
        guard let source = pane.chatSource else {
            throw RPCError.invalidParams("no local agent session in pane \(pane.id)")
        }
        // No file yet (a new Claude Code session before its first message): an empty chat that waits for it.
        showChat(pane, source: source, path: source.path)
    }

    /// A pane shown as a chat before the relaunch (`Pane.chatWanted`): the chat again once that session runs here
    /// and waits at its empty prompt (not over a startup question or a picker, not while the person types into it).
    /// Another session here drops the wish. Checked on every agent scan and status report.
    func restoreChatIfWanted(_ pane: Pane) {
        guard let wanted = pane.chatWanted, pane.chatView == nil, let source = pane.chatSource else { return }
        let id: String? = switch source {
        // Only once Claude Code reported in this run: until then the session is the one restored, whichever runs.
        case .claude(let session): pane.agentUsage?.agent == .claude ? session.sessionID : nil
        case .codex(let path): path.flatMap(CodexRollout.sessionID(fromPath:))
        case .antigravity(let id): pane.agentUsage?.agent == .antigravity ? id : nil
        }
        guard id?.lowercased() == wanted.lowercased() else {
            // The remembered session is still the pane's until another one reports.
            if pane.chatAgentInForeground != nil, id != nil { pane.chatWanted = nil }
            return
        }
        guard pane.chatGateVerdict == .ready, source.path != nil else { return }
        try? setChatShown(pane, true)
    }

    /// A chat view of `pane`'s agent session, wired to the pane: sending, answering, stopping, its commands and earlier
    /// messages. The pane's own chat over its terminal (`showChat`) and the console's (#1118) add what differs.
    /// `draft`: text kept from before, put in the message box before it reports typing (showing it is not a person
    /// typing, which would hold queued text and schedules back, #919).
    func makeChatView(_ pane: Pane, source: ChatSource, path: String?, draft: String = "") -> ChatTranscriptView {
        let view = ChatTranscriptView(path: path ?? "", format: source.format)
        if !draft.isEmpty { view.composer.draft = draft }
        pane.chatViews.add(view)
        if path == nil { view.pendingPath = { [weak pane] in pane?.chatSource?.path } }
        view.sessionKey = source.key
        setChatCommands(view, pane, source)
        // Up / Down in the message box: this session's earlier messages (#693).
        view.composer.history = { [weak view] in view?.promptHistory ?? [] }
        view.composerState = { [weak pane] reusingScreen in pane?.chatComposerState(reusingScreen: reusingScreen) ?? ChatComposerView.State() }
        view.turnClock = pane.chatTurnClock
        view.composer.onSend = { [weak self, weak pane, weak view] text in
            guard let self, let pane else { return false }
            return self.chatSend(pane, text, from: view)
        }
        view.composer.onPick = { [weak self, weak pane, weak view] question, number in
            guard let self, let pane else { return }
            self.chatPick(pane, question, number, from: view)
        }
        view.composer.onStop = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.chatStop(pane)
        }
        view.composer.onTyping = { [weak pane] in pane?.terminal?.noteHumanInput() }
        view.composer.liveState = { [weak pane] in pane?.chatComposerState() ?? ChatComposerView.State() }
        view.composer.onScrollTranscript = { [weak view] selector in view?.scrollTranscript(selector) ?? false }
        view.onCancelQuestion = { [weak self, weak pane] in
            guard let pane else { return }
            pane.terminal?.noteHumanInput()
            pane.terminal?.typeText("\u{1B}")
            self?.personTyped("\u{1B}", in: pane)
        }
        view.currentSessionKey = { [weak pane] in pane?.chatSource?.key }
        return view
    }

    /// The same view reads `pane`'s other session (#1028): the message box keeps its text, undo and an input method's
    /// composition, and the find bar stays open. No file yet (after `/clear`): empty until it exists.
    func followSession(_ view: ChatTranscriptView, of pane: Pane, source: ChatSource) {
        let path = source.path
        view.pendingPath = path == nil ? { [weak pane] in pane?.chatSource?.path } : nil
        view.sessionKey = source.key
        setChatCommands(view, pane, source)
        view.switchSession(path: path ?? "", format: source.format)
    }

    private func showChat(_ pane: Pane, source: ChatSource, path: String?) {
        let draft = pane.chatView?.composer.draft ?? pane.chatDraft ?? ""
        pane.chatDraft = nil
        let view = makeChatView(pane, source: source, path: path, draft: draft)
        // Back from the CLI to the same session: where the reader was (#695).
        if let saved = pane.chatPosition, saved.key == source.key, pane.chatView == nil { view.restoring = saved.position }
        pane.chatPosition = nil
        // Another session here now (`/clear`, `/new`, a new `claude`, an account switch, Codex started after Claude
        // Code): its file once it exists; the old one stays until then. No session any more: back to the terminal.
        view.onSessionChanged = { [weak self, weak pane] in
            guard let self, let pane, pane.chatView != nil else { return }
            guard let source = pane.chatSource else {
                try? self.setChatShown(pane, false)
                return
            }
            guard let view = pane.chatView else { return }
            self.followSession(view, of: pane, source: source)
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

    /// "/" in the message box: Claude Code's commands, the account's and the project's (#694); none for other agents.
    private func setChatCommands(_ view: ChatTranscriptView, _ pane: Pane, _ source: ChatSource) {
        if case .claude(let session) = source {
            view.composer.commands = { [weak pane] in
                SlashCommands.claude(configDir: session.configDir, cwd: session.cwd ?? pane?.workingDirectory)
            }
        } else {
            view.composer.commands = nil
        }
    }

    /// The chat's message, pasted into the agent's input (one paste: line breaks stay in the message) and Return
    /// pressed after `ScheduleRunTiming.enterDelay`, as a schedule's prompt is. Only at its idle prompt
    /// (`chatComposerState`); Return only if the box then holds the text, still in its normal mode with no question
    /// (a permission dialog that came up meanwhile would take Return as Yes; `ChatSendGate.mayPressReturn`).
    /// Otherwise the text stays in the agent's input, unsent, and the chat says so.
    /// `sent`: after the paste, whether Return was pressed (the phone's chat, #593). `from`: the chat view it was typed
    /// in (the pane's own or the console's, #1118), which says it too.
    func chatSend(_ pane: Pane, _ text: String, from origin: ChatTranscriptView? = nil, sent: ((Bool) -> Void)? = nil) -> Bool {
        pane.terminal?.noteHumanInput()
        // One message at a time: another chat view, the phone or the menu bar's reply panel (which checks it too)
        // waits for this one's Return; the box it was typed in beeps and keeps the text.
        guard !pane.chatSendInFlight, pane.chatComposerState().blocked == nil, let terminal = pane.terminal,
              let message = ChatMessageText.pasteable(text) else { return false }
        pane.chatSendInFlight = true
        terminal.pasteText(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + ScheduleRunTiming.enterDelay) { [weak pane, weak origin] in
            guard let pane else {
                sent?(false)
                return
            }
            pane.chatSendInFlight = false
            let mayPress = pane.chatMayPressReturn(message)
            if mayPress { pane.terminal?.sendText("\r") }
            for view in Self.chatViews(of: pane, and: origin) { view.updateComposer() }
            if !mayPress { (origin ?? pane.chatView)?.composer.showUnsent(message) }
            // Typed in the pane's own chat (not the console's, not the phone's).
            if mayPress, sent == nil, let origin, origin === pane.chatView { self.showCLIForScreen(pane, message) }
            sent?(mayPress)
        }
        return true
    }

    /// A command sent from the pane's own chat that opens a screen of its own in Claude Code (`/model`, `/resume`,
    /// `SlashCommands.opensClaudeScreen`): the CLI is shown for it, and the chat comes back once the session waits at
    /// its empty prompt again (`chatWanted`, `restoreChatIfWanted`); another session there (`/resume`) keeps the CLI.
    private func showCLIForScreen(_ pane: Pane, _ message: String) {
        guard pane.chatView != nil, case .claude(let session)? = pane.chatSource,
              SlashCommands.opensClaudeScreen(message) else { return }
        try? setChatShown(pane, false)
        let name = message.trimmingCharacters(in: .whitespacesAndNewlines)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: String(localized: "\(name) opens in the CLI. The chat comes back when it closes.",
                                  comment: "chat view (#1028): VoiceOver, after a command that opens a screen of its own; %@ is the command"),
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        // Ask for the chat back only once the screen came up (right after Return the empty prompt still shows and
        // would bring the chat straight back); looked at five times a second for up to 10 s.
        let id = session.sessionID
        // By the clock: timers in a window behind others fire late.
        let deadline = Date().addingTimeInterval(10)
        func check() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self, weak pane] in
                guard let self, let pane, pane.chatView == nil, pane.chatWanted == nil else { return }
                guard case .claude(let now)? = pane.chatSource, now.sessionID == id else { return }
                // Also after 10 s without seeing it (a screen closed between two looks): the chat back at the prompt.
                if pane.chatGateVerdict != .ready || Date() >= deadline {
                    pane.chatWanted = id
                    self.scheduleSave()
                    self.restoreChatIfWanted(pane)
                } else {
                    check()
                }
            }
        }
        check()
    }

    /// Every chat view of the pane (its own, the console's) and `other`, each once.
    private static func chatViews(of pane: Pane, and other: ChatTranscriptView?) -> [ChatTranscriptView] {
        var views: [ChatTranscriptView] = []
        for view in pane.chatViews.allObjects + [pane.chatView, other].compactMap({ $0 })
        where !views.contains(where: { $0 === view }) {
            views.append(view)
        }
        return views
    }

    /// An option of the agent's question, picked as the menu bar's reply panel does (`pickPromptOption`), only while
    /// the question on screen is still the one whose button was clicked.
    func chatPick(_ pane: Pane, _ question: AgentPromptOptions, _ number: Int, from origin: ChatTranscriptView? = nil) {
        let views = Self.chatViews(of: pane, and: origin)
        guard case .question(let current)? = pane.chatGateVerdict, current == question,
              current.options.contains(where: { $0.number == number }) else {
            for view in views { view.updateComposer() }
            return
        }
        pane.terminal?.noteHumanInput() // a person's click (#919)
        let outcome = pickPromptOption(paneID: pane.id, number: number,
                                       label: current.options.first { $0.number == number }?.label, question: current.question)
        // Nothing pressed and nothing will be: say so instead of a click that does nothing (#1028).
        if outcome == .cannotDrive { (origin ?? pane.chatView)?.composer.showCannotPick() }
        for view in views { view.updateComposer() }
    }

    /// Stop: Esc, which ends the agent's turn, only while it works (Esc twice at rest opens Claude Code's rewind menu
    /// and Codex's edit of the previous message), and once: the button waits for the next state.
    func chatStop(_ pane: Pane) {
        guard pane.chatAgentWorking else { return }
        pane.terminal?.typeText("\u{1B}")
    }

    #if DEBUG
    /// `debug.chat {pane, show?, click_tool?, earlier?, snapshot?, dark?}` (DEBUG builds): shows or hides the chat
    /// view, opens a tool call as a click does, shows earlier items, and returns what the view shows after it read the
    /// transcript. `snapshot`: a copy of the view drawn off screen (700×900, `dark`: in the dark appearance) as PNG.
    func debugChat(paneID: String?, show: Bool?, clickTool: String?, earlier: Bool, later: Bool = false, type: String?, send: Bool,
                   pick: Int?, stop: Bool, snapshot: Bool, dark: Bool,
                   pasteFiles: [String]? = nil, pastePNG: String? = nil,
                   width: Int? = nil, top: Bool = false, copyTexts: Bool = false, showAll: Bool = false, textSize: String? = nil,
                   findText: String? = nil, findNext: Int = 0, keys: String? = nil,
                   copyButtons: Bool = false, hover: Bool = false, exportPath: String? = nil,
                   contextMenu: Int? = nil, contextPick: String? = nil) async throws -> JSONValue {
        let pane = try resolvePane(paneID)
        if let show { try setChatShown(pane, show) }
        // The session check of the view's timer (which waits while the window is not on screen, as in tests).
        if let view = pane.chatView, let current = view.currentSessionKey,
           current() != view.sessionKey || view.pendingPath?() != nil { view.onSessionChanged?() }
        guard let view = pane.chatView else { return .object(["shown": .bool(false)]) }
        view.updateComposer()
        // The message box's own paths: text as typed, Send as Return in the box, the question's and Stop's buttons.
        if let type { view.composer.draft = type }
        // A paste (⌘V) of files or of an image, from a private pasteboard (the clipboard stays as it is).
        if pasteFiles != nil || pastePNG != nil {
            let board = NSPasteboard(name: .init("cmds.debug.chat.\(UUID().uuidString)"))
            defer { board.releaseGlobally() }
            board.clearContents()
            if let pasteFiles { board.writeObjects(pasteFiles.map { URL(fileURLWithPath: $0) as NSURL }) }
            if let pastePNG {
                guard let data = Data(base64Encoded: pastePNG) else { throw RPCError.invalidParams("paste_png must be base64") }
                board.setData(data, forType: .png)
            }
            let before = view.composer.draft
            view.composer.textView.paste(from: board, sender: nil)
            // An image is saved off the main thread: wait for its path (up to 3 s).
            if pastePNG != nil {
                for _ in 0..<30 where view.composer.draft == before { try await Task.sleep(for: .milliseconds(100)) }
            }
        }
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
        if later { view.debugShowLater() }
        let textSizeTaken = textSize.map { view.debugTextSize($0) }
        for key in (keys ?? "").split(separator: " ") {
            view.debugPressKey(String(key))
            try? await Task.sleep(for: .milliseconds(150)) // taken from the queue meanwhile
        }
        if keys != nil, pane.chatView !== view { return .object(["shown": .bool(false)]) } // Esc showed the CLI
        if let exportPath {
            try Data(view.exportMarkdown().utf8).write(to: URL(fileURLWithPath: exportPath), options: .atomic)
        }
        var contextResult: JSONValue?
        if let contextMenu {
            let general = ChatCopyControls.board
            ChatCopyControls.board = NSPasteboard(name: NSPasteboard.Name("tokyo.n-n.cmds.debug-copy"))
            let (titles, copied) = view.debugContextMenu(shown: contextMenu, pick: contextPick)
            contextResult = .object(["titles": .array(titles.map(JSONValue.string)), "copied": copied.map(JSONValue.string) ?? .null])
            ChatCopyControls.board.releaseGlobally()
            ChatCopyControls.board = general
        }
        var pressedCopies: [String]?
        if copyButtons {
            let general = ChatCopyControls.board
            ChatCopyControls.board = NSPasteboard(name: NSPasteboard.Name("tokyo.n-n.cmds.debug-copy"))
            pressedCopies = view.debugCopyRows().flatMap { $0.debugPressCopyButtons() }
            ChatCopyControls.board.releaseGlobally()
            ChatCopyControls.board = general
        }
        // Without a snapshot, Show All is pressed in the live view.
        let pressedLive = showAll && !snapshot ? view.debugPressShowAll() : nil
        if let findText {
            view.find.open()
            view.find.bar?.field.stringValue = findText
            view.find.bar?.onChange?()
        }
        for _ in 0..<abs(findNext) { view.find.navigate(next: findNext > 0) }
        if let clickTool, !view.debugToggleTool(clickTool) { throw RPCError.notFound("no tool call \(clickTool) shown") }
        guard case .object(var state) = view.debugState() else { return .null }
        if let textSizeTaken { state["text_size_taken"] = .bool(textSizeTaken) }
        if let pressedCopies { state["copy_buttons"] = .array(pressedCopies.map(JSONValue.string)) }
        if let contextResult { state["context_menu"] = contextResult }
        if let pressedLive { state["pressed_show_all"] = .number(Double(pressedLive)) }
        state["shown"] = .bool(true)
        state["text_zoom"] = .number(AppSettings.shared.chatZoom)
        // The live view's sizes (not the snapshot's copy): the first text and the message box.
        state["font_sizes"] = .array([(view.findableFields().first?.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize, view.composer.textView.font?.pointSize]
            .map { .number(Double($0 ?? 0)) })
        if view.find.isOpen {
            let found = view.find.debugState
            state["find"] = .object(["count": .string(found.count), "selected": found.selected.map(JSONValue.string) ?? .null])
        }
        state["path"] = .string(view.path)
        // Which view this is (kept across another session in the pane, #1028), and whether the box can undo.
        state["view_id"] = .string(String(UInt(bitPattern: ObjectIdentifier(view).hashValue), radix: 16))
        state["can_undo"] = .bool(view.composer.textView.undoManager?.canUndo ?? false)
        let format: String = switch view.format {
        case .codex: "codex"
        case .antigravity: "antigravity"
        case .claude: "claude"
        }
        state["format"] = .string(format)
        let composer = view.composer.state
        // Built in parts: one literal of all of them is too much for the type checker.
        var composerState: [String: JSONValue] = [
            "blocked": composer.blocked.map(JSONValue.string) ?? .null, "working": .bool(composer.working),
            "draft": .string(view.composer.draft), "focused": .bool(view.window?.firstResponder === view.composer.textView),
            "stopShown": .bool(view.composer.stopButtonIfShown != nil),
        ]
        let options: JSONValue = composer.question.map { question in
            .array(question.options.map { .string("\($0.number) \($0.label)") })
        } ?? .null
        composerState["question"] = options
        composerState["conversationHasKeys"] = .bool(view.debugConversationHasKeys) // #1028
        composerState["movedKeys"] = .array(view.composer.debugMovedKeySeen.map(JSONValue.string))
        composerState["responder"] = view.window?.firstResponder.map { .string(String(describing: Swift.type(of: $0))) } ?? .null
        composerState["cursor"] = .number(Double(view.composer.textView.selectedRange().location))
        composerState["details"] = composer.question?.details.map(JSONValue.string) ?? .null
        composerState["detailsBox"] = view.composer.debugDetailsBox.map { box in .object(box.mapValues { JSONValue.number($0) }) } ?? .null
        composerState["workingBadge"] = view.debugWorkingBadge.map(JSONValue.string) ?? .null
        composerState["note"] = view.composer.noteShown.map(JSONValue.string) ?? .null
        composerState["commands"] = .array(view.composer.debugCommands.map { .string($0) })
        state["composer"] = .object(composerState)
        if let sent { state["sent"] = .bool(sent) }
        if snapshot {
            // In a window that is never shown, so the copy has a fixed size as in a pane.
            let copy = ChatTranscriptView(path: view.path, format: view.format)
            copy.composerState = view.composerState
            copy.turnClock = view.turnClock
            copy.openTools = view.openTools
            copy.composer.commands = view.composer.commands
            copy.composer.draft = view.composer.draft
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: CGFloat(width ?? 700), height: 900), styleMask: [.borderless],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = copy
            await withCheckedContinuation { continuation in copy.refresh { continuation.resume() } }
            if let clickTool { _ = copy.debugToggleTool(clickTool) }
            if view.find.isOpen, let text = view.find.bar?.field.stringValue {
                // The same search in the copy, so the bar and its tints are drawn.
                copy.layoutSubtreeIfNeeded()
                copy.find.open(focus: false)
                copy.find.bar?.field.stringValue = text
                copy.find.bar?.onChange?()
                for _ in 0..<abs(findNext) { copy.find.navigate(next: findNext > 0) }
            }
            if hover { copy.layoutSubtreeIfNeeded(); copy.debugCopyRows().forEach { $0.setHovered(true) } }
            if showAll { state["pressed_show_all"] = .number(Double(copy.debugPressShowAll())) }
            if top { copy.debugScrollToTop() } else { copy.debugScrollToBottom() }
            if let png = OffscreenSnapshot.png(of: copy, dark: dark) { state["png_base64"] = .string(png.base64EncodedString()) }
            else { state["png_error"] = .string("no image (bounds \(copy.bounds))") }
            if copyTexts { state["copied"] = .array(copy.debugCopyAll().map(JSONValue.string)) }
            window.contentView = nil
        }
        return .object(state)
    }
    #endif
}
