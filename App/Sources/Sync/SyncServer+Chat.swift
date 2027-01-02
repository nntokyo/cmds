import CmdsCore
import Foundation

/// A pane's chat on the phone (`SyncFeature.chat`, #593; docs/internals/sync-protocol.md "Chat"): the items of the
/// Mac's chat view, in pages, and its message box. The phone's sends, option picks and Stop go through the same
/// paths as the Mac's chat view (`AppController.chatSend` with `ChatSendGate`, `pickPromptOption`, `chatStop`).
/// A paired phone is its owner's (#965's guard is for agents typing into other panes, not for a person's taps).
@MainActor final class ChatFollow {
    let paneID: String
    let session: String
    let reader: ChatTranscriptReader?
    /// The items as sent, from `start` on: what the phone has.
    var start = 0
    var sent: [SyncChatItem] = []
    var composer: SyncChatComposer?
    /// The items as read last (all of them), and a read running now.
    var items: [SyncChatItem] = []
    var reading = false
    /// The first page went out.
    var opened = false

    init(paneID: String, session: String, path: String?, format: ChatTranscriptReader.Format) {
        self.paneID = paneID
        self.session = session
        reader = path.map { ChatTranscriptReader(path: $0, format: format) }
    }
}

extension SyncServer {
    /// How often a followed chat is read again.
    static let chatInterval: TimeInterval = 1
    /// Transcripts are read here, one at a time (a large one takes a while the first time).
    nonisolated static let chatQueue = DispatchQueue(label: "cmds.sync.chat", qos: .utility)

    func requestChat(_ request: ClientMessage.RequestChat, from client: Client) {
        if request.follow == false {
            if client.chatFollow?.paneID == request.paneID { client.chatFollow = nil }
            return
        }
        if let before = request.before {
            // Show Earlier: from what was read for the followed pane.
            guard let follow = client.chatFollow, follow.paneID == request.paneID, follow.opened else {
                return sendError(.badRequest, "follow the pane's chat first", to: client, request: "requestChat")
            }
            // Always the page before what the phone has now (a reset may have moved it since it asked).
            _ = before
            let end = min(follow.start, follow.items.count)
            let start = SyncChat.page(follow.items, end: end)
            let page = Array(follow.items[start..<end])
            follow.sent = page + follow.sent
            follow.start = start
            send(.chat(.init(paneID: follow.paneID, session: follow.session, total: follow.items.count, start: start,
                             items: page)), to: client)
            return
        }
        guard let pane = AppController.shared.pane(id: request.paneID) else {
            return sendPaneNotFound(request.paneID, to: client, request: "requestChat")
        }
        client.chatFollow = follow(pane)
        startChatTimer()
        readChat(of: client)
    }

    private func follow(_ pane: Pane) -> ChatFollow {
        let source = pane.chatSource
        return ChatFollow(paneID: pane.id, session: source?.key ?? "", path: source?.path,
                          format: source?.format ?? .claude)
    }

