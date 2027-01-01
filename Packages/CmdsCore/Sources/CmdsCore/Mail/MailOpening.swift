import Foundation

/// Whether the text of the open mail is still missing, and when it is asked for by itself. Without it a mail whose connection was lost waits
/// for an answer that nobody asked for (#1444). The table of states is in the section "Mail" of docs/internals/architecture.md, a test per row
/// in `MailOpeningTests`.
public struct MailOpening: Equatable, Sendable {
    /// What stands where the text goes, as long as there is none: a spinner, or why.
    public enum Shows: Equatable, Sendable { case waiting, reason }

    /// So often after the first time. A mail that ends the connection each time is not asked for without an end: then only when the person
    /// presses Try Again.
    public static let tries = 3

    private enum State: Equatable { case asked, failed, ended }
    private var state = State.asked
    private var asksAgain = false
    private var triesLeft = Self.tries
    /// `MailBox.Snapshot.round` when it was last asked for; nil: the person wants it now.
    private var round: Int?
    /// A server that does not number its folders for good may mean another mail by the same number on the next connection.
    private let isNumbered: Bool

    public init(_ snapshot: MailBox.Snapshot) { (round, isNumbered) = (snapshot.round, snapshot.uidValidity != nil) }

    /// The text is there, or there is nothing to get: the mail is gone.
    public mutating func ended() { (state, asksAgain) = (.ended, false) }

    public mutating func failed(_ error: Error) {
        state = .failed
        asksAgain = isNumbered && triesLeft > 0 && MailProblem.endedTheConnection(error)
    }

    /// The person pressed Try Again.
    public mutating func again() {
        guard canAskAgain else { return }
        (asksAgain, triesLeft, round) = (true, Self.tries, nil)
    }

    public var canAskAgain: Bool { state == .failed }

    /// True: it is to be asked for now. Once for each time the folder becomes ready.
    public mutating func next(_ snapshot: MailBox.Snapshot) -> Bool {
        guard asksAgain, snapshot.state == .ready, round != snapshot.round else { return false }
        (state, asksAgain, triesLeft, round) = (.asked, false, triesLeft - 1, snapshot.round)
        return true
    }

    public func shows(_ snapshot: MailBox.Snapshot) -> Shows {
        state == .asked || asksAgain && snapshot.state == .connecting ? .waiting : .reason
    }
}

/// The mails a person opened that the server does not know as read yet: one opened from what is kept, without a connection, is marked when
/// there is one again, also when another is open by then. Kept as long as the pane.
public struct MailMarks: Sendable {
    private struct Mark { var triesLeft = MailOpening.tries + 1, round: Int? }
    private var waiting: [MailBox.Place: [UInt32: Mark]] = [:]

    public init() {}

    /// `isSameConnection`: the folder is ready, over the connection that brought the mail. Without numbers for good only then: on another one the
    /// same number may be another mail.
    public mutating func opened(_ uid: UInt32, in place: MailBox.Place, isSameConnection: Bool) {
        guard place.uidValidity != nil || isSameConnection else { return }
        if waiting[place]?[uid] == nil { waiting[place, default: [:]][uid] = Mark() }
    }

    /// The pane has a new box, for this account or another: it counts its rounds from the start.
    public mutating func startsAnew() {
        waiting = waiting.mapValues { $0.mapValues { Mark(triesLeft: $0.triesLeft) } }
    }

    /// Those to mark now, once for each time the folder becomes ready. Before that it is not known whether the folder can be written.
    public mutating func next(_ snapshot: MailBox.Snapshot) -> [UInt32] {
        guard snapshot.state == .ready, let place = snapshot.place, var marks = waiting[place] else { return [] }
        if snapshot.isReadOnly { waiting[place] = nil; return [] }
        let uids = marks.filter { $0.value.round != snapshot.round }.keys.sorted()
        for uid in uids {
            marks[uid]?.round = snapshot.round
            marks[uid]?.triesLeft -= 1
        }
        waiting[place] = marks
        return uids
    }

    public mutating func ended(_ uids: [UInt32], in place: MailBox.Place) {
        for uid in uids { waiting[place]?[uid] = nil }
        if waiting[place]?.isEmpty == true { waiting[place] = nil }
    }

    /// True: they are not tried again, and the person is told.
    public mutating func failed(_ uids: [UInt32], in place: MailBox.Place, _ error: Error) -> Bool {
        // Another folder was opened before the mark got there: when this one is shown again. Not where the same number may be another mail then.
        let waits = place.uidValidity != nil && (MailProblem.endedTheConnection(error) || error as? MailProblem == .folderNotOpen)
        let given = waits ? uids.filter { waiting[place]?[$0]?.triesLeft ?? 0 <= 0 } : uids
        ended(given, in: place)
        return !given.isEmpty
    }
}

extension MailProblem {
    /// The next connection may bring what this one did not.
    static func endedTheConnection(_ error: Error) -> Bool {
        switch error as? MailProblem {
        case .lost, .timedOut, .hungUp: true
        default: false
        }
    }
}
