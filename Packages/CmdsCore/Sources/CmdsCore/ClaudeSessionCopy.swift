import Foundation

/// Claude Code's copies of a session (#858). Resumed under another login, Claude Code may continue the conversation
/// in a new session (a new id and transcript) whose records still carry the id of the session they came from. cmds
/// follows a pane's conversation through those copies (`SessionLineage`) so that a switch, a restart or a continue run
/// never takes the copy for another session, nor resumes the original a second time.
public enum ClaudeSessionCopy {
    /// How much of a transcript is read: a copy repeats the original's records at its start.
    public static let maxBytes = 2 * 1024 * 1024
    public static let maxRecords = 400

    /// The session ids the transcript at `path` carries other than its own (its file name): each line's top-level
    /// `sessionId`, parsed as JSON (an id quoted in a message's text never counts). nil when the file cannot be read.
    public static func sourceIDs(path: String, maxBytes: Int = maxBytes, maxRecords: Int = maxRecords) -> Set<String>? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let data: Data
        do { data = try handle.read(upToCount: maxBytes) ?? Data() } catch { return nil }
        let own = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return sourceIDs(transcript: data, own: own, maxRecords: maxRecords)
    }

    /// `sourceIDs(path:)` of transcript bytes; `own` is the transcript's session id.
    public static func sourceIDs(transcript data: Data, own: String, maxRecords: Int = maxRecords) -> Set<String> {
        var ids: Set<String> = []
        var records = 0
        var start = data.startIndex
        while start < data.endIndex, records < maxRecords {
            let end = data[start...].firstIndex(of: UInt8(ascii: "\n")) ?? data.endIndex
            defer { start = end < data.endIndex ? end + 1 : end }
            guard end > start else { continue }
            records += 1
            // A line cut off by the read limit (or still being written) does not parse, and is left out.
            guard let record = try? JSONSerialization.jsonObject(with: data[start..<end]) as? [String: Any],
                  let id = record["sessionId"] as? String, id != own, AgentResume.isValidSessionID(id) else { continue }
            ids.insert(id)
        }
        return ids
    }
}

/// The ids of one conversation in a pane, oldest first (`Pane.sessionLineage`, #858): the session cmds resumed there
/// and the copies Claude Code made of it.
public enum SessionLineage {
    /// Ids kept; the first (the root) is kept when trimming, so a stored schedule naming it keeps working.
    public static let limit = 8
    /// After the account question disappears, a new id the pane reports is still checked for being a copy this long.
    public static let questionGrace: TimeInterval = 10 * 60
    /// A transcript still being written is read again after these delays (seconds).
    public static let retryDelays: [TimeInterval] = [1, 2, 4, 8, 15]

    /// `lineage` with `id` added at the end (once), trimmed to `limit` keeping the root.
    public static func appending(_ id: String, to lineage: [String]) -> [String] {
        guard !lineage.contains(id) else { return lineage }
        var next = lineage + [id]
        if next.count > limit { next.removeSubrange(1...(next.count - limit)) }
        return next
    }

    /// Whether a transcript carrying `sourceIDs` continues `lineage`.
    public static func continues(_ lineage: [String], sourceIDs: Set<String>) -> Bool {
        lineage.contains { sourceIDs.contains($0) }
    }
}
