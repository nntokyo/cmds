// Mouse reports, pastes and focus reports of the own terminal engine (#1047, docs/internals/terminal-engine.md
// stage 3): ports of libghostty's `input/mouse_encode.zig` and `input/paste.zig`, held to the cases of their tests
// (VTMouseEncoderTests).

/// A mouse button as libghostty numbers them (4-7 are the wheel).
public enum VTMouseButton: Int, Sendable {
    case unknown = 0, left, right, middle, four, five, six, seven, eight, nine, ten, eleven
}

/// A mouse press, release or move, at a point in the view in pixels (from its top left, padding included).
public struct VTMouseEvent: Sendable {
    public enum Action: Sendable { case press, release, motion }

    public var action: Action
    /// nil: no button (a move with none held).
    public var button: VTMouseButton?
    public var mods: VTKeyMods
    public var x: Float
    public var y: Float

    public init(action: Action = .press, button: VTMouseButton? = nil, mods: VTKeyMods = [], x: Float = 0,
                y: Float = 0) {
        self.action = action
        self.button = button
        self.mods = mods
        self.x = x
        self.y = y
    }
}

/// The view's size in pixels: the whole view, one cell, and the padding around the grid.
public struct VTMouseGeometry: Sendable, Equatable {
    public var width: UInt32, height: UInt32
    public var cellWidth: UInt32, cellHeight: UInt32
    public var paddingTop: UInt32 = 0, paddingBottom: UInt32 = 0, paddingLeft: UInt32 = 0, paddingRight: UInt32 = 0

    public init(width: UInt32, height: UInt32, cellWidth: UInt32, cellHeight: UInt32) {
        self.width = width
        self.height = height
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
    }

    /// Columns and rows that fit (at least 1 each).
    var grid: (columns: Int, rows: Int) {
        let width = width.subtractingClamped(paddingLeft.addingClamped(paddingRight))
        let height = height.subtractingClamped(paddingTop.addingClamped(paddingBottom))
        func fit(_ length: UInt32, _ cell: UInt32) -> Int {
            let count = Float(length) / Float(cell)
            return count.isFinite && count >= 1 ? Int(min(count, Float(UInt16.max))) : 1
        }
        return (fit(width, cellWidth), fit(height, cellHeight))
    }
}

private extension UInt32 {
    func subtractingClamped(_ other: UInt32) -> UInt32 { self > other ? self - other : 0 }
    func addingClamped(_ other: UInt32) -> UInt32 { let (sum, over) = addingReportingOverflow(other); return over ? .max : sum }
}

/// What the report depends on: the terminal's mouse modes and the view.
public struct VTMouseOptions: Sendable {
    /// Which events are reported (modes 9, 1000, 1002, 1003).
    public enum Tracking: Sendable { case none, x10, normal, button, any }
    /// How they are written (default X10 bytes; modes 1005, 1006, 1015, 1016).
    public enum Format: Sendable { case x10, utf8, sgr, urxvt, sgrPixels }

    public var tracking = Tracking.none
    public var format = Format.x10
    public var geometry: VTMouseGeometry
    /// A button is held (a drag outside the view is still reported).
    public var anyButtonPressed = false

    public init(tracking: Tracking = .none, format: Format = .x10, geometry: VTMouseGeometry,
                anyButtonPressed: Bool = false) {
        self.tracking = tracking
        self.format = format
        self.geometry = geometry
        self.anyButtonPressed = anyButtonPressed
    }
}

/// Mouse reports; keeps the last cell reported so moves within one cell are sent once.
public struct VTMouseEncoder: Sendable {
    /// The cell of the last report (column, row).
    public var lastCell: (column: Int, row: Int)?

    public init() {}

    /// The bytes for the event (none when the modes do not report it).
    public mutating func encode(_ event: VTMouseEvent, _ options: VTMouseOptions) -> [UInt8] {
        guard Self.shouldReport(event, options) else { return [] }
        let geometry = options.geometry
        // Outside the view only drags are reported, and only in the modes that report motion.
        if event.action != .release, Self.isOutside(event, geometry) {
            guard options.tracking == .button || options.tracking == .any, options.anyButtonPressed else { return [] }
        }
        let cell = Self.cell(event, geometry)
        if event.action == .motion, options.format != .sgrPixels, let lastCell,
           lastCell.column == cell.column, lastCell.row == cell.row {
            return []
        }
        lastCell = cell
        guard let code = Self.buttonCode(event, options) else { return [] }
        let final = event.action == .release ? "m" : "M"
        switch options.format {
        case .x10:
            guard cell.column <= 222, cell.row <= 222 else { return [] } // X10 bytes reach 223 only
            return [0x1B, UInt8(ascii: "["), UInt8(ascii: "M"), 32 + code, UInt8(33 + cell.column), UInt8(33 + cell.row)]
        case .utf8:
            var out: [UInt8] = [0x1B, UInt8(ascii: "["), UInt8(ascii: "M")]
            for value in [32 + UInt32(code), UInt32(cell.column + 33), UInt32(cell.row + 33)] {
                guard let scalar = Unicode.Scalar(value) else { return [] }
                out += Array(String(Character(scalar)).utf8)
            }
            return out
        case .sgr:
            return Array("\u{1B}[<\(code);\(cell.column + 1);\(cell.row + 1)\(final)".utf8)
        case .urxvt:
            return Array("\u{1B}[\(32 + Int(code));\(cell.column + 1);\(cell.row + 1)M".utf8)
        case .sgrPixels:
            let x = Self.pixel(Double(event.x) - Double(geometry.paddingLeft))
            let y = Self.pixel(Double(event.y) - Double(geometry.paddingTop))
            return Array("\u{1B}[<\(code);\(x);\(y)\(final)".utf8)
        }
    }

