import Foundation

/// A colour as programs and configs write it (`color.zig` `RGB.parse`): an X11 name, `#rgb` to `#rrrrggggbbbb`,
/// `rgb` or `rrggbb` without the `#`, `rgb:r/g/b` with 1 to 4 hex digits each, `rgbi:r/g/b` with fractions.
enum VTColorSpec {
    typealias RGB = VTColorScheme.RGB

    static func parse<C: Collection>(_ spec: C) -> RGB? where C.Element == UInt8 {
        // No form is as long: the longest name has 22 letters, fractions need few digits.
        let bytes = Array(spec.prefix(257)), isBlank = { (byte: UInt8) in byte == 0x20 || byte == 0x09 }
        guard bytes.count <= 256, let first = bytes.firstIndex(where: { !isBlank($0) }),
              let last = bytes.lastIndex(where: { !isBlank($0) }) else { return nil }
        let text = bytes[first...last]
        if text.first == UInt8(ascii: "#") {
            return [4, 7, 10, 13].contains(text.count) ? digits(text.dropFirst()) : nil
        }
        // Only ASCII letters have two cases here.
        let name = text.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
        if let named = names[String(decoding: name, as: UTF8.self)] { return named }
        if text.count == 3 || text.count == 6 { return digits(text) }
        let value: (ArraySlice<UInt8>) -> UInt8?, parts: ArraySlice<UInt8>
        if text.starts(with: "rgbi:".utf8) {
            (value, parts) = (fraction, text.dropFirst(5))
        } else if text.starts(with: "rgb:".utf8) {
            (value, parts) = (hex, text.dropFirst(4))
        } else {
            return nil
        }
        let fields = parts.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard fields.count == 3, let r = value(fields[0]), let g = value(fields[1]), let b = value(fields[2])
        else { return nil }
        return RGB(r, g, b)
    }

    private static let names: [String: RGB] = {
        var names: [String: RGB] = [:]
        for line in VTX11Colors.table.split(separator: "\n") {
            guard let color = digits(Array(line.utf8.prefix(6))[...]) else { continue }
            for name in line.dropFirst(7).split(separator: ",") { names[String(name)] = color }
        }
        return names
    }()

    /// Three numbers of the same length.
    private static func digits(_ text: ArraySlice<UInt8>) -> RGB? {
        let size = text.count / 3, start = text.startIndex
        guard let r = hex(text[start..<start + size]), let g = hex(text[start + size..<start + 2 * size]),
              let b = hex(text[(start + 2 * size)...]) else { return nil }
        return RGB(r, g, b)
    }

    /// 1 to 4 hex digits, scaled to a byte.
    private static func hex(_ text: ArraySlice<UInt8>) -> UInt8? {
        guard (1...4).contains(text.count) else { return nil }
        var value = 0
        for byte in text {
            guard let digit = Character(Unicode.Scalar(byte)).hexDigitValue, byte < 0x80 else { return nil }
            value = value * 16 + digit
        }
        return UInt8(value * 255 / (1 << (4 * text.count) - 1))
    }

    /// `fraction.zig`: a decimal from 0 to 1 without an exponent.
    private static func fraction(_ text: ArraySlice<UInt8>) -> UInt8? {
        let unsigned = text.first == UInt8(ascii: "+") || text.first == UInt8(ascii: "-") ? text.dropFirst() : text
        guard unsigned.contains(where: { (0x30...0x39).contains($0) }),
              unsigned.allSatisfy({ (0x30...0x39).contains($0) || $0 == UInt8(ascii: ".") }),
              unsigned.count(where: { $0 == UInt8(ascii: ".") }) <= 1,
              let value = Double("0" + String(decoding: unsigned, as: UTF8.self) + (unsigned.contains(0x2E) ? "0" : "")),
              value <= 1, value == 0 || text.first != UInt8(ascii: "-") else { return nil }
        return UInt8(value * 255)
    }
}
