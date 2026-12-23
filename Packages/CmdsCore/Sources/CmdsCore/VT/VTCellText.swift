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

    /// The value `packed` gave.
    init(packed: UInt32) { value = packed }

    /// Of a cluster what fits when the table is full.
    init(text: String) {
        var cell = VTCellText.empty, quota = Int.max
        for scalar in text.unicodeScalars { cell = cell.adding(scalar, quota: &quota) ?? cell }
        self = cell
    }

    /// This text and one more scalar; nil when that is a cluster nobody showed before and `quota` or the table is used up.
    func adding(_ scalar: Unicode.Scalar, quota: inout Int) -> VTCellText? {
        if isEmpty { return VTCellText(scalar) }
        return Self.clusters.index(of: .init(before: value, last: scalar.value), quota: &quota)
            .map { VTCellText(value: Self.clusterFlag | $0) }
    }

    var isEmpty: Bool { value == 0 }

    private var isCluster: Bool { value & Self.clusterFlag != 0 }

    var text: String {
        if value == 0 { return "" }
        if !isCluster { return Unicode.Scalar(value).map { String(Character($0)) } ?? "" }
        var text = ""
        text.unicodeScalars.append(contentsOf: scalars)
        return text
    }

    var firstScalar: Unicode.Scalar? { isCluster ? scalars.first : value == 0 ? nil : Unicode.Scalar(value) }

    var scalars: [Unicode.Scalar] {
        var out: [Unicode.Scalar] = [], next = self
        while next.isCluster {
            let link = Self.clusters.link(next.value & ~Self.clusterFlag)
            if let scalar = Unicode.Scalar(link.last) { out.append(scalar) }
            next = VTCellText(value: link.before)
        }
        if next.value != 0, let scalar = Unicode.Scalar(next.value) { out.append(scalar) }
        return out.reversed()
    }

    private static let clusters = Clusters(limit: 1 << 21)

    /// Every cluster shown so far, each as the text before its last scalar and that scalar: some 30 bytes. Never emptied,
    /// as any cell may name one. Real text has some thousands; each terminal may add only so many (`VTScreen`), so one
    /// that makes up ever new ones does not take the room of the others.
    final class Clusters: @unchecked Sendable {
        struct Link: Hashable {
            /// A `VTCellText.value`.
            var before: UInt32
            var last: UInt32
        }

        private let limit: Int
        private let lock = NSLock()
        private var links: [Link] = []
        private var indexes: [Link: UInt32] = [:]

        init(limit: Int) { self.limit = limit }

        /// Nil for a new one without room for it.
        func index(of link: Link, quota: inout Int) -> UInt32? {
            lock.withLock {
                if let known = indexes[link] { return known }
                guard quota > 0, links.count < limit else { return nil }
                quota -= 1
                links.append(link)
                indexes[link] = UInt32(links.count - 1)
                return UInt32(links.count - 1)
            }
        }

        func link(_ index: UInt32) -> Link { lock.withLock { links[Int(index)] } }
    }
}
