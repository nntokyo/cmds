import Foundation

/// A mail in a list (#1444), from its header.
public struct MailEntry: Codable, Equatable, Identifiable, Sendable {
    public var uid: UInt32
    public var from: MailAddress?
    public var to: [MailAddress]
    public var subject: String
    /// When it came; without that, what the sender says.
    public var date: Date
    public var isUnread: Bool
    public var isFlagged: Bool
    public var isAnswered: Bool
    public var size: Int
    /// Likely: the header only says that there are more parts than texts.
    public var hasAttachment: Bool
    var messageID: String?
    /// The mails it answers.
    var answers: [String]

    public var id: UInt32 { uid }

    /// nil: not what a question for headers brings.
    public init?(_ fetched: MailFetched) {
        guard let uid = fetched.uid, let data = fetched.sections["HEADER"] else { return nil }
        let headers = MailHeaders(data)
        self.uid = uid
        from = MailAddress.list(headers["From"] ?? headers["Sender"] ?? "").first
        to = Array(MailAddress.list(headers["To"] ?? "").prefix(20))
        subject = headers.text("Subject") ?? ""
        date = fetched.received ?? headers["Date"].flatMap(MailMessage.date) ?? .distantPast
        size = fetched.size ?? data.count
        hasAttachment = MailParameters(headers["Content-Type"] ?? "").value == "multipart/mixed"
        messageID = Self.ids(headers["Message-ID"]).first
        answers = Self.ids(headers["References"]) + Self.ids(headers["In-Reply-To"])
        isUnread = false
        isFlagged = false
        isAnswered = false
        take(fetched.flags ?? [])
    }

    public mutating func take(_ flags: Set<String>) {
        let flags = Set(flags.map { $0.lowercased() })
        isUnread = !flags.contains("\\seen")
        isFlagged = flags.contains("\\flagged")
        isAnswered = flags.contains("\\answered")
    }

    /// `<a@b> <c@d>`; at most the last hundred of a long chain.
    private static func ids(_ value: String?) -> [String] {
        (value ?? "").split(separator: "<").dropFirst(value?.hasPrefix("<") == true ? 0 : 1).suffix(100).compactMap { piece in
            piece.firstIndex(of: ">").map { String(piece[..<$0]) }
        }.filter { !$0.isEmpty }
    }
}

/// Mails that answer each other.
public struct MailConversation: Equatable, Identifiable, Sendable {
    /// Oldest first; never empty.
    public var entries: [MailEntry]

    public var last: MailEntry { entries[entries.count - 1] }
    /// Of its first mail: it stays when an answer comes.
    public var id: UInt32 { entries[0].uid }
    public var isUnread: Bool { entries.contains(where: \.isUnread) }
    public var isFlagged: Bool { entries.contains(where: \.isFlagged) }

    /// Newest first. By the ids the mails name, not by their subject: "Invoice" from two people is not one conversation.
    public static func group(_ entries: [MailEntry]) -> [MailConversation] {
        // Each id leads to the group of the first entry that has or names it.
        var parent = Array(entries.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }
        var owner: [String: Int] = [:]
        for (index, entry) in entries.enumerated() {
            for id in [entry.messageID].compactMap({ $0 }) + entry.answers {
                if let other = owner[id] { parent[root(index)] = root(other) } else { owner[id] = index }
            }
        }
        return Dictionary(grouping: entries.indices, by: root).values.map { group in
            MailConversation(entries: group.map { entries[$0] }.sorted { ($0.date, $0.uid) < ($1.date, $1.uid) })
        }.sorted { ($0.last.date, $0.last.uid) > ($1.last.date, $1.last.uid) }
    }
}
