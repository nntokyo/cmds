import AppKit

/// Sidebar footer row for people who used cmds before short rows came (#1365): says once that they exist, only while the rows do not fit.
/// Either answer, and the switch in View or Settings, ends it.
@MainActor
enum ShortRowsNotice {
    static func makeButton() -> NSButton {
        let button = NSButton(title: String(localized: "Fit more workspaces: short rows", comment: "sidebar footer (#1365): the rows do not fit; click for the choice"),
                              target: Opener.shared, action: #selector(Opener.open(_:)))
        button.isBordered = false
        button.bezelStyle = .inline
        button.contentTintColor = .secondaryLabelColor
        applyTextSize(to: button)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.lineBreakMode = .byTruncatingTail
        // Cut when the sidebar is narrow, never a reason for its width (`NextScheduleIndicator`).
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.isHidden = true
        button.toolTip = String(localized: "Each workspace gets its name, state and branch. The selected one keeps its full row; point at another one to see the rest.", comment: "tooltip of the sidebar's row about short rows (#1365)")
        return button
    }

    static func applyTextSize(to button: NSButton) {
        button.font = .systemFont(ofSize: SidebarTextSize.size(10), weight: .medium)
        button.image = NSImage(systemSymbolName: "rectangle.compress.vertical", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: SidebarTextSize.size(10), weight: .medium))
    }

    @MainActor final class Opener: NSObject {
        static let shared = Opener()

        @objc func open(_ sender: NSButton) {
            let menu = NSMenu()
            for (title, action) in [(String(localized: "Use Short Rows", comment: "menu of the sidebar's row about short rows (#1365)"), #selector(use(_:))),
                                    (String(localized: "Keep the Rows as They Are", comment: "menu of the sidebar's row about short rows (#1365)"), #selector(keep(_:)))] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 2), in: sender)
        }

        @objc private func use(_ sender: Any?) { AppSettings.shared.shortSidebarRows = true }
        @objc private func keep(_ sender: Any?) { AppSettings.shared.shortSidebarRows = false }
    }
}
