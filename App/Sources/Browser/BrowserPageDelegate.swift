import AppKit
import LocalAuthentication
import ObjectiveC
import WebKit
import CmdsCore

/// One `PageWindowGuard` for a page and the panes and pop-ups opened from it.
@MainActor
final class PageWindowChain {
    private var rule = PageWindowGuard()
    /// The pane that shows that no more windows are opened.
    private weak var told: BrowserPane?

    /// A page asks for a window, or for another app with a link: whether it may.
    func opens(_ url: URL?, for pane: BrowserPane?) -> Bool {
        guard case .refuse(let first) = rule.opens() else { return true }
        pane?.noteConsole(.dialog, level: .warn, "not opened: this page and those it opened asked for \(PageWindowGuard.maxInARow) "
                          + "windows in a row by themselves. A click or key in the page, browser.click or browser.navigate allows them again", url: url)
        if first, let pane, pane.noticeMayGo {
            pane.showNotice(.windowsHeld)
            told = pane
        }
        return false
    }

    /// A person, or an agent for them, clicked, typed or loaded an address.
    func acted() {
        rule.acted()
        if case .windowsHeld? = told?.noticeBanner?.notice { told?.showNotice(nil) }
        told = nil
    }
}

/// What a browser pane's pages may ask of the app (#235; docs/guide/workspaces-and-panes.md "Pop-ups, dialogs and
/// downloads"): new windows, JavaScript dialogs, file uploads and downloads. One per pane; the UI and navigation
/// delegate of the pane's web view, the responsive view's other frames and the pane's pop-ups.
///
/// - New windows (`BrowserNewWindow.decide`): a link to `_blank` opens a browser pane beside this one; `window.open`
///   gets a `BrowserPopupWindow` whose web view is made from the configuration WebKit passes, so `window.opener` and
///   `postMessage` work (sign-in pop-ups). A pane that is not on screen (a hidden workspace, an off-screen snapshot)
///   opens no window. Without a click or key in the pages only so many in a row (`PageWindowGuard`).
/// - Dialogs and the open panel are sheets on the window of the web view that asked, never on an off-screen
///   `RenderOnlyWindow`; without such a window, and for a responsive frame loading what another frame navigated to (the
///   same dialog would come once per frame), they get WebKit's answer for no UI (OK, false, nil). WebKit raises an
///   exception for a completion handler that is never called, so `tearDown()` answers whatever is still open.
/// - Downloads go to `BrowserDownloads`, which outlives the pane.
@MainActor
final class BrowserPageDelegate: NSObject, WKUIDelegate, WKNavigationDelegate {
    weak var pane: BrowserPane?
    /// Main-frame documents of the pane's own web view committed so far (not the responsive view's other frames): a
    /// script whose document was replaced has lost its answer (#743).
    private(set) var commits = 0
    /// A navigation of the pane's own web view has started and not yet committed or failed: the document is about to
    /// be replaced (#743).
    private(set) var navigationPending = false
    /// The URL the pane's page is navigating to (the failed URL when an error does not name it).
    private var pendingURL: URL?
    private var popups: [BrowserPopupWindow] = []
    /// The count of windows this pane's pages opened, shared with the panes they opened.
    var windowChain = PageWindowChain()
    private var sheets: [PendingSheet] = []
    /// The page dialogs on screen now, per web view, as `confirm("…")` (#919): an agent's script in that web view
    /// gives up at once (`BrowserPane.runPageScript`) instead of timing out and reloading the page.
    private var shownDialogs: [ObjectIdentifier: String] = [:]

    func shownDialog(in webView: WKWebView) -> String? { shownDialogs[ObjectIdentifier(webView)] }
    /// Files an agent gives the next file dialog of the page (`browser.upload` via the dialog): answered without a
    /// panel, once, until `until`, and only for a dialog of the page's own origin.
    private var armedFiles: ArmedFiles?
    /// An agent's `browser.click` happened until then: a file dialog it opens is not shown (nobody would answer it on
    /// the user's screen); `refusedDialogAt` tells the click (#540).
    private var agentClickUntil: Date?
    private(set) var refusedDialogAt: Date?
    /// The text field of a `prompt()` dialog.
    static let promptFieldSize = NSSize(width: 300, height: 22)

    func attach(_ webView: WKWebView) {
        webView.uiDelegate = self
        webView.navigationDelegate = self
    }

