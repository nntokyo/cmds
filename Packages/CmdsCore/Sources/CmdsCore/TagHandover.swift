import Foundation

/// A pane's schedule tag follows its agent's conversation (#919): when a tagged pane is lost (its shell killed, its
/// workspace closed) and the same conversation is resumed in a new pane (`claude --resume <id>` keeps the session id),
/// the new pane takes the old tag, so schedules, kept instructions and team orders aimed at it find it again.
public enum TagHandover {
    /// The agent session last seen in a tagged pane.
    public struct Record: Codable, Equatable, Sendable {
        public var tag: String
        public var sessionID: String
        public var seenAt: Date

        public init(tag: String, sessionID: String, seenAt: Date) {
            self.tag = tag
            self.sessionID = sessionID
            self.seenAt = seenAt
        }
    }

    /// Records older than this are forgotten: a conversation resumed after weeks is a new start.
    public static let keepFor: TimeInterval = 30 * 24 * 3600
    /// At most this many records are kept (the newest).
    public static let maxRecords = 200

    /// Notes that `sessionID` runs in the pane tagged `tag`: one record per tag, and per session (a session that moved
    /// to another tagged pane belongs to that one now).
    public static func note(tag: String, sessionID: String, now: Date, in records: inout [Record]) {
        records.removeAll { $0.tag == tag || $0.sessionID == sessionID }
        records.append(Record(tag: tag, sessionID: sessionID, seenAt: now))
        prune(&records, now: now)
    }

    /// The tag a pane without one should take now that one of `sessionIDs` (its session, and the copies it was resumed
    /// from) runs in it: the newest record of those sessions whose tag no open pane has (`liveTags`) and that is not
    /// too old. Nil when there is none.
    public static func tag(for sessionIDs: [String], records: [Record], liveTags: Set<String>, now: Date) -> String? {
        let wanted = Set(sessionIDs)
        return records
            .filter { wanted.contains($0.sessionID) && !liveTags.contains($0.tag)
                && now.timeIntervalSince($0.seenAt) < keepFor }
            .max { $0.seenAt < $1.seenAt }?.tag
    }

    public static func prune(_ records: inout [Record], now: Date) {
        records.removeAll { now.timeIntervalSince($0.seenAt) >= keepFor }
        if records.count > maxRecords {
            records = Array(records.sorted { $0.seenAt < $1.seenAt }.suffix(maxRecords))
        }
    }
}
