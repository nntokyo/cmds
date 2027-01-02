import AppKit
import CmdsCore
import LocalAuthentication
import WebKit

/// Saved passwords in browser panes (#503; docs/guide/workspaces-and-panes.md "Passwords"). The capture script
/// (`BrowserPasswords.captureScript`) runs in a content world of its own: the page cannot post to its handler, and the
/// agent tools (page world, `.defaultClient`) never run there. It reports the user's own submits only; the pane then
/// offers to save (never while an agent works on it), and the key button fills a saved password after Touch ID or the
/// Mac's password. No API, CLI, MCP tool or sync message reads or fills a password.
@MainActor
final class PanePasswords {
    /// The page has a password field / a user name field (the capture script's `form` report).
    var pageHasPasswordField = false
    var pageHasUserField = false
    /// A submitted sign-in waiting for Save / Not Now; dropped after `BrowserPasswords.offerLifetime`.
    var pending: CapturedPassword?
    var pendingExpiry: DispatchWorkItem?
    /// A user name submitted on its own (the first page of a two-step sign-in).
    var rememberedUser: (site: PasswordSite, name: String, at: Date)?
    /// User names saved for the site shown (the key button's menu), read when the page changes.
    var usernames: [String] = []
    var usernamesSite: PasswordSite?
    /// An agent's sign-in is being filled and sent (#1343).
    var isSigningIn = false
    /// What the page may load while cmds signs in; holds the password only for that time.
    var signInGuard: SignInGuard?
    /// DEBUG test hook: trust scripted events (`debug.browser` `passwordsTrustScripted`).
    var trustScripted = false

    static let world = WKContentWorld.world(name: BrowserPasswords.worldName)
}

