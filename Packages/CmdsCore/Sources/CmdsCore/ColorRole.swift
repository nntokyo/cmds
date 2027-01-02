import Foundation

/// The colours of cmds' own surfaces, marks and lines, each named by what it is for (#1498). This is the only place that
/// holds their values: a view asks for a role through `ChromeColors`. `ColorRoleTests` measures every pair whose colour
/// says something; the track of a meter is decoration (the amount is also in figures).
///
/// System parts (buttons, switches, the selection of text) are not in here: they keep the system's colours and the
/// user's accent colour.
public enum ColorRole: String, CaseIterable, Sendable {
    /// Top of the sidebar.
    case skyTop
    /// Bottom of the sidebar.
    case skyLow
    /// Behind the panes and between them.
    case window
    /// A bar of tabs, a tile's header, a strip under a pane.
    case bar
    /// A tab selected in a pane without the keyboard, one pointed at.
    case header
    /// What is chosen: a row of the sidebar, a tab; a card.
    case raised
    /// The frontmost surface.
    case float
    /// A line without meaning.
    case line
    /// Edge of a control.
    case edge
    /// Main text.
    case text
    /// Secondary text.
    case text2
    /// The quietest text.
    case text3
    /// The signal: focus, selection, work in progress, the fill of a meter.
    case horizon
    /// Text on `horizon`.
    case onHorizon
    /// An agent waits for the user's answer, and nothing else.
    case needsYou
    /// Text on `needsYou`.
    case onNeedsYou
    /// Failed, critical.
    case failed
    /// Finished, good.
    case done
    /// A bell or a program's notice.
    case notice
    /// A warning that asks for no answer.
    case caution
    /// Small parts without meaning: the track of a meter.
    case brass

    /// How much `horizon` lies over `bar` in the header of the tile with the keyboard.
    public static let activeHeaderShare = 0.16

    /// Whether the values for Dark show better than those for Light on this ground (a terminal's background).
    public static func isDark(_ ground: UInt32) -> Bool {
        let parts = [16, 8, 0].map { pow((Double((ground >> $0) & 0xFF) / 255 + 0.055) / 1.055, 2.4) }
        return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2] < 0.18
    }

    /// The value as 0xRRGGBB. With Increase Contrast on, the quieter texts are as strong as the main one and the lines one
    /// step stronger.
    public func value(dark: Bool, increasedContrast: Bool = false) -> UInt32 {
        let role = increasedContrast ? stronger : self
        let pair = role.pair
        return dark ? pair.dark : pair.light
    }

    private var stronger: ColorRole {
        switch self {
        case .text2, .text3: .text
        case .line: .edge
        case .edge: .text3
        default: self
        }
    }

    private var pair: (dark: UInt32, light: UInt32) {
        switch self {
        case .skyTop: (0x121D25, 0xE6E1D5)
        case .skyLow: (0x121D25, 0xE6E1D5)
        case .window: (0x0D151C, 0xDAD4C5)
        case .bar: (0x14202A, 0xE9E4D9)
        case .header: (0x1A2833, 0xF0ECE3)
        case .raised: (0x21323F, 0xFCFAF5)
        case .float: (0x263948, 0xFFFDF8)
        case .line: (0x2B3D4B, 0xC9C0AD)
        case .edge: (0x74909F, 0x6E695D)
        case .text: (0xEAEEF0, 0x1A242B)
        case .text2: (0xB6C3CB, 0x3B474F)
        case .text3: (0x9DAEB8, 0x48545C)
        case .horizon: (0x73BEDB, 0x1B5573)
        case .onHorizon: (0x04151D, 0xFFFFFF)
        case .needsYou: (0xFFA04D, 0x833700)
        case .onNeedsYou: (0x1D0E00, 0xFFFFFF)
        case .failed: (0xFF787C, 0x97192A)
        case .done: (0x97CB8E, 0x2B5723)
        case .notice: (0xB9C0F6, 0x43449A)
        case .caution: (0xE8CC72, 0x5E4500)
        case .brass: (0xBC9F58, 0x765E22)
        }
    }
}
