import CmdsCore
import Foundation
import Observation

/// A pane's agent conversation on the phone (`SyncFeature.chat`, #593): the items the Mac sent (`chat`), paged as on
/// the Mac, and its message box. One pane is followed at a time; the Mac sends its changes until another one is opened
/// or it is closed (docs/internals/sync-protocol.md "Chat").
@MainActor
@Observable
final class ChatStore {
    struct Chat: Equatable {
        var session = ""
        /// Index of `items[0]` in the conversation.
        var start = 0
        var total = 0
        var items: [SyncChatItem] = []
        var composer: SyncChatComposer?
        /// The first page came.
        var loaded = false
        var loadingEarlier = false
    }

    /// A `chatAction` sent and not answered yet: the pane's message box waits.
    struct Pending: Equatable {
        var action: SyncChatAction
        var paneID: String
        /// `send`, `answer`: the text, put back into its box if it did not reach the agent.
        var text: String?
        /// The box the text came from (a key of `drafts`).
        var box: String
        /// The same message, sent before and given up, has arrived meanwhile: a refusal of this one is no matter.
        var sentBefore = false
    }

    /// What the pane's chat tells once (an alert), then forgets.
    enum Notice: Equatable {
        /// The Mac did not do the action.
        case refused(SyncChatRefusal, answer: Bool = false)
        /// An own answer came too late: its question is gone, and with it the box. The text, to copy (#1282).
        case answerTooLate(String)
        /// The connection dropped before the Mac answered: it may or may not have been done (#1028); `putBack`: a
        /// message went back into the box.
        case connectionLost(putBack: Bool)
        /// The Mac is connected and did not answer the action `id` in `answerTime` (#1281); `putBack` as above.
        case noAnswer(id: String, putBack: Bool, answer: Bool = false)
        /// The answer to a message given up came after all: it was sent, and what is in the box now is something else.
        case sentAfterAll(answer: Bool = false)
    }

    private(set) var chats: [String: Chat] = [:]
    /// The pane whose chat is open (followed): asked for again after a reconnect.
    private(set) var followed: String?
    /// `chatAction`s sent and not answered yet, by id.
    private(set) var pending: [String: Pending] = [:]
    /// Those given up after `answerTime`: a late answer still counts, so a message is not sent twice (#1281).
    private var givenUp: [String: Pending] = [:]
    /// How long the message box waits for the Mac's answer. The Mac answers a message once the agent has taken it, a few
    /// seconds at most. Shorter with `-mockSilentChat`, whose Mac answers late.
    static let answerTime: Duration = ProcessInfo.processInfo.arguments.contains("-mockSilentChat") ? .seconds(2) : .seconds(30)
    /// When a piece of a file last came: the Mac's answers wait behind those on a slow connection.
    @ObservationIgnored var lastFilePiece: ContinuousClock.Instant?
    /// Per pane, so a result never lands in another pane's chat (#1028).
    var notices: [String: Notice] = [:]
    /// Each pane's message box, by pane, and the boxes for an own answer to a question (`answerBox`): kept while the
    /// person looks at the terminal or another pane (#1028).
    var drafts: [String: String] = [:]
    /// Panes shown as a chat rather than the terminal (the pane's Chat / Terminal choice).
    var showsChat: Set<String> = []

    /// The box for an own answer to `question` (#1282): apart from the message box, and from another question's.
    static func answerBox(_ paneID: String, question: String?) -> String { paneID + "\u{1F}" + (question ?? "") }
    /// The pane a box of `drafts` is in.
    private static func pane(ofBox box: String) -> String { String(box.prefix { $0 != "\u{1F}" }) }

    func open(_ paneID: String) -> ClientMessage? {
        followed = paneID
        if chats[paneID] == nil { chats[paneID] = Chat() }
        return .requestChat(.init(paneID: paneID))
    }

    func close(_ paneID: String) -> ClientMessage? {
        guard followed == paneID else { return nil }
        followed = nil
        return .requestChat(.init(paneID: paneID, follow: false))
    }

    /// The page before the first item shown.
    func earlier(_ paneID: String) -> ClientMessage? {
        guard followed == paneID, var chat = chats[paneID], chat.loaded, chat.start > 0, !chat.loadingEarlier else { return nil }
        chat.loadingEarlier = true
        chats[paneID] = chat
        return .requestChat(.init(paneID: paneID, before: chat.start))
    }

