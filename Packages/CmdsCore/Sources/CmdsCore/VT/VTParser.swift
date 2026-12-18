import Foundation

/// What `VTParser` found in the byte stream (#1047, docs/internals/terminal-engine.md stage 2).
public enum VTAction: Equatable, Sendable {
    /// A printable character (UTF-8 decoded; an invalid sequence gives U+FFFD).
    case print(Unicode.Scalar)
    /// A C0 or C1 control (BEL, BS, HT, LF, VT, FF, CR, SO, SI, IND, NEL, HTS, RI…).
    case execute(UInt8)
    /// `ESC [ … final`: `parameters` (each with its `:` sub-parameters), the private marker (`?`, `>`, `<`, `=`),
    /// intermediates (`space`…`/`) and the final byte.
    case csi(parameters: [[Int]], marker: UInt8?, intermediates: [UInt8], final: UInt8)
    /// `ESC intermediates final` (not CSI, OSC, DCS, SOS/PM/APC).
    case esc(intermediates: [UInt8], final: UInt8)
    /// `ESC ] … BEL` or `… ESC \`: the bytes between, as sent (callers split at the first `;`).
    case osc([UInt8])
    /// `ESC P … ESC \`: the CSI-like header, then the data string.
    case dcs(parameters: [[Int]], marker: UInt8?, intermediates: [UInt8], final: UInt8, data: [UInt8])
}

/// The DEC/ANSI parser state machine (after Paul Williams' "A parser for DEC's ANSI-compatible video terminals"),
/// with UTF-8 for printable text, `:` sub-parameters (SGR 4:3, 38:2::r:g:b) and bounded strings. Feed it bytes in
/// any chunks: state carries over between calls.
public struct VTParser: Sendable {
    /// Longest OSC or DCS string kept (bytes); the rest is dropped, the sequence still ends normally.
    public static let maxStringLength = 1 << 20
    /// Most parameters kept in one sequence (more are ignored, as xterm does).
    public static let maxParameters = 32

    private enum State: Sendable {
        case ground, escape, escapeIntermediate
        case csiEntry, csiParam, csiIntermediate, csiIgnore
        case oscString
        case dcsEntry, dcsParam, dcsIntermediate, dcsPassthrough, dcsIgnore
        case sosPmApcString
    }

    private var state: State = .ground
    private var intermediates: [UInt8] = []
    private var marker: UInt8?
    private var parameters: [[Int]] = []
    private var current: [Int] = []
    private var number: Int?
    private var tooMany = false
    private var string: [UInt8] = []
    private var dcsHeader: (parameters: [[Int]], marker: UInt8?, intermediates: [UInt8], final: UInt8)?
    /// An `ESC` seen inside a string: `\` after it ends the string (ST).
    private var stringEscape = false
    // UTF-8 being decoded in ground.
    private var utf8: UInt32 = 0
    private var utf8Needed = 0
    private var utf8Min: UInt32 = 0

    public init() {}

    /// Parses `bytes`, calling `emit` for each action in order.
    public mutating func feed<S: Sequence>(_ bytes: S, _ emit: (VTAction) -> Void) where S.Element == UInt8 {
        for byte in bytes { step(byte, emit) }
    }

    /// The actions of `bytes` (tests, small inputs).
    public mutating func actions<S: Sequence>(_ bytes: S) -> [VTAction] where S.Element == UInt8 {
        var out: [VTAction] = []
        feed(bytes) { out.append($0) }
        return out
    }

