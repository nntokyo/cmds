import Foundation

// A pane's agent conversation on the phone (#593; docs/internals/sync-protocol.md "Chat"): the items of the Mac's chat
// view (`ChatTranscript.Item`), paged as there, and its message box (send, a question's options as buttons, Stop).
// A paired phone can already read and type into every terminal, so this adds no new power: what the phone sends goes
// through the same checks as the Mac's chat view (`ChatSendGate`).

extension SyncFeature {
    /// Phone (`hello.features`) and Mac (`welcome.features`): the phone asks for a pane's chat (`requestChat` →
    /// `chat`) and sends from it (`chatAction` → `chatActionResult`). Panes that have one carry `PaneInfo.chat`.
    /// Phones without it never ask; with a Mac without it the phone shows the terminal only.
    public static let chat = "chat"
}

extension ClientMessage {
    /// A page of a pane's chat. Without `before`: the latest page, and from then on the Mac sends `chat` whenever the
    /// conversation or its message box changes (one followed pane per phone; another `requestChat` without `before`,
    /// or `follow: false`, ends it). With `before`: the page ending before that item (Show Earlier), once.
    public struct RequestChat: Codable, Equatable, Sendable {
        public var paneID: String
        /// An item index (`ServerMessage.Chat.start` of what the phone has).
        public var before: Int?
        /// false: stop sending this pane's changes (the phone left the chat).
        public var follow: Bool?

        public init(paneID: String, before: Int? = nil, follow: Bool? = nil) {
            self.paneID = paneID
            self.before = before
            self.follow = follow
        }
    }

    /// Something done in a pane's chat (`SyncChatAction`), answered with `chatActionResult` under the same `id`.
    public struct ChatAction: Codable, Equatable, Sendable {
        /// Chosen by the phone.
        public var id: String
        public var paneID: String
        /// `SyncChatAction` raw value, as a string so a newer phone's action reaches an older Mac (refused there).
        public var action: String
        /// `send`: the message (at most `SyncChat.maxMessageBytes` bytes of UTF-8). `answer`: one line of at most
        /// `OwnAnswer.limit` characters.
        public var text: String?
        /// `pick`: the option's number, its label and the question, as the phone showed them; refused unless the
        /// question on screen is still that one. `answer`: the question.
        public var number: Int?
        public var label: String?
        public var question: String?

        public init(id: String, paneID: String, action: SyncChatAction, text: String? = nil, number: Int? = nil,
                    label: String? = nil, question: String? = nil) {
            self.id = id
            self.paneID = paneID
            self.action = action.rawValue
            self.text = text
            self.number = number
            self.label = label
            self.question = question
        }
    }
}

/// What a `chatAction` does.
public enum SyncChatAction: String, Codable, Equatable, Sendable, CaseIterable {
    /// Pastes `text` into the agent's input and presses Return when the agent shows it there (`ChatSendGate`).
    case send
    /// Picks option `number` of the agent's question.
    case pick
    /// Answers the agent's `question` with `text` instead of an option (`SyncChatComposer.ownAnswer`, #1282).
    case answer
    /// Esc, while the agent works on a turn.
    case stop
}

extension ServerMessage {
    /// Items of a pane's chat: the answer to `requestChat`, and the changes of a followed pane.
    public struct Chat: Codable, Equatable, Sendable {
        public var paneID: String
        /// Which session it is; another one (after `/clear`, a new agent) comes with `reset`.
        public var session: String
        /// Items in the conversation now.
        public var total: Int
        /// Index of `items[0]` in the conversation.
        public var start: Int
        public var items: [SyncChatItem]
        /// true: drop what the phone has of this pane's chat first (the first page, another session). Otherwise
        /// `items` replace the phone's items from `start` on (a tool call whose result came, new items), or, for a
        /// page asked for with `before`, go in front of them.
        public var reset: Bool?
        /// The message box: what it may do now. Absent on an earlier page.
        public var composer: SyncChatComposer?

