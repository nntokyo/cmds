import AppKit
import CmdsCore

/// Asking before a person closes panes that are still doing something (#919). Only the UI paths ask (⌘W, ⌘⇧W, a
/// tab's ×, the sidebar's close); the socket API and agents close without a question, as before.
extension Pane {
    /// Closing it ends work: a coding agent, a program other than the shell in the foreground, or a live SSH session.
    /// An unreadable foreground counts as idle, so a terminal that is still starting never asks.
    var closingEndsWork: Bool {
        guard let terminal, !isClosing else { return false }
        if agentUsage != nil { return true }
        if let ssh { return ssh.connected }
        guard let group = terminal.foregroundProcessGroupID else { return false }
        switch PaneProcessProbe.foreground(of: group) {
        case .agent: return true
        case .other: return !PaneProcessProbe.multiplexers.contains(PaneProcessProbe.name(of: group) ?? "")
        case .shell: return false
        // A program macOS does not tell about in time (#1291) may be at work; one that cannot be read is idle.
        case .unknown: return PaneProcessProbe.startDate(of: group) != nil
        }
    }
}

extension AppController {
    /// Settings default: on. "Don't ask again" in the question turns it off.
    static let confirmClosingBusyPanesKey = "confirmClosingBusyPanes"

    static var confirmsClosingBusyPanes: Bool {
        AppSettings.shared.defaults.object(forKey: confirmClosingBusyPanesKey) as? Bool ?? true
    }

    /// Runs `close` at once when none of `panes` is busy (or asking is off); otherwise asks in a sheet on `window`
    /// first, naming the busy panes. Without a window it asks in a modal alert.
    func confirmClosing(_ panes: [Pane], title: String, window: NSWindow?, then close: @escaping @MainActor () -> Void) {
        guard Self.confirmsClosingBusyPanes else { return close() }
        let busy = panes.filter(\.closingEndsWork)
        guard !busy.isEmpty else { return close() }
        // A question is up already (⌘W pressed twice, ⇧⌘W over it): that one answers; no second, app-modal one.
        if let window, window.attachedSheet != nil { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = title
        let names = busy.prefix(3).map { String(localized: "“\($0.title)”", comment: "A pane's name in quotes (#919)") }
        var listed = ListFormatter.localizedString(byJoining: names)
        if busy.count > 3 {
            listed = String(localized: "\(names.joined(separator: ", ")) and \(busy.count - 3) more",
                            comment: "Asking before closing busy panes (#919): three pane names and how many others")
        }
        alert.informativeText = String(localized: "Something is still running in \(listed). Closing ends it.",
                                       comment: "Asking before closing busy panes (#919): the list names the panes")
        alert.addButton(withTitle: String(localized: "Close", comment: "Tab context menu"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don't ask again", comment: "Asking before closing busy panes (#919)")
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if alert.suppressionButton?.state == .on, response == .alertFirstButtonReturn {
                AppSettings.shared.defaults.set(false, forKey: Self.confirmClosingBusyPanesKey)
            }
            if response == .alertFirstButtonReturn { close() }
        }
        if let window {
            alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { finish(response) } }
        } else {
            finish(alert.runModal())
        }
    }

    /// Terminals that quitting would end besides the agents the quit question already counts.
    var busyNonAgentPaneCount: Int {
        workspaces.reduce(0) { count, workspace in
            count + workspace.orderedPanes.filter { $0.agentUsage == nil && $0.closingEndsWork }.count
        }
    }
}
