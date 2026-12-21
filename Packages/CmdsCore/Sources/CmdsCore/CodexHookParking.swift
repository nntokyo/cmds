import Foundation

/// Codex hook events that arrived before cmds knew their pane (#1162): a Codex that just started, `/new`, a session
/// whose session file has no usage yet. The metadata scan lists the panes running Codex and their sessions every 2 s
/// while any pane runs Codex; until it has seen the pane, `CodexHook.targetPane` finds none and the event waits here.
///
/// - Events whose pane is known are applied at once and never parked (`noteApplied`).
/// - Parking never asks for a scan; each scan the app applies anyway retries the parked events (`replay`) with the
///   time each arrived, so a pane whose Codex started after an event cannot get it.
/// - Only the state that still holds is delivered: an event is dropped when a later one of the same session (parked,
///   or applied at once: `noteApplied`) or a later one on the same pane (`lastHookAt`) exists, so an answered
///   `PermissionRequest` does not notify. Dropped working events still count as work (`Replay.worked`).
/// - Bounded: events older than `maxAge` are dropped, at most `capacity` are kept (first out: events for a directory
///   with no Codex pane, then the oldest). There is no ignore list: events from Codex sessions in no pane of ours (a
///   TUI in another terminal sharing the app-server daemon) simply age out, and never keep a later matching event out.
///
/// A value type; the app keeps one on the main actor.
public struct CodexHookParking: Sendable {
    public struct Hook: Equatable, Sendable {
        public var payload: CodexHook.Payload
        /// The `CMDS_PANE_ID` the hook ran with (a hint, `CodexHook.targetPane`).
        public var envPane: String?
        /// When the app received it.
        public var arrivedAt: Date

        public init(payload: CodexHook.Payload, envPane: String?, arrivedAt: Date) {
            self.payload = payload
            self.envPane = envPane
            self.arrivedAt = arrivedAt
        }
    }

    public struct Delivery: Equatable, Sendable {
        public var hook: Hook
        public var paneID: String
    }

    /// A working event (`UserPromptSubmit`, tool use) a later event superseded: the pane still worked then.
    public struct Worked: Equatable, Sendable {
        public var paneID: String
        public var at: Date
    }

    public struct Replay: Equatable, Sendable {
        /// Events to apply, oldest first.
        public var deliveries: [Delivery] = []
        public var worked: [Worked] = []
    }

    /// How long an event waits for its pane: several 2 s scans, enough for a new session's first usage.
    public static let maxAge: TimeInterval = 10
    /// At most this many events wait.
    public static let capacity = 32

    /// In arrival order (events are parked as they arrive).
    public private(set) var parked: [Hook] = []

    public init() {}

    /// An event applied at once (its pane was known). Parked older events of that session no longer hold, even if
    /// they would resolve to another pane than this one (the start-time and directory rules can tell them apart);
    /// `lastHookAt` in `replay` covers only the pane this one went to.
    public mutating func noteApplied(sessionID: String?, at date: Date) {
        prune(now: date)
        guard let sessionID else { return }
        parked.removeAll { $0.payload.sessionID == sessionID && $0.arrivedAt <= date }
    }

    /// An event no pane can be told for yet. `panes`: the Codex panes of the last scan; over `capacity`, events for a
    /// directory none of them is in go first.
    public mutating func park(_ hook: Hook, panes: [CodexHook.Pane] = []) {
        prune(now: hook.arrivedAt)
        parked.append(hook)
        while parked.count > Self.capacity {
            let orphan = parked.firstIndex { hook in
                guard let cwd = hook.payload.cwd else { return true }
                return !panes.contains { $0.cwd != nil && CodexSessionMatcher.sameDirectory($0.cwd, cwd) }
            }
            parked.remove(at: orphan ?? 0)
        }
    }

    /// After a metadata scan: the parked events whose pane can now be told, without those a later event supersedes;
    /// those leave the list, the others wait (until `maxAge`). `lastHookAt`: when each pane's last hook event (as
    /// applied, by its arrival) was. `envPaneIsOwn`: as for `CodexHook.targetPane`.
    public mutating func replay(panes: [CodexHook.Pane], lastHookAt: [String: Date], envPaneIsOwn: Bool = false,
                                now: Date) -> Replay {
        prune(now: now)
        guard !parked.isEmpty else { return Replay() }
        let targets = parked.map { hook in
            CodexHook.targetPane(sessionID: hook.payload.sessionID, cwd: hook.payload.cwd, envPane: hook.envPane,
                                 arrivedAt: hook.arrivedAt, envPaneIsOwn: envPaneIsOwn, panes: panes)
        }
        var replay = Replay()
        // `parked` is in arrival order, so the deliveries are too.
        for (index, hook) in parked.enumerated() {
            guard let paneID = targets[index] else { continue }
            let session = hook.payload.sessionID
            let paneMovedOn = lastHookAt[paneID].map { $0 > hook.arrivedAt } ?? false
            let laterParked = parked.indices.contains { other in
                guard other != index, parked[other].arrivedAt > hook.arrivedAt else { return false }
                return (session != nil && parked[other].payload.sessionID == session) || targets[other] == paneID
            }
            if !paneMovedOn, !laterParked {
                replay.deliveries.append(Delivery(hook: hook, paneID: paneID))
            } else if hook.payload.event == .working {
                replay.worked.append(Worked(paneID: paneID, at: hook.arrivedAt))
            }
        }
        parked = parked.indices.filter { targets[$0] == nil }.map { parked[$0] }
        return replay
    }

    /// Drops events older than `maxAge`.
    private mutating func prune(now: Date) {
        parked.removeAll { now.timeIntervalSince($0.arrivedAt) > Self.maxAge }
    }
}

extension AgentSignals {
    /// Whether a parked `PermissionRequest` / `Stop` (`state`) applied now still deserves its notification: not when
    /// the user typed into the pane after it arrived (`keyInputAt`: the prompt was answered), nor when later evidence
    /// (the title spinner, a usage change) shows the agent working since.
    public func notificationHolds(state: HookState, arrivedAt: Date, now: Date) -> Bool {
        if let keyInputAt, keyInputAt > arrivedAt { return false }
        var applied = self
        applied.hook = state
        applied.hookAt = arrivedAt
        return applied.activity(at: now) != .busy
    }
}