    func action(_ action: SyncChatAction, paneID: String, text: String? = nil,
                option: SyncChatComposer.Option? = nil, question: String? = nil) -> ClientMessage {
        let id = UUID().uuidString
        pending[id] = Pending(action: action, paneID: paneID, text: text,
                              box: action == .answer ? Self.answerBox(paneID, question: question) : paneID)
        Task { [weak self] in
            var deadline = ContinuousClock.now + Self.answerTime
            while true {
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard let self, self.pending[id] != nil else { return }
                let now = ContinuousClock.now
                if now - deadline > .seconds(2) {
                    // The app was suspended meanwhile: the answer may be waiting to be read.
                    deadline = now + .seconds(5)
                } else if let piece = self.lastFilePiece, piece + Self.answerTime > now {
                    deadline = piece + Self.answerTime
                } else {
                    return self.giveUp(id)
                }
            }
        }
        return .chatAction(.init(id: id, paneID: paneID, action: action, text: text, number: option?.number,
                                 label: option?.label, question: question))
    }

    /// The pane's box waits for the Mac's answer (another pane's does not hold it up).
    func isWaiting(_ paneID: String) -> Bool { pending.values.contains { $0.paneID == paneID } }

    func receive(_ message: ServerMessage.Chat) {
        var chat = chats[message.paneID] ?? Chat()
        if message.reset == true || message.session != chat.session || !chat.loaded {
            chat = Chat(session: message.session, start: message.start, total: message.total, items: message.items,
                        composer: message.composer, loaded: true)
        } else if message.composer == nil, message.start < chat.start {
            // An earlier page: in front of what is here.
            let joined = message.start + message.items.count
            chat.items = message.items + chat.items.dropFirst(max(0, joined - chat.start))
            chat.start = message.start
            chat.loadingEarlier = false
        } else {
            // Changes from `start` on.
            let keep = max(0, min(chat.items.count, message.start - chat.start))
            chat.items = Array(chat.items.prefix(keep)) + message.items
            if let composer = message.composer { chat.composer = composer }
        }
        chat.total = message.total
        chats[message.paneID] = chat
        if message.composer != nil { dropAnswers(in: message.paneID, composer: chat.composer) }
    }

    /// Own answers typed for a question that is certainly over go, unless their fate is still open.
    private func dropAnswers(in paneID: String, composer: SyncChatComposer?) {
        guard let composer else { return }
        let open = Set((Array(pending.values) + Array(givenUp.values)).map(\.box))
        let gone = drafts.keys.filter { box in
            box != paneID && Self.pane(ofBox: box) == paneID && !open.contains(box)
                && composer.isPast(question: String(box.dropFirst(paneID.count + 1)))
        }
        for box in gone { drafts[box] = nil }
    }

    /// No answer came: the box is free again and says so, with the message back in it.
    private func giveUp(_ id: String) {
        guard var sent = pending.removeValue(forKey: id) else { return }
        notices[sent.paneID] = .noAnswer(id: id, putBack: isBack(sent), answer: sent.action == .answer)
        // The same text typed again meanwhile is the person's next message: a late answer leaves it there.
        if let text = sent.text, !putBack(text, in: sent.box) { sent.text = nil }
        givenUp[id] = sent
    }

