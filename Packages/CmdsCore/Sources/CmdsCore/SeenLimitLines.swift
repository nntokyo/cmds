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

    private var until: [Key: Date] = [:]

    public init() {}

    public func contains(_ key: Key) -> Bool { until[key] != nil }

    /// `key` was handled; it can be new again only after `date` (`forget`).
    public mutating func insert(_ key: Key, until date: Date) { until[key] = date }

    /// The lines of `account` seen on the screen.
    public func screenLines(account: String?) -> Set<String> {
        Set(until.keys.filter { $0.source == .screen && $0.account == account }.map(\.line))
    }

    /// Forgets what is over at `now`. A line of the screen only once it is gone from there (`onScreen`, asked only when
    /// needed) and the agent worked after the line's time (`workedSince`): without work there is no new limit, only the
    /// old line again (scrolled back to, or drawn anew).
    public mutating func forget(at now: Date, onScreen: () -> Set<String>, workedSince: (Date) -> Bool) {
        let over = until.filter { $0.value <= now }
        guard !over.isEmpty else { return }
        var shown: Set<String>?
        for (key, date) in over {
            if key.source == .screen {
                guard workedSince(date) else { continue }
                let lines = shown ?? onScreen()
                shown = lines
                if lines.contains(key.line) { continue }
            }
            until[key] = nil
        }
    }
}