    static func detach(_ webView: WKWebView) {
        webView.uiDelegate = nil
        webView.navigationDelegate = nil
    }

    /// Pop-up windows the page opened are open (a sign-in in progress).
    var hasPopups: Bool { !popups.isEmpty }

    #if DEBUG
    var debugFirstPopupWebView: WKWebView? { popups.first?.webView }
    #endif

    /// `browser_sign_in` (#510): asks the user, in a sheet over the pane, whether the agent `requester` may sign in to
    /// `site` with a saved password, and with which account. The user name chosen, or nil (Deny, no window, or no
    /// answer within `agentSignInTimeout`).
    /// The sheet names the page and the button that will be pressed (`button`: its words, empty when it has none, nil when the
    /// form is sent without a button; #1348).
    func askAgentSignIn(site: PasswordSite, usernames: [String], requester: String, pageTitle: String?, button: String?,
                        in webView: WKWebView) async -> String? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "\(requester) asks to sign in to \(site.display) with a saved password",
                                   comment: "browser_sign_in sheet; arguments: the agent's terminal, the site")
        let title = BrowserPasswords.sheetText(pageTitle), words = BrowserPasswords.sheetText(button)
        let press = if button == nil {
            String(localized: "The form has no button: cmds sends it.", comment: "browser_sign_in sheet")
        } else if words.isEmpty {
            String(localized: "cmds presses a button without words.", comment: "browser_sign_in sheet")
        } else {
            String(localized: "cmds presses the button “\(words)”.", comment: "browser_sign_in sheet; argument: the words on the page's button")
        }
        let about = title.isEmpty ? press
            : String(localized: "Page: “\(title)”", comment: "browser_sign_in sheet; argument: the page's title") + "\n" + press
        alert.informativeText = about + "\n\n" + String(localized: "cmds fills in the password and sends the form; the agent never receives it. Scripts the agent put in the page could read it while it is filled in: allow only an agent you trust with this account.",
                                       comment: "browser_sign_in sheet")
        alert.addButton(withTitle: String(localized: "Sign In", comment: "browser_sign_in sheet"))
        alert.addButton(withTitle: String(localized: "Deny", comment: "browser_sign_in sheet"))
        let accounts = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: Self.promptFieldSize.width, height: 26), pullsDown: false)
        for name in usernames {
            accounts.addItem(withTitle: name.isEmpty ? String(localized: "(no user name)") : name)
            accounts.lastItem?.representedObject = name
        }
        accounts.setAccessibilityIdentifier("cmds.agentSignIn.account")
        alert.accessoryView = accounts
        let answered = AnswerOnce()
        return await withCheckedContinuation { continuation in
            present(alert, for: webView) { response in
                guard answered.take() else { return }
                continuation.resume(returning: response == .alertFirstButtonReturn
                                    ? accounts.selectedItem?.representedObject as? String : nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.agentSignInTimeout) { [weak alert] in
                MainActor.assumeIsolated {
                    guard let sheet = alert?.window, let parent = sheet.sheetParent else { return }
                    parent.endSheet(sheet, returnCode: .alertSecondButtonReturn)
                }
            }
        }
    }

    static let agentSignInTimeout: TimeInterval = 120

    /// The pop-up whose web view `webView` is, if it is one of this pane's (saved passwords, #508).
    func popup(for webView: WKWebView) -> BrowserPopupWindow? { popups.first { $0.webView === webView } }

    /// Of the page's pop-ups, before an agent's sign-in.
    var popupAddresses: Set<URL> { popups.reduce(into: []) { $0.formUnion(SignInGuard.addresses(of: $1.webView)) } }

    /// At the end of an agent's sign-in: a pop-up that has the password in its address now, or in its Back and Forward, is closed. A page
    /// of the same site can write it there without a load cmds could refuse. Whether there was one.
    func closePopups(holdingPasswordFor signInGuard: SignInGuard, before: Set<URL>) -> Bool {
        let holding = popups.filter { signInGuard.isPasswordInAddresses(of: $0.webView, before: before) }
        for popup in holding { popup.close() }
        return !holding.isEmpty
    }

    /// The pane closes: dialogs answered, pop-ups closed.
    func tearDown() {
        disarmFiles()
        for sheet in sheets { sheet.cancel() }
        sheets.removeAll()
        for popup in popups { popup.close() }
        popups.removeAll()
    }

    /// A window the user sees: not off screen for a snapshot, not hidden.
    static func isOnScreen(_ window: NSWindow?) -> Bool {
        guard let window, !(window is RenderOnlyWindow) else { return false }
        return window.isVisible
    }

    // MARK: - New windows

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let features: [NSNumber?] = [windowFeatures.width, windowFeatures.height, windowFeatures.x, windowFeatures.y,
                                     windowFeatures.menuBarVisibility, windowFeatures.statusBarVisibility,
                                     windowFeatures.toolbarsVisibility, windowFeatures.allowsResizing]
        let decision = BrowserNewWindow.decide(isLinkActivation: navigationAction.navigationType == .linkActivated,
                                               hasWindowFeatures: features.contains { $0 != nil },
                                               url: navigationAction.request.url,
                                               paneOnScreen: Self.isOnScreen(webView.window),
                                               canOpenPane: pane?.onOpenInNewPane != nil)
        if decision != .refuse, !windowChain.opens(navigationAction.request.url, for: pane) { return nil }
        switch decision {
        case .newPane(let url):
            guard let opened = pane?.onOpenInNewPane?(url) else {
                webView.load(navigationAction.request)
                return nil
            }
            opened.pageDelegate.windowChain = windowChain
            return nil
        case .samePane:
            webView.load(navigationAction.request)
            return nil
        case .refuse:
            return nil
        case .popup:
            return openPopup(configuration: configuration, features: windowFeatures, from: webView)
        }
    }

    private func openPopup(configuration: WKWebViewConfiguration, features: WKWindowFeatures,
                           from opener: WKWebView) -> WKWebView {
        let screen = (opener.window?.screen ?? NSScreen.main)?.visibleFrame.size ?? BrowserPopupSize.maximum
        let size = BrowserPopupSize.clamped(width: features.width?.doubleValue, height: features.height?.doubleValue,
                                            available: screen)
        // WebKit requires the configuration it passes (it links the new page to its opener).
        let child = PaneWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        child.customUserAgent = opener.customUserAgent
        child.appearance = opener.appearance
        child.allowsMagnification = true
        child.isInspectable = AppSettings.shared.browserInspectable
        attach(child)
        let popup = BrowserPopupWindow(webView: child, contentSize: size, over: opener.window)
        popup.pane = pane
        popup.onClose = { [weak self] popup in self?.popups.removeAll { $0 === popup } }
        popups.append(popup)
        popup.makeKeyAndOrderFront(nil)
        return child
    }

    /// `window.close()` in a pop-up.
    func webViewDidClose(_ webView: WKWebView) {
        popups.first { $0.webView === webView }?.close()
    }

    // MARK: - JavaScript dialogs

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        let message = withoutPassword(message), alert = dialog(message: message, frame: frame)
        alert.addButton(withTitle: String(localized: "OK"))
        present(alert, for: webView, describing: Self.describe("alert", message)) { [weak self] response in
            self?.noteDialog("alert", message, frame: frame, answer: response.map { $0 == .cancel ? nil : "OK" } ?? nil, closed: response == .cancel, in: webView)
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let message = withoutPassword(message), alert = dialog(message: message, frame: frame)
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        present(alert, for: webView, describing: Self.describe("confirm", message)) { [weak self] response in
            self?.noteDialog("confirm", message, frame: frame, answer: Self.answer(response), closed: response == .cancel, in: webView)
            completionHandler(response == .alertFirstButtonReturn)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let prompt = withoutPassword(prompt), alert = dialog(message: prompt, frame: frame)
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(string: withoutPassword(defaultText ?? ""))
        field.frame = NSRect(origin: .zero, size: Self.promptFieldSize)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        present(alert, for: webView, describing: Self.describe("prompt", prompt)) { [weak self] response in
            // What the person typed stays out of the log.
            self?.noteDialog("prompt", prompt, frame: frame, answer: Self.answer(response), closed: response == .cancel, in: webView)
            completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }

    /// A dialog's words while cmds signs in for an agent.
    private func withoutPassword(_ text: String) -> String {
        guard pane?.passwords.signInGuard?.hidden(text) == true else { return text }
        return String(localized: "(cmds does not show this text: it has the password in it.)", comment: "in place of a page's dialog during an agent's sign-in (#1342)")
    }

    /// The dialog in the pane's console (#919): an agent that clicked in a pane that is not on screen learns that the
    /// page asked something and that cmds answered Cancel (an alert: dismissed) without showing it.
    private func noteDialog(_ kind: String, _ message: String, frame: WKFrameInfo, answer: String?, closed: Bool = false,
                            in webView: WKWebView) {
        // A responsive view's other frames get the same dialog as the main one, which the person answers.
        if pane?.responsiveView?.isFollowing(webView) == true { return }
        let quoted = Self.describe(kind, message)
        let text = if closed {
            "\(quoted) closed by cmds (the page was reloaded or the pane closed); answered \(kind == "alert" ? "OK" : "Cancel")"
        } else if let answer {
            "\(quoted) shown; the person answered \(answer)"
        } else {
            "\(quoted) not shown (the pane is not on screen); answered \(kind == "alert" ? "OK" : "Cancel")"
        }
        pane?.noteConsole(.dialog, level: answer == nil ? .warn : .info, text, url: frame.request.url)
    }

    static func describe(_ kind: String, _ message: String) -> String {
        let text = message.prefix(500).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "\\\"")
        return "\(kind)(\"\(text)\")"
    }

    /// OK or Cancel; nil when cmds answered (not shown, or closed with `.cancel`).
    private static func answer(_ response: NSApplication.ModalResponse?) -> String? {
        guard let response, response != .cancel else { return nil }
        return response == .alertFirstButtonReturn ? "OK" : "Cancel"
    }

    /// The page's host as the title (pages cannot pass their text off as the app's), its text below.
    private func dialog(message: String, frame: WKFrameInfo) -> NSAlert {
        let alert = NSAlert()
        if let host = frame.securityOrigin.label {
            alert.messageText = String(localized: "\(host) says:")
        } else {
            alert.messageText = String(localized: "This page says:")
        }
        alert.informativeText = message
        return alert
    }

    /// `alert` as a sheet on `webView`'s window; `answer` gets nil when nothing could be shown or the pane closed.
    /// `describing`: a page's JavaScript dialog (`shownDialog`); nil for cmds' own questions.
    private func present(_ alert: NSAlert, for webView: WKWebView, describing: String? = nil,
                         answer: @escaping (NSApplication.ModalResponse?) -> Void) {
        guard let window = sheetWindow(for: webView) else { return answer(nil) }
        let key = ObjectIdentifier(webView)
        if let describing { shownDialogs[key] = describing }
        let pending = PendingSheet(window: window, sheet: alert.window, alert: alert) { [weak self] response in
            if describing != nil { self?.shownDialogs[key] = nil }
            answer(response)
        }
        alert.beginSheetModal(for: window, completionHandler: track(pending))
    }

    /// Keeps `pending` until its sheet ends (`tearDown()` answers it before); the returned handler is the sheet's.
    private func track(_ pending: PendingSheet) -> (NSApplication.ModalResponse) -> Void {
        sheets.append(pending)
        return { [weak self] response in
            MainActor.assumeIsolated {
                pending.finish(response)
                self?.sheets.removeAll { $0 === pending }
            }
        }
    }

    private func sheetWindow(for webView: WKWebView) -> NSWindow? {
        guard Self.isOnScreen(webView.window), pane?.responsiveView?.isFollowing(webView) != true else { return nil }
        return webView.window
    }

    // MARK: - File uploads

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        if let armed = armedFiles, Date() < armed.until, webView === pane?.webView,
           ArmedFiles.sameOrigin(frame.securityOrigin, armed.page) {
            armedFiles = nil
            if armed.urls.count > 1 && !parameters.allowsMultipleSelection {
                completionHandler(nil)
                armed.finish(.takesOne)
            } else {
                completionHandler(armed.urls)
                armed.finish(.chosen)
            }
            return
        }
        if let until = agentClickUntil, Date() < until {
            refusedDialogAt = Date()
            return completionHandler(nil)
        }
        guard let window = sheetWindow(for: webView) else { return completionHandler(nil) }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.prompt = String(localized: "Choose")
        if let host = frame.securityOrigin.label {
            panel.message = String(localized: "Choose files to upload to \(host)")
        }
        let pending = PendingSheet(window: window, sheet: panel, chooseFiles: { completionHandler($0) }) { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
        panel.beginSheetModal(for: window, completionHandler: track(pending))
    }

    /// Answers the page's next file dialog with `urls` (staged copies of an agent's files) instead of showing the
    /// panel: from now until `seconds` have passed, for a dialog of `origin` (the page's, when cmds clicked). The result
    /// comes back once: chosen, refused (one file only), or nil when no dialog opened in time.
    func armFiles(_ urls: [URL], page: URL?, seconds: TimeInterval) -> ArmedFiles {
        disarmFiles()
        let armed = ArmedFiles(urls: urls, page: page, until: Date().addingTimeInterval(seconds))
        armedFiles = armed
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self, weak armed] in
            MainActor.assumeIsolated {
                guard let armed, self?.armedFiles === armed else { return }
                self?.disarmFiles()
            }
        }
        return armed
    }

    /// An agent clicks now: a file dialog in the next `seconds` is refused (`refusedDialogAt`); nil: the click is over
    /// (a dialog the user opens afterwards shows as usual).
    func agentClicking(for seconds: TimeInterval?) {
        agentClickUntil = seconds.map { Date().addingTimeInterval($0) }
        if seconds != nil { windowChain.acted() }
    }

    /// Takes back files waiting for a dialog (the pane closes, a new upload).
    func disarmFiles() {
        let armed = armedFiles
        armedFiles = nil
        armed?.finish(nil)
    }

    // MARK: - Downloads

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // While cmds signs in with a saved password: also for a frame or another window the page sends its form to.
        if pane?.passwords.signInGuard?.allows(navigationAction, in: webView, page: pane?.webView) == false {
            return decisionHandler(.cancel)
        }
        // `mailto:`, `tel:`…: a link the user follows goes to the app that handles it; WebKit cannot load them (#338).
        if let url = navigationAction.request.url, !BrowserAddress.loadsInPane(url),
           !WKWebView.handlesURLScheme(url.scheme ?? "") {
            // A script can follow such a link too, again and again.
            if BrowserAddress.opensExternally(url), navigationAction.navigationType == .linkActivated,
               windowChain.opens(url, for: pane) {
                NSWorkspace.shared.open(url)
            }
            return decisionHandler(.cancel)
        }
        // A script that leaves the empty page before the last run's sign-ins are back (`PaneWebView` holds cmds' own loads).
        if !SessionCookies.shared.isReady, ["http", "https"].contains(navigationAction.request.url?.scheme?.lowercased()) {
            return decisionHandler(.cancel)
        }
        if navigationAction.targetFrame?.isMainFrame == true, webView === pane?.webView {
            pendingURL = navigationAction.request.url
            // Somewhere else than the page asked for (a link, back / forward, a form): no longer "that page" for an
            // agent re-opening it (server redirects are `.other` and keep it).
            switch navigationAction.navigationType {
            case .linkActivated, .backForward, .formSubmitted, .formResubmitted: pane?.requestedURL = nil
            default: break
            }
            // A page that came from a form (a POST's answer) is not suspended: loading its address again would not
            // give it back.
            pane?.loadedFromForm = [.formSubmitted, .formResubmitted].contains(navigationAction.navigationType)
                || navigationAction.request.httpMethod?.uppercased() == "POST"
        }
        decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        let save = !navigationResponse.canShowMIMEType || BrowserDownloadName.isAttachment(contentDisposition: disposition)
        decisionHandler(save ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        BrowserDownloads.shared.start(download, for: pane)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        BrowserDownloads.shared.start(download, for: pane)
    }
}

