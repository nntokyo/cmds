import Foundation

/// How much history a terminal keeps: libghostty's `scrollback-limit-bytes` and `scrollback-limit-lines`, the first one
/// reached. The bytes are those of its pages, 8 for each cell, so the rows depend on the width.
public struct VTScrollbackLimits: Equatable, Sendable {
    public var bytes = 50_000_000
    public var lines = Int.max
    public init() {}

    /// Any at all are at least two of its pages. (A small number of lines is kept as it is; there it is raised to a page.)
    var usedBytes: Int { bytes == 0 ? 0 : max(bytes, 2 * 400_000) }

    func rows(columns: Int) -> Int {
        // Its pages also have room for styles and clusters: measured, 0.935 of them are cells and row headers.
        min(lines, usedBytes == .max ? .max : Int(Double(usedBytes) * 0.935) / (8 * (columns + 1)))
    }
}

/// The rows scrolled off the top of the primary screen, oldest first (#1047, stage 2 PR 6). Adding a row when full drops
/// the oldest in constant time, taken over many. Kept packed (`VTPackedRow`); reading a row makes it anew.
public struct VTScrollback: RandomAccessCollection, Sendable {
    /// The rows from `head` on; those before it are dropped and empty.
    private var storage: [VTPackedRow] = []
    private var head = 0
    /// Most rows kept (0: none).
    public private(set) var limit: Int
    /// Most bytes the packed rows take. Usual rows are far smaller than in libghostty; where every cell has another style
    /// than the one before, they are larger and fewer are kept.
    private(set) var byteLimit = VTScrollbackLimits().bytes
    private(set) var bytes = 0
    /// Rows dropped past the limit so far (TerminalScrollbar.pruned): screen rows read earlier moved up by the
    /// difference. Clearing, a new limit and a reflow do not count, as in libghostty's `PageList.pruned_rows`.
    public private(set) var pruned = 0
    /// Changes whenever kept rows are dropped or replaced other than by the limit (clearing, a lower limit, a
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
    public var endIndex: Int { storage.count - head }

    public subscript(position: Int) -> VTRow { packed(position).row }

    /// For a question about a row that does not need all its cells.
    func packed(_ position: Int) -> VTPackedRow {
        precondition(position >= 0 && position < endIndex, "scrollback index out of range")
        return storage[head + position]
    }

    mutating func append(_ row: VTRow) {
        guard limit > 0 else {
            // Nothing is kept: the row is pruned at once.
            pruned += 1
            return
        }
        let packed = VTPackedRow(row)
        storage.append(packed)
        bytes += packed.size
        // After a wider screen lowered the limit there are more rows than it: two go for each that comes.
        var most = 2
        while (count > limit && most > 0) || (bytes > byteLimit && count > 1) {
            dropOldest()
            pruned += 1
            most -= 1
        }
    }

    private mutating func dropOldest() {
        bytes -= storage[head].size
        storage[head] = .empty
        head += 1
        // Now and then, so that each row is moved about once.
        if head >= 1024, head * 2 >= storage.count {
            storage.removeFirst(head)
            head = 0
        }
    }

    /// All rows, oldest first.
    var allPacked: [VTPackedRow] { head == 0 ? storage : Array(storage[head...]) }

    /// The OSC 8 links of all rows.
    func forEachLink(_ body: (Int32) -> Void) {
        for row in storage[head...] { row.forEachLink(body) }
    }

    mutating func removeAll() { keep([]) }

    /// A new limit: the newest rows are kept.
    mutating func setLimit(_ newLimit: Int) {
        let newLimit = Swift.max(0, newLimit)
        guard newLimit != limit else { return }
        limit = newLimit
        // A limit above what there is changes no row, and a wider one never does.
        if count > newLimit { keep(storage.suffix(newLimit)) }
    }

    mutating func setByteLimit(_ newLimit: Int) {
        byteLimit = Swift.max(0, newLimit)
    }

    /// Replaces the rows (a reflow) and the limit, which may be lower than their number.
    mutating func replace(with rows: [VTPackedRow], limit: Int) {
        self.limit = Swift.max(0, limit)
        keep(rows[...])
    }

    private mutating func keep(_ rows: ArraySlice<VTPackedRow>) {
        (storage, head) = (Array(rows), 0)
        bytes = storage.reduce(0) { $0 + $1.size }
        generation = Self.nextGeneration()
    }
}
