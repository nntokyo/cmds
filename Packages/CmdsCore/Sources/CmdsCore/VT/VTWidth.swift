import Foundation

/// How many columns a character takes and which characters share a cell (#1047), by libghostty's tables and rules
/// (`unicode/grapheme.zig`, `uucode`), so a program's text has the same layout in both engines.
public enum VTWidth {
    /// Most scalars kept in one cell, as libghostty's `grapheme_max_len` and the first; more are dropped.
    public static let maxScalars = 65

    /// What the tables say of a scalar.
    struct Properties: Equatable {
        fileprivate let bits: UInt16
        /// Columns when it starts a cell: 0, 1 or 2.
        var width: Int { Int(bits & 3) }
        /// It leaves a cluster's width as it is; others make it 2.
        var isZeroInCluster: Bool { bits & 4 != 0 }
        /// The base of an emoji variation sequence.
        var isVariationBase: Bool { bits & 8 != 0 }
        var kind: VTGraphemeBreak.Class { .init(rawValue: UInt8(bits >> 4)) ?? .other }
    }

    static func properties(_ scalar: Unicode.Scalar) -> Properties {
        let value = Int(scalar.value)
        if value < lowPlanes.count { return Properties(bits: lowPlanes[value]) }
        return Properties(bits: bits(at: runIndex(scalar.value)))
    }

    /// Of every scalar of the first two planes, which hold nearly all text: made once.
    static let lowPlanes: [UInt16] = {
        var table = [UInt16](repeating: 0, count: 0x20000)
        for (index, run) in VTWidthTables.runs.enumerated() {
            let start = Int(run >> 10)
            guard start < table.count else { break }
            let next = index + 1 < VTWidthTables.runs.count ? Int(VTWidthTables.runs[index + 1] >> 10) : 0x110000
            for value in start..<min(next, table.count) { table[value] = bits(at: index) }
        }
        return table
    }()

    private static func bits(at index: Int) -> UInt16 { UInt16(VTWidthTables.runs[index] & 0x3FF) }

    private static func runIndex(_ value: UInt32) -> Int {
        var low = 0, high = VTWidthTables.runs.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if VTWidthTables.runs[middle] >> 10 <= value { low = middle } else { high = middle }
        }
        return low
    }

    /// Columns of a scalar that starts a cell; 0: it is not shown by itself.
    public static func width(of scalar: Unicode.Scalar) -> Int {
        if isControl(scalar) { return 0 }
        return scalar.value <= 0xFF ? 1 : properties(scalar).width
    }

    /// It takes two columns and never shares a cell with another such character: ideographs, kana, full-width forms.
    static func standsAlone(_ scalar: Unicode.Scalar) -> Bool {
        let properties = properties(scalar)
        return properties.width == 2 && properties.kind == .other
    }

    /// Where the run of characters that stand alone, in UTF-8 of three bytes each, that begins at `start` ends.
    static func endOfWideRun(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int {
        var end = start
        // Without U+0800 to U+0FFF, where nothing is wide, and U+D000 to U+DFFF, which has the surrogates.
        while end + 2 < bytes.count, (0xE1...0xEF).contains(bytes[end]), bytes[end] != 0xED,
              bytes[end + 1] & 0xC0 == 0x80, bytes[end + 2] & 0xC0 == 0x80,
              standsAlone(scalar(UnsafeBufferPointer(rebasing: bytes[end..<end + 3]), at: 0)) { end += 3 }
        return end
    }

    /// The character number `index` of text that has three valid bytes for each.
    @inline(__always)
    static func scalar(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Unicode.Scalar {
        let i = index * 3
        let value = UInt32(bytes[i] & 0x0F) << 12 | UInt32(bytes[i + 1] & 0x3F) << 6 | UInt32(bytes[i + 2] & 0x3F)
        return Unicode.Scalar(value) ?? "\u{FFFD}"
    }

    /// C0, DEL and C1: never printed.
    static func isControl(_ scalar: Unicode.Scalar) -> Bool { scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) }

    /// What a scalar that continues a cluster does to its width (`graphemeWidthEffect`).
    enum Effect { case ignored, none, wide, narrow }

    static func effect(of scalar: Unicode.Scalar, after previous: Unicode.Scalar) -> Effect {
        if scalar.value == 0xFE0F || scalar.value == 0xFE0E {
            // VS16 and VS15 count only right after a base of an emoji variation sequence; elsewhere they are dropped.
            guard properties(previous).isVariationBase else { return .ignored }
            return scalar.value == 0xFE0F ? .wide : .narrow
        }
        return properties(scalar).isZeroInCluster ? .none : .wide
    }

    /// Whether `scalar` continues `cluster`, the scalars of the cell before it. Nothing up to U+00FF does.
    public static func extends(_ scalar: Unicode.Scalar, cluster: [Unicode.Scalar]) -> Bool {
        guard scalar.value > 0xFF, var last = cluster.first else { return false }
        var breaks = VTGraphemeBreak()
        for next in cluster.dropFirst() {
            _ = breaks.isBreak(last, next)
            last = next
        }
        return !breaks.isBreak(last, scalar)
    }

    /// Columns of a cluster: 0, 1 or 2 (`graphemeWidth`).
    public static func width(of cluster: [Unicode.Scalar]) -> Int {
        guard var last = cluster.first else { return 0 }
        var width = width(of: last)
        for scalar in cluster.dropFirst() {
            switch effect(of: scalar, after: last) {
            case .ignored: continue
            case .none: break
            case .wide: width = 2
            case .narrow: width = 1
            }
            last = scalar
        }
        return width
    }
}