// MARK: - Load failures, sign-in and crashes (BrowserPane+LoadErrors.swift, #338)

extension BrowserPageDelegate {
    /// `host:port` of servers whose untrusted certificate the user accepted (Continue Anyway) until the app quits.
    static var trustedHosts: Set<String> = []

    static func trustKey(_ url: URL) -> String? {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        return "\(host):\(url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443))"
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if webView === pane?.webView { navigationPending = true }
        pane?.pageDidStartLoading(in: webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === pane?.webView {
            commits += 1
            navigationPending = false
            pane?.passwords.signInGuard?.pageCame()
        }
        pane?.pageDidStartLoading(in: webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === pane?.webView { navigationPending = false }
        pane?.loadDidFail(in: webView, error: error, url: pendingURL)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        pane?.loadDidFail(in: webView, error: error, url: pendingURL)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pane?.webContentProcessDidTerminate(webView)
    }

    /// Untrusted certificates: refused (WebKit's handling) unless the user chose Continue Anyway for the host.
    /// HTTP Basic / Digest: a sign-in sheet; the credential is kept for the session only, never saved.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            if let trust = space.serverTrust, Self.trustedHosts.contains("\(space.host.lowercased()):\(space.port)") {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest:
            askForCredential(challenge, in: webView, completionHandler: completionHandler)
        default:
            completionHandler(.performDefaultHandling, nil)
        }
    }

