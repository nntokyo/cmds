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

    /// A reply that ended as the model meant (the server's last line came: its count, 0 when it gave none).
    public var isComplete: Bool { role == .assistant && ending == nil && replyTokens != nil }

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

    /// A reply still open when the conversation was kept (cmds quit, or the chat closed, while it was written): stopped
    /// where it was.
    public mutating func markUnfinishedStopped() {
        for index in messages.indices where messages[index].role == .assistant
            && messages[index].ending == nil && messages[index].replyTokens == nil {
            messages[index].ending = .stopped
        }
    }

    /// At most `LocalChatStore.keptMessages`: the oldest go first.
    public mutating func append(_ message: LocalChatMessage) {
        messages.append(message)
        trim()
    }

    public mutating func trim(to limit: Int = LocalChatStore.keptMessages) {
        if messages.count > limit { messages.removeFirst(messages.count - limit) }
    }

    /// What goes to the model for the next reply: the conversation so far as the model saw it.
    /// - A reply that failed (with or without text before the failure) is left out together with the message it
    ///   answered: the model never finished an answer to it, and you write it again if you still want one.
    /// - A reply cut by Stop goes as far as it came. Stopped before any text, it is left out but the message it
    ///   answered stays (you stopped it, the model was given it): two of yours then go in a row, as written.
    /// - The last `limit` messages only (Ollama cuts a long prompt to its context anyway), starting at one of yours.
    public func requestMessages(limit: Int = LocalChatStore.sentMessages) -> [OllamaMessage] {
        var kept: [LocalChatMessage] = []
        for message in messages {
            if message.role == .assistant, message.ending == .failed {
                if kept.last?.role == .user { kept.removeLast() }
                continue
            }
            if message.role == .assistant, message.content.isEmpty { continue }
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
    /// A file larger than this is not read; one written is kept under it (the oldest messages go first).
    static let readLimit = 8 * 1024 * 1024
    static let writeLimit = 4 * 1024 * 1024
    /// A message longer than this is kept cut to it (a model that never stops writing).
    public static let messageLimit = 400_000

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

    /// The conversation kept for `model` on `endpoint`, or a new one. A file that is there but cannot be taken (too
    /// large, not JSON, a newer version's, another conversation's) is moved aside as `<name>.unreadable` first, so the
    /// next save does not write over it.
    public static func load(endpoint: String, model: String,
                            supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> LocalChatConversation {
        let empty = LocalChatConversation(endpoint: endpoint, model: model)
        let file = url(endpoint: endpoint, model: model, supportDirectory: supportDirectory)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int else { return empty }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard size <= readLimit, let data = try? Data(contentsOf: file),
              var conversation = try? decoder.decode(LocalChatConversation.self, from: data),
              conversation.version <= LocalChatConversation.currentVersion,
              conversation.endpoint == endpoint, conversation.model == model else {
            setAside(file)
            return empty
        }
        conversation.trim()
        return conversation
    }

    /// `file` renamed to `<name>.unreadable` (with a number when one is there already).
    static func setAside(_ file: URL) {
        var target = file.appendingPathExtension("unreadable")
        var number = 2
        while FileManager.default.fileExists(atPath: target.path), number < 100 {
            target = file.appendingPathExtension("\(number).unreadable")
            number += 1
        }
        try? FileManager.default.moveItem(at: file, to: target)
    }

    /// What is written for `conversation`: each message cut to `messageLimit`, then the oldest dropped until it is
    /// under `writeLimit`.
    static func encoded(_ conversation: LocalChatConversation) throws -> Data {
        var kept = conversation
        kept.trim()
        for index in kept.messages.indices where kept.messages[index].content.count > messageLimit {
            kept.messages[index].content = String(kept.messages[index].content.prefix(messageLimit))
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(kept)
        while data.count > writeLimit, kept.messages.count > 1 {
            // A quarter of what is over goes at once (at least one message).
            let over = Double(data.count - writeLimit) / Double(data.count)
            kept.messages.removeFirst(max(1, min(kept.messages.count - 1, Int(Double(kept.messages.count) * over) + 1)))
            data = try encoder.encode(kept)
        }
        return data
    }

    public enum SaveError: Error, LocalizedError {
        /// The folder or the file could not be made yours alone.
        case permissions(String)

        public var errorDescription: String? {
            switch self {
            case .permissions(let path): "could not limit \(path) to you"
            }
        }
    }

    /// Writes it (at most `keptMessages`, under `writeLimit`); an empty conversation removes the file. The folder is
    /// made yours alone (0700) on every write, and the file is written 0600 from the start: a new file with those
    /// permissions, renamed over the old one.
    public static func save(_ conversation: LocalChatConversation,
                            supportDirectory: URL = CmdsEnv.supportDirectoryURL()) throws {
        let file = url(endpoint: conversation.endpoint, model: conversation.model, supportDirectory: supportDirectory)
        if conversation.messages.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let data = try encoded(conversation)
        let folder = folder(supportDirectory: supportDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch {
            throw SaveError.permissions(folder.path)
        }
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
        }
        let mode = (try? FileManager.default.attributesOfItem(atPath: temporary.path))?[.posixPermissions] as? Int
        guard mode == 0o600 else {
            try? FileManager.default.removeItem(at: temporary)
            throw SaveError.permissions(temporary.path)
        }
        guard rename(temporary.path, file.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
