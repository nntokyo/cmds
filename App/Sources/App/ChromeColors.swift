import AppKit

/// The main window's own greys (#1106), where the system's colours are too light or too dark beside a terminal: the dark
/// ones as they always were, and one for each in Light. As layer backgrounds they go through `LayerColors`.
enum ChromeColors {
    /// Behind the panes and between them; the main window itself.
    static let window = grey(dark: 0.09, light: 0.90)
    /// The strip of subagents under a pane.
    static let strip = grey(dark: 0.11, light: 0.93)
    static let card = grey(dark: 0.17, light: 1)
    /// A page's surroundings when it is shown at a device's size.
    static let viewport = grey(dark: 0.11, light: 0.88)
    static let console = grey(dark: 0.10, light: 0.98)
    static let tileHeader = grey(dark: 0.14, light: 0.95)
    /// The bar of tabs: its background, the selected tab in the pane with the keyboard and in another one, one pointed at.
    static let tabBar = grey(dark: 0.12, light: 0.87)
    static let tabActive = grey(dark: 0.20, light: 1)
    static let tabSelected = grey(dark: 0.17, light: 0.95)
    static let tabHovered = grey(dark: 0.16, light: 0.91)
    static let line = grey(dark: 0.22, light: 0.76)
    static let tabSeparator = grey(dark: 0.24, light: 0.76)
    static let drawerLine = grey(dark: 0.25, light: 0.76)
    /// Small text and bars in green, orange and yellow: the system's are too pale on white.
    static let good = NSColor(name: nil) { isDark($0) ? .systemGreen : NSColor(srgbRed: 0.10, green: 0.50, blue: 0.22, alpha: 1) }
    static let attention = NSColor(name: nil) { isDark($0) ? .systemOrange : NSColor(srgbRed: 0.72, green: 0.33, blue: 0, alpha: 1) }
    static let warning = NSColor(name: nil) { isDark($0) ? .systemYellow : NSColor(srgbRed: 0.60, green: 0.40, blue: 0, alpha: 1) }
    /// Behind a small button pointed at.
    static let hover = NSColor(name: nil) { isDark($0) ? NSColor(calibratedWhite: 1, alpha: 0.12) : NSColor(calibratedWhite: 0, alpha: 0.10) }

    private static func grey(dark: CGFloat, light: CGFloat) -> NSColor {
        NSColor(name: nil) { NSColor(calibratedWhite: isDark($0) ? dark : light, alpha: 1) }
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool { appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

/// The main window's look (Settings › General, #1106): dark whatever the system uses, as it always was, unless chosen
/// otherwise. Other windows follow the system.
enum WindowAppearance: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }

    /// Whether the main window is dark now: for what is made before it is in the window.
    @MainActor static var mainWindowIsDark: Bool {
        (AppSettings.shared.windowAppearance.appearance ?? NSApp.effectiveAppearance).bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// Nil: the system's.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