    /// The sign-in sheet; Cancel (or no window to show it on) shows the server's own answer (401).
    private func askForCredential(_ challenge: URLAuthenticationChallenge, in webView: WKWebView,
                                  completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let alert = NSAlert()
        let host = space.port == 80 || space.port == 443 ? space.host : "\(space.host):\(space.port)"
        alert.messageText = String(localized: "Log in to \(host)")
        var notes: [String] = []
        if let realm = space.realm, !realm.isEmpty { notes.append(String(localized: "The server says: \(realm)")) }
        if challenge.previousFailureCount > 0 { notes.append(String(localized: "The user name or password was not accepted.")) }
        if !space.receivesCredentialSecurely { notes.append(String(localized: "Your password will be sent unencrypted.")) }
        alert.informativeText = notes.joined(separator: "\n")
        alert.addButton(withTitle: String(localized: "Log In"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let user = NSTextField(string: challenge.proposedCredential?.user ?? "")
        user.placeholderString = String(localized: "User Name")
        let password = NSSecureTextField(string: "")
        password.placeholderString = String(localized: "Password")
        let saved = SignInSheetPasswords(user: user, password: password, space: space, pane: pane)
        let fields = NSStackView(views: [user, password] + saved.views)
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 8
        for field in [user, password] {
            field.widthAnchor.constraint(equalToConstant: Self.promptFieldSize.width).isActive = true
        }
        fields.frame = NSRect(x: 0, y: 0, width: Self.promptFieldSize.width,
                              height: Self.promptFieldSize.height * CGFloat(2 + saved.views.count) + 8 * CGFloat(1 + saved.views.count))
        alert.accessoryView = fields
        objc_setAssociatedObject(alert, &SignInSheetPasswords.key, saved, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        alert.window.initialFirstResponder = user.stringValue.isEmpty ? user : password
        present(alert, for: webView) { response in
            if response == .alertFirstButtonReturn {
                saved.saveIfAsked()
                completionHandler(.useCredential, URLCredential(user: user.stringValue, password: password.stringValue,
                                                                persistence: .forSession))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }
}

/// Saved passwords in the HTTP sign-in sheet (#508): "Fill Saved Password" (Touch ID or the Mac's password first, as the
/// key button) and "Save in Keychain" (off by default; not offered when offers are off or the site is on the Never list).
/// Only for sites passwords are kept for (`PasswordSite`: https, http on loopback names), so never for a password the
/// sheet warns is sent unencrypted. The sheet is the app's own: no page script or agent tool can read it.
@MainActor
final class SignInSheetPasswords: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    let site: PasswordSite?
    private weak var user: NSTextField?
    private weak var password: NSSecureTextField?
    private let fillMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let saveCheckbox = NSButton(checkboxWithTitle: String(localized: "Save in Keychain", comment: "HTTP sign-in sheet"),
                                target: nil, action: nil)
    private(set) var views: [NSView] = []
    let usernames: [String]

    init(user: NSTextField, password: NSSecureTextField, space: URLProtectionSpace, pane: BrowserPane?) {
        self.user = user
        self.password = password
        site = PasswordSite(scheme: space.protocol ?? "", host: space.host, port: space.port)
        usernames = site.map(BrowserPasswordStore.usernames(for:)) ?? []
        super.init()
        guard let site else { return }
        if !usernames.isEmpty {
            fillMenu.addItem(withTitle: String(localized: "Fill Saved Password"))
            for name in usernames {
                fillMenu.addItem(withTitle: name.isEmpty ? String(localized: "(no user name)") : name)
                fillMenu.lastItem?.representedObject = name
            }
            fillMenu.target = self
            fillMenu.action = #selector(fillChosen(_:))
            fillMenu.controlSize = .small
            fillMenu.setAccessibilityIdentifier("cmds.signIn.fill")
            views.append(fillMenu)
        }
        if AppSettings.shared.offerToSavePasswords, !AppSettings.shared.passwordNeverSites.contains(site.origin) {
            saveCheckbox.state = .off
            saveCheckbox.setAccessibilityIdentifier("cmds.signIn.save")
            views.append(saveCheckbox)
        }
    }

    @objc private func fillChosen(_ sender: NSPopUpButton) {
        guard let name = sender.selectedItem?.representedObject as? String else { return }
        Task { await fill(username: name) }
    }

    func fill(username: String) async {
        guard let site else { return }
        if AppSettings.shared.passwordFillNeedsAuthentication {
            let reason = String(localized: "fill the password for \(site.display)",
                                comment: "Touch ID prompt; macOS shows it after “cmds is trying to”")
            guard (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true else { return }
        }
        guard let saved = BrowserPasswordStore.password(for: site, username: username) else { return NSSound.beep() }
        user?.stringValue = username
        password?.stringValue = saved
    }

    /// Log In with "Save in Keychain" ticked: keeps (or replaces) the password.
    func saveIfAsked() {
        guard let site, saveCheckbox.state == .on, let user, let password,
              let captured = CapturedPassword(site: site, username: user.stringValue, password: password.stringValue),
              BrowserPasswordStore.save(captured) else { return }
        NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
    }
}

private extension WKSecurityOrigin {
    /// How a dialog or the open panel names the page (`BrowserDialogOrigin`).
    var label: String? { BrowserDialogOrigin.label(scheme: self.protocol, host: host, port: port) }
}

/// A continuation resumed once.
@MainActor
private final class AnswerOnce {
    private var done = false
    func take() -> Bool {
        guard !done else { return false }
        done = true
        return true
    }
}

/// An agent's files waiting for the page's next file dialog (`BrowserPageDelegate.armFiles`).
@MainActor
final class ArmedFiles {
    enum Outcome { case chosen, takesOne }

    let urls: [URL]
    /// The page cmds clicked in.
    let page: URL?
    let until: Date
    private var finished = false
    private var outcome: Outcome?
    private var waiters: [CheckedContinuation<Outcome?, Never>] = []

    init(urls: [URL], page: URL?, until: Date) {
        self.urls = urls
        self.page = page
        self.until = until
    }

    /// Once: chosen, refused, or nil (no dialog in time, taken back).
    func finish(_ outcome: Outcome?) {
        guard !finished else { return }
        finished = true
        self.outcome = outcome
        for waiter in waiters { waiter.resume(returning: outcome) }
        waiters.removeAll()
    }

    /// The outcome, when there is one.
    func wait() async -> Outcome? {
        if finished { return outcome }
        return await withCheckedContinuation { waiters.append($0) }
    }

    /// The dialog's frame has the origin of the page cmds clicked in (an embedded frame of another site gets nothing).
    static func sameOrigin(_ frame: WKSecurityOrigin, _ page: URL?) -> Bool {
        guard let page, let scheme = page.scheme?.lowercased(), let host = page.host()?.lowercased() else { return false }
        let defaultPort = ["http": 80, "https": 443][scheme]
        let pagePort = page.port.flatMap { $0 == defaultPort ? nil : $0 } ?? 0
        let framePort = frame.port == defaultPort ? 0 : frame.port
        return frame.protocol.lowercased() == scheme && frame.host.lowercased() == host && framePort == pagePort
    }
}

/// A sheet a page waits for. `finish` answers once; `cancel` (the pane closed) also takes the sheet down.
@MainActor
private final class PendingSheet {
    private weak var window: NSWindow?
    private weak var sheet: NSWindow?
    private var answer: ((NSApplication.ModalResponse?) -> Void)?
    /// The JavaScript dialog shown (nil: the open panel).
    let alert: NSAlert?
    /// The open panel's answer with given files (`debug.browser`).
    private let chooseFiles: (([URL]) -> Void)?

    init(window: NSWindow, sheet: NSWindow, alert: NSAlert? = nil, chooseFiles: (([URL]) -> Void)? = nil,
         answer: @escaping (NSApplication.ModalResponse?) -> Void) {
        self.window = window
        self.sheet = sheet
        self.alert = alert
        self.chooseFiles = chooseFiles
        self.answer = answer
    }

    func finish(_ response: NSApplication.ModalResponse?) {
        guard let answer else { return }
        self.answer = nil
        answer(response)
    }

    func cancel() {
        end(.cancel)
        finish(nil)
    }

    /// The open panel's answer with `files` instead of what the panel has (once, as `finish`).
    func answerWithFiles(_ files: [URL]) {
        guard answer != nil, let chooseFiles else { return }
        answer = nil
        chooseFiles(files)
    }

    /// Takes the sheet down as its button `response` would.
    func end(_ response: NSApplication.ModalResponse) {
        if let window, let sheet { window.endSheet(sheet, returnCode: response) }
    }
}

#if DEBUG
extension BrowserPageDelegate {
    /// `debug.browser`: the pop-ups and the sheet a page waits for; `answer` (`ok` / `cancel`) answers that sheet as
    /// its buttons do, with `text` typed into a prompt or, for the open panel, the path of the file chosen.
    func debugState(answer: String?, text: String?) -> [String: JSONValue] {
        var result: [String: JSONValue] = ["popups": .array(popups.map(\.debugState))]
        guard let sheet = sheets.first else { return result }
        result["sheet"] = sheet.debugState
        guard let answer else { return result }
        if answer == "fill" {
            // #508: Fill Saved Password with the user name `text` (the Touch ID setting off in tests).
            let passwords = sheet.signInPasswords
            Task { await passwords?.fill(username: text ?? "") }
            result["answered"] = .string(answer)
            return result
        }
        sheet.debugAnswer(ok: answer == "ok", text: text)
        result["answered"] = .string(answer)
        return result
    }
}

private extension BrowserPopupWindow {
    var debugState: JSONValue {
        .object([
            "title": .string(title),
            "subtitle": .string(subtitle),
            "url": webView.url.map { .string($0.absoluteString) } ?? .null,
            "size": .array([webView.frame.width, webView.frame.height].map { .number(Double($0)) }),
            "key": .bool(isKeyWindow),
            "passwordButton": .bool(!passwordButton.isHidden),
        ])
    }
}

private extension PendingSheet {
    /// The alert's title, message, buttons and prompt field, or `openPanel`.
    var debugState: JSONValue {
        guard let alert else { return .object(["openPanel": .bool(true)]) }
        return .object([
            "title": .string(alert.messageText),
            "message": .string(alert.informativeText),
            "buttons": .array(alert.buttons.map { .string($0.title) }),
            "field": (alert.accessoryView as? NSTextField).map { .string($0.stringValue) } ?? .null,
            "fields": .array(signInFields.map { .string($0 is NSSecureTextField ? "" : $0.stringValue) }),
            // #508: the saved user names offered, and whether Save in Keychain is offered / ticked.
            "savedUsers": signInPasswords.map { .array($0.usernames.map(JSONValue.string)) } ?? .null,
            "save": signInPasswords.flatMap { $0.views.contains($0.saveCheckbox) ? .bool($0.saveCheckbox.state == .on) : nil } ?? .null,
            "passwordFilled": .bool(signInFields.count == 2 && !signInFields[1].stringValue.isEmpty),
        ])
    }

    /// The user name and password fields of a sign-in sheet.
    var signInFields: [NSTextField] {
        (alert?.accessoryView as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSTextField } ?? []
    }

    var signInPasswords: SignInSheetPasswords? {
        alert.flatMap { objc_getAssociatedObject($0, &SignInSheetPasswords.key) as? SignInSheetPasswords }
    }

    /// Ends the sheet as its OK (first) or Cancel (second, else first) button would; `text` goes into a prompt's
    /// field, or is the file the open panel chooses. Sign-in sheets (#508): `save!user:password` ticks Save in
    /// Keychain first.
    func debugAnswer(ok: Bool, text: String?) {
        var text = text
        if let raw = text, raw.hasPrefix("save!") {
            signInPasswords?.saveCheckbox.state = .on
            text = String(raw.dropFirst(5))
        }
        if let alert {
            if let text, let field = alert.accessoryView as? NSTextField { field.stringValue = text }
            // browser_sign_in (#510): `text` picks the account.
            if let text, let accounts = alert.accessoryView as? NSPopUpButton { accounts.selectItem(withTitle: text) }
            // The sign-in sheet (#338): `text` is `user:password`.
            if let text, signInFields.count == 2, let colon = text.firstIndex(of: ":") {
                signInFields[0].stringValue = String(text[..<colon])
                signInFields[1].stringValue = String(text[text.index(after: colon)...])
            }
            let cancel: NSApplication.ModalResponse = alert.buttons.count > 1 ? .alertSecondButtonReturn : .alertFirstButtonReturn
            end(ok ? .alertFirstButtonReturn : cancel)
        } else {
            if ok, let text { answerWithFiles([URL(fileURLWithPath: text)]) }
            end(.cancel)
        }
    }
}
#endif