    private mutating func step(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        // Inside a string, ESC may start ST (ESC \); anything else after it ends the string and is parsed anew.
        if stringEscape {
            stringEscape = false
            endString(emit)
            if byte == 0x5C { return } // ST
            state = .escape
            clear()
            step(byte, emit)
            return
        }
        // Anywhere: CAN and SUB abort, ESC starts over (except in strings, above).
        switch byte {
        case 0x18, 0x1A:
            if isString { endString(emit, abort: true) }
            flushUTF8(emit)
            emit(.execute(byte))
            state = .ground
            return
        case 0x1B:
            if isString {
                stringEscape = true
                return
            }
            flushUTF8(emit)
            state = .escape
            clear()
            return
        default:
            break
        }
        switch state {
        case .ground: ground(byte, emit)
        case .escape: escape(byte, emit)
        case .escapeIntermediate: escapeIntermediate(byte, emit)
        case .csiEntry, .csiParam: csiParam(byte, emit)
        case .csiIntermediate: csiIntermediate(byte, emit)
        case .csiIgnore:
            if byte < 0x20 { emit(.execute(byte)) } else if (0x40...0x7E).contains(byte) { state = .ground }
        case .oscString:
            if byte == 0x07 { endString(emit) } else if byte >= 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { append(byte) }
        case .dcsEntry, .dcsParam: dcsParam(byte)
        case .dcsIntermediate:
            if (0x20...0x2F).contains(byte) { intermediates.append(byte) }
            else if (0x40...0x7E).contains(byte) { startDCS(byte) }
            else if byte >= 0x30 { state = .dcsIgnore }
        case .dcsPassthrough: append(byte)
        case .dcsIgnore, .sosPmApcString: break
        }
    }

    private var isString: Bool {
        switch state {
        case .oscString, .dcsPassthrough, .dcsIgnore, .sosPmApcString: return true
        default: return false
        }
    }

    private mutating func clear() {
        intermediates.removeAll(keepingCapacity: true)
        marker = nil
        parameters.removeAll(keepingCapacity: true)
        current.removeAll(keepingCapacity: true)
        number = nil
        tooMany = false
        string.removeAll(keepingCapacity: true)
        dcsHeader = nil
    }

    // MARK: Ground and UTF-8

    private mutating func ground(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        if utf8Needed > 0 {
            if byte & 0xC0 == 0x80 {
                utf8 = utf8 << 6 | UInt32(byte & 0x3F)
                utf8Needed -= 1
                if utf8Needed == 0 {
                    let valid = utf8 >= utf8Min && !(0xD800...0xDFFF).contains(utf8) && utf8 <= 0x10FFFF
                    emit(.print(valid ? Unicode.Scalar(utf8)! : "\u{FFFD}"))
                }
                return
            }
            // A sequence cut short: a replacement character, then this byte on its own.
            utf8Needed = 0
            emit(.print("\u{FFFD}"))
        }
        switch byte {
        case 0x00...0x1F: emit(.execute(byte))
        case 0x20...0x7E: emit(.print(Unicode.Scalar(byte)))
        case 0x7F: break // DEL is ignored
        case 0xC2...0xDF: startUTF8(UInt32(byte & 0x1F), needed: 1, min: 0x80)
        case 0xE0...0xEF: startUTF8(UInt32(byte & 0x0F), needed: 2, min: 0x800)
        case 0xF0...0xF4: startUTF8(UInt32(byte & 0x07), needed: 3, min: 0x10000)
        default: emit(.print("\u{FFFD}")) // a stray continuation byte, C0/C1 lead bytes, F5…FF
        }
    }

    private mutating func startUTF8(_ bits: UInt32, needed: Int, min: UInt32) {
        utf8 = bits
        utf8Needed = needed
        utf8Min = min
    }

    private mutating func flushUTF8(_ emit: (VTAction) -> Void) {
        if utf8Needed > 0 {
            utf8Needed = 0
            emit(.print("\u{FFFD}"))
        }
    }

    // MARK: Escape

    private mutating func escape(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        switch byte {
        case 0x00...0x1F: emit(.execute(byte))
        case 0x20...0x2F:
            intermediates.append(byte)
            state = .escapeIntermediate
        case 0x5B: state = .csiEntry          // [
        case 0x5D: state = .oscString         // ]
        case 0x50: state = .dcsEntry          // P
        case 0x58, 0x5E, 0x5F: state = .sosPmApcString // X ^ _
        case 0x30...0x7E:
            emit(.esc(intermediates: intermediates, final: byte))
            state = .ground
        default: state = .ground
        }
    }

