import Foundation

/// What a cell shows, as a number (#1047): nothing (0), one character (its scalar), or a cluster of several, kept once
/// in a table shared by all terminals. A cell is then plain bytes, so rows are copied, cleared and compared without a
/// reference count for each cell.
struct VTCellText: Equatable, Hashable, Sendable {
    let value: UInt32

    static let empty = VTCellText(value: 0)
    private static let clusterFlag: UInt32 = 1 << 31

    private init(value: UInt32) { self.value = value }

    init(_ scalar: Unicode.Scalar) { value = scalar.value }

    init(ascii: UInt8) { value = UInt32(ascii) }

    /// Of a cluster, or of its first character alone when the table is full.
    init<S: Collection>(_ scalars: S) where S.Element == Unicode.Scalar {
        guard let first = scalars.first else { self = .empty; return }
        if scalars.count == 1 { self.init(first) }
        else if let index = Self.clusters.index(of: Array(scalars)) { self.init(value: Self.clusterFlag | index) }
        else { self.init(first) }
    }

    init(text: String) { self.init(text.unicodeScalars) }

    /// The value `packed` gave.
    init(packed: UInt32) { value = packed }

    var isEmpty: Bool { value == 0 }

    /// Several characters, kept in the table.
    var isCluster: Bool { value & Self.clusterFlag != 0 }

    var text: String {
        if value == 0 { return "" }
        if isCluster { return Self.clusters.text(value & ~Self.clusterFlag) }
        return Unicode.Scalar(value).map { String(Character($0)) } ?? ""
    }

    var firstScalar: Unicode.Scalar? {
        if value == 0 { return nil }
        return isCluster ? text.unicodeScalars.first : Unicode.Scalar(value)
    }

    private static let clusters = Clusters(limit: 1 << 16)

    /// Every cluster shown so far, and what each was while it grew. Never emptied, as any cell may name one; real text has some thousands. A program that
    /// makes up ever new ones fills it, and further new clusters then show their first character only.
    final class Clusters: @unchecked Sendable {
        private let limit: Int
        private let lock = NSLock()
        private var texts: [String] = []
        /// By scalars, not by `String`, which counts different sequences as equal.
        private var indexes: [[Unicode.Scalar]: UInt32] = [:]

        init(limit: Int) { self.limit = limit }

        /// Nil for a new one when the table is full.
        func index(of scalars: [Unicode.Scalar]) -> UInt32? {
            lock.withLock {
                if let known = indexes[scalars] { return known }
                guard texts.count < limit else { return nil }
                var text = ""
                text.unicodeScalars.append(contentsOf: scalars)
                texts.append(text)
                indexes[scalars] = UInt32(texts.count - 1)
                return UInt32(texts.count - 1)
            }
        }

        func text(_ index: UInt32) -> String { lock.withLock { texts[Int(index)] } }
    }
}