    private func startChatTimer() {
        guard chatTimer == nil else { return }
        let timer = Timer(timeInterval: Self.chatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.chatTick() }
        }
        timer.tolerance = Self.chatInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        chatTimer = timer
    }

    private func chatTick() {
        let following = clients.values.filter { $0.authenticated && $0.chatFollow != nil }
        guard !following.isEmpty else {
            chatTimer?.invalidate()
            chatTimer = nil
            return
        }
        for client in following { readChat(of: client) }
    }

    /// Reads the followed chat off the main thread, then sends what changed.
    private func readChat(of client: Client) {
        guard let follow = client.chatFollow, !follow.reading else { return }
        guard let pane = AppController.shared.pane(id: follow.paneID) else {
            client.chatFollow = nil
            return
        }
        // Another session here (`/clear`, a new agent), or its file found only now: from the start.
        let source = pane.chatSource
        if (source?.key ?? "") != follow.session || (follow.reader == nil && source?.path != nil) {
            client.chatFollow = self.follow(pane)
            return readChat(of: client)
        }
        follow.reading = true
        let reader = follow.reader
        // Items are converted again only when the file changed (and once at the start).
        let first = !follow.opened
        Self.chatQueue.async {
            var items: [SyncChatItem]?
            if let reader, reader.read() || first {
                let transcript = reader.transcript
                items = zip(transcript.items, transcript.times).map { SyncChat.item($0, time: $1) }
            }
            let read = items
            DispatchQueue.main.async { [weak self, weak client] in
                MainActor.assumeIsolated {
                    follow.reading = false
                    guard let self, let client, client.chatFollow === follow else { return }
                    if let read { follow.items = read }
                    self.sendChatChanges(follow, pane: AppController.shared.pane(id: follow.paneID), to: client)
                }
            }
        }
    }

    private func sendChatChanges(_ follow: ChatFollow, pane: Pane?, to client: Client) {
        let composer = pane?.syncChatComposer ?? SyncChatComposer(agent: "", state: "notRunning", working: false)
        let items = follow.items
        guard follow.opened else {
            // The latest page.
            let start = SyncChat.page(items, end: items.count)
            follow.start = start
            follow.sent = Array(items[start...])
            follow.composer = composer
            follow.opened = true
            send(.chat(.init(paneID: follow.paneID, session: follow.session, total: items.count, start: start,
                             items: follow.sent, reset: true, composer: composer)), to: client)
            return
        }
        guard follow.start <= items.count else {
            // Fewer items than the phone has (the file was replaced under the same session): from the start.
            follow.opened = false
            return sendChatChanges(follow, pane: pane, to: client)
        }
        let shown = Array(items[follow.start...])
        let change = SyncChat.firstChange(follow.sent, shown)
        guard change != nil || composer != follow.composer else { return }
        follow.composer = composer
        let from = change ?? shown.count
        let changed = Array(shown[from...])
        // Far behind (many items at once): the latest page again instead of all of them.
        if changed.count > SyncChat.pageSize || SyncChat.page(changed, end: changed.count) > 0 {
            follow.opened = false
            return sendChatChanges(follow, pane: pane, to: client)
        }
        follow.sent = shown
        send(.chat(.init(paneID: follow.paneID, session: follow.session, total: items.count,
                         start: follow.start + from, items: changed, composer: composer)), to: client)
    }

    // MARK: - Actions

    func actInChat(_ action: ClientMessage.ChatAction, from client: Client) {
        func answer(_ ok: Bool, _ reason: SyncChatRefusal? = nil) {
            send(.chatActionResult(.init(id: String(action.id.prefix(64)), ok: ok, reason: reason)), to: client)
            // The message box as it is now, without waiting for the next read.
            if let follow = client.chatFollow, follow.paneID == action.paneID, follow.opened {
                sendChatChanges(follow, pane: AppController.shared.pane(id: follow.paneID), to: client)
            }
        }
        guard let pane = AppController.shared.pane(id: action.paneID), pane.chatSource != nil else {
            return answer(false, .noChat)
        }
        let controller = AppController.shared
        switch SyncChatAction(rawValue: action.action) {
        case .send?:
            guard let text = action.text, let message = ChatMessageText.pasteable(text),
                  text.utf8.count <= SyncChat.maxMessageBytes else { return answer(false, .invalid) }
            guard spendInput(text.utf8.count, from: client) else { return answer(false, .rateLimited) }
            let accepted = controller.chatSend(pane, message) { [weak self, weak client] sent in
                guard let self, let client else { return }
                self.send(.chatActionResult(.init(id: String(action.id.prefix(64)), ok: sent,
                                                  reason: sent ? nil : .unsent)), to: client)
            }
            pane.phoneChatActedAt = pane.terminal?.lastKeyDownAt // noted by `chatSend`, also when it refused
            if !accepted { answer(false, .notNow) }
        case .pick?:
            guard let number = action.number, action.label != nil else { return answer(false, .invalid) }
            guard case .question(let current)? = pane.chatGateVerdict,
                  current.question == action.question,
                  let option = current.options.first(where: { $0.number == number }),
                  option.label == action.label else { return answer(false, .questionChanged) }
            guard spendInput(1, from: client) else { return answer(false, .rateLimited) }
            // The owner's tap on a paired phone, as a click on the Mac's chat view (`chatPick`).
            pane.notePhoneChatAction()
            pane.phonePickedAt = pane.phoneChatActedAt
            // Nothing pressed: the tap did not count, and the phone says why (#1021).
            switch controller.pickPromptOption(paneID: pane.id, number: number, label: option.label,
                                               question: current.question) {
            case .pressing: answer(true)
            case .changed: answer(false, .questionChanged)
            case .cannotDrive: answer(false, .notNow)
            }
        case .answer?:
            guard let text = action.text, let question = action.question, OwnAnswer.problem(text) == nil else { return answer(false, .invalid) }
            guard spendInput(text.utf8.count, from: client) else { return answer(false, .rateLimited) }
            Task { @MainActor in
                let refusal = await controller.chatAnswer(pane, question: question, text: text)
                if refusal == nil { controller.personTyped(text, in: pane) }
                answer(refusal == nil, refusal)
            }
        case .stop?:
            guard pane.chatAgentWorking else { return answer(false, .notNow) }
            guard spendInput(1, from: client) else { return answer(false, .rateLimited) }
            controller.chatStop(pane)
            answer(true)
        case nil:
            answer(false, .invalid)
        }
    }
}

extension Pane {
    /// The person acted in the phone's chat: counts as their key press, and is known as the phone's (`chatAnswer`).
    func notePhoneChatAction() {
        terminal?.noteHumanInput()
        phoneChatActedAt = terminal?.lastKeyDownAt
    }

    /// The option of `question` that takes the person's own words (`AppController.chatAnswer`), for Claude Code's selector.
    private func ownAnswerNumber(of question: AgentPromptOptions) -> Int? {
        guard chatSource?.agent == .claude, let screen = terminal?.liveScreenText(),
              let own = OwnAnswer.question(onScreen: screen, columns: terminal?.gridSize?.cols),
              own.question == question.question else { return nil }
        return own.number
    }

    /// The chat's message box for the phone (`chatComposerState` as codes).
    var syncChatComposer: SyncChatComposer? {
        guard let source = chatSource else { return nil }
        let agent = source.agent.rawValue
        guard let verdict = chatGateVerdict else { return SyncChatComposer(agent: agent, state: "notRunning", working: false) }
        let working = chatAgentWorking
        switch verdict {
        case .ready where working && source.agent == .antigravity:
            return SyncChatComposer(agent: agent, state: "working", working: true)
        case .ready where chatSessionInDoubt:
            // A phone app older than this says that the agent is not at its prompt, and to look at the terminal.
            return SyncChatComposer(agent: agent, state: "inDoubt", working: working)
        case .ready:
            return SyncChatComposer(agent: agent, state: "ready", working: working)
        case .question(let question):
            return SyncChatComposer(agent: agent, state: "question", working: working, question: question.question,
                                    options: question.options.map { .init(number: $0.number, label: $0.label) },
                                    ownAnswer: ownAnswerNumber(of: question))
        case .typed:
            return SyncChatComposer(agent: agent, state: "typed", working: working)
        case .otherMode:
            return SyncChatComposer(agent: agent, state: "otherMode", working: working)
        case .notAtPrompt:
            return SyncChatComposer(agent: agent, state: "notAtPrompt", working: working)
        }
    }
}
