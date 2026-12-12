import AppKit
import CmdsCore

/// The chat view of a local Claude Code pane (#593): `ChatTranscriptView` over the terminal, which keeps running
/// below. Read only for now; not saved in the session.
extension Pane {
    /// The session whose transcript a chat view would show: a local Claude Code session remembered here.
    var chatSession: AgentSession? {
        guard kind == .terminal, ssh == nil, let session = agentSession, session.agent == .claude, session.host == nil else { return nil }
        return session
    }

    var chatView: ChatTranscriptView? { container.overlay as? ChatTranscriptView }

    /// Which session a chat view shows: its id and config folder.
    var chatSessionKey: String? { chatSession.map { "\($0.sessionID)|\($0.configDir ?? "")" } }
}

extension AppController {
    /// View › Show as Chat / Show CLI, `debug.chat {show}`: shows or hides `pane`'s chat view. Throws when there is
    /// no local Claude Code session here or its transcript cannot be found.
    func setChatShown(_ pane: Pane, _ shown: Bool) throws {
        guard shown else {
            if pane.chatView != nil {
                pane.container.setOverlay(nil)
                if pane.id == focusedPane?.id, let view = pane.terminal?.view { view.window?.makeFirstResponder(view) }
            }
            return
        }
        guard pane.chatView == nil else { return }
        guard let session = pane.chatSession else {
            throw RPCError.invalidParams("no local Claude Code session in pane \(pane.id)")
        }
        guard let path = ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir) else {
            throw RPCError.notFound("the transcript of session \(session.sessionID) was not found")
        }
        showChat(pane, path: path)
    }

    private func showChat(_ pane: Pane, path: String) {
        let view = ChatTranscriptView(path: path)
        view.sessionKey = pane.chatSessionKey
        view.currentSessionKey = { [weak pane] in pane?.chatSessionKey }
        // Another session here now (`/clear`, a new `claude`, an account switch): its transcript once it exists; the
        // old one stays until then. No local Claude Code session any more: back to the terminal.
        view.onSessionChanged = { [weak self, weak pane] in
            guard let self, let pane, pane.chatView != nil else { return }
            guard let session = pane.chatSession else {
                try? self.setChatShown(pane, false)
                return
            }
            guard let path = ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir) else { return }
            let hadFocus = pane.chatView?.window?.firstResponder === pane.chatView
            self.showChat(pane, path: path)
            if hadFocus, let view = pane.chatView { view.window?.makeFirstResponder(view) }
        }
        view.onShowCLI = { [weak self, weak pane] in
            guard let self, let pane else { return }
            try? self.setChatShown(pane, false)
        }
        view.onFocus = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.paneDidBecomeFocused(pane)
        }
        pane.container.setOverlay(view)
        // Keys no longer reach the terminal below while the chat covers it.
        if pane.id == focusedPane?.id { view.window?.makeFirstResponder(view) }
    }

    #if DEBUG
    /// `debug.chat {pane, show?, click_tool?, earlier?, snapshot?, dark?}` (DEBUG builds): shows or hides the chat
    /// view, opens a tool call as a click does, shows earlier items, and returns what the view shows after it read the
    /// transcript. `snapshot`: a copy of the view drawn off screen (700×900, `dark`: in the dark appearance) as PNG.
    func debugChat(paneID: String?, show: Bool?, clickTool: String?, earlier: Bool, snapshot: Bool, dark: Bool) async throws -> JSONValue {
        let pane = try resolvePane(paneID)
        if let show { try setChatShown(pane, show) }
        guard let view = pane.chatView else { return .object(["shown": .bool(false)]) }
        await withCheckedContinuation { continuation in view.refresh { continuation.resume() } }
        if earlier { view.debugShowEarlier() }
        if let clickTool, !view.debugToggleTool(clickTool) { throw RPCError.notFound("no tool call \(clickTool) shown") }
        guard case .object(var state) = view.debugState() else { return .null }
        state["shown"] = .bool(true)
        state["path"] = .string(view.path)
        if snapshot {
            // In a window that is never shown, so the copy has a fixed size as in a pane.
            let copy = ChatTranscriptView(path: view.path)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 900), styleMask: [.borderless],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = copy
            await withCheckedContinuation { continuation in copy.refresh { continuation.resume() } }
            if let clickTool { _ = copy.debugToggleTool(clickTool) }
            copy.debugScrollToBottom()
            if let png = OffscreenSnapshot.png(of: copy, dark: dark) { state["png_base64"] = .string(png.base64EncodedString()) }
            window.contentView = nil
        }
        return .object(state)
    }
    #endif
}
