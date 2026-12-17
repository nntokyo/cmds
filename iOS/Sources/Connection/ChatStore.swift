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

    private(set) var chats: [String: Chat] = [:]
    /// The pane whose chat is open (followed): asked for again after a reconnect.
    private(set) var followed: String?
    /// `chatAction`s sent and not answered yet, by id: the message box waits.
    private(set) var pending: [String: SyncChatAction] = [:]
    /// The last action the Mac did not do, shown once by the chat (nil once shown).
    var refusal: SyncChatRefusal?
    /// The text of a send the Mac refused, put back into the message box.
    var unsentText: String?
    private var sentTexts: [String: String] = [:]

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
        pending[id] = action
        if let text { sentTexts[id] = text }
        return .chatAction(.init(id: id, paneID: paneID, action: action, text: text, number: option?.number,
                                 label: option?.label, question: question))
    }

    var isWaiting: Bool { !pending.isEmpty }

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
    }

    func receive(_ result: ServerMessage.ChatActionResult) {
        pending.removeValue(forKey: result.id)
        let text = sentTexts.removeValue(forKey: result.id)
        if !result.ok {
            refusal = result.refusal ?? .other
            // Text that never reached the agent's input goes back to the box; text left unsent there stays there.
            if result.refusal != .unsent, let text { unsentText = text }
        }
    }

    /// The Mac answered a request with an error (errors carry no request id): Show Earlier may be asked again
    /// instead of loading for good (the Mac refuses it while it follows no chat, e.g. right after it restarted one).
    func requestFailed() {
        for key in chats.keys where chats[key]?.loadingEarlier == true { chats[key]?.loadingEarlier = false }
    }

    /// A new connection: open chats are asked for again (the Mac follows none yet).
    func reconnected() -> ClientMessage? {
        pending.removeAll()
        sentTexts.removeAll()
        for key in chats.keys { chats[key]?.loaded = false; chats[key]?.loadingEarlier = false }
        return followed.map { .requestChat(.init(paneID: $0)) }
    }

    func retain(paneIDs: Set<String>) {
        chats = chats.filter { paneIDs.contains($0.key) }
        if let followed, !paneIDs.contains(followed) { self.followed = nil }
    }
}
