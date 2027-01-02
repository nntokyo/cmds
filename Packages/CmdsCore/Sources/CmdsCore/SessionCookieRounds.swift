/// The copies of undated cookies one quit makes: one, and at a logout or shutdown another after the administrator dialog (#1463). The
/// time limit of the first, or an answer of WebKit that comes late, can arrive while the second is made, as the dialog stops the main
/// thread: each holds the number of its copy, and does nothing when that one is over.
public struct SessionCookieRounds: Sendable {
    public typealias Round = Int
    private var last: Round = 0
    private var running: Round?

    public init() {}

    /// The quit waits for a copy.
    public var isRunning: Bool { running != nil }

    /// A new copy; one that still runs is over with it.
    public mutating func begin() -> Round {
        last += 1
        running = last
        return last
    }

    public func isRunning(_ round: Round) -> Bool { running == round }

    /// True once for each copy, and never for an earlier one.
    public mutating func end(_ round: Round) -> Bool {
        guard running == round else { return false }
        running = nil
        return true
    }
}
