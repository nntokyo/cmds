import Foundation

/// `palette-generate` (`color.zig` `generate256Color`): the cube and the greys between the background, six colours of
/// the palette and the foreground, in CIELAB. In 32 bits, as there: a component differs by 1 at most, and rarely.
enum VTPaletteGenerator {
    typealias RGB = VTColorScheme.RGB

    static func palette(_ colors: VTColorScheme, keeping keys: Set<UInt8>, isHarmonious: Bool) -> [RGB] {
        var base = ([colors.background] + colors.palette[1...6] + [colors.foreground]).map(LAB.init)
        // On a light background the cube still goes from dark to light, unless it is to be harmonious.
        if base[7].l < base[0].l, !isHarmonious { base.swapAt(0, 7) }
        var result = colors.palette, index = 16
        func add(_ color: LAB) {
            if !keys.contains(UInt8(index)) { result[index] = color.rgb }
            index += 1
        }
        for r in 0..<6 {
            let red = (0..<4).map { LAB.between(base[2 * $0], base[2 * $0 + 1], Float(r) / 5) }
            for g in 0..<6 {
                let green = (0..<2).map { LAB.between(red[2 * $0], red[2 * $0 + 1], Float(g) / 5) }
                for b in 0..<6 { add(LAB.between(green[0], green[1], Float(b) / 5)) }
            }
        }
        for grey in 1...24 { add(LAB.between(base[0], base[7], Float(grey) / 25)) }
        return result
    }

    private struct LAB {
        var l: Float, a: Float, b: Float

        static func between(_ from: LAB, _ to: LAB, _ t: Float) -> LAB {
            LAB(l: from.l + t * (to.l - from.l), a: from.a + t * (to.a - from.a), b: from.b + t * (to.b - from.b))
        }

        init(l: Float, a: Float, b: Float) {
            (self.l, self.a, self.b) = (l, a, b)
        }

        init(_ color: RGB) {
            func linear(_ byte: UInt8) -> Float {
                let value = Float(byte) / 255
                return value > 0.04045 ? powf((value + 0.055) / 1.055, 2.4) : value / 12.92
            }
            func curve(_ value: Float) -> Float {
                value > 0.008856 ? cbrtf(value) : 7.787 * value + 16.0 / 116.0
            }
            let (r, g, b) = (linear(color.r), linear(color.g), linear(color.b))
            let x = curve((r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047)
            let y = curve(r * 0.2126729 + g * 0.7151522 + b * 0.0721750)
            let z = curve((r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883)
            self.init(l: 116 * y - 16, a: 500 * (x - y), b: 200 * (y - z))
        }

        var rgb: RGB {
            func linear(_ value: Float) -> Float {
                let cube = value * value * value
                return cube > 0.008856 ? cube : (value - 16.0 / 116.0) / 7.787
            }
            func byte(_ value: Float) -> UInt8 {
                let curved = value > 0.0031308 ? 1.055 * powf(value, 1 / 2.4) - 0.055 : 12.92 * value
                return UInt8(min(max(curved, 0), 1) * 255 + 0.5)
            }
            let y = (l + 16) / 116
            let (xf, yf, zf) = (linear(a / 500 + y) * 0.95047, linear(y), linear(y - b / 200) * 1.08883)
            return RGB(byte(xf * 3.2404542 - yf * 1.5371385 - zf * 0.4985314),
                       byte(-xf * 0.9692660 + yf * 1.8760108 + zf * 0.0415560),
                       byte(xf * 0.0556434 - yf * 0.2040259 + zf * 1.0572252))
        }
    }
}
