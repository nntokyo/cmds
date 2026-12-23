import Foundation

/// A history row in little memory (#1047): the blank cells at its end left out, one byte a cell while the text is
/// Latin-1 and nothing is wide (four otherwise), and style, link and meaning once for each run of cells that share them.
/// `row` gives back exactly the row it was made of.
struct VTPackedRow: Sendable {
    private struct Header {
        var columns: UInt32
        var cells: UInt32
        var runs: UInt32
        var wrapped: Bool
        var isWide: Bool
        var prompt: VTRowPrompt
    }

    /// Cells in a row that differ in their text and width only.
    private struct Run {
        var end: UInt32
        var cell: VTCell
    }

    /// Header, runs, cells: read and written by this process only.
    private let bytes: ContiguousArray<UInt8>
    private static let headerSize = MemoryLayout<Header>.stride, runSize = MemoryLayout<Run>.stride

    init(_ row: VTRow) {
        bytes = row.cells.withUnsafeBufferPointer { cells in
            var count = cells.count
            // Most rows end in many blanks: some at a time first.
            Self.blanks.withUnsafeBytes { blanks in
                while count >= Self.blanks.count,
                      memcmp(cells.baseAddress! + count - Self.blanks.count, blanks.baseAddress!, blanks.count) == 0 {
                    count -= Self.blanks.count
                }
            }
            while count > 0, cells[count - 1].glyph.isEmpty, cells[count - 1] == .blank { count -= 1 }
            var runs = 0, isWide = false
            for i in 0..<count {
                if i == 0 || !Self.shareRun(cells, i) { runs += 1 }
                if cells[i].glyph.value > 0xFF || cells[i].width != 1 { isWide = true }
            }
            let size = Self.headerSize + runs * Self.runSize + count * (isWide ? 4 : 1)
            return ContiguousArray(unsafeUninitializedCapacity: size) { buffer, used in
                let out = UnsafeMutableRawPointer(buffer.baseAddress!)
                // Padding between the fields is written too.
                out.initializeMemory(as: UInt8.self, repeating: 0, count: Self.headerSize + runs * Self.runSize)
                out.storeBytes(of: Header(columns: UInt32(cells.count), cells: UInt32(count), runs: UInt32(runs),
                                          wrapped: row.wrapped, isWide: isWide, prompt: row.prompt), as: Header.self)
                let text = out + Self.headerSize + runs * Self.runSize
                var run = -1
                for i in 0..<count {
                    let cell = cells[i]
                    if i == 0 || !Self.shareRun(cells, i) {
                        run += 1
                        (out + Self.headerSize + run * Self.runSize).storeBytes(of: Run(end: 0, cell: cell), as: Run.self)
                    }
                    (out + Self.headerSize + run * Self.runSize).storeBytes(of: UInt32(i + 1), as: UInt32.self)
                    if isWide {
                        // A cluster's flag is bit 31 and its number small; a scalar has 21 bits.
                        text.storeBytes(of: cell.glyph.value | UInt32(cell.width) << 28, toByteOffset: i * 4, as: UInt32.self)
                    } else {
                        text.storeBytes(of: UInt8(truncatingIfNeeded: cell.glyph.value), toByteOffset: i, as: UInt8.self)
                    }
                }
                used = size
            }
        }
    }

    /// Whether two cells are the same byte for byte: then they are equal. (Equal cells may differ in unused bytes.)
    @inline(__always)
    private static func sameBytes(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer, _ range: Range<Int>) -> Bool {
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            if a.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                != b.loadUnaligned(fromByteOffset: offset, as: UInt64.self) { return false }
            offset += 8
        }
        while offset < range.upperBound {
            if a.load(fromByteOffset: offset, as: UInt8.self) != b.load(fromByteOffset: offset, as: UInt8.self) { return false }
            offset += 1
        }
        return true
    }

    private static let cellSize = MemoryLayout<VTCell>.stride
    private static let blanks = [VTCell](repeating: .blank, count: 16)
    /// The bytes between the glyph and the width.
    private static let attributes = MemoryLayout<VTCell>.offset(of: \.style)!..<MemoryLayout<VTCell>.offset(of: \.width)!

    /// Whether the cell at `i` belongs to the run of the one before it.
    @inline(__always)
    private static func shareRun(_ cells: UnsafeBufferPointer<VTCell>, _ i: Int) -> Bool {
        let cell = UnsafeRawPointer(cells.baseAddress! + i)
        return sameBytes(cell, cell - cellSize, attributes) || cells[i].sharesAttributes(with: cells[i - 1])
    }

    var row: VTRow {
        bytes.withUnsafeBytes { raw in
            let header = raw.loadUnaligned(as: Header.self), runs = Int(header.runs), count = Int(header.cells)
            let text = Self.headerSize + runs * Self.runSize
            let cells = [VTCell](unsafeUninitializedCapacity: Int(header.columns)) { out, used in
                var i = 0
                for r in 0..<runs {
                    let run = raw.loadUnaligned(fromByteOffset: Self.headerSize + r * Self.runSize, as: Run.self)
                    var cell = run.cell
                    while i < Int(run.end) {
                        if header.isWide {
                            let value = raw.loadUnaligned(fromByteOffset: text + i * 4, as: UInt32.self)
                            cell.glyph = VTCellText(packed: value & ~(7 << 28))
                            cell.width = UInt8(value >> 28 & 7)
                        } else {
                            cell.glyph = VTCellText(ascii: raw[text + i])
                            cell.width = 1
                        }
                        out.initializeElement(at: i, to: cell)
                        i += 1
                    }
                }
                for i in count..<Int(header.columns) { out.initializeElement(at: i, to: .blank) }
                used = Int(header.columns)
            }
            return VTRow(cells: cells, wrapped: header.wrapped, prompt: header.prompt)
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