extension BrowserPane {
    func startPasswords() {
        let controller = webView.configuration.userContentController
        controller.add(PasswordMessageHandler(self), contentWorld: PanePasswords.world, name: BrowserPasswords.handlerName)
        controller.addUserScript(WKUserScript(source: BrowserPasswords.captureScript(), injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: PanePasswords.world))
        passwordButton.target = self
        passwordButton.action = #selector(passwordButtonClicked(_:))
        passwordButton.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(passwordSettingsChanged),
                                               name: BrowserPane.passwordsDidChange, object: nil)
    }

    /// Posted when a password is saved or deleted anywhere, so every pane's key button follows.
    static let passwordsDidChange = Notification.Name("CmdsBrowserPasswordsDidChange")

    @objc private func passwordSettingsChanged() { refreshPasswordButton(force: true) }

    /// The site of the page shown, if passwords may be kept for it.
    var passwordSite: PasswordSite? { loadFailure == nil ? PasswordSite(url: webView.url) : nil }

    /// Called on every page change (`stateDidChange`): reads the user names saved for a new site.
    func refreshPasswordButton(force: Bool = false) {
        let site = passwordSite
        if force || site != passwords.usernamesSite {
            passwords.usernamesSite = site
            passwords.usernames = site.map(BrowserPasswordStore.usernames(for:)) ?? []
            if site == nil { passwords.pageHasPasswordField = false }
        }
        passwordButton.isHidden = passwords.usernames.isEmpty
        passwordButton.contentTintColor = passwords.pageHasPasswordField || passwords.pageHasUserField
            ? ChromeColors.horizon : nil
    }

    // MARK: - From the page

    /// A message of the capture script in `source`: the pane's own page, or one of its pop-ups (#508; a sign-in
    /// pop-up's offer shows in the pane, which stays when the pop-up closes). Anything else is ignored.
    func receivePasswordMessage(_ body: [String: Any], securityOrigin: WKSecurityOrigin, from source: WKWebView) {
        let popup = source === webView ? nil : pageDelegate.popup(for: source)
        guard source === webView || popup != nil else { return }
        guard let site = source === webView ? passwordSite : PasswordSite(url: source.url),
              securityOrigin.protocol.lowercased() == site.scheme, securityOrigin.host.lowercased() == site.host,
              (securityOrigin.port == 0 ? (site.scheme == "https" ? 443 : 80) : securityOrigin.port) == site.port else { return }
        switch body["kind"] as? String {
        case "form":
            if let popup {
                popup.refreshPasswordButton(hasForm: body["password"] as? Bool ?? false || body["user"] as? Bool ?? false)
                return
            }
            passwords.pageHasPasswordField = body["password"] as? Bool ?? false
            passwords.pageHasUserField = body["user"] as? Bool ?? false
            refreshPasswordButton()
        case "username":
            guard let name = body["username"] as? String, !name.isEmpty,
                  name.count <= BrowserPasswords.maxUsernameLength else { return }
            passwords.rememberedUser = (site, name.trimmingCharacters(in: .whitespacesAndNewlines), Date())
        case "submit":
            guard let password = body["password"] as? String else { return }
            let name = BrowserPasswords.username(body["username"] as? String ?? "", remembered: passwords.rememberedUser,
                                                 site: site)
            guard let captured = CapturedPassword(site: site, username: name, password: password) else { return }
            offerToSave(captured)
        default:
            break
        }
    }

    /// A submitted sign-in: offer Save (or Update), unless the user turned offers off or chose Never for the site, an
    /// agent works on the pane (its clicks are not the user's, and it could read the page), or nothing changed.
    func offerToSave(_ captured: CapturedPassword) {
        guard AppSettings.shared.offerToSavePasswords, !agentRendering.isActive,
              !AppSettings.shared.passwordNeverSites.contains(captured.site.origin),
              passwords.pending != captured else { return }
        let saved = BrowserPasswordStore.password(for: captured.site, username: captured.username)
        let offer = BrowserPasswords.offer(captured, savedPassword: saved)
        guard offer != .nothing else { return }
        dropPendingPassword()
        passwords.pending = captured
        let expiry = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.passwords.pending != nil else { return }
                self.dropPendingPassword()
                if case .savePassword? = self.noticeBanner?.notice { self.showNotice(nil) }
            }
        }
        passwords.pendingExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + BrowserPasswords.offerLifetime, execute: expiry)
        showNotice(.savePassword(site: captured.site.display, user: captured.username, update: offer == .update),
                   onSave: { [weak self] in self?.savePendingPassword() },
                   onNever: { [weak self] in
                       AppSettings.shared.passwordNeverSites.append(captured.site.origin)
                       self?.dropPendingPassword()
                   },
                   onDismiss: { [weak self] in self?.dropPendingPassword() })
    }

    private func savePendingPassword() {
        guard let captured = passwords.pending else { return }
        dropPendingPassword()
        if BrowserPasswordStore.save(captured) {
            NotificationCenter.default.post(name: Self.passwordsDidChange, object: nil)
        } else {
            showNotice(.passwordProblem(text: String(localized: "The Keychain did not save the password.")))
        }
    }

    func dropPendingPassword() {
        passwords.pendingExpiry?.cancel()
        passwords.pendingExpiry = nil
        passwords.pending = nil
    }

    // MARK: - Fill

    @objc private func passwordButtonClicked(_ sender: NSButton) {
        refreshPasswordButton(force: true)
        let menu = NSMenu()
        for name in passwords.usernames {
            let item = NSMenuItem(title: name.isEmpty ? String(localized: "(no user name)") : name,
                                  action: #selector(fillMenuItemChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = name
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if passwords.pageHasPasswordField, !passwords.usernames.isEmpty {
            let standing = NSMenuItem(title: String(localized: "Confirm Password Without Asking…", comment: "key button's menu (#1342)"), action: #selector(allowStandingSignIn), keyEquivalent: "")
            standing.target = self
            menu.addItem(standing)
        }
        let manage = NSMenuItem(title: String(localized: "Saved Passwords…"), action: #selector(showSavedPasswords),
                                keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func showSavedPasswords() { BrowserPasswordsWindowController.shared.show() }

    @objc private func fillMenuItemChosen(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String else { return }
        Task { await fillPassword(username: name) }
    }

    /// Fills the saved password for `username` into the sign-in form of the pane's page, or of `popup` (one of its
    /// pop-ups, #508), after Touch ID or the Mac's password when the setting asks for it. Refused while an agent works
    /// on the pane: it could read the filled field.
    func fillPassword(username: String, authenticate: Bool? = nil, in popup: WKWebView? = nil) async {
        let target = popup ?? webView
        let currentSite = { popup.map { PasswordSite(url: $0.url) } ?? self.passwordSite }
        guard let site = currentSite() else { return }
        guard !agentRendering.isActive else {
            showNotice(.passwordProblem(text: String(localized: "An agent is working in this pane: sign in when it is done.",
                                                     comment: "browser pane notice when a saved password is not filled")))
            return
        }
        if authenticate ?? AppSettings.shared.passwordFillNeedsAuthentication {
            let context = LAContext()
            let reason = String(localized: "fill the password for \(site.display)",
                                comment: "Touch ID prompt; macOS shows it after “cmds is trying to”")
            guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true else { return }
        }
        // The page may have moved on while the user confirmed.
        guard currentSite() == site, !agentRendering.isActive else { return }
        guard let password = BrowserPasswordStore.password(for: site, username: username) else {
            showNotice(.passwordProblem(text: String(localized: "The password could not be read from the Keychain.")))
            return
        }
        let result = try? await target.callScript(BrowserPasswords.fillScript,
                                                   arguments: ["origin": site.origin, "username": username, "password": password],
                                                   in: PanePasswords.world, until: Date().addingTimeInterval(5))
        let filled = (result as? [String: Any])?["password"] as? Bool ?? false
        let userFilled = (result as? [String: Any])?["user"] as? Bool ?? false
        if !filled && !userFilled { NSSound.beep() }
    }

    // MARK: - An agent's sign-in (#510)

    struct AgentSignInResult {
        let site: PasswordSite
        let username: String
        let submitted: Bool
        /// False: the page still showed the password's field, which cmds emptied.
        let movedOn: Bool
    }

    /// While cmds fills in and sends a saved password, nothing else reads the page or acts on it (#1343).
    func checkNoSignInRuns() throws {
        guard passwords.isSigningIn else { return }
        throw RPCError(code: 409, message: "cmds is signing in with a saved password in this pane: try again in a moment")
    }

    /// For `agentSignIn`, itself one of the calls.
    private func checkNoOtherCallRuns() throws {
        guard agentRendering.runningCalls > 1 else { return }
        throw RPCError(code: 409, message: "another command is still running on this pane: wait for it, then try again")
    }

    /// `browser.sign_in`: the agent `requester` asks to sign in with a saved password. The user approves in a sheet and
    /// picks the account, then confirms with Touch ID or the Mac's password (always, whatever the fill setting); cmds
    /// fills the form and sends it. The password never leaves the app. Errors say why not (the agent sees them).
    func agentSignIn(requester: String) async throws -> AgentSignInResult {
        try checkNoSignInRuns()
        // A page just opened: the user is asked about the page that comes, not while it still replaces the one before.
        await waitForPendingLoad()
        // The address is that of the new page before its load has even started: no page yet (`commits`).
        let shown = Date().addingTimeInterval(AppController.browserLoadWait)
        while Date() < shown, loadFailure == nil, pageDelegate.navigationPending || pageDelegate.commits == 0 {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard pageDelegate.commits > 0, !pageDelegate.navigationPending else {
            throw RPCError(code: 409, message: "the page is still loading: wait for it, then try again")
        }
        try checkNoSignInRuns()
        guard let site = passwordSite else {
            throw RPCError(code: 409, message: "this page is not a site saved passwords are used for (https, or http on localhost)")
        }
        let usernames = BrowserPasswordStore.usernames(for: site)
        guard !usernames.isEmpty else {
            throw RPCError(code: 404, message: "no saved password for \(site.display): the user signs in once in this pane and saves it")
        }
        guard BrowserPageDelegate.isOnScreen(page: self) else {
            throw RPCError(code: 409, message: "the browser pane is not on screen: ask the user to show it, then try again")
        }
        try checkNoOtherCallRuns()
        // The page the user is asked about: another one, also of the same site or in another login profile, is asked about anew.
        let page = webView, commits = pageDelegate.commits
        let (button, place) = try await signInButton(on: page, site: site)
        guard passwordSite == site, webView === page, pageDelegate.commits == commits, !isTornDown else { throw RPCError(code: 409, message: "the page changed: wait for it, then try again") }
        guard let username = await pageDelegate.askAgentSignIn(site: site, usernames: usernames, requester: requester,
                                                               pageTitle: page.title, button: button, in: webView) else {
            throw RPCError(code: 403, message: "the user did not allow the sign-in")
        }
        guard await Self.confirmAgentSignIn(site) else {
            throw RPCError(code: 403, message: "the user did not confirm with Touch ID or the Mac's password")
        }
        guard passwordSite == site, webView === page, pageDelegate.commits == commits, !isTornDown else { throw RPCError(code: 409, message: "the page changed while the user was asked") }
        guard let password = BrowserPasswordStore.password(for: site, username: username) else {
            throw RPCError(code: 500, message: "the saved password could not be read from the Keychain")
        }
        // Until the page has moved on or the field is empty again, other calls on the pane are refused (`AppController.browser`),
        // and none that began before may still run in the page.
        try checkNoSignInRuns()
        try checkNoOtherCallRuns()
        passwords.isSigningIn = true
        let addressesBefore = SignInGuard.addresses(of: page), windowsBefore = pageDelegate.popupAddresses
        passwords.signInGuard = SignInGuard(site: site, page: page.url, username: username, password: password)
        defer {
            passwords.isSigningIn = false
            passwords.signInGuard = nil
        }
        let result = try? await page.callScript(BrowserPasswords.signInScript,
                                                arguments: ["origin": site.origin, "username": username, "password": password,
                                                            "named": button.map { $0 as Any } ?? NSNull(), "seen": place],
                                                in: PanePasswords.world, until: Date().addingTimeInterval(8))
        let answer = result as? [String: Any]
        let problem = (answer?["problem"] as? String).flatMap(BrowserPasswords.SignInProblem.init)
        try? await Task.sleep(for: .milliseconds(50)) // a form that was sent asks for its load a moment later
        let isStopped = problem != nil || passwords.signInGuard?.refusal != nil
        // The address alone does not say it: a load that failed leaves the page, and its field, under the notice.
        let cleared = problem != nil && answer?["filled"] == nil ? .movedOn : await BrowserPasswords.clearPassword(
            within: isStopped ? 1 : 10, quiet: isStopped ? 0.5 : 3,
            samePage: { self.webView === page && self.pageDelegate.commits == commits },
            look: { empty in
                try? await page.callScript(BrowserPasswords.leftoverScript, arguments: ["password": password, "empty": empty],
                                           in: PanePasswords.world, until: Date().addingTimeInterval(2)) as? Bool
            })
        // Before the guard goes, whatever came of the sign-in: from here on the address is given out again.
        let hasClosedWindow = passwords.signInGuard.map { pageDelegate.closePopups(holdingPasswordFor: $0, before: windowsBefore) } ?? false
        if !isTornDown, passwords.signInGuard?.isPasswordInAddresses(of: webView, before: addressesBefore) == true {
            replaceWebViewAfterSignIn()
            throw RPCError(code: 409, message: BrowserPasswords.SignInProblem.inAddress.message)
        }
        if hasClosedWindow {
            throw RPCError(code: 409, message: "a window the page opened had the password in its address, so cmds closed it. The page may have sent the sign-in: look at the page before anything else")
        }
        if let problem = problem ?? passwords.signInGuard?.refusal { throw RPCError(code: 409, message: problem.message) }
        guard answer?["submitted"] as? Bool == true else {
            throw RPCError(code: 409, message: "the page did not answer while it was signed in to: look at the page before trying again")
        }
        if let failure = loadFailure {
            throw RPCError(code: 409, message: "the sign-in was sent, but the page did not load: \(failure.reason)")
        }
        guard cleared != .unknown else {
            throw RPCError(code: 409, message: "the sign-in was sent, but the page has not answered since: look at the page before anything else")
        }
        return AgentSignInResult(site: site, username: username, submitted: true, movedOn: cleared == .movedOn)
    }

    /// The page wrote the password into its address: the page goes, with its Back and Forward and what its console and requests
    /// noted, and the pane is empty. An empty page alone would leave the way back.
    private func replaceWebViewAfterSignIn() {
        replaceWebView()
        consoleBuffer.clear()
        networkBuffer.clear()
        consoleDrawer?.setNeedsRefresh()
        showStartPage()
        stateDidChange()
    }

    /// The words of the button an agent's sign-in would press, nil when the form has none, and where the page is and sends its form
    /// (#1348). A page that cannot be signed in
    /// to is refused here, before the user is asked; one that still draws its form gets 5 seconds, and
    /// 1.5 for the button of a form without one.
    private func signInButton(on page: WKWebView, site: PasswordSite) async throws -> (button: String?, place: String) {
        let start = Date()
        while true {
            let answer = try? await page.callScript(BrowserPasswords.signInPreviewScript, arguments: ["origin": site.origin],
                                                    in: PanePasswords.world, until: Date().addingTimeInterval(3)) as? [String: Any]
            guard let answer else { throw RPCError(code: 409, message: "the page did not answer: look at the page, then try again") }
            let waited = Date().timeIntervalSince(start), problem = (answer["problem"] as? String).flatMap(BrowserPasswords.SignInProblem.init)
            if let problem {
                guard [.noForm, .noButton].contains(problem), waited < 5, webView === page, !isTornDown else {
                    throw RPCError(code: 409, message: problem.message)
                }
            } else if answer["button"] is String || waited >= 1.5 {
                return (answer["button"] as? String, answer["place"] as? String ?? "")
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Touch ID or the Mac's password for an agent's sign-in. Tests only: an isolated DEBUG instance may skip it with
    /// the `DebugAgentSignInSkipsAuth` default (so no system dialog shows during a test).
    private static func confirmAgentSignIn(_ site: PasswordSite) async -> Bool {
        #if DEBUG
        if CmdsEnv.supportDirectoryOverride() != nil, AppSettings.shared.defaults.bool(forKey: "DebugAgentSignInSkipsAuth") {
            return true
        }
        #endif
        let reason = String(localized: "let an agent sign in to \(site.display) with your saved password",
                            comment: "Touch ID prompt for browser_sign_in; macOS shows it after “cmds is trying to”")
        return (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    #if DEBUG
    /// Tests only (`debug.browser`): what the pane knows, never a password.
    var debugPasswordState: JSONValue {
        .object(["site": passwordSite.map { .string($0.origin) } ?? .null,
                 "usernames": .array(passwords.usernames.map(JSONValue.string)),
                 "passwordField": .bool(passwords.pageHasPasswordField), "userField": .bool(passwords.pageHasUserField),
                 "buttonShown": .bool(!passwordButton.isHidden),
                 "pending": passwords.pending.map { .string($0.username) } ?? .null])
    }

    /// Tests only: as if the user typed `username` / `password` into the sign-in form and pressed its submit button
    /// (run in the passwords world, so it does not count as an agent's work; needs `debugTrustScriptedPasswordEvents`).
    func debugSubmitSignIn(username: String, password: String, in target: WKWebView? = nil) async {
        let script = """
            const pw = document.querySelector("input[type=password]");
            const user = document.querySelector("input[type=text], input[type=email], input:not([type])");
            const set = (el, v) => { if (el) { el.value = v; el.dispatchEvent(new Event("input", { bubbles: true })); } };
            set(user, username); set(pw, password);
            const form = (pw || user).form;
            form.dispatchEvent(new SubmitEvent("submit", { bubbles: true, cancelable: true }));
            return true;
            """
        _ = try? await (target ?? webView).callScript(script, arguments: ["username": username, "password": password],
                                          in: PanePasswords.world, until: Date().addingTimeInterval(3))
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// Tests only: the sign-in form's user name and whether its password field holds something (never the password).
    func debugSignInFields(in target: WKWebView? = nil) async -> JSONValue {
        let script = """
            const pw = document.querySelector("input[type=password]");
            const user = document.querySelector("input[type=text], input[type=email], input:not([type])");
            return { user: user ? user.value : null, passwordSet: !!(pw && pw.value) };
            """
        let value = try? await (target ?? webView).callScript(script, in: PanePasswords.world, until: Date().addingTimeInterval(3))
        guard let fields = value as? [String: Any] else { return .null }
        return .object(["user": (fields["user"] as? String).map(JSONValue.string) ?? .null,
                        "passwordSet": .bool(fields["passwordSet"] as? Bool ?? false)])
    }

    /// Tests only: Save on the offer shown.
    func debugPressSave() {
        guard case .savePassword? = noticeBanner?.notice else { return }
        noticeBanner?.onSave?()
        showNotice(nil)
    }

    /// Tests only: trust scripted events in the capture script from now on (a page cannot make trusted ones).
    func debugTrustScriptedPasswordEvents(in target: WKWebView? = nil) async {
        let webView = target ?? self.webView
        _ = try? await webView.callScript("window.__cmdsPasswords = false;", in: PanePasswords.world, until: Date().addingTimeInterval(3))
        _ = try? await webView.callScript(BrowserPasswords.captureScript(trustScripted: true) + "\nreturn true;",
                                          in: PanePasswords.world, until: Date().addingTimeInterval(3))
    }
    #endif
}

extension BrowserPasswords.SignInProblem {
    /// For the agent; nothing was sent.
    var message: String {
        switch self {
        case .wrongSite: "the page changed to another site; nothing was sent"
        case .noForm: "no sign-in form on the page to fill"
        case .unclear: "the page has more than one sign-in form, or more than one field for the user name; nothing was sent. The user signs in here"
        case .changePassword: "the page asks for a new password; nothing was filled in. The user has to do this"
        case .otherAccount: "the page is for another user name than the one chosen; nothing was filled in"
        case .otherSite: "the form sends the password to another site; cmds did not send it. The page's own script may have sent something: look at the page before anything else. The user signs in here"
        case .noButton: "no button that clearly signs in was found; nothing was sent. The user signs in here"
        case .notAccepted: "the page did not take the values (its button stayed off, or the page changed); nothing was sent"
        case .otherMatter: "the page seems to be about deleting, paying or changing something, and it has no button that says only that it signs in (\"Sign in to continue\" says more); nothing was sent. The user does this here"
        case .inAddress: "the page wrote the password into its own address, so cmds closed the page and emptied the pane. The page may have sent the sign-in. Do not try again here: the user signs in"
        case .notReady: "cmds stopped the form, which would have put the password in the page's address. The page's own script may have sent the sign-in: look at the page before anything else"
        }
    }
}

/// The capture script's messages, from the main frame of the pane's own web view or its pop-ups (not frames).
private final class PasswordMessageHandler: NSObject, WKScriptMessageHandler {
    weak var pane: BrowserPane?

    init(_ pane: BrowserPane) { self.pane = pane }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        MainActor.assumeIsolated {
            guard let pane, let source = message.webView else { return }
            pane.receivePasswordMessage(body, securityOrigin: message.frameInfo.securityOrigin, from: source)
        }
    }
}