    static func shouldReport(_ event: VTMouseEvent, _ options: VTMouseOptions) -> Bool {
        switch options.tracking {
        case .none: return false
        case .x10: return event.action == .press && [.left, .middle, .right].contains(event.button)
        case .normal: return event.action != .motion
        case .button: return event.button != nil
        case .any: return true
        }
    }

    static func buttonCode(_ event: VTMouseEvent, _ options: VTMouseOptions) -> UInt8? {
        var code: UInt8
        if let button = event.button, event.action != .release || options.format == .sgr || options.format == .sgrPixels {
            switch button {
            case .left: code = 0
            case .middle: code = 1
            case .right: code = 2
            case .four: code = 64
            case .five: code = 65
            case .six: code = 66
            case .seven: code = 67
            case .eight: code = 128
            case .nine: code = 129
            case .unknown, .ten, .eleven: return nil
            }
        } else {
            code = 3 // no button, or a release in the formats that cannot say which
        }
        if options.tracking != .x10 {
            if event.mods.contains(.shift) { code += 4 }
            if event.mods.contains(.alt) { code += 8 }
            if event.mods.contains(.ctrl) { code += 16 }
        }
        if event.action == .motion { code += 32 }
        return code
    }

    static func isOutside(_ event: VTMouseEvent, _ geometry: VTMouseGeometry) -> Bool {
        !(event.x >= 0 && event.y >= 0 && event.x <= Float(geometry.width) && event.y <= Float(geometry.height))
    }

    /// The cell under the point, clamped to the grid.
    static func cell(_ event: VTMouseEvent, _ geometry: VTMouseGeometry) -> (column: Int, row: Int) {
        let grid = geometry.grid
        func index(_ position: Float, _ padding: UInt32, _ cell: UInt32, _ count: Int) -> Int {
            let offset = max(0, Double(position) - Double(padding)) / Double(cell)
            guard offset.isFinite else { return offset > 0 ? count - 1 : 0 }
            return Int(min(offset, Double(count - 1)))
        }
        return (index(event.x, geometry.paddingLeft, geometry.cellWidth, grid.columns),
                index(event.y, geometry.paddingTop, geometry.cellHeight, grid.rows))
    }

    /// A pixel coordinate for SGR pixel reports, rounded and kept in Int32.
    private static func pixel(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(max(Double(Int32.min), min(Double(Int32.max), value.rounded())))
    }
}

// MARK: Paste

public enum VTPaste {
    static let bracketedPrefix = Array("\u{1B}[200~".utf8), bracketedSuffix = Array("\u{1B}[201~".utf8)

    /// Bytes xterm turns into spaces in any pasted or dropped text, so a paste cannot carry Ctrl+C, ESC sequences
    /// or the tty's editing keys.
    static let stripped: Set<UInt8> = [0x00, 0x08, 0x05, 0x04, 0x1B, 0x7F, 0x03, 0x1C, 0x15, 0x1A, 0x11, 0x13,
                                       0x17, 0x16, 0x12, 0x0F]

    /// The bytes to write for pasted data: unsafe bytes as spaces, then the bracketed-paste frame (mode 2004) or,
    /// without it, newlines as carriage returns.
    public static func encode(_ data: [UInt8], bracketed: Bool) -> [UInt8] {
        var body = data.map { stripped.contains($0) ? UInt8(ascii: " ") : $0 }
        if bracketed { return bracketedPrefix + body + bracketedSuffix }
        for i in body.indices where body[i] == 0x0A { body[i] = 0x0D }
        return body
    }

    /// Data that could run a command when pasted: a line break, or the end of a bracketed paste.
    public static func isSafe(_ data: [UInt8]) -> Bool {
        !data.contains(0x0A) && !data.contains(0x0D) && !contains(data, bracketedSuffix)
    }

    /// As `isSafe`, but with bracketed paste on line breaks are fine (the program gets the paste as one unit).
    public static func isSafe(_ data: [UInt8], bracketed: Bool) -> Bool {
        bracketed ? !contains(data, bracketedSuffix) : isSafe(data)
    }

    private static func contains(_ data: [UInt8], _ needle: [UInt8]) -> Bool {
        guard data.count >= needle.count else { return false }
        return (0...(data.count - needle.count)).contains { data[$0..<($0 + needle.count)].elementsEqual(needle) }
    }
}
