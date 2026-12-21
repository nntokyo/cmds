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
/// - Bounded: an event that waited `maxAge` gets a last try with the rule from before (`CodexHook.lastTryPane`: the
///   only pane in its directory without a known session) and is dropped if that fails too; at most `capacity` are
///   kept (first out: events for a directory with no Codex pane, then the oldest). There is no ignore list: events
///   from Codex sessions in no pane of ours (a TUI in another terminal sharing the app-server daemon) simply age out,
///   and never keep a later matching event out.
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
        guard let sessionID else { return }
        parked.removeAll { $0.payload.sessionID == sessionID && $0.arrivedAt <= date }
    }

    /// An event no pane can be told for yet. `panes`: the Codex panes of the last scan. Over `capacity` go first:
    /// events for a directory none of them is in, then events a later parked one of the same session supersedes,
    /// then working events (a `PermissionRequest` / `Stop` is kept longest), then the oldest.
    public mutating func park(_ hook: Hook, panes: [CodexHook.Pane] = []) {
        parked.append(hook)
        while parked.count > Self.capacity {
            let orphan = parked.firstIndex { hook in
                guard let cwd = hook.payload.cwd else { return true }
                return !panes.contains { $0.cwd != nil && CodexSessionMatcher.sameDirectory($0.cwd, cwd) }
            }
            let superseded = parked.indices.first { index in
                guard let session = parked[index].payload.sessionID else { return false }
                return parked[(index + 1)...].contains { $0.payload.sessionID == session }
            }
            let working = parked.firstIndex { $0.payload.event == .working }
            parked.remove(at: orphan ?? superseded ?? working ?? 0)
        }
    }

    /// After a metadata scan: the parked events whose pane can now be told, without those a later event supersedes;
    /// those leave the list, the others wait. An event that has waited `maxAge` gets its last try
    /// (`CodexHook.lastTryPane`) and leaves the list either way. `lastHookAt`: when each pane's last hook event (as
    /// applied, by its arrival) was. `servicePanes`: the `CMDS_PANE_ID`s of running Codex services (the app-server
    /// daemon): an event carrying one of them does not trust it (`CodexHook.targetPane`'s `envPaneIsOwn`).
    public mutating func replay(panes: [CodexHook.Pane], lastHookAt: [String: Date], servicePanes: Set<String> = [],
                                now: Date) -> Replay {
        guard !parked.isEmpty else { return Replay() }
        let expired = parked.map { now.timeIntervalSince($0.arrivedAt) > Self.maxAge }
        let targets = parked.indices.map { index -> String? in
            let hook = parked[index]
            let own = hook.envPane.map { !servicePanes.contains($0) } ?? false
            if let pane = CodexHook.targetPane(sessionID: hook.payload.sessionID, cwd: hook.payload.cwd,
                                               envPane: hook.envPane, arrivedAt: hook.arrivedAt, envPaneIsOwn: own,
                                               panes: panes) {
                return pane
            }
            guard expired[index] else { return nil }
            return CodexHook.lastTryPane(cwd: hook.payload.cwd, envPane: hook.envPane, arrivedAt: hook.arrivedAt,
                                         panes: panes)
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
        parked = parked.indices.filter { targets[$0] == nil && !expired[$0] }.map { parked[$0] }
        return replay
    }
}

extension AgentSignals {
    /// Whether a parked `PermissionRequest` / `Stop` (`state`) applied now still deserves its notification: not when
    /// the user typed into the pane clearly after it arrived (more than a second: `paneDidReceiveKeyInput` spares the
    /// same), nor when the agent shows work clearly after it (the title spinner, a usage change, more than
    /// `reportGrace`: Codex runs these hooks while its spinner still turns).
    public func notificationHolds(state: HookState, arrivedAt: Date) -> Bool {
        if let keyInputAt, keyInputAt > arrivedAt.addingTimeInterval(1) { return false }
        var applied = self
        applied.hook = state
        applied.hookAt = arrivedAt
        if let busy = applied.lastBusyAt, busy > arrivedAt.addingTimeInterval(Self.reportGrace) { return false }
        return true
    }
}
