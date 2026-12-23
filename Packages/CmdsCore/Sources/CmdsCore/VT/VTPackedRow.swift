import Foundation

/// A history row in little memory (#1047): the blank cells at its end left out, one byte a cell while the text is
/// Latin-1 and nothing is wide (four otherwise), and style, link and meaning once for each run of cells that share them, or
/// not at all when no cell has any.
/// `row` gives back exactly the row it was made of.
struct VTPackedRow: Sendable {
    private struct Header {
        var cells: UInt32
        /// None with cells: all of them have the attributes of a blank one, as most output has.
        var runs: UInt32
        /// In one byte, so the header takes 12: every row of a history has one.
        private var flags: UInt8
        var prompt: VTRowPrompt

        init(cells: Int, runs: Int, row: VTRow, isWide: Bool) {
            (self.cells, self.runs, prompt) = (UInt32(cells), UInt32(runs), row.prompt)
            flags = (row.wrapped ? 1 : 0) | (row.hasEdge ? 2 : 0) | (row.continues ? 4 : 0) | (isWide ? 8 : 0)
        }

        var wrapped: Bool { flags & 1 != 0 }
        var hasEdge: Bool { flags & 2 != 0 }
        var continues: Bool { flags & 4 != 0 }
        var isWide: Bool { flags & 8 != 0 }
    }

    /// Cells in a row that differ in their text and width only.
    private struct Run {
        var end: UInt32
        var cell: VTCell
    }

    /// Header, runs, cells: read and written by this process only.
    private let bytes: ContiguousArray<UInt8>
    /// The row's width: may change to any that its cells fit in (`fit`).
    var columns: Int
    private static let headerSize = MemoryLayout<Header>.stride, runSize = MemoryLayout<Run>.stride

    static let empty = VTPackedRow(VTRow(columns: 0))

    /// The memory it takes, about: its bytes, the array's own 32 and its place in the history.
    var size: Int { bytes.count + 32 + MemoryLayout<Self>.stride }

