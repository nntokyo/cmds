import AppKit
import CmdsCore

/// Mail panes (#1444).
extension AppController {
    /// File › New Mail Pane and `mail.open`: a mail pane split off `paneID` (none: the focused pane). A mail pane the workspace already has
    /// is focused instead: each has a connection of its own.
    @discardableResult
    func openMail(paneID: String? = nil, direction: SplitDirection = .right, focus: Bool = true, recordOpener: Bool = false) throws -> PaneInfo {
        let source = try resolvePane(paneID)
        if let existing = workspace(id: source.workspaceID)?.orderedPanes.first(where: { $0.mail != nil }) {
            if focus { try focusPane(id: existing.id) }
            return try paneInfo(id: existing.id)
        }
        return try split(paneID: source.id, direction: direction, kind: .mail, focus: focus, recordOpener: recordOpener)
    }

    /// The pane's mark, and a macOS notification when the person wants one. Only the number: this text is also in `cmds ls` and on the phone.
    func mailArrived(_ pane: Pane, count: Int) {
        raiseAttention(pane: pane, title: TabGroupView.defaultTitle(.mail), body: String(localized: "New mail: \(count)", comment: "notification (#1444): how many"),
                       posts: MailSettings.notifies)
    }
}
