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
    /// `ESC ] … BEL` or `… ESC \`: the bytes between, as sent (callers split at the first `;`), and whether BEL ended
    /// it (a reply ends as its question did).
    case osc([UInt8], bell: Bool)
    /// `ESC P … ESC \`: the CSI-like header, then the data string.
    case dcs(parameters: [[Int]], marker: UInt8?, intermediates: [UInt8], final: UInt8, data: [UInt8])
    /// `ESC _ G … ESC \`: a command of the Kitty graphics protocol, the bytes after the G. Bytes past 7F are none of its,
    /// and here no C1 controls either: a command with some is no command.
    case graphics([UInt8])
}

/// The DEC/ANSI parser state machine (after Paul Williams' "A parser for DEC's ANSI-compatible video terminals"),
/// with UTF-8 for printable text, `:` sub-parameters (SGR 4:3, 38:2::r:g:b) and bounded strings. Feed it bytes in
/// any chunks: state carries over between calls.
public struct VTParser: Sendable {
    /// Longest OSC or DCS string kept (bytes); the rest is dropped, the sequence still ends normally.
    public static let maxStringLength = 1 << 20
    /// Longest graphics command (bytes), keys included; libghostty allows its payload as much (`Protocol.defaultMaxBytes`).
    /// Kitty, too, takes more than the 4096 its protocol asks for. A longer one is dropped.
    public static let maxGraphicsLength = 65 << 20
    /// Most parameters kept in one sequence (more are ignored, as xterm does).
    public static let maxParameters = 32
    /// Most `:` sub-parameters kept after a parameter (more are ignored).
    public static let maxSubParameters = 16
    /// Most intermediate bytes in one sequence; a sequence with more is not a command and is dropped.
    public static let maxIntermediates = 4

    private enum State: Sendable {
        case ground, escape, escapeIntermediate
        case csiEntry, csiParam, csiIntermediate, csiIgnore
        case oscString
        case dcsEntry, dcsParam, dcsIntermediate, dcsPassthrough, dcsIgnore
        case sosPmApcString
        /// After `ESC _`, and in a graphics command.
        case apcEntry, graphicsString
    }

    /// `maxGraphicsLength`, less in tests.
    var graphicsLimit = Self.maxGraphicsLength
    private var state: State = .ground
    private var intermediates: [UInt8] = []
    private var marker: UInt8?
    private var parameters: [[Int]] = []
    private var current: [Int] = []
    private var number: Int?
    /// An `ESC` sequence with more than `maxIntermediates` intermediates: its final byte dispatches nothing.
    private var escapeOverflow = false
    private var string: [UInt8] = []
    private var dcsHeader: (parameters: [[Int]], marker: UInt8?, intermediates: [UInt8], final: UInt8)?
    /// An `ESC` seen inside a string: `\` after it ends the string (ST).
    private var stringEscape = false
    // UTF-8 being decoded in ground.
    private var utf8: UInt32 = 0
    private var utf8Needed = 0
    /// The bytes the next continuation byte may be (narrower than 80…BF only after E0, ED, F0 and F4).
    private var utf8Next: ClosedRange<UInt8> = 0x80...0xBF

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

    mutating func step(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        // Inside a string, ESC may start ST (ESC \); anything else after it ends the string and is parsed anew. The
        // string is dispatched then, as in Williams' state machine and libghostty (which the corpus compares with),
        // so CAN or SUB right after that ESC no longer cancel it. DEL between ESC and \ is ignored.
        if stringEscape {
            if byte == 0x7F { return }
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
            // BEL ends it (CAN, SUB and ESC are handled above); other C0 bytes are ignored, as in xterm.
            if byte == 0x07 { endString(emit, bell: true) } else if byte >= 0x20 { append(byte) }
        case .dcsEntry, .dcsParam: dcsParam(byte)
        case .dcsIntermediate:
            if (0x20...0x2F).contains(byte) { if !addIntermediate(byte) { state = .dcsIgnore } }
            else if (0x40...0x7E).contains(byte) { startDCS(byte) }
            else if (0x30...0x3F).contains(byte) { state = .dcsIgnore }
            // C0, DEL and bytes past 7F are ignored here.
        case .dcsPassthrough: if byte != 0x7F { append(byte) } // DEL is ignored
        case .apcEntry: state = byte == UInt8(ascii: "G") ? .graphicsString : .sosPmApcString
        case .graphicsString:
            if string.count < graphicsLimit { string.append(byte) } else { dropGraphics() }
        case .dcsIgnore, .sosPmApcString: break
        }
    }

