import AppKit
import OSLog
import Security
import WebKit
import CmdsCore

private let passkeyLog = Logger(subsystem: "tokyo.n-n.cmds", category: "passkey")

// Passkeys in browser panes (#162; docs/guide/workspaces-and-panes.md "Passkeys"). Agents drive pages too (eval, click,
// fill, navigate; sometimes in panes that are not on screen), so a passkey or security-key request goes on only when
// the user is the one in front of the page:
// - no agent works on the pane, or did within `AgentRendering.linger` (every browser API call on the pane counts:
//   `noteAgentAction`),
// - the page is in a window the user sees, that window is the key window and cmds is the active app, and
// - the user clicked or pressed a key in that page within `PasskeyRequestCapture.userActionWindow`, after the last
//   agent action. Agents never send real mouse or key events to a page (their clicks are scripts), so this is the
//   user's own action.
// Otherwise the page's call is rejected with `NotAllowedError` (as when the user cancels) and the pane says why. Every
// request is noted in `<support dir>/passkeys.log` (0600) and the unified log. The page script and the reply protocol
// are `PasskeyRequestCapture` in CmdsCore. Until Apple grants the browser entitlement, WebKit cannot answer allowed
// requests either; the pane then offers Safari.
extension BrowserPane {
    /// `com.apple.developer.web-browser.public-key-credential`: Apple's grant for browsers (requested, #162).
    static let hasPasskeyEntitlement: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.web-browser.public-key-credential" as CFString, nil)
        return (value as? Bool) == true
    }()

    func startPasskeyGuard() {
        PasskeyUserInput.start()
        let controller = webView.configuration.userContentController
        controller.addScriptMessageHandler(PasskeyMessageHandler(self), contentWorld: .defaultClient,
                                           name: PasskeyRequestCapture.handlerName)
        // Every frame: a site's sign-in can sit in an iframe allowed to ask for passkeys.
        controller.addUserScript(WKUserScript(source: PasskeyRequestCapture.listener(eventName: passkeyEventName),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: PasskeyRequestCapture.hook(eventName: passkeyEventName),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
    }

    /// The user sees `view`'s page and works in cmds now.
    static func passkeyPageIsShown(_ view: WKWebView) -> Bool {
        guard let window = view.window, BrowserPageDelegate.isOnScreen(page: view), NSApp.isActive, window.isKeyWindow,
              window.occlusionState.contains(.visible), !view.isHiddenOrHasHiddenAncestor else { return false }
        return true
    }

    /// A page asks for a passkey (`get` or `create`) in `view` (this pane's page or a pop-up it opened): true lets it
    /// go on.
    func decidePasskeyRequest(method: String, frame: WKFrameInfo, in view: WKWebView?) -> Bool {
        let now = Date()
        let agentWorking = agentRendering.isActive
            || lastAgentAction.map { now.timeIntervalSince($0) < AgentRendering.linger } ?? false
        let userActed = view.map { PasskeyRequestCapture.userActed(input: PasskeyUserInput.lastInput(in: $0),
                                                                   lastAgentAction: lastAgentAction, now: now) } ?? false
        let refusal = PasskeyRequestCapture.refusal(agentWorking: agentWorking,
                                                    shown: view.map(Self.passkeyPageIsShown) ?? false, userActed: userActed)
        let origin = Self.passkeyOrigin(frame.securityOrigin)
        notePasskeyRequest(origin: origin, method: method, refusal: refusal, mainFrame: frame.isMainFrame)
        // The site that asked (a pop-up's or a frame's, not always the pane's page); Safari opens the page it is on.
        let host = frame.securityOrigin.host
        if let page = view?.url ?? webView.url, !host.isEmpty, refusal != nil || !Self.hasPasskeyEntitlement {
            showNotice(.passkey(host: host, page: page, refused: refusal))
        }
        return refusal == nil
    }

    static func passkeyOrigin(_ origin: WKSecurityOrigin) -> String {
        "\(origin.protocol)://\(origin.host)" + (origin.port == 0 ? "" : ":\(origin.port)")
    }

    /// At most `passkeyLogLimit` lines a minute per pane, so a page asking in a loop cannot fill the disk.
    private static let passkeyLogLimit = 20
    private static var passkeyLogTimes: [ObjectIdentifier: [Date]] = [:]

    private func notePasskeyRequest(origin: String, method: String, refusal: PasskeyRequestCapture.Refusal?, mainFrame: Bool) {
        let now = Date()
        let key = ObjectIdentifier(self)
        var times = (Self.passkeyLogTimes[key] ?? []).filter { now.timeIntervalSince($0) < 60 }
        guard times.count < Self.passkeyLogLimit else { return }
        times.append(now)
        Self.passkeyLogTimes[key] = times
        let pane = paneID ?? "?"
        let line = PasskeyRequestCapture.logLine(time: now, origin: origin, method: method, refusal: refusal,
                                                 mainFrame: mainFrame, pane: pane)
        let url = CmdsEnv.supportDirectoryURL().appendingPathComponent("passkeys.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: Data(line.utf8), attributes: [.posixPermissions: 0o600])
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let outcome = refusal.map { "refused (\($0.rawValue))" } ?? "allowed"
        passkeyLog.info("passkey \(method, privacy: .public) from \(origin, privacy: .public) in \(pane, privacy: .public): \(outcome, privacy: .public)")
    }

    /// An agent (any browser API call on this pane) acted now: no passkey request for `AgentRendering.linger`, and
    /// only a user action after this one counts.
    func noteAgentAction() { lastAgentAction = Date() }

    /// Responsive mode's extra frames: no passkeys there at all.
    static func refusePasskeys(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: PasskeyRequestCapture.refuseAllHook, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .page))
    }

    /// The pane is gone: forget its log counter.
    func forgetPasskeyRequests() { Self.passkeyLogTimes[ObjectIdentifier(self)] = nil }
}

/// The user's last click or key press in a web view (#162): an app-wide monitor that only notes it.
@MainActor
enum PasskeyUserInput {
    private static var monitor: Any?
    private static weak var view: WKWebView?
    private static var time: Date?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { event in
            MainActor.assumeIsolated { note(event) }
            return event
        }
    }

    private static func note(_ event: NSEvent) {
        guard let window = event.window else { return }
        var target: NSView?
        if event.type == .keyDown {
            target = window.firstResponder as? NSView
        } else if let content = window.contentView {
            target = content.hitTest(content.convert(event.locationInWindow, from: nil))
        }
        while let current = target, !(current is WKWebView) { target = current.superview }
        view = target as? WKWebView
        time = view == nil ? nil : Date()
        // ⌘W on a pop-up is no wish for more of them.
        guard event.type != .keyDown || !event.modifierFlags.contains(.command) else { return }
        (view?.uiDelegate as? BrowserPageDelegate)?.windowChain.acted()
    }

    /// When the user last clicked or typed in `webView`, if that was the last input anywhere in cmds.
    static func lastInput(in webView: WKWebView) -> Date? { view === webView ? time : nil }
}

/// The listener's question (#162): answers true to let the page's request go on.
private final class PasskeyMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var pane: BrowserPane?

    init(_ pane: BrowserPane) { self.pane = pane }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        let method = (message.body as? String) == "create" ? "create" : "get"
        MainActor.assumeIsolated {
            let allowed = pane?.decidePasskeyRequest(method: method, frame: message.frameInfo, in: message.webView) ?? false
            replyHandler(allowed, nil)
        }
    }
}
