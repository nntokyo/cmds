import Foundation
@testable import CmdsCore

/// The terminal corpus (#1047, docs/internals/terminal-engine.md "Corpus"): byte streams recorded from real programs
/// with `script -r`, replayed into `VTTerminal` and compared cell by cell with libghostty's screens of the same bytes.
///
/// A case is a folder in `VTCorpus/` with:
/// - `output.rec`: the recording (`script -q -r output.rec -F command`); only its output records are replayed.
/// - `case.json`: `{"columns": 80, "rows": 24}`, the pane size it was recorded in, and optionally `"resizes"`:
///   `[{"offset": 1234, "columns": 100, "rows": 30}]`, sizes the pane took after that many output bytes.
/// - `libghostty.json` (optional): libghostty's screen after the same bytes, `{"rows": [StyledRow], "history":
///   [StyledRow], "cursor": [row, column]}`, rows as `{"text": "…", "runs": [[column, length, …]]}`.
enum VTCorpus {
    /// Most output a case may have (the design's bound); its files are checked before they are read.
    static let maxCaseBytes = 4 << 20
    /// Largest `output.rec` read: the output plus input records and headers.
    static let maxRecordingBytes = 2 * maxCaseBytes

    struct Case {
        let name: String
        let output: [UInt8]
        let meta: Meta
        let expected: Screen?
    }

    struct Meta: Decodable {
        struct Resize: Decodable {
            let offset: Int
            let columns: Int
            let rows: Int
        }
        let columns: Int
        let rows: Int
        var resizes: [Resize] = []

