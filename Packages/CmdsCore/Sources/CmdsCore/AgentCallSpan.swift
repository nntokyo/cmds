import Foundation

/// How long a browser pane counts as worked on by an agent (#1286): from the start of an agent's call, however long it
/// takes, until `linger` after the last one returned. Meanwhile no saved password is offered or filled and no passkey
/// request goes on: the agent could read the page, and its clicks are not the person's.
public struct AgentCallSpan: Equatable, Sendable {
    public static let linger: TimeInterval = 20

    /// Calls that have not returned.
    public private(set) var running = 0
    /// The end of the time after the last call.
    private var until = Date.distantPast

    public init() {}

    public mutating func callStarted() { running += 1 }
    public mutating func callEnded(at now: Date) {
        running = max(0, running - 1)
        until = now.addingTimeInterval(Self.linger)
    }

    public func isActive(at now: Date) -> Bool { running > 0 || now < until }
}
