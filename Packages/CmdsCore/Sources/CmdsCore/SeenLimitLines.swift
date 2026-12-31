import Foundation

/// The limit messages of a pane that were handled already (#1216). A clock time in one ("resets 3pm") is read as the
/// next one after now, so a line taken for new once its limit is over would be a limit until tomorrow, day after day.
public struct SeenLimitLines: Equatable, Sendable {
    /// Where a limit was seen.
    public enum Source: Hashable, Sendable {
        /// A line on the screen, which Claude Code leaves there.
        case screen
        /// The status line's figures; the text names their reset, so it is another one for each limit.
        case statusLine
    }

    public struct Key: Hashable, Sendable {
        public var source: Source
        /// The pane's account; nil: none of the user's.
        public var account: String?
        public var line: String

        public init(_ source: Source, account: String?, line: String) {
            self.source = source
            self.account = account
            self.line = line
        }
    }

    /// Screen lines kept at most; the ones over for longest go first.
    public static let maxLines = 50
    /// Claude Code shows a new message right after it worked. Signals of work may be this much older than the look before
    /// the one that finds the message.
    public static let workGrace: TimeInterval = 60

    private var until: [Key: Date] = [:]
    /// How often each message was on the screen at the last look, and when that was.
    private var shown: [String: Int] = [:]
    private var lookedAt: Date?
    /// The messages there are more of than at the look before, and when that one was.
    private var added: Set<String> = []
    private var addedSince = Date.distantPast

    public init() {}

    public func contains(_ key: Key) -> Bool { until[key] != nil }

    /// `key` was handled; it is not new again before `date`.
    public mutating func insert(_ key: Key, until date: Date) {
        until[key] = date
        let screen = until.filter { $0.key.source == .screen }
        if screen.count > Self.maxLines, let oldest = screen.min(by: { $0.value < $1.value })?.key { until[oldest] = nil }
        // Another reset is another key, so these would only pile up.
        let status = until.filter { $0.key.source == .statusLine }
        if status.count > Self.maxLines, let oldest = status.min(by: { $0.value < $1.value })?.key { until[oldest] = nil }
    }

    /// The lines of `account` seen on the screen.
    public func screenLines(account: String?) -> Set<String> {
        Set(until.keys.filter { $0.source == .screen && $0.account == account }.map(\.line))
    }

    /// The lines that are no news when another conversation or Claude Code speaks: `onScreen`, and those the account `before` hit, which can be
    /// painted again. Under the `sameAccount` these are left to `isNew`: a new limit may read the same as one that is over (#1434).
    public func carried(from before: String?, sameAccount: Bool, onScreen: Set<String>) -> Set<String> {
        sameAccount ? onScreen : onScreen.union(screenLines(account: before))
    }

    /// Every look at the screen, before `isNew`: the limit messages on it and how often each is there
    /// (`ClaudeLimitDetector.hitCounts`).
    public mutating func look(at now: Date, counts: [String: Int]) {
        added = Set(counts.filter { $0.value > shown[$0.key, default: 0] }.keys)
        addedSince = lookedAt ?? now
        shown = counts
        lookedAt = now
    }

    /// Whether `key` is a limit not handled yet. One handled before is new again only when its time is over and, on the
    /// screen, one more of it came just now while the agent worked (`workedSince`): the old line may stay there, or come
    /// back when a person scrolls.
    public func isNew(_ key: Key, at now: Date, workedSince: (Date) -> Bool) -> Bool {
        guard let date = until[key] else { return true }
        guard date <= now else { return false }
        guard key.source == .screen else { return true }
        return added.contains(key.line) && workedSince(addedSince.addingTimeInterval(-Self.workGrace))
    }
}
