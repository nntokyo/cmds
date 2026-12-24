import Foundation

/// How long a browser pane counts as worked on by an agent (#1286): from the start of an agent's call, however long it
/// takes, until `linger` after the last one returned. Meanwhile no saved password is offered or filled and no passkey
/// request goes on: the agent could read the page, and its clicks are not the person's.
public struct AgentCallSpan: Equatable, Sendable {
    public static let linger: TimeInterval = 20

    /// Calls that have not returned.
    public private(set) var running = 0
    /// The end of the time after the last call; nil once that is over (`ended`), or before any.
    public private(set) var until: Date?

    public init() {}

    public mutating func callStarted() { running += 1 }
    /// `extend` tells when the time after it counts from.
    public mutating func callEnded() { running = max(0, running - 1) }
    /// `linger` counts from `now`.
    public mutating func extend(from now: Date) { until = now.addingTimeInterval(Self.linger) }
    /// Nothing is kept any longer; calls still running count.
    public mutating func end() { until = nil }

    public func isActive(at now: Date) -> Bool { running > 0 || until.map { now < $0 } ?? false }
}
