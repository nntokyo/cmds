import Foundation

/// The colours a terminal is drawn with (#1047 stage 4 step 4), as libghostty's config and OSC colours give them.
public struct VTColorScheme: Equatable, Sendable {
    public typealias RGB = TerminalPalette.RGB

    /// A colour for selected text, hits or the cursor: one of its own, or the cell's text or background colour.
    public enum Choice: Equatable, Sendable {
        case color(RGB), cellForeground, cellBackground
    }

    /// `bold-color`: bold text in the bright one of the first 8 colours, and text of the default colour in this one.
    public enum Bold: Equatable, Sendable {
        case bright, color(RGB)
    }

    public var foreground: RGB
    public var background: RGB
    /// The 256 colours.
    public var palette: [RGB]
    /// Nil: `foreground`, and for the text under a block cursor `background`.
    public var cursor: Choice?
    public var cursorText: Choice?
    /// Nil: `background` on `foreground`.
    public var selectionForeground: Choice?
    public var selectionBackground: Choice?
    public var searchForeground = Choice.color(RGB(0, 0, 0))
    public var searchBackground = Choice.color(RGB(0xFF, 0xE0, 0x82))
    public var searchSelectedForeground = Choice.color(RGB(0, 0, 0))
    public var searchSelectedBackground = Choice.color(RGB(0xF2, 0xA5, 0x7E))
    public var bold: Bold?
    /// Of faint text (`faint-opacity` 0.5).
    public var faintAlpha: UInt8 = 128

    public init(foreground: RGB, background: RGB, palette: [RGB] = VTColorScheme.standardPalette) {
        self.foreground = foreground
        self.background = background
        self.palette = palette
    }

    public static let standardPalette = (0...255).map { TerminalPalette.rgb(.palette(UInt8($0))) }

    func indexed(_ index: UInt8) -> RGB {
        palette.indices.contains(Int(index)) ? palette[Int(index)] : TerminalPalette.rgb(.palette(index))
    }

    /// `style.zig` `fg`.
    func foreground(_ style: VTStyle) -> RGB {
        switch style.foreground {
        case .default:
            if style.bold, case .color(let bold) = bold { return bold }
            return foreground
        case .indexed(let index):
            return indexed(style.bold && bold != nil && index < 8 ? index + 8 : index)
        case .rgb(let r, let g, let b):
            let color = RGB(r, g, b)
            if style.bold, color == foreground, case .color(let bold) = bold { return bold }
            return color
        }
    }

    /// `style.zig` `bg` and `underlineColor`; nil for the default.
    func explicit(_ color: VTColor) -> RGB? {
        switch color {
        case .default: nil
        case .indexed(let index): indexed(index)
        case .rgb(let r, let g, let b): RGB(r, g, b)
        }
    }

    /// `choice` for a cell. An inverse cell's text colour is its background's.
    func resolve(_ choice: Choice, _ style: VTStyle) -> RGB {
        switch choice {
        case .color(let color): color
        case .cellForeground: style.inverse ? explicit(style.background) ?? background : foreground(style)
        case .cellBackground: style.inverse ? foreground(style) : explicit(style.background) ?? background
        }
    }
}