    func receive(_ result: ServerMessage.ChatActionResult) {
        if let late = givenUp.removeValue(forKey: result.id), result.ok || result.refusal == .unsent {
            // It did arrive: its text leaves the box again (other text stays), and nothing is left to tell.
            let draft = drafts[late.box] ?? ""
            var rest = draft
            if let text = late.text {
                if draft == text {
                    rest = ""
                } else if draft.hasPrefix(text + "\n") || late.action == .answer && draft.hasPrefix(text + " ") {
                    rest = String(draft.dropFirst(text.count + 1))
                } else if draft.hasSuffix("\n" + text) {
                    rest = String(draft.dropLast(text.count + 1))
                }
                drafts[late.box] = rest
            }
            // Sent again meanwhile: once is enough, so that one no longer comes back to the box.
            if let text = late.text {
                for (id, again) in pending where again.box == late.box && again.text == text {
                    pending[id]?.text = nil
                    pending[id]?.sentBefore = true
                }
            }
            if !result.ok {
                tell(.refused(.unsent, answer: late.action == .answer), in: late.paneID)
            } else if late.action == .send || late.action == .answer, rest == draft, !draft.isEmpty {
                // The box has something else: changed, typed since (also the same text again), or a later message that
                // came back.
                tell(.sentAfterAll(answer: late.action == .answer), in: late.paneID)
            } else if late.action == .send || late.action == .answer, rest.isEmpty {
                // Also a second try with the same text the Mac refused meanwhile.
                notices[late.paneID] = nil
            } else if case .noAnswer(result.id, _, _)? = notices[late.paneID] {
                notices[late.paneID] = nil
            }
            return
        }
        guard let sent = pending.removeValue(forKey: result.id), !result.ok else { return }
        if sent.sentBefore, result.refusal != .unsent { return }
        if sent.action == .answer, result.refusal != .unsent, let text = sent.text, !isBack(sent) || result.refusal == .questionChanged {
            // Also in its box: the Mac says so for a question it cannot answer just now, which may still be asked.
            putBack(text, in: sent.box)
            notices[sent.paneID] = .answerTooLate(text)
            return
        }
        notices[sent.paneID] = .refused(result.refusal ?? .other, answer: sent.action == .answer)
        // Text that never reached the agent's input goes back to its pane's box; text left unsent there stays there.
        if result.refusal != .unsent, let text = sent.text { putBack(text, in: sent.box) }
    }

    /// Tells `notice`; an alert on screen goes first, as one that is up may keep its old words.
    private func tell(_ notice: Notice, in paneID: String) {
        guard notices[paneID] != nil else { return notices[paneID] = notice }
        notices[paneID] = nil
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, self.notices[paneID] == nil else { return }
            // Its box was emptied meanwhile (that message arrived too, or was sent): nothing left to warn about.
            if notice == .sentAfterAll(), (self.drafts[paneID] ?? "").isEmpty { return }
            self.notices[paneID] = notice
        }
    }

    /// In front of what was typed since (nothing is written over). False when the box has just that text already.
    @discardableResult
    private func putBack(_ text: String, in box: String) -> Bool {
        let draft = drafts[box] ?? ""
        if draft == text { return false }
        // An own answer is one line.
        drafts[box] = draft.isEmpty ? text : text + (box == Self.pane(ofBox: box) ? "\n" : " ") + draft
        return true
    }

    /// The text of `sent` is seen in its box again: an own answer only while its question is asked.
    private func isBack(_ sent: Pending) -> Bool {
        guard sent.text != nil, sent.action == .answer else { return sent.text != nil }
        guard let composer = chats[sent.paneID]?.composer, composer.ownAnswer != nil else { return false }
        return Self.answerBox(sent.paneID, question: composer.question) == sent.box
    }

    /// The Mac answered a request with an error (errors carry no request id): Show Earlier may be asked again
    /// instead of loading for good (the Mac refuses it while it follows no chat, e.g. right after it restarted one).
    func requestFailed() {
        for key in chats.keys where chats[key]?.loadingEarlier == true { chats[key]?.loadingEarlier = false }
    }

    /// A new connection: open chats are asked for again (the Mac follows none yet).
    /// Actions not answered may or may not have been done: their panes say so, and a message goes back to its box.
    func reconnected() -> ClientMessage? {
        for sent in pending.values {
            // Whether an answer's question is still asked shows only with the first page: not promised.
            notices[sent.paneID] = .connectionLost(putBack: sent.text != nil && sent.action != .answer)
            if let text = sent.text { putBack(text, in: sent.box) }
        }
        pending.removeAll()
        givenUp.removeAll()  // the Mac answers on the connection the action came on
        for key in chats.keys { chats[key]?.loaded = false; chats[key]?.loadingEarlier = false }
        return followed.map { .requestChat(.init(paneID: $0)) }
    }

    func retain(paneIDs: Set<String>) {
        chats = chats.filter { paneIDs.contains($0.key) }
        drafts = drafts.filter { paneIDs.contains(Self.pane(ofBox: $0.key)) }
        notices = notices.filter { paneIDs.contains($0.key) }
        showsChat = showsChat.intersection(paneIDs)
        pending = pending.filter { paneIDs.contains($0.value.paneID) }
        givenUp = givenUp.filter { paneIDs.contains($0.value.paneID) }
        if let followed, !paneIDs.contains(followed) { self.followed = nil }
    }
}
