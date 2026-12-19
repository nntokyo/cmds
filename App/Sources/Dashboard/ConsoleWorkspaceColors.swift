import AppKit
import SwiftUI

/// A colour for each workspace in the console's pictures (#1118, the Timeline tab), so one project's turns read
/// together at a glance.
///
/// Eight categorical colours handed out in a fixed order (never cycled): a workspace takes the first free one when it
/// first shows and keeps it while it is open (the colour follows the workspace, not its place in a list); a closed one
/// frees its colour. Past eight, workspaces are drawn in a neutral grey. Light and Dark have their own steps of the same
/// eight hues, checked as a set on the console's surfaces (#ffffff, #1e1e1e): every pair next to each other in the
/// order stays apart for colour-blind and full-colour eyes. In Light four of them (orange, aqua, yellow, pink) are below
/// 3:1 against the surface, so the colour never stands alone: the workspace's name is always written beside it.
@MainActor
final class ConsoleWorkspaceColors {
    static let shared = ConsoleWorkspaceColors()

    private var slots: [String: Int] = [:]

    /// Frees the colours of workspaces no longer open (`open`: the open workspaces' ids).
    func keep(_ open: Set<String>) {
        slots = slots.filter { open.contains($0.key) }
    }

    /// The workspace's colour slot: its own, else the first free one; nil past eight (neutral).
    func slot(for workspaceID: String) -> Int? {
        if let slot = slots[workspaceID] { return slot }
        let used = Set(slots.values)
        guard let free = Self.palette.indices.first(where: { !used.contains($0) }) else { return nil }
        slots[workspaceID] = free
        return free
    }

    static func color(_ slot: Int?) -> Color {
        guard let slot, palette.indices.contains(slot) else { return neutral }
        return palette[slot]
    }

    /// Blue, orange, aqua, yellow, pink, green, violet, red: Light and Dark steps.
    static let palette: [Color] = [
        pair(0x257DE0, 0x338CED), pair(0xF47230, 0xE76624), pair(0x00B894, 0x00A888), pair(0xF2A600, 0xD28E05),
        pair(0xEE7FAC, 0xE24D8B), pair(0x008A17, 0x0AAC23), pair(0x6A4CE2, 0x9887EF), pair(0xEC4647, 0xEB6263),
    ]
    /// A workspace past eight, or one no longer open.
    static let neutral = pair(0x8A8A8A, 0x8A8A8A)
    /// Hairline gridlines, one step off the surface.
    static let grid = pair(0xE7E7E7, 0x303030)

    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}
