import Foundation

/// The mails on their way to another folder (#1472). A move waits on the Mac before the server hears of it, so Undo never has to undo anything
/// there. The table is in the section "Mail" of docs/internals/architecture.md, a test per row in `MailMovesTests`.
public struct MailMoves: Sendable {
    public struct Move: Equatable, Sendable, Identifiable {
        public let id: Int
        public let uids: [UInt32]
        /// Where the person saw them. The server is asked there or not at all.
        public let place: MailBox.Place
        public let target: MailFolder
        /// `MailBox.Snapshot.round` when it was chosen.
        public let round: Int
    }

    /// How long Undo is offered, in seconds.
    public static let wait: Double = 6

    /// The one Undo can still stop.
    public private(set) var waiting: Move?
    private var going: [Move] = []
    /// Moved: a list read before the move ended still has them. A number is not used twice where numbers are for good.
    private var gone: [MailBox.Place: Set<UInt32>] = [:]
    private var last = 0

    public init() {}

    /// The server was asked and has not answered.
    public var isGoing: Bool { !going.isEmpty }

    /// `goes`: the one that waited until now, to be sent at once. nil: there is nothing to move, or all of it is on its way already.
    public mutating func choose(_ uids: [UInt32], in place: MailBox.Place, round: Int, to target: MailFolder) -> (goes: Move?, waits: Move)? {
        let hidden = hidden(in: place), uids = uids.filter { !hidden.contains($0) }
        guard !uids.isEmpty, target.isAnother(than: place.folder) else { return nil }
        let goes = leave()
        last += 1
        let waits = Move(id: last, uids: uids, place: place, target: target, round: round)
        waiting = waits
        return (goes, waits)
    }

    /// `id`: of the move the button stood beside. By the time it is pressed another one may wait.
    public mutating func undo(_ id: Move.ID) { if waiting?.id == id { waiting = nil } }

    /// Its time is over: to be sent now. nil: it was undone, or went before.
    public mutating func due(_ id: Move.ID) -> Move? { waiting?.id == id ? leave() : nil }

    /// Another folder or account is chosen: what waits goes before.
    public mutating func leave() -> Move? {
        guard let move = waiting else { return nil }
        waiting = nil
        going.append(move)
        return move
    }

    /// The pane closes: nothing that waits is sent.
    public mutating func drop() { waiting = nil }

    /// The server answered, or the connection ended. What did not move is in the list again.
    public mutating func ended(_ move: Move, moved: Bool) {
        going.removeAll { $0.id == move.id }
        if moved, move.place.uidValidity != nil { gone[move.place, default: []].formUnion(move.uids) }
    }

    private func hidden(in place: MailBox.Place) -> Set<UInt32> {
        (going + [waiting].compactMap { $0 }).filter { $0.place == place }.reduce(into: gone[place] ?? []) { $0.formUnion($1.uids) }
    }

    /// The list without the mails on their way.
    public func rest(of conversations: [MailConversation]) -> [MailConversation] {
        guard waiting != nil || !going.isEmpty || !gone.isEmpty else { return conversations }
        var known: [MailBox.Place: Set<UInt32>] = [:]
        return conversations.compactMap { conversation in
            guard let place = conversation.place else { return conversation }
            let hidden = known[place] ?? hidden(in: place)
            known[place] = hidden
            guard !hidden.isEmpty else { return conversation }
            var conversation = conversation
            conversation.entries.removeAll { hidden.contains($0.uid) }
            return conversation.entries.isEmpty ? nil : conversation
        }
    }
}
