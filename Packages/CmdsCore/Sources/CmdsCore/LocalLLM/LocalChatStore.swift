import CryptoKit
import Foundation

/// One message of a conversation with a local model in the console's chat (#1121).
public struct LocalChatMessage: Codable, Equatable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
    }

    /// How a reply ended (nil for your messages, and for a reply that ended as the model meant).
    public enum Ending: String, Codable, Sendable {
        /// Stop was pressed: the reply is cut where it was.
        case stopped
        /// The server failed (`error` says how): the text is what came before.
        case failed
    }

    public var id: UUID
    public var role: Role
    public var content: String
    public var date: Date
    public var ending: Ending?
    /// Why the reply failed, as the server or the connection said it.
    public var error: String?
    /// Reply tokens and tokens a second, as the server gave them at the end.
    public var replyTokens: Int?
    public var tokensPerSecond: Double?
    /// The model read only the end of the conversation (`OllamaChatStats.promptCut`).
    public var promptCut: Bool?

    public init(id: UUID = UUID(), role: Role, content: String, date: Date = Date(), ending: Ending? = nil,
                error: String? = nil, replyTokens: Int? = nil, tokensPerSecond: Double? = nil, promptCut: Bool? = nil) {
        self.id = id
        self.role = role
        self.content = content
        self.date = date
        self.ending = ending
        self.error = error
        self.replyTokens = replyTokens
        self.tokensPerSecond = tokensPerSecond
        self.promptCut = promptCut
    }
}

/// A conversation with one model on one server, as kept in the support folder.
public struct LocalChatConversation: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    /// The server's address (`OllamaEndpoint.url`), the model's name.
    public var endpoint: String
    public var model: String
    public var messages: [LocalChatMessage]

    public init(endpoint: String, model: String, messages: [LocalChatMessage] = []) {
        version = Self.currentVersion
        self.endpoint = endpoint
        self.model = model
        self.messages = messages
    }

    /// At most `LocalChatStore.keptMessages`: the oldest go first.
    public mutating func append(_ message: LocalChatMessage) {
        messages.append(message)
        trim()
    }

    public mutating func trim(to limit: Int = LocalChatStore.keptMessages) {
        if messages.count > limit { messages.removeFirst(messages.count - limit) }
    }

    /// What goes to the model for the next reply: the conversation so far as the model saw it. Replies that failed
    /// before any text are left out, and so is the message they answered when nothing else answered it (the model
    /// never replied to it, so a new attempt does not send it twice); a reply cut by Stop goes as far as it came. The
    /// last `limit` messages only (Ollama cuts a long prompt to its context anyway), starting at one of yours.
    public func requestMessages(limit: Int = LocalChatStore.sentMessages) -> [OllamaMessage] {
        var kept: [LocalChatMessage] = []
        for message in messages {
            if message.role == .assistant, message.content.isEmpty {
                // Nothing came back: the message it answered goes too, unless it is the last one (being sent now).
                if kept.last?.role == .user { kept.removeLast() }
                continue
            }
            if message.role == .user, kept.last?.role == .user {
                // Two of yours in a row (the first never answered): the earlier is dropped.
                kept.removeLast()
            }
            kept.append(message)
        }
        var tail = Array(kept.suffix(limit))
        while let first = tail.first, first.role != .user { tail.removeFirst() }
        return tail.map { OllamaMessage(role: $0.role == .user ? .user : .assistant, content: $0.content) }
    }
}

/// The console's conversations with local models (#1121), one JSON file per server and model in the support folder's
/// `local-chats` (written atomically, readable only by you). They stay on this Mac: nothing in them is sent anywhere
/// but to the model's own server when you write to it.
public enum LocalChatStore {
    /// Messages kept per conversation.
    public static let keptMessages = 200
    /// Messages sent to the model with a new one (the newest).
    public static let sentMessages = 60
    /// A file larger than this is not read (it was not written by cmds).
    static let readLimit = 8 * 1024 * 1024

    public static func folder(supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> URL {
        supportDirectory.appendingPathComponent("local-chats", isDirectory: true)
    }

    /// The file of `model` on `endpoint`: named by a hash of both, so neither a model's name nor an address shows in
    /// it, and two servers' models of one name stay apart.
    public static func url(endpoint: String, model: String, supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> URL {
        let digest = SHA256.hash(data: Data("\(endpoint)\n\(model)".utf8))
        let name = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return folder(supportDirectory: supportDirectory).appendingPathComponent("\(name).json")
    }

    /// The conversation kept for `model` on `endpoint`, or a new one (also when the file is someone else's: another
    /// server or model, a newer version, unreadable).
    public static func load(endpoint: String, model: String,
                            supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> LocalChatConversation {
        let empty = LocalChatConversation(endpoint: endpoint, model: model)
        let file = url(endpoint: endpoint, model: model, supportDirectory: supportDirectory)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size <= readLimit,
              let data = try? Data(contentsOf: file) else { return empty }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var conversation = try? decoder.decode(LocalChatConversation.self, from: data),
              conversation.version <= LocalChatConversation.currentVersion,
              conversation.endpoint == endpoint, conversation.model == model else { return empty }
        conversation.trim()
        return conversation
    }

    /// Writes it (at most `keptMessages`); an empty conversation removes the file.
    public static func save(_ conversation: LocalChatConversation,
                            supportDirectory: URL = CmdsEnv.supportDirectoryURL()) throws {
        let file = url(endpoint: conversation.endpoint, model: conversation.model, supportDirectory: supportDirectory)
        if conversation.messages.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        var kept = conversation
        kept.trim()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(kept)
        let folder = folder(supportDirectory: supportDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