        public init(paneID: String, session: String, total: Int, start: Int, items: [SyncChatItem], reset: Bool? = nil,
                    composer: SyncChatComposer? = nil) {
            self.paneID = paneID
            self.session = session
            self.total = total
            self.start = start
            self.items = items
            self.reset = reset
            self.composer = composer
        }
    }

    /// How a `chatAction` went.
    public struct ChatActionResult: Codable, Equatable, Sendable {
        public var id: String
        public var ok: Bool
        /// Why not (`SyncChatRefusal` raw value; an unknown one reads as `other`).
        public var reason: String?

        public init(id: String, ok: Bool, reason: SyncChatRefusal? = nil) {
            self.id = id
            self.ok = ok
            self.reason = reason?.rawValue
        }

        public var refusal: SyncChatRefusal? { reason.map { SyncChatRefusal(rawValue: $0) ?? .other } }
    }
}

/// Why a `chatAction` was not done.
public enum SyncChatRefusal: String, Codable, Equatable, Sendable, CaseIterable {
    /// The message box may not do that now (`SyncChatComposer.state`: not at the prompt, a question, text in the
    /// agent's input, it is working).
    case notNow
    /// The text was pasted but the agent's input did not show it as sent, so Return was not pressed: it stays there.
    case unsent
    /// The question was answered or changed on the Mac.
    case questionChanged
    /// No chat in that pane (no such pane, no agent).
    case noChat
    /// Empty, too long, or an unknown action.
    case invalid
    /// Too much input from this phone (`input`'s limits).
    case rateLimited
    case other
}

/// One item of a chat as sent (`ChatTranscript.Item`); `kind` as a string so a newer Mac's kind reaches an older phone
/// (shown as a note).
public struct SyncChatItem: Codable, Equatable, Hashable, Sendable {
    /// prompt, reply, tool, command, compacted, interrupted, notice, images, thinking.
    public var kind: String
    /// The prompt's, reply's, note's, summary's or thinking's text (Markdown for replies); a command's output.
    public var text: String?
    /// tool: its name; command: the command.
    public var name: String?
    /// tool: its input in one line.
    public var summary: String?
    /// tool: its result once it came (at most `SyncChat.resultLimit` characters: its start and end, `OutputCut`).
    public var result: String?
    public var failed: Bool?
    /// prompt, images: how many images (their bytes are not sent).
    public var images: Int?
    /// tool (Edit, Write): lines added and removed.
    public var added: Int?
    public var removed: Int?
    public var time: Date?

    public init(kind: String, text: String? = nil, name: String? = nil, summary: String? = nil, result: String? = nil,
                failed: Bool? = nil, images: Int? = nil, added: Int? = nil, removed: Int? = nil, time: Date? = nil) {
        self.kind = kind
        self.text = text
        self.name = name
        self.summary = summary
        self.result = result
        self.failed = failed
        self.images = images
        self.added = added
        self.removed = removed
        self.time = time
    }
}

/// A chat's message box as the Mac's chat view has it (`ChatComposerView.State`).
public struct SyncChatComposer: Codable, Equatable, Sendable {
    /// claude, antigravity (`AgentKind`).
    public var agent: String
    /// ready (send), question (answer it with `options`), typed (the agent's own input has text), otherMode (Claude
    /// Code's ! or # mode), notAtPrompt (a dialog, a menu, starting up), working (agy while it works), notRunning
    /// (the agent is not in the foreground), inDoubt (#593: another Codex in the same folder, so the Mac cannot tell
    /// which conversation is the pane's). A newer Mac's state reads as notAtPrompt.
    public var state: String
    /// The agent works on a turn: Stop is offered.
    public var working: Bool
    public var question: String?
    public var options: [Option]?
    /// The number of the option that takes an answer in the person's own words (`answer`); absent when the question has
    /// none, cmds cannot type there (several questions, a multiple choice, agy), or from an older Mac.
    public var ownAnswer: Int?