    /// The next byte is text of its own: not inside a sequence, a string or a UTF-8 character.
    var isAtText: Bool { state == .ground && utf8Needed == 0 }

    /// The run of a graphics command's bytes that begins at `start`, all at once: where it ends. An image is most of what a
    /// program sends then.
    mutating func takeGraphics(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int {
        guard state == .graphicsString, !stringEscape else { return start }
        var end = start
        while end < bytes.count, bytes[end] != 0x1B, bytes[end] != 0x18, bytes[end] != 0x1A { end += 1 }
        if string.count + end - start <= graphicsLimit {
            string.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<end]))
        } else {
            dropGraphics()
        }
        return end
    }

    /// Where the string being collected is and how much room it has (tests).
    var stringBuffer: (address: UInt, capacity: Int) {
        (string.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }, string.capacity)
    }

    private mutating func dropGraphics() {
        string = []
        state = .sosPmApcString
    }

    private var isString: Bool {
        switch state {
        case .oscString, .dcsPassthrough, .dcsIgnore, .sosPmApcString, .apcEntry, .graphicsString: return true
        default: return false
        }
    }

    private mutating func clear() {
        intermediates.removeAll(keepingCapacity: true)
        marker = nil
        parameters.removeAll(keepingCapacity: true)
        current.removeAll(keepingCapacity: true)
        number = nil
        escapeOverflow = false
        string.removeAll(keepingCapacity: true)
        dcsHeader = nil
    }

    // MARK: Ground and UTF-8

    private mutating func ground(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        if utf8Needed > 0 {
            if utf8Next.contains(byte) {
                utf8 = utf8 << 6 | UInt32(byte & 0x3F)
                utf8Needed -= 1
                utf8Next = 0x80...0xBF
                if utf8Needed == 0 {
                    // The ranges above leave only valid scalars (no overlongs, surrogates or values past 10FFFF).
                    emit(.print(Unicode.Scalar(utf8) ?? "\u{FFFD}"))
                }
                return
            }
            // A sequence cut short (the maximal subpart, Unicode 3.9 / W3C): one replacement character for the
            // bytes so far, then this byte on its own.
            utf8Needed = 0
            emit(.print("\u{FFFD}"))
        }
        switch byte {
        case 0x00...0x1F: emit(.execute(byte))
        case 0x20...0x7E: emit(.print(Unicode.Scalar(byte)))
        case 0x7F: break // DEL is ignored
        case 0xC2...0xDF: startUTF8(UInt32(byte & 0x1F), needed: 1, next: 0x80...0xBF)
        case 0xE0: startUTF8(0, needed: 2, next: 0xA0...0xBF)              // no overlongs
        case 0xED: startUTF8(0x0D, needed: 2, next: 0x80...0x9F)           // no surrogates
        case 0xE1...0xEF: startUTF8(UInt32(byte & 0x0F), needed: 2, next: 0x80...0xBF)
        case 0xF0: startUTF8(0, needed: 3, next: 0x90...0xBF)              // no overlongs
        case 0xF4: startUTF8(0x04, needed: 3, next: 0x80...0x8F)           // nothing past 10FFFF
        case 0xF1...0xF3: startUTF8(UInt32(byte & 0x07), needed: 3, next: 0x80...0xBF)
        default: emit(.print("\u{FFFD}")) // a stray continuation byte, C0/C1 lead bytes, F5…FF
        }
    }

    private mutating func startUTF8(_ bits: UInt32, needed: Int, next: ClosedRange<UInt8>) {
        utf8 = bits
        utf8Needed = needed
        utf8Next = next
    }

    private mutating func flushUTF8(_ emit: (VTAction) -> Void) {
        if utf8Needed > 0 {
            utf8Needed = 0
            emit(.print("\u{FFFD}"))
        }
    }

    /// Adds an intermediate byte; false when there are already `maxIntermediates` (the sequence is then dropped).
    private mutating func addIntermediate(_ byte: UInt8) -> Bool {
        guard intermediates.count < Self.maxIntermediates else { return false }
        intermediates.append(byte)
        return true
    }

    // MARK: Escape

    private mutating func escape(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        switch byte {
        case 0x00...0x1F: emit(.execute(byte))
        case 0x7F: break // DEL is ignored
        case 0x20...0x2F:
            _ = addIntermediate(byte)
            state = .escapeIntermediate
        case 0x5B: state = .csiEntry          // [
        case 0x5D: state = .oscString         // ]
        case 0x50: state = .dcsEntry          // P
        case 0x58, 0x5E: state = .sosPmApcString // X ^
        case 0x5F: state = .apcEntry          // _
        case 0x30...0x7E:
            emit(.esc(intermediates: intermediates, final: byte))
            state = .ground
        default: abortToGround(byte, emit)
        }
    }

    /// A byte past 7F ends an escape sequence and is read again as text, so UTF-8 right after ESC stays whole.
    private mutating func abortToGround(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        state = .ground
        ground(byte, emit)
    }

    private mutating func escapeIntermediate(_ byte: UInt8, _ emit: (VTAction) -> Void) {
        switch byte {
        case 0x00...0x1F: emit(.execute(byte))
        case 0x7F: break // DEL is ignored
        case 0x20...0x2F:
            if !addIntermediate(byte) { escapeOverflow = true }
        case 0x30...0x7E:
            if !escapeOverflow { emit(.esc(intermediates: intermediates, final: byte)) }
            state = .ground
        default: abortToGround(byte, emit)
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
            appendToCurrent(number ?? -1)
            number = nil
            return true
        case 0x3B: // ;
            endParameter()
            return true
        default:
            return false
        }
    }

    /// The parameter and its sub-parameters: at most 1 + `maxSubParameters` values, the rest ignored.
    private mutating func appendToCurrent(_ value: Int) {
        if current.count <= Self.maxSubParameters { current.append(value) }
    }

    private mutating func endParameter() {
        appendToCurrent(number ?? -1)
        number = nil
        if parameters.count < Self.maxParameters { parameters.append(current) }
        current.removeAll(keepingCapacity: true)
    }

    /// The parameters at the final byte: `-1` stands for an omitted one (its default is the command's). Nothing after the
    /// last `;` is no parameter, as in libghostty.
    private mutating func finishParameters() -> [[Int]] {
        if number != nil || !current.isEmpty { endParameter() }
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
            state = addIntermediate(byte) ? .csiIntermediate : .csiIgnore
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
        case 0x20...0x2F: if !addIntermediate(byte) { state = .csiIgnore }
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
        if byte < 0x20 || byte == 0x7F { return } // C0 and DEL inside a DCS header are ignored
        if state == .dcsEntry, (0x3C...0x3F).contains(byte) {
            marker = byte
            state = .dcsParam
            return
        }
        if parameterByte(byte) { state = .dcsParam; return }
        switch byte {
        case 0x20...0x2F:
            state = addIntermediate(byte) ? .dcsIntermediate : .dcsIgnore
        case 0x40...0x7E: startDCS(byte)
        case 0x3C...0x3F: state = .dcsIgnore // a marker after parameters
        default: break // bytes past 7F are ignored, as in CSI
        }
    }

    private mutating func startDCS(_ final: UInt8) {
        dcsHeader = (finishParameters(), marker, intermediates, final)
        string.removeAll(keepingCapacity: true)
        state = .dcsPassthrough
    }

    private mutating func endString(_ emit: (VTAction) -> Void, abort: Bool = false, bell: Bool = false) {
        defer {
            state = .ground
            // An image's memory is not kept.
            string.removeAll(keepingCapacity: string.capacity <= Self.maxStringLength)
            dcsHeader = nil
        }
        guard !abort else { return }
        switch state {
        case .oscString: emit(.osc(string, bell: bell))
        case .graphicsString: emit(.graphics(string))
        case .dcsPassthrough:
            if let header = dcsHeader {
                emit(.dcs(parameters: header.parameters, marker: header.marker, intermediates: header.intermediates,
                          final: header.final, data: string))
            }
        default: break
        }
    }
}
