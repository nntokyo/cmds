import Foundation

/// Panes closed in this run of cmds, so a call on a closed pane's id says what happened and what to do next instead of
/// a bare "pane not found" (#757). Agents kept calling a browser pane that the user or another agent had closed, or one
/// from before cmds restarted (pane ids change then).
public struct ClosedPanes: Sendable {
    public struct Entry: Sendable, Equatable {
        public let kind: PaneKind
        /// A browser page's host, else the last component of the pane's working folder; nil when there is nothing to say.
        public let detail: String?
        public let at: Date
        /// The terminal pane's shell ended by itself, with this code (#835): `pane.wait_command` still answers with it.
        public var shellExit: FinishedCommand? = nil
        /// The pane it was opened from, for the same opener check as when it was open.
        public var openedBy: String? = nil
    }

    /// The most recent closings kept.
    public static let capacity = 200

    private var entries: [String: Entry] = [:]
    private var order: [String] = []

    public init() {}

    public mutating func record(id: String, kind: PaneKind, detail: String?, at: Date = Date(),
                                shellExit: FinishedCommand? = nil, openedBy: String? = nil) {
        if entries[id] == nil { order.append(id) }
        entries[id] = Entry(kind: kind, detail: detail, at: at, shellExit: shellExit, openedBy: openedBy)
        while order.count > Self.capacity { entries[order.removeFirst()] = nil }
    }

    public func entry(_ id: String) -> Entry? { entries[id] }

    /// The answer to a wait on a closed pane whose shell exited: the exit when it came after command `after` (nil: any),
    /// and only to the pane that opened it when `openedBy` is given.
    public func shellExit(_ id: String, after: Int?, openedBy: String?) -> FinishedCommand? {
        guard let entry = entries[id], let exit = entry.shellExit else { return nil }
        if let openedBy, entry.openedBy != openedBy { return nil }
        if let after, exit.seq <= after { return nil }
        return exit
    }

    /// The error text for a call on `id`, which is not open now.
    public func notFound(_ id: String, now: Date = Date()) -> String {
        guard let entry = entries[id] else {
            return "pane not found: \(id) (no pane has this id now; pane ids change when cmds restarts: list_panes or "
                + "`cmds panes` shows the open panes)"
        }
        let what = entry.kind == .browser ? "browser pane" : entry.kind == .terminal ? "terminal pane" : "\(entry.kind.rawValue) pane"
        let detail = entry.detail.map { " (\($0))" } ?? ""
        let next = entry.kind == .browser ? "open the page again with browser_open (`cmds browser open URL`)"
            : "list_panes or `cmds panes` shows the open panes"
        return "pane not found: \(id): this \(what)\(detail) was closed \(Self.ago(entry.at, now: now)); \(next)"
    }

    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds) s ago" }
        if seconds < 3600 { return "\(seconds / 60) min ago" }
        return "\(seconds / 3600) h ago"
    }
}