        enum CodingKeys: CodingKey { case columns, rows, resizes }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            columns = try c.decode(Int.self, forKey: .columns)
            rows = try c.decode(Int.self, forKey: .rows)
            resizes = try c.decodeIfPresent([Resize].self, forKey: .resizes) ?? []
        }
    }

    /// A screen as either engine gives it.
    struct Screen: Codable, Equatable {
        struct Row: Codable, Equatable {
            var text: String
            var runs: [StyleRun]
            /// The width of each character of `text`, when the engine knows its cells (the own engine). libghostty's
            /// rows carry only text, so their widths are taken from `VTWidth`.
            var widths: [Int]? = nil
        }
        var rows: [Row]
        var history: [Row] = []
        /// Row and column, 0-based.
        var cursor: [Int]

        init(rows: [Row], history: [Row], cursor: [Int]) {
            self.rows = rows
            self.history = history
            self.cursor = cursor
        }

        enum CodingKeys: CodingKey { case rows, history, cursor }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            rows = try c.decode([Row].self, forKey: .rows)
            history = try c.decodeIfPresent([Row].self, forKey: .history) ?? []
            cursor = try c.decode([Int].self, forKey: .cursor)
        }

        init(_ terminal: VTTerminal, historyRows: Int) {
            rows = terminal.screen.grid.map(Self.row)
            history = terminal.screen.scrollback.suffix(max(0, historyRows)).map(Self.row)
            cursor = [terminal.screen.cursorRow, terminal.screen.cursorColumn]
        }

        /// A row of the own engine with the width of each of its characters.
        static func row(_ vtRow: VTRow) -> Row {
            let styled = VTScreen.styled(vtRow)
            var widths: [Int] = []
            var joined = ""
            for cell in vtRow.cells where !cell.isWideTail {
                joined += cell.text.isEmpty ? " " : cell.text
                widths.append(max(1, Int(cell.width)))
            }
            // Cells whose text joins the one before (an orphan mark) do not map one to one: widths unknown.
            let count = styled.text.count
            let known = joined.count == widths.count && count <= widths.count
            return Row(text: styled.text, runs: styled.runs, widths: known ? Array(widths.prefix(count)) : nil)
        }
    }

    enum LoadError: Error, CustomStringConvertible {
        case truncated(offset: Int)
        case tooLarge(Int)
        case badSize(String)
        case badRecord(offset: Int)
        case fileTooLarge(String)

        var description: String {
            switch self {
            case .truncated(let offset): return "recording ends inside a record at byte \(offset)"
            case .tooLarge(let bytes): return "case output is \(bytes) bytes, more than \(maxCaseBytes)"
            case .badSize(let why): return "bad case.json: \(why)"
            case .badRecord(let offset): return "record at byte \(offset) has an unknown direction"
            case .fileTooLarge(let name): return "\(name) is larger than the corpus allows"
            }
        }
    }

    /// The folder next to this file.
    static var folder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("VTCorpus")
    }

    static func cases() throws -> [Case] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix(".") }.sorted()
        return try names.map { try load($0) }
    }

    static func load(_ name: String) throws -> Case {
        let dir = folder.appendingPathComponent(name)
        /// A file's bytes, refused before reading when it is larger than `limit`.
        func read(_ file: String, limit: Int) throws -> Data {
            let url = dir.appendingPathComponent(file)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= limit else { throw LoadError.fileTooLarge(file) }
            return try Data(contentsOf: url)
        }
        let output = try outputRecords(read("output.rec", limit: maxRecordingBytes))
        guard output.count <= maxCaseBytes else { throw LoadError.tooLarge(output.count) }
        let meta = try JSONDecoder().decode(Meta.self, from: read("case.json", limit: 1 << 16))
        guard (1...VTScreen.maxColumns).contains(meta.columns), (1...VTScreen.maxRows).contains(meta.rows) else {
            throw LoadError.badSize("size \(meta.columns)x\(meta.rows)")
        }
        for resize in meta.resizes where resize.columns <= 0 || resize.rows <= 0 || resize.offset < 0
            || resize.offset > output.count {
            throw LoadError.badSize("resize at \(resize.offset)")
        }
        let expectedFile = "libghostty.json"
        let expected = FileManager.default.fileExists(atPath: dir.appendingPathComponent(expectedFile).path)
            ? try JSONDecoder().decode(Screen.self, from: read(expectedFile, limit: maxCaseBytes)) : nil
        return Case(name: name, output: output, meta: meta, expected: expected)
    }

    /// The output bytes of a macOS `script -r` recording. Each record is a header — length (UInt64), seconds
    /// (UInt64), microseconds (UInt32), direction (UInt32: `s` start, `i` input, `o` output, `e` end), little-endian
    /// — then `length` bytes. Input and the start/end records are skipped; another direction is a broken (or
    /// big-endian) file.
    static func outputRecords(_ data: Data) throws -> [UInt8] {
        guard data.count <= maxRecordingBytes else { throw LoadError.fileTooLarge("output.rec") }
        let bytes = [UInt8](data)
        var out: [UInt8] = []
        var i = 0
        func number(_ at: Int, _ size: Int) -> UInt64 {
            (0..<size).reduce(UInt64(0)) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) }
        }
        while i < bytes.count {
            guard bytes.count - i >= 24 else { throw LoadError.truncated(offset: i) }
            let length = number(i, 8)
            let direction = number(i + 20, 4)
            guard "sioe".utf8.contains(where: { UInt64($0) == direction }) else { throw LoadError.badRecord(offset: i) }
            i += 24
            guard length <= UInt64(bytes.count - i) else { throw LoadError.truncated(offset: i - 24) }
            if direction == UInt64(UInt8(ascii: "o")) { out += bytes[i..<i + Int(length)] }
            i += Int(length)
        }
        return out
    }

    /// Feeds `output` in pieces cut where `cuts` says (sorted offsets), taking the case's resizes at their offsets.
    static func replay(_ c: Case, cuts: [Int] = []) -> VTTerminal {
        var terminal = VTTerminal(rows: c.meta.rows, columns: c.meta.columns)
        var stops = Set(cuts.filter { $0 > 0 && $0 < c.output.count })
        for resize in c.meta.resizes where resize.offset > 0 && resize.offset < c.output.count { stops.insert(resize.offset) }
        // A resize at offset 0 comes before any output; one at the end after all of it.
        for resize in c.meta.resizes where resize.offset == 0 { terminal.resize(rows: resize.rows, columns: resize.columns) }
        var start = 0
        for stop in stops.sorted() + [c.output.count] {
            terminal.feed(c.output[start..<stop])
            for resize in c.meta.resizes where resize.offset == stop && stop > 0 {
                terminal.resize(rows: resize.rows, columns: resize.columns)
            }
            start = stop
        }
        return terminal
    }

    /// `count` random cut points in `0..<length`, from a seeded generator so a failure can be replayed.
    static func randomCuts(length: Int, count: Int, seed: UInt64) -> [Int] {
        guard length > 1, count > 0 else { return [] }
        var generator = SplitMix64(seed: seed)
        return (0..<count).map { _ in Int(generator.next() % UInt64(length - 1)) + 1 }.sorted()
    }

    // MARK: Compare

    /// One cell laid out from a `StyledRow`: what is drawn there, how wide it is (0: a wide tail) and its style.
    struct Cell: Equatable {
        var text: String
        var width: Int
        var style: TerminalStyle
    }

    /// A row's cells: graphemes laid out by their width (the row's own widths, else `VTWidth`), blanks after them,
    /// styles from the runs. At least `columns` cells, more when the text or a run goes past the edge (up to
    /// `VTScreen.maxColumns`), so nothing past the edge is dropped unseen. Spaces and blanks are the same cell.
    static func cells(_ row: Screen.Row, columns: Int) -> [Cell] {
        let limit = VTScreen.maxColumns
        var laid: [Cell] = []
        let widths = row.widths.flatMap { $0.count == row.text.count ? $0 : nil }
        for (i, character) in row.text.enumerated() where laid.count < limit {
            let width = min(2, max(1, widths?[i] ?? VTWidth.width(of: Array(character.unicodeScalars))))
            laid.append(Cell(text: character == " " ? "" : String(character), width: width, style: .plain))
            if width == 2 { laid.append(Cell(text: "", width: 0, style: .plain)) }
        }
        let runEnd = row.runs.map { $0.length > limit - min($0.column, limit) ? limit : $0.column + $0.length }.max() ?? 0
        let count = min(limit, max(max(0, columns), laid.count, runEnd))
        var cells = Array(laid.prefix(count))
        cells += Array(repeating: Cell(text: "", width: 1, style: .plain), count: count - cells.count)
        for run in row.runs {
            let lower = max(0, run.column)
            let upper = run.length > count - min(lower, count) ? count : min(count, lower + max(0, run.length))
            guard lower < upper else { continue }
            for c in lower..<upper { cells[c].style = run.style }
        }
        return cells
    }

    /// The first difference on a row.
    struct Difference: Equatable, CustomStringConvertible {
        enum Kind: String { case text, width, style, missingRow, cursor }
        var row: Int
        var column: Int
        var kind: Kind
        var expected: String
        var actual: String

        var description: String { "row \(row) col \(column) \(kind.rawValue): expected \(expected), got \(actual)" }
    }

    /// The first difference of each row (text first, then width, then style), then the cursor's. History rows are
    /// numbered below 0 (-1 the newest), compared from the newest up as far as both have rows.
    static func compare(expected: Screen, actual: Screen, columns: Int) -> [Difference] {
        var differences: [Difference] = []
        func compareRows(_ e: Screen.Row?, _ a: Screen.Row?, row: Int) {
            guard let e, let a else {
                differences.append(Difference(row: row, column: 0, kind: .missingRow,
                                              expected: e.map { "\"\($0.text)\"" } ?? "none",
                                              actual: a.map { "\"\($0.text)\"" } ?? "none"))
                return
            }
            var ec = cells(e, columns: columns), ac = cells(a, columns: columns)
            let width = max(ec.count, ac.count)
            let blank = Cell(text: "", width: 1, style: .plain)
            ec += Array(repeating: blank, count: width - ec.count)
            ac += Array(repeating: blank, count: width - ac.count)
            for kind in [Difference.Kind.text, .width, .style] {
                for c in 0..<width {
                    let (x, y) = (ec[c], ac[c])
                    let found: (String, String)?
                    switch kind {
                    case .text: found = x.text == y.text ? nil : ("\"\(x.text)\"", "\"\(y.text)\"")
                    case .width: found = x.width == y.width ? nil : ("\(x.width)", "\(y.width)")
                    default: found = x.style == y.style ? nil : (describe(x.style), describe(y.style))
                    }
                    if let (exp, act) = found {
                        differences.append(Difference(row: row, column: c, kind: kind, expected: exp, actual: act))
                        return
                    }
                }
            }
        }
        for r in 0..<max(expected.rows.count, actual.rows.count) {
            compareRows(expected.rows.indices.contains(r) ? expected.rows[r] : nil,
                        actual.rows.indices.contains(r) ? actual.rows[r] : nil, row: r)
        }
        // History from the newest row up; a row only one side has is a difference.
        for back in stride(from: 1, through: max(expected.history.count, actual.history.count), by: 1) {
            compareRows(back <= expected.history.count ? expected.history[expected.history.count - back] : nil,
                        back <= actual.history.count ? actual.history[actual.history.count - back] : nil, row: -back)
        }
        if expected.cursor != actual.cursor {
            differences.append(Difference(row: expected.cursor.first ?? 0, column: expected.cursor.last ?? 0,
                                          kind: .cursor, expected: "\(expected.cursor)", actual: "\(actual.cursor)"))
        }
        return differences
    }

    static func describe(_ style: TerminalStyle) -> String {
        guard !style.isPlain else { return "plain" }
        let wire = StyleRun(column: 0, length: 1, style: style)
        let data = (try? JSONEncoder().encode(wire)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// A small seeded generator (SplitMix64), so random cuts repeat for a seed.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
