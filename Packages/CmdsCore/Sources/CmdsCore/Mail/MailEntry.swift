import Foundation

/// A mail in a list (#1444), from its header.
public struct MailEntry: Codable, Equatable, Identifiable, Sendable {
    public var uid: UInt32
    public var from: MailAddress?
    public var to: [MailAddress]
    public var cc: [MailAddress]
    /// So many more were named: a list is kept short.
    public var moreTo = 0, moreCc = 0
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

    private static func shown(_ header: String?) -> ([MailAddress], Int) {
        let all = MailAddress.list(header ?? "")
        return (Array(all.prefix(20)), max(0, all.count - 20))
    }

    /// nil: not what a question for headers brings.
    public init?(_ fetched: MailFetched) {
        guard let uid = fetched.uid, let data = fetched.sections["HEADER"] else { return nil }
        let headers = MailHeaders(data)
        self.uid = uid
        from = MailAddress.list(headers["From"] ?? headers["Sender"] ?? "").first
        (to, moreTo) = Self.shown(headers["To"])
        (cc, moreCc) = Self.shown(headers["Cc"])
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
    /// Where its numbers hold. What a person does with it goes there or nowhere: by the time they press, the pane may show another folder,
    /// account or numbering, in which the same number is another mail (docs/internals/architecture.md, "Mail panes").
    public var place: MailBox.Place?

    public var last: MailEntry { entries[entries.count - 1] }
    /// Of its first mail: it stays when an answer comes. With its place: a menu that is open while the list changes must not get the actions
    /// of the mail with the same number in another folder.
    public var id: ID { ID(place: place, uid: entries[0].uid) }

    public struct ID: Hashable, Sendable {
        var place: MailBox.Place?
        public var uid: UInt32
    }

    /// Whether the pane still shows the place this was drawn from.
    public func isIn(_ shown: MailBox.Place?) -> Bool { place != nil && place == shown }

    /// As the server marked it. Of an answer to a search, which no list renews.
    public mutating func mark(_ flag: String, _ on: Bool, of uids: Set<UInt32>) {
        for index in entries.indices where uids.contains(entries[index].uid) {
            switch flag.lowercased() {
            case "\\seen": entries[index].isUnread = !on
            case "\\flagged": entries[index].isFlagged = on
            default: break
            }
        }
    }
    public var isUnread: Bool { entries.contains(where: \.isUnread) }
    public var isFlagged: Bool { entries.contains(where: \.isFlagged) }

    /// Newest first. By the ids the mails name, not by their subject: "Invoice" from two people is not one conversation.
    ///
    /// Each mail joins one conversation at most, that of the nearest mail it answers: what a stranger names in one mail must not make one
    /// of many, which then go to the Trash together.
    public static func group(_ entries: [MailEntry], in place: MailBox.Place? = nil) -> [MailConversation] {
        var parent = Array(entries.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }
        var named: [String: Int] = [:]
        for (index, entry) in entries.enumerated() { if let id = entry.messageID, named[id] == nil { named[id] = index } }
        // The mails that answer one that is not here, by the first they name: how the conversation began.
        var gone: [String: Int] = [:]
        for (index, entry) in entries.enumerated() {
            if let near = entry.answers.reversed().lazy.compactMap({ named[$0] }).first(where: { $0 != index }) {
                parent[root(index)] = root(near)
            } else if let first = entry.answers.first {
                if let other = gone[first] { parent[root(index)] = root(other) } else { gone[first] = index }
            }
        }
        return Dictionary(grouping: entries.indices, by: root).values.map { group in
            MailConversation(entries: group.map { entries[$0] }.sorted { ($0.date, $0.uid) < ($1.date, $1.uid) }, place: place)
        }.sorted { ($0.last.date, $0.last.uid) > ($1.last.date, $1.last.uid) }
    }
}

extension MailConversation {
    /// One mail by itself, as in an answer of the server's search.
    public init(_ mail: MailEntry, in place: MailBox.Place?) { self.init(entries: [mail], place: place) }
}
