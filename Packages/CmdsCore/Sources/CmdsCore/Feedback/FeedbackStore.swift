import Foundation

/// One feedback of this Mac: a draft until it was sent (`feedback.json`).
public struct FeedbackItem: Codable, Equatable, Identifiable, Sendable {
    public enum State: Codable, Equatable, Sendable {
        /// Being written, or sending failed before anything could arrive.
        case draft
        /// Sending began and nothing is known of its end: it may have arrived. Looked for before it is sent again.
        case unsure
        /// The browser was opened with it; the person sends it there.
        case inBrowser
        case sent(number: Int, url: String)
    }

    /// Also in the text sent.
    public var id: String
    public var kind: Feedback.Kind
    public var text: String
    /// nil: made from the text.
    public var title: String?
    public var leftOut: Set<Feedback.Fact>
    /// The issue it is a comment on; nil: an issue of its own.
    public var commentOn: Int?
    public var state: State
    public var changedAt: Date
    /// When it first went out: a list that does not go back so far does not tell that it is missing.
    public var sentAt: Date?

    public init(id: String = Feedback.newReference(), kind: Feedback.Kind = .broken, text: String = "", title: String? = nil,
                leftOut: Set<Feedback.Fact> = [], commentOn: Int? = nil, state: State = .draft, changedAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.text = text
        self.title = title
        self.leftOut = leftOut
        self.commentOn = commentOn
        self.state = state
        self.changedAt = changedAt
    }

    public var shownTitle: String {
        let own = Feedback.shortTitle(title ?? "")
        return own.isEmpty ? Feedback.title(from: text) : own
    }

    /// Nothing of it may be changed: it may be on GitHub as it is, and is looked for where it went.
    public var isLocked: Bool { state == .unsure || isSent }

    /// What "Edit" goes on with. One opened in the browser may have been sent there, which cmds cannot see: a new one with its text.
    public func toEdit() -> FeedbackItem {
        guard state == .inBrowser else { return self }
        return FeedbackItem(kind: kind, text: text, title: title, leftOut: leftOut, commentOn: commentOn)
    }

    public var isSent: Bool { if case .sent = state { true } else { false } }

    /// The complete text that is sent.
    public func content(facts: Feedback.Facts) -> String {
        commentOn == nil ? Feedback.body(kind: kind, text: text, facts: facts, leftOut: leftOut, reference: id)
            : Feedback.comment(kind: kind, text: text, facts: facts, leftOut: leftOut, reference: id)
    }
}

/// `feedback.json` in the support directory: drafts and what was sent, readable by the user only.
public enum FeedbackStore {
    public static let fileName = "feedback.json"
    /// Sent ones beyond this go, oldest first; drafts stay.
    public static let maxSent = 200

    public static func url(supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> URL {
        supportDirectory.appendingPathComponent(fileName)
    }

    /// nil: the file is there but cannot be read, and must not be written over. A damaged one was moved aside.
    public static func load(from url: URL) -> [FeedbackItem]? {
        switch StoredFile.load([FeedbackItem].self, from: url) {
        case .missing, .unreadable(_, .success): []
        case .loaded(let items): items
        case .unreadable(_, .failure): nil
        }
    }

    public static func save(_ items: [FeedbackItem], to url: URL) throws {
        var sent = 0
        let kept = items.sorted { $0.changedAt > $1.changedAt }.filter { item in
            guard item.isSent else { return true }
            sent += 1
            return sent <= maxSent
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(kept).write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// The feedback of this Mac in memory and in its file; used by the window and, while one is sent, by the thread that sends.
public final class FeedbackLog: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var kept: [FeedbackItem]
    /// The file is there but could not be read: nothing is written over it, so nothing is sent either.
    private let blocked: Bool

    public init(url: URL = FeedbackStore.url()) {
        self.url = url
        let loaded = FeedbackStore.load(from: url)
        blocked = loaded == nil
        kept = loaded ?? []
    }

    /// Newest first.
    public var items: [FeedbackItem] {
        lock.lock()
        defer { lock.unlock() }
        return kept.sorted { $0.changedAt > $1.changedAt }
    }

    public func item(id: String) -> FeedbackItem? { items.first { $0.id == id } }

    /// Whether it is on the disk now.
    @discardableResult
    public func put(_ item: FeedbackItem) -> Bool {
        change { $0.removeAll { $0.id == item.id }; $0.append(item) }
    }

    @discardableResult
    public func remove(id: String) -> Bool { change { $0.removeAll { $0.id == id } } }

    private func change(_ edit: (inout [FeedbackItem]) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        edit(&kept)
        return !blocked && (try? FeedbackStore.save(kept, to: url)) != nil
    }
}
