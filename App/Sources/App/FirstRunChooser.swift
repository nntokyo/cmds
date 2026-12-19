import AppKit
import CmdsCore

/// What a new user wants first (#1096): shown once, on the first launch with nothing to restore, and again from
/// Help › Getting Started. Each choice does one thing.
@MainActor
enum FirstRunChooser {
    static let shownKey = "FirstRunChooserShown"
    /// The getting-started guide, opened in a browser pane beside the terminal.
    static let guideURL = "https://github.com/nntokyo/cmds/blob/master/docs/guide/getting-started.md"

    /// Not for isolated test instances, and only once.
    static var shouldShow: Bool {
        CmdsEnv.supportDirectoryOverride() == nil && !UserDefaults.standard.bool(forKey: shownKey)
    }

    /// Remembers that it needs no showing (a user with workspaces to restore already knows cmds).
    static func markShown() { UserDefaults.standard.set(true, forKey: shownKey) }

    static func present(in window: NSWindow?, controller: AppController) {
        markShown()
        let alert = NSAlert()
        alert.messageText = String(localized: "Welcome to cmds", comment: "First-run chooser (#1096)")
        alert.informativeText = String(localized: "What would you like to start with? Help › Getting Started shows this again.", comment: "First-run chooser (#1096)")
        alert.addButton(withTitle: String(localized: "Run AI Agents Here", comment: "First-run chooser (#1096): opens the guide beside the terminal"))
        alert.addButton(withTitle: String(localized: "Watch from My iPhone…", comment: "First-run chooser (#1096): opens the iPhone pairing"))
        alert.addButton(withTitle: String(localized: "Just a Terminal", comment: "First-run chooser (#1096)"))
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            switch response {
            case .alertFirstButtonReturn:
                // The guide beside the terminal; the terminal keeps the keyboard.
                _ = try? controller.openBrowser(url: guideURL, focus: false)
            case .alertSecondButtonReturn:
                SyncPairingWindowController.shared.present()
            default:
                break
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }
}
