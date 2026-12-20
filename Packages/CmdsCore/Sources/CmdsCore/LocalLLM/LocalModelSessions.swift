import Foundation

/// The agent sessions that ran on a local model (#1121, `ollama launch`): never remembered, offered, listed or
/// continued by a schedule, since a resume (`claude --resume`, `codex resume`) would run on an account instead. Kept in
/// `local-model-sessions.json` in the support folder (the newest `limit` ids), so this holds across restarts.
public struct LocalModelSessions: Codable, Equatable, Sendable {
    public static let fileName = "local-model-sessions.json"
    public static let limit = 200

    /// Oldest first.
    public private(set) var ids: [String]

    public init(ids: [String] = []) {
        self.ids = Array(ids.suffix(Self.limit))
    }

    public func contains(_ id: String) -> Bool { ids.contains(id) }

    /// Adds `id` (an empty one is ignored); the oldest ids go past `limit`. True when it changed.
    @discardableResult
    public mutating func insert(_ id: String) -> Bool {
        guard !id.isEmpty, !ids.contains(id) else { return false }
        ids.append(id)
        if ids.count > Self.limit { ids.removeFirst(ids.count - Self.limit) }
        return true
    }

    public static func url(supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> URL {
        supportDirectory.appendingPathComponent(fileName)
    }

    /// Empty when the file is missing or unreadable.
    public static func load(from url: URL) -> LocalModelSessions {
        guard let data = try? Data(contentsOf: url),
              let read = try? JSONDecoder().decode(LocalModelSessions.self, from: data) else { return LocalModelSessions() }
        return LocalModelSessions(ids: read.ids)
    }

    public func save(to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
