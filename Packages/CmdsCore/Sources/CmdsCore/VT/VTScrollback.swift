import Foundation

/// The rows scrolled off the top of the primary screen, oldest first (#1047, stage 2 PR 6): a ring buffer, so adding
/// a row when full drops the oldest in constant time.
public struct VTScrollback: RandomAccessCollection, Sendable {
    private var storage: [VTRow] = []
    /// Where the oldest row is in `storage` once it is full.
    private var head = 0
    /// Most rows kept (0: none).
    public private(set) var limit: Int

    init(limit: Int) {
        self.limit = Swift.max(0, limit)
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { storage.count }

    public subscript(position: Int) -> VTRow {
        precondition(position >= 0 && position < storage.count, "scrollback index out of range")
        return storage[(head + position) % storage.count]
    }

    mutating func append(_ row: VTRow) {
        guard limit > 0 else { return }
        if storage.count < limit {
            storage.append(row)
        } else {
            storage[head] = row
            head = (head + 1) % limit
        }
    }

    mutating func removeAll() {
        storage.removeAll()
        head = 0
    }

    /// A new limit: the newest rows are kept.
    mutating func setLimit(_ newLimit: Int) {
        let newLimit = Swift.max(0, newLimit)
        guard newLimit != limit else { return }
        let kept = Array(suffix(newLimit))
        limit = newLimit
        storage = kept
        head = 0
    }

    /// Replaces the rows (a reflow); only the newest `limit` are kept.
    mutating func replace<C: Collection>(with rows: C) where C.Element == VTRow {
        storage = Array(rows.suffix(limit))
        head = 0
    }
}
