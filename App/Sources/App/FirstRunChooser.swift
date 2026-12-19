import AppKit
import CmdsCore

/// What a new user wants first (#1096): shown once, on the first launch with nothing to restore, and again from
/// Help › Getting Started. Each choice does one thing.
@MainActor
enum FirstRunChooser {
    static let shownKey = "FirstRunChooserShown"
    /// The getting-started guide, opened in a browser pane beside the terminal.
    static let guideURL = "https://github.com/nntokyo/cmds/blob/master/docs/guide/getting-started.md"

    /// Only once, for a new user: none before this run saved a session (a user updating cmds has one, also with no
    /// workspaces open). Never for isolated test instances.
    static func shouldShow(hadSession: Bool) -> Bool {
        CmdsEnv.supportDirectoryOverride() == nil && !hadSession && !AppSettings.shared.defaults.bool(forKey: shownKey)
    }

    /// Remembers that it was shown (in the instance's own settings: an isolated instance never marks the real app's).
    static func markShown() { AppSettings.shared.defaults.set(true, forKey: shownKey) }

    static func present(in window: NSWindow?, controller: AppController) {
        // Not over another sheet (Help › Getting Started while one is up), and on a window that is shown.
        if let window, window.attachedSheet != nil { return NSSound.beep() }
        window?.makeKeyAndOrderFront(nil)
        markShown()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Welcome to cmds", comment: "First-run chooser (#1096)")
        alert.informativeText = String(localized: "What would you like to start with? Help › Getting Started shows this again.", comment: "First-run chooser (#1096)")
        alert.addButton(withTitle: String(localized: "Run AI Agents Here", comment: "First-run chooser (#1096): opens the guide beside the terminal"))
        alert.addButton(withTitle: String(localized: "Watch from My iPhone…", comment: "First-run chooser (#1096): opens the iPhone pairing"))
        alert.addButton(withTitle: String(localized: "Just a Terminal", comment: "First-run chooser (#1096)"))
        // Escape closes it as "Just a Terminal" does.
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            switch response {
            case .alertFirstButtonReturn:
                // The guide beside the terminal; the terminal keeps the keyboard.
                do { _ = try controller.openBrowser(url: guideURL, focus: false) } catch { NSSound.beep() }
            case .alertSecondButtonReturn:
                SyncPairingWindowController.shared.present()
            default:
                break
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }
}