    public struct Option: Codable, Equatable, Sendable {
        public var number: Int
        public var label: String

        public init(number: Int, label: String) {
            self.number = number
            self.label = label
        }
    }

    public init(agent: String, state: String, working: Bool, question: String? = nil, options: [Option]? = nil,
                ownAnswer: Int? = nil) {
        self.agent = agent
        self.state = state
        self.working = working
        self.question = question
        self.options = options
        self.ownAnswer = ownAnswer
    }

    public var canSend: Bool { state == "ready" }

    /// Proof that `question` is no longer asked: the agent is at its prompt, or asks something else. Not a state that
    /// may pass with the question still there (the Mac's terminal scrolled back, another program in front for a moment).
    public func isPast(question: String?) -> Bool {
        state == "ready" || state == "question" && self.question != question
    }
}

public enum SyncChat {
    /// Items per page sent to the phone.
    public static let pageSize = 200
    /// UTF-8 bytes of the items of one `chat` at most (a quarter of the frame limit, room for JSON escapes, and quick
    /// over Bluetooth): a page
    /// of long items has fewer.
    public static let pageBytes = 256 * 1024
    /// Characters kept of a tool's result and of a command's output (the chat shows them folded).
    public static let resultLimit = 2_000
    /// Characters kept of a prompt, reply or note.
    public static let textLimit = 24_000
    /// A message from the phone at most (as `input`).
    public static let maxMessageBytes = 16 * 1024

    /// The item as sent.
    public static func item(_ item: ChatTranscript.Item, time: Date?) -> SyncChatItem {
        switch item {
        case .prompt(let text, let images):
            SyncChatItem(kind: "prompt", text: cut(text, textLimit), images: images > 0 ? images : nil, time: time)
        case .reply(let text):
            SyncChatItem(kind: "reply", text: cut(text, textLimit), time: time)
        case .tool(let call):
            SyncChatItem(kind: "tool", name: call.name, summary: cut(call.summary, 300),
                         result: call.result.map { OutputCut.keepingEnds($0, resultLimit) }, failed: call.failed ? true : nil,
                         added: call.diff?.added, removed: call.diff?.removed, time: time)
        case .command(let name, let output):
            SyncChatItem(kind: "command", text: OutputCut.keepingEnds(output, resultLimit), name: name, time: time)
        case .compacted(let summary):
            SyncChatItem(kind: "compacted", text: cut(summary, textLimit), time: time)
        case .interrupted:
            SyncChatItem(kind: "interrupted", time: time)
        case .notice(let text):
            SyncChatItem(kind: "notice", text: cut(text, textLimit), time: time)
        case .images(let images):
            SyncChatItem(kind: "images", images: images.count, time: time)
        case .thinking(let text):
            SyncChatItem(kind: "thinking", text: cut(text, resultLimit), time: time)
        }
    }

    /// The page of `items` that ends before `end`: up to `pageSize` items, fewer when they would pass `pageBytes`
    /// (at least one). Returns the index of its first item.
    public static func page(_ items: [SyncChatItem], end: Int) -> Int {
        let end = min(max(0, end), items.count)
        var start = end, bytes = 0
        while start > 0, end - start < pageSize {
            let size = byteSize(items[start - 1])
            if start < end, bytes + size > pageBytes { break }
            bytes += size
            start -= 1
        }
        return start
    }

    /// About how many bytes the item takes as JSON.
    static func byteSize(_ item: SyncChatItem) -> Int {
        64 + [item.text, item.name, item.summary, item.result].reduce(0) { $0 + ($1?.utf8.count ?? 0) }
    }

    /// Where `new` starts to differ from `old` (both from the same index): items from there on are sent again.
    public static func firstChange(_ old: [SyncChatItem], _ new: [SyncChatItem]) -> Int? {
        let common = min(old.count, new.count)
        if let index = (0..<common).first(where: { old[$0] != new[$0] }) { return index }
        return old.count == new.count ? nil : common
    }

    private static func cut(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "…"
    }
}