    private mutating func escapeIntermediate(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        switch byte {
        case 0x00...0x1F: emit(.execute(byte))
        case 0x20...0x2F: intermediates.append(byte)
        case 0x30...0x7E:
            emit(.esc(intermediates: intermediates, final: byte))
            state = .ground
        default: state = .ground
        }
    }

    // MARK: CSI

    /// Digits, `;` and `:` build the parameters; returns false for a byte that is none of them.
    private mutating func parameterByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39:
            let digit = Int(byte - 0x30)
            // Capped, as terminals do: a huge number must not overflow.
            number = min((number ?? 0) * 10 + digit, 65_535)
            return true
        case 0x3A: // : sub-parameter
            current.append(number ?? -1)
            number = nil
            return true
        case 0x3B: // ;
            endParameter()
            return true
        default:
            return false
        }
    }

    private mutating func endParameter() {
        current.append(number ?? -1)
        number = nil
        if parameters.count < Self.maxParameters { parameters.append(current) } else { tooMany = true }
        current.removeAll(keepingCapacity: true)
    }

    /// The parameters at the final byte: `-1` stands for an omitted one (its default is the command's).
    private mutating func finishParameters() -> [[Int]] {
        if number != nil || !current.isEmpty || !parameters.isEmpty { endParameter() }
        return parameters
    }

    private mutating func csiParam(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        if byte < 0x20 { emit(.execute(byte)); return }
        if state == .csiEntry, (0x3C...0x3F).contains(byte) {
            marker = byte
            state = .csiParam
            return
        }
        if parameterByte(byte) { state = .csiParam; return }
        switch byte {
        case 0x3C...0x3F: state = .csiIgnore // a marker after parameters
        case 0x20...0x2F:
            intermediates.append(byte)
            state = .csiIntermediate
        case 0x40...0x7E:
            let params = finishParameters()
            emit(.csi(parameters: params, marker: marker, intermediates: intermediates, final: byte))
            state = .ground
        default: break // DEL
        }
    }

    private mutating func csiIntermediate(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        switch byte {
        case 0x00...0x1F: emit(.execute(byte))
        case 0x20...0x2F: intermediates.append(byte)
        case 0x30...0x3F: state = .csiIgnore
        case 0x40...0x7E:
            let params = finishParameters()
            emit(.csi(parameters: params, marker: marker, intermediates: intermediates, final: byte))
            state = .ground
        default: break
        }
    }

    // MARK: Strings (OSC, DCS, SOS/PM/APC)

    private mutating func append(_ byte: UInt8) {
        if string.count < Self.maxStringLength { string.append(byte) }
    }

    private mutating func dcsParam(_ byte: UInt8) {
        if byte < 0x20 { return } // C0 inside a DCS header is ignored
        if state == .dcsEntry, (0x3C...0x3F).contains(byte) {
            marker = byte
            state = .dcsParam
            return
        }
        if parameterByte(byte) { state = .dcsParam; return }
        switch byte {
        case 0x20...0x2F:
            intermediates.append(byte)
            state = .dcsIntermediate
        case 0x40...0x7E: startDCS(byte)
        default: state = .dcsIgnore
        }
    }

    private mutating func startDCS(_ final: UInt8) {
        dcsHeader = (finishParameters(), marker, intermediates, final)
        string.removeAll(keepingCapacity: true)
        state = .dcsPassthrough
    }

    private mutating func endString(_ emit: (VTAction) -> Void, abort: Bool = false) {
        defer {
            state = .ground
            string.removeAll(keepingCapacity: true)
            dcsHeader = nil
        }
        guard !abort else { return }
        switch state {
        case .oscString: emit(.osc(string))
        case .dcsPassthrough:
            if let header = dcsHeader {
                emit(.dcs(parameters: header.parameters, marker: header.marker, intermediates: header.intermediates,
                          final: header.final, data: string))
            }
        default: break
        }
    }
}
