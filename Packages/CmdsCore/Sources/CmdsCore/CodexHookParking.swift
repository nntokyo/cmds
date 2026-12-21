import Foundation

/// Codex hook events that arrived before cmds knew their pane (#1162): a Codex that just started, `/new`, a session
/// whose session file has no usage yet. The metadata scan lists the panes running Codex and their sessions every 2 s
/// while any pane runs Codex; until it has seen the pane, `CodexHook.targetPane` finds none and the event waits here.
///
/// - Events whose pane is known are applied at once and never parked (`noteApplied`).
/// - Parking never asks for a scan; each scan the app applies anyway retries the parked events (`replay`) with the
///   time each arrived, so a pane whose Codex started after an event cannot get it.
/// - Only the state that still holds is delivered: an event is dropped when a later one of the same session (applied
///   or parked) or a later one on the same pane exists, so an answered `PermissionRequest` does not notify.
/// - Bounded: events older than `maxAge` are dropped, at most `capacity` are kept (the oldest go first). There is no
///   ignore list: events from Codex sessions in no pane of ours (a TUI in another terminal sharing the app-server
///   daemon) simply age out, and never keep a later matching event out.
///
/// Not thread-safe: the app uses it on the main actor.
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

    /// How long an event waits for its pane: several 2 s scans, enough for a new session's first usage.
    public static let maxAge: TimeInterval = 10
    /// At most this many events wait.
    public static let capacity = 32

    public private(set) var parked: [Hook] = []
    /// Arrival of the latest event applied per session (directly or replayed), within `maxAge`.
    private var appliedAt: [String: Date] = [:]

    public init() {}

    /// An event applied at once (its pane was known). Parked older events of that session no longer hold.
    public mutating func noteApplied(sessionID: String?, at date: Date) {
        prune(now: date)
        guard let sessionID else { return }
        appliedAt[sessionID] = max(appliedAt[sessionID] ?? .distantPast, date)
        parked.removeAll { $0.payload.sessionID == sessionID && $0.arrivedAt <= date }
    }

    /// An event no pane can be told for yet.
    public mutating func park(_ hook: Hook) {
        prune(now: hook.arrivedAt)
        parked.append(hook)
        if parked.count > Self.capacity { parked.removeFirst(parked.count - Self.capacity) }
    }

    /// After a metadata scan: the parked events whose pane can now be told, oldest first, without those a later event
    /// supersedes; those leave the list, the others wait (until `maxAge`). `lastHookAt`: when each pane's last hook
    /// event (as applied, by its arrival) was.
    public mutating func replay(panes: [CodexHook.Pane], lastHookAt: [String: Date], now: Date) -> [Delivery] {
        prune(now: now)
        guard !parked.isEmpty else { return [] }
        var targets: [Int: String] = [:]
        for (index, hook) in parked.enumerated() {
            targets[index] = CodexHook.targetPane(sessionID: hook.payload.sessionID, cwd: hook.payload.cwd,
                                                  envPane: hook.envPane, arrivedAt: hook.arrivedAt, panes: panes)
        }
        var deliveries: [Delivery] = []
        for (index, hook) in parked.enumerated() {
            guard let paneID = targets[index] else { continue }
            let session = hook.payload.sessionID
            let paneMovedOn = lastHookAt[paneID].map { $0 > hook.arrivedAt } ?? false
            let sessionMovedOn = session.flatMap { appliedAt[$0] }.map { $0 > hook.arrivedAt } ?? false
            let laterParked = parked.indices.contains { other in
                guard other != index, parked[other].arrivedAt > hook.arrivedAt else { return false }
                return (session != nil && parked[other].payload.sessionID == session) || targets[other] == paneID
            }
            if !paneMovedOn, !sessionMovedOn, !laterParked { deliveries.append(Delivery(hook: hook, paneID: paneID)) }
        }
        parked = parked.indices.filter { targets[$0] == nil }.map { parked[$0] }
        for delivery in deliveries {
            guard let session = delivery.hook.payload.sessionID else { continue }
            appliedAt[session] = max(appliedAt[session] ?? .distantPast, delivery.hook.arrivedAt)
        }
        return deliveries.sorted { $0.hook.arrivedAt < $1.hook.arrivedAt }
    }

    /// Whether a parked `PermissionRequest` / `Stop` (`state`) applied now to a pane with these signals still holds:
    /// not when later evidence (the title spinner, a usage change) shows the agent working since it arrived.
    public static func notificationHolds(signals: AgentSignals, state: AgentSignals.HookState, arrivedAt: Date,
                                         now: Date) -> Bool {
        var applied = signals
        applied.hook = state
        applied.hookAt = arrivedAt
        return applied.activity(at: now) != .busy
    }

    /// Drops events and records older than `maxAge`.
    private mutating func prune(now: Date) {
        parked.removeAll { now.timeIntervalSince($0.arrivedAt) > Self.maxAge }
        appliedAt = appliedAt.filter { now.timeIntervalSince($0.value) <= Self.maxAge }
    }
}
