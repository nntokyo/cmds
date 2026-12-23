/// The character sets of libghostty (terminal/charsets.zig): G0–G3 designated with ESC ( ) * + and a final of B
/// (ASCII), A (British) or 0 (DEC Special Graphics, the line drawing of terminfo's smacs/acsc); GL invoked with SI/SO
/// (G0/G1) and LS2/LS3 (ESC n, ESC o); one character from G2/G3 with SS2/SS3 (ESC N, ESC O). GR is not used for
/// printing, as in libghostty.
public enum VTCharset: Sendable, Equatable {
    case utf8, ascii, british, decSpecial

    /// The set an `ESC ( final` designates; nil for a final libghostty ignores.
    init?(final: UInt8) {
        switch final {
        case UInt8(ascii: "B"): self = .ascii
        case UInt8(ascii: "A"): self = .british
        case UInt8(ascii: "0"): self = .decSpecial
        default: return nil
        }
    }

    /// The character printed for `scalar`. Only 0x00–0xFF are remapped; anything above prints as it is (as xterm
    /// in UTF-8 mode does).
    func map(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        switch self {
        case .utf8, .ascii: return scalar
        case .british: return scalar == "#" ? "\u{00A3}" : scalar
        case .decSpecial:
            guard (0x60...0x7E).contains(scalar.value) else { return scalar }
            return Unicode.Scalar(Self.decSpecialTable[Int(scalar.value - 0x60)]) ?? scalar
        }
    }

    /// https://en.wikipedia.org/wiki/DEC_Special_Graphics, 0x60 through 0x7E (charsets.zig's `dec_special`).
    private static let decSpecialTable: [UInt32] = [
        0x25C6, 0x2592, 0x2409, 0x240C, 0x240D, 0x240A, 0x00B0, 0x00B1, // ` a b c d e f g
        0x2424, 0x240B, 0x2518, 0x2510, 0x250C, 0x2514, 0x253C, 0x23BA, // h i j k l m n o
        0x23BB, 0x2500, 0x23BC, 0x23BD, 0x251C, 0x2524, 0x2534, 0x252C, // p q r s t u v w
        0x2502, 0x2264, 0x2265, 0x03C0, 0x2260, 0x00A3, 0x00B7,         // x y z { | } ~
    ]
}

/// Which sets are designated and invoked (libghostty's `Screen.CharsetState`). Kept across the screens and saved
/// with the cursor (DECSC).
struct VTCharsetState: Sendable, Equatable {
    var slots: [VTCharset] = [.utf8, .utf8, .utf8, .utf8]
    /// The slot GL is invoked from (0–3).
    var gl = 0
    /// A slot for the next printed character only (SS2/SS3).
    var singleShift: Int?

    /// ASCII prints as it is.
    var isPlain: Bool { singleShift == nil && (slots[gl] == .utf8 || slots[gl] == .ascii) }

    /// Everything prints as it is.
    var isUTF8: Bool { singleShift == nil && slots[gl] == .utf8 }

    /// The character to print for `scalar`, using up a single shift.
    mutating func map(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let slot = singleShift ?? gl
        singleShift = nil
        return slots[slot].map(scalar)
    }
}
