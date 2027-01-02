import AppKit
import CmdsCore
import SwiftUI

/// The colours of what cmds draws itself, by role (#1498): the values are in CmdsCore's `ColorRole`. Resolved for the
/// appearance they are drawn in, also with Increase Contrast. As layer backgrounds they go through `LayerColors`.
enum ChromeColors {
    static let window = role(.window)
    static let bar = role(.bar)
    static let header = role(.header)
    static let raised = role(.raised)
    static let line = role(.line)
    static let text = role(.text)
    static let text2 = role(.text2)
    static let text3 = role(.text3)
    static let horizon = role(.horizon)
    static let onHorizon = role(.onHorizon)
    static let needsYou = role(.needsYou)
    static let onNeedsYou = role(.onNeedsYou)
    static let failed = role(.failed)
    static let done = role(.done)
    static let notice = role(.notice)
    static let caution = role(.caution)
    static let brass = role(.brass)
    /// The sidebar, from top to bottom.
    static let sky = [role(.skyTop), role(.skyLow)]
    /// The header of the tile with the keyboard: some `horizon` over `bar`.
    static let activeHeader = NSColor(name: nil) { appearance in
        let (top, ground) = (resolved(.horizon, appearance), resolved(.bar, appearance))
        return ground.blended(withFraction: ColorRole.activeHeaderShare, of: top) ?? ground
    }
    /// Behind a small button pointed at.
    static let hover = NSColor(name: nil) { resolved(.text, $0).withAlphaComponent(0.12) }

    private static func role(_ role: ColorRole) -> NSColor { NSColor(name: nil) { resolved(role, $0) } }

    private static func resolved(_ role: ColorRole, _ appearance: NSAppearance) -> NSColor {
        let high: [NSAppearance.Name] = [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                                         .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark]
        let match = appearance.bestMatch(from: [.aqua, .darkAqua] + high)
        let value = role.value(dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
                               increasedContrast: match.map(high.contains) ?? false
                                   || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

/// The same roles in SwiftUI.
extension Color {
    static let horizon = Color(nsColor: ChromeColors.horizon)
    static let needsYou = Color(nsColor: ChromeColors.needsYou)
    static let onNeedsYou = Color(nsColor: ChromeColors.onNeedsYou)
    static let failed = Color(nsColor: ChromeColors.failed)
    static let done = Color(nsColor: ChromeColors.done)
    static let notice = Color(nsColor: ChromeColors.notice)
    static let caution = Color(nsColor: ChromeColors.caution)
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
