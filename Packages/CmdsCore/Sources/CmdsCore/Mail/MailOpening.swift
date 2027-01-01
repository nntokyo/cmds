import Foundation

/// What the open mail still lacks, and when it is asked for by itself. Without it a mail whose connection was lost waits for an answer
/// that nobody asked for (#1444). The table of states is in the section "Mail" of docs/internals/architecture.md, a test per row in `MailOpeningTests`.
public struct MailOpening: Equatable, Sendable {
    public enum Need: Equatable, Sendable {
        /// Its text.
        case mail
        /// Its text is there; the server does not know yet that it was read.
        case mark
    }

    /// What stands where the text goes, as long as there is none.
    public enum Shows: Equatable, Sendable { case waiting, nothing }

    /// A mail that ends the connection each time is not asked for without an end: then only when the person presses Try Again.
    public static let tries = 3

    public private(set) var need: Need?
    private var isAsked = true
    private var asksAgain = false
    private var triesLeft = Self.tries
    /// `MailBox.Snapshot.round` when it was last asked for; nil: the person wants it now.
    private var round: Int?

    public init(_ snapshot: MailBox.Snapshot) { round = snapshot.round }

    /// Everything is there, or there is nothing to get: the mail is gone.
    public mutating func ended() { (need, isAsked, asksAgain) = (nil, false, false) }

    /// True: the person is told. Not of what comes by itself: a mail chosen before the connection stands, a mark after the connection is back.
    public mutating func failed(_ need: Need, _ error: Error, _ snapshot: MailBox.Snapshot) -> Bool {
        self.need = need
        isAsked = false
        switch error as? MailProblem {
        case .lost, .timedOut, .hungUp: asksAgain = triesLeft > 0
        default: asksAgain = false
        }
        guard asksAgain else { return true }
        return need == .mail && snapshot.state != .connecting
    }

    /// The person pressed Try Again.
    public mutating func again() {
        guard need != nil else { return }
        (asksAgain, triesLeft, round) = (true, Self.tries, nil)
    }

    /// What is to be asked for now: once for each time the connection stands.
    public mutating func next(_ snapshot: MailBox.Snapshot) -> Need? {
        guard asksAgain, let need, snapshot.state == .ready, round != snapshot.round else { return nil }
        (isAsked, asksAgain, triesLeft, round) = (true, false, triesLeft - 1, snapshot.round)
        return need
    }

    /// The line that says why a text is missing stays until it is asked for again.
    public var keepsProblem: Bool { need == .mail && !isAsked }

    public func shows(_ snapshot: MailBox.Snapshot) -> Shows {
        isAsked || asksAgain && snapshot.state == .connecting ? .waiting : .nothing
    }
}