    init(_ row: VTRow) {
        columns = row.cells.count
        bytes = row.cells.withUnsafeBufferPointer { cells in
            var count = row.used
            // Most rows end in many blanks: some at a time first.
            Self.blanks.withUnsafeBytes { blanks in
                while count >= Self.blanks.count,
                      memcmp(cells.baseAddress! + count - Self.blanks.count, blanks.baseAddress!, blanks.count) == 0 {
                    count -= Self.blanks.count
                }
            }
            while count > 0, cells[count - 1].glyph.isEmpty, cells[count - 1] == .blank { count -= 1 }
            return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: max(count, 1)) { ends in
                // Where each run ends, and whether a byte is enough for every cell.
                var runs = 0, wide: UInt32 = 0
                if count > 0 {
                    var attributes = Attributes(cells.baseAddress!)
                    for i in 0..<count {
                        let next = Attributes(cells.baseAddress! + i)
                        // Equal cells may differ in unused bytes; the fields decide then.
                        if next.differ(from: attributes), !cells[i].sharesAttributes(with: cells[i - 1]) {
                            ends[runs] = UInt32(i)
                            runs += 1
                        }
                        attributes = next
                        wide |= cells[i].glyph.value & ~0xFF | UInt32(cells[i].width ^ 1)
                    }
                    ends[runs] = UInt32(count)
                    runs = runs == 0 && cells[0].sharesAttributes(with: .blank) ? 0 : runs + 1
                }
                return Self.packed(row, cells, count, runs: UnsafeBufferPointer(rebasing: ends[0..<runs]), isWide: wide != 0)
            }
        }
    }

    private static func packed(_ row: VTRow, _ cells: UnsafeBufferPointer<VTCell>, _ count: Int,
                               runs: UnsafeBufferPointer<UInt32>, isWide: Bool) -> ContiguousArray<UInt8> {
        let start = headerSize + runs.count * runSize, size = start + count * (isWide ? 4 : 1)
        return ContiguousArray(unsafeUninitializedCapacity: size) { buffer, used in
            let out = UnsafeMutableRawPointer(buffer.baseAddress!)
            // Padding between the fields is written too.
            out.initializeMemory(as: UInt8.self, repeating: 0, count: start)
            out.storeBytes(of: Header(cells: count, runs: runs.count, row: row, isWide: isWide), as: Header.self)
            var first = 0
            for (r, end) in runs.enumerated() {
                (out + headerSize + r * runSize).storeBytes(of: Run(end: end, cell: cells[first]), as: Run.self)
                first = Int(end)
            }
            if isWide {
                for i in 0..<count {
                    // A cluster's flag is bit 31 and its number small; a scalar has 21 bits.
                    out.storeBytes(of: cells[i].glyph.value | UInt32(cells[i].width) << 28, toByteOffset: start + i * 4,
                                   as: UInt32.self)
                }
            } else {
                let text = buffer.baseAddress! + start
                for i in 0..<count { text[i] = UInt8(truncatingIfNeeded: cells[i].glyph.value) }
            }
            used = size
        }
    }

    /// A cell's bytes after its glyph but for the width, which changes from cell to cell in wide text.
    private struct Attributes {
        private let words: (UInt64, UInt64, UInt64, UInt64)

        @inline(__always)
        init(_ cell: UnsafePointer<VTCell>) {
            assert(MemoryLayout<VTCell>.offset(of: \.style) == 4 && MemoryLayout<VTCell>.offset(of: \.width) == 33
                && MemoryLayout<VTCell>.stride == 36)
            let raw = UnsafeRawPointer(cell)
            words = (raw.loadUnaligned(fromByteOffset: 4, as: UInt64.self), raw.loadUnaligned(fromByteOffset: 12, as: UInt64.self),
                     raw.loadUnaligned(fromByteOffset: 20, as: UInt64.self), raw.loadUnaligned(fromByteOffset: 28, as: UInt64.self) & ~(0xFF << 40))
        }

        /// One test for all of them, without a branch for each. (A `SIMD4` compiles to some twenty instructions here.)
        @inline(__always)
        func differ(from other: Attributes) -> Bool {
            (words.0 ^ other.words.0) | (words.1 ^ other.words.1) | (words.2 ^ other.words.2) | (words.3 ^ other.words.3) != 0
        }
    }

    private static let blanks = [VTCell](repeating: .blank, count: 16)

    var row: VTRow {
        bytes.withUnsafeBytes { raw in
            let header = raw.loadUnaligned(as: Header.self), runs = Int(header.runs), count = Int(header.cells)
            let text = Self.headerSize + runs * Self.runSize
            let cells = [VTCell](unsafeUninitializedCapacity: columns) { out, used in
                var i = 0
                func fill(to end: Int, like attributes: VTCell) {
                    var cell = attributes
                    while i < end {
                        Self.read(&cell, at: i, in: raw, text: text, isWide: header.isWide)
                        out.initializeElement(at: i, to: cell)
                        i += 1
                    }
                }
                for r in 0..<runs {
                    let run = raw.loadUnaligned(fromByteOffset: Self.headerSize + r * Self.runSize, as: Run.self)
                    fill(to: Int(run.end), like: run.cell)
                }
                if runs == 0 { fill(to: count, like: .blank) }
                for i in count..<columns { out.initializeElement(at: i, to: .blank) }
                used = columns
            }
            return VTRow(cells: cells, used: count, wrapped: header.wrapped, hasEdge: header.hasEdge, continues: header.continues,
                         prompt: header.prompt)
        }
    }

    /// How many cells are kept: those after them are blank.
    var storedCells: Int { bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Header.self).cells) } }
    /// A cell of it has text.
    var hasText: Bool { storedCells > 0 && row.cells.contains { !$0.glyph.isEmpty } }
    var wrapped: Bool { bytes.withUnsafeBytes { $0.loadUnaligned(as: Header.self).wrapped } }
    var continues: Bool { bytes.withUnsafeBytes { $0.loadUnaligned(as: Header.self).continues } }
    var prompt: VTRowPrompt { bytes.withUnsafeBytes { $0.loadUnaligned(as: Header.self).prompt } }

    /// What a reflow to `columns` makes of it.
    enum Fit {
        /// A line of its own: it only gets the new width.
        case whole
        /// The same, but nothing is in it.
        case blank
        /// Its cells have to be looked at.
        case no
    }

    func fit(_ columns: Int) -> Fit {
        bytes.withUnsafeBytes { raw in
            let header = raw.loadUnaligned(as: Header.self), count = Int(header.cells)
            if header.wrapped || header.continues || count > columns { return .no }
            if count == 0 { return header.prompt == .none ? .blank : .whole }
            // Blanks at the end that are kept for their style alone are dropped.
            let text = Self.headerSize + Int(header.runs) * Self.runSize
            let hasText = header.isWide ? raw.loadUnaligned(fromByteOffset: text + (count - 1) * 4, as: UInt32.self) & ~(7 << 28) != 0
                : raw[text + count - 1] != 0
            return hasText || !cell(at: count - 1).isUnused ? .whole : .no
        }
    }

    /// One cell of `row`, without making the others.
    func cell(at column: Int) -> VTCell {
        bytes.withUnsafeBytes { raw in
            let header = raw.loadUnaligned(as: Header.self), runs = Int(header.runs)
            guard column < Int(header.cells) else { return .blank }
            var cell = VTCell.blank
            if runs > 0 {
                var r = 0
                while raw.loadUnaligned(fromByteOffset: Self.headerSize + r * Self.runSize, as: UInt32.self) <= column { r += 1 }
                cell = raw.loadUnaligned(fromByteOffset: Self.headerSize + r * Self.runSize, as: Run.self).cell
            }
            Self.read(&cell, at: column, in: raw, text: Self.headerSize + runs * Self.runSize, isWide: header.isWide)
            return cell
        }
    }

    /// Sets the glyph and the width of the cell at `column`; `text` is where the cells begin.
    @inline(__always)
    private static func read(_ cell: inout VTCell, at column: Int, in raw: UnsafeRawBufferPointer, text: Int, isWide: Bool) {
        if isWide {
            let value = raw.loadUnaligned(fromByteOffset: text + column * 4, as: UInt32.self)
            cell.glyph = VTCellText(packed: value & ~(7 << 28))
            cell.width = UInt8(value >> 28 & 7)
        } else {
            cell.glyph = VTCellText(ascii: raw[text + column])
            cell.width = 1
        }
    }

    /// The OSC 8 links its cells have.
    func forEachLink(_ body: (Int32) -> Void) {
        bytes.withUnsafeBytes { raw in
            for r in 0..<Int(raw.loadUnaligned(as: Header.self).runs) {
                let link = raw.loadUnaligned(fromByteOffset: Self.headerSize + r * Self.runSize, as: Run.self).cell.link
                if link != 0 { body(link) }
            }
        }
    }
}
