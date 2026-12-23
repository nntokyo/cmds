import Foundation

/// The rows scrolled off the top of the primary screen, oldest first (#1047, stage 2 PR 6): a ring buffer, so adding
/// a row when full drops the oldest in constant time. Kept packed (`VTPackedRow`); reading a row makes it anew.
public struct VTScrollback: RandomAccessCollection, Sendable {
    private var storage: [VTPackedRow] = []
    /// Where the oldest row is in `storage` once it is full.
    private var head = 0
    /// Most rows kept (0: none).
    public private(set) var limit: Int
    /// Rows dropped past the limit so far (TerminalScrollbar.pruned): screen rows read earlier moved up by the
    /// difference. Clearing, a new limit and a reflow do not count, as in libghostty's `PageList.pruned_rows`.
    public private(set) var pruned = 0
    /// Changes whenever kept rows are dropped or replaced other than by the limit (clearing, a new limit, a
    /// reflow), and differs between scrollbacks (a full reset makes a new one). While it stays the same, a row's
    /// absolute number (`pruned` + its index) names the same row with the same cells: rows only move up and fall off
    /// the top. `VTSearch` keeps its hits in these numbers.
    public private(set) var generation = VTScrollback.nextGeneration()

    init(limit: Int) {
        self.limit = Swift.max(0, limit)
    }

    private static let generations = GenerationCounter()

    private static func nextGeneration() -> UInt64 { generations.next() }

    private final class GenerationCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var last: UInt64 = 0
        func next() -> UInt64 {
            lock.withLock {
                last += 1
                return last
            }
        }
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { storage.count }

    public subscript(position: Int) -> VTRow { packed(position).row }

    /// For a question about a row that does not need all its cells.
    func packed(_ position: Int) -> VTPackedRow {
        precondition(position >= 0 && position < storage.count, "scrollback index out of range")
        return storage[(head + position) % storage.count]
    }

    mutating func append(_ row: VTRow) {
        guard limit > 0 else {
            // Nothing is kept: the row is pruned at once.
            pruned += 1
            return
        }
        if storage.count < limit {
            storage.append(VTPackedRow(row))
        } else {
            storage[head] = VTPackedRow(row)
            head = (head + 1) % limit
            pruned += 1
        }
    }

    /// The OSC 8 links of all rows.
    func forEachLink(_ body: (Int32) -> Void) {
        for row in storage { row.forEachLink(body) }
    }

    mutating func removeAll() {
        storage.removeAll()
        head = 0
        generation = Self.nextGeneration()
    }

    /// A new limit: the newest rows are kept.
    mutating func setLimit(_ newLimit: Int) {
        let newLimit = Swift.max(0, newLimit)
        guard newLimit != limit else { return }
        let kept = Array((storage[head...] + storage[..<head]).suffix(newLimit))
        limit = newLimit
        storage = kept
        head = 0
        generation = Self.nextGeneration()
    }

    /// Replaces the rows (a reflow); only the newest `limit` are kept.
    mutating func replace<C: Collection>(with rows: C) where C.Element == VTRow {
        replace(with: rows.suffix(limit).map(VTPackedRow.init))
    }

    mutating func replace(with rows: [VTPackedRow]) {
        storage = rows.suffix(limit)
        head = 0
        generation = Self.nextGeneration()
    }
}
