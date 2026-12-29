import CmdsCore
import WebKit

/// The page cmds answers "Confirm your password" on by itself (#1342): in no pane, so no command, tool or script of an agent reaches it. It starts
/// with the site's cookies only, not with what a page may have left in the site's storage, and opens only the address the person allowed.
/// It looks at the page with the scripts of `browser_sign_in` and is watched by the same `SignInGuard`.
@MainActor
final class StandingSignInPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Look: Equatable {
        /// The page asks for the password alone. The button's words are the page's own, not yet made fit to show.
        case confirms(title: String, button: String?, headings: [String], place: String)
        /// The page is there and asks for no password.
        case notAsked
        /// Only a person can go on, and why. For the agent.
        case needsPerson(String)
    }

    enum Outcome: Equatable {
        case done
        /// Sent, and the site does not ask any more, but it did not come back to the allowed page: whether it got through is not known.
        case sent
        /// Sent and through, but not everything the site gave out for it could be put into the login profile.
        /// `through`: the site let the allowed page come up afterwards.
        case notGiven(through: Bool)
        case notNeeded
        /// Nothing was filled in.
        case needsPerson(String)
        /// The password was filled in and sent, or may have been.
        case failed(String)
    }

    /// From the start to the end, and what of it is for looking: what is left is enough to see how the sending ended.
    static let timeLimit: TimeInterval = 45, lookLimit: TimeInterval = 12
    /// A page without a password field may still draw one.
    static let quiet: TimeInterval = 4

    private let entry: StandingSignIn
    private let site: PasswordSite
    private let profileStore: WKWebsiteDataStore
    private let pageStore = WKWebsiteDataStore.nonPersistent()
    private let page: PaneWebView
    /// Off the screen: without a window a page's own drawing stands still.
    private let window: RenderOnlyWindow
    private let started = Date()
    private var before: [HTTPCookie] = []
    private var signInGuard: SignInGuard?
    private var commits = 0
    private var loading = false
    private var loadFailed = false
    /// The server's answer for the page shown, when it is an error.
    private var errorStatus: Int?
    /// A main-frame load to another site was asked for, and refused.
    private var leftSite = false
    /// The last look showed the page of somebody signed in.
    private var isStillSignedIn = false

    /// For the person who allows it: `draft` names the page only.
    static func look(at draft: StandingSignIn, store: WKWebsiteDataStore, userAgent: String?) async -> Look {
        let page = StandingSignInPage(draft, store: store, userAgent: userAgent)
        defer { page.close() }
        let look = await page.look()
        await page.giveBack()
        return look
    }

    init(_ entry: StandingSignIn, store: WKWebsiteDataStore, userAgent: String?) {
        self.entry = entry
        site = entry.site
        profileStore = store
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = pageStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let size = NSSize(width: 1100, height: 900)
        page = PaneWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        window = RenderOnlyWindow(offscreenAt: NSPoint(x: -20_000, y: -20_000), size: size)
        super.init()
        page.customUserAgent = userAgent
        page.navigationDelegate = self
        page.uiDelegate = self
        page.isInspectable = false
        window.contentView?.addSubview(page)
        window.orderFrontRegardless()
        AgentRendering.setOcclusionDetection(page, enabled: false) // else what the page draws in an animation frame never comes
    }

    /// Always at the end: the page and all it stored go.
    func close() {
        page.stopLoading()
        page.navigationDelegate = nil
        page.uiDelegate = nil
        page.removeFromSuperview()
        window.orderOut(nil)
        window.close()
    }

    private var deadline: Date { started.addingTimeInterval(Self.timeLimit) }

    /// Opens the address and waits for its form.
    private func look() async -> Look {
        await SessionCookies.shared.ready()
        before = await profileStore.httpCookieStore.allCookies().filter { entry.covers(cookieDomain: $0.domain) }
        for cookie in before { await pageStore.httpCookieStore.setCookie(cookie) }
        return await open(until: started.addingTimeInterval(Self.lookLimit))
    }

    private func open(until end: Date) async -> Look {
        let from = commits
        (loading, loadFailed, leftSite, errorStatus) = (true, false, false, nil)
        _ = page.load(URLRequest(url: entry.page))
        var nothingSince: Date?, pageSeen = commits, last: StandingSignIn.Seen?, lastTitle: String?
        while Date() < end {
            try? await Task.sleep(for: .milliseconds(200))
            if loadFailed { return .needsPerson("the page did not load") }
            if leftSite {
                isStillSignedIn = false
                return .needsPerson("the page went on to another site: the login may have ended")
            }
            if commits != pageSeen { (nothingSince, pageSeen) = (nil, commits) }
            // Another part of the site (`www.` after `accounts.`): the site did not stay to ask. What it shows there is judged alike, but nothing is confirmed there.
            guard commits > from, !loading, let here = PasswordSite(url: page.url), entry.covers(cookieDomain: here.host) else { nothingSince = nil; continue }
            if let errorStatus { return .needsPerson("the site answered with error \(errorStatus)") }
            guard let state = await state(), let answer = await script(BrowserPasswords.signInPreviewScript, ["origin": here.origin, "unseen": true]) as? [String: Any] else { continue }
            let title = BrowserPasswords.sheetText(page.title), seen = StandingSignIn.seen(answer, hasPassword: state.password, on: here)
            defer { (last, lastTitle) = (seen, title) }
            switch seen {
            case .confirms(let button, let headings, let place):
                // Twice the same: a page still being drawn may get its user name field a moment later.
                guard last == seen, lastTitle == title else { continue }
                guard here == site else { return .needsPerson("the site asks for the password on another part of it than the user allowed") }
                isStillSignedIn = true
                return .confirms(title: title, button: button, headings: headings, place: place)
            case .signIn:
                guard last == seen else { continue }
                isStillSignedIn = false
                return .needsPerson("the site asks to sign in, not only for the password: the login has ended")
            case .other(let problem):
                if problem == .noButton { continue } // still drawn
                return .needsPerson(problem.message)
            case .nothing:
                if state.code { return .needsPerson("the site asks for a code or a picture test") }
                if signInGuard != nil, StandingSignIn.saysTooMany(state.text) { return .needsPerson("the site says that there were too many tries") }
                let since = nothingSince ?? Date()
                nothingSince = since
                guard Date().timeIntervalSince(since) >= Self.quiet else { continue }
                // A page that is not drawn may only not have got to its form.
                guard state.drawn else { return .needsPerson("the page is not being drawn now (the display may be off)") }
                // Sent on elsewhere without having asked: maybe signed out there.
                if signInGuard == nil { isStillSignedIn = entry.isPage(page.url) }
                return .notAsked
            }
        }
        return .needsPerson(last == .other(.noButton) ? BrowserPasswords.SignInProblem.noButton.message : "the page did not come up in time")
    }

    private enum After { case through, elsewhere, stillAsks(String) }

    /// What the allowed address shows, opened anew. `elsewhere`: the site went on to another page, as it may after a sign-out too. That a password field went away says nothing: a page
    /// may be waiting for its answer, or say that the password is wrong.
    private func lookAgain() async -> After {
        for _ in 0..<3 {
            switch await open(until: deadline) {
            case .notAsked: return entry.isSameAddress(page.url) ? .through : .elsewhere
            case .needsPerson(let why): return .stillAsks(why)
            case .confirms: try? await Task.sleep(for: .seconds(2)) // a site may take a moment to note it
            }
        }
        return .stillAsks("the site still asks for the password: it may be wrong, or this page may ask at every visit")
    }

    /// The site may have given out new cookies for the old ones, also to a page that was only looked at. Only while the login stands there: a site that
    /// needs more than its cookies takes this page for signed out, and its cookies would sign the profile out.
    /// False: something of it was kept back.
    @discardableResult private func giveBack() async -> Bool {
        guard isStillSignedIn else { return false }
        let after = await pageStore.httpCookieStore.allCookies(), now = await profileStore.httpCookieStore.allCookies()
        let changed = entry.changed(after, since: before, now: now, unless: signInGuard)
        for cookie in changed.give { await profileStore.httpCookieStore.setCookie(cookie) }
        return changed.isAll
    }

    /// `begin`: called right before the password is filled in; false stops it.
    func run(password: String, begin: () -> Bool) async -> Outcome {
        let outcome = await answer(password: password, begin: begin)
        let isAll = await giveBack()
        return !isAll && (outcome == .done || outcome == .sent) ? .notGiven(through: outcome == .done) : outcome
    }

    private func answer(password: String, begin: () -> Bool) async -> Outcome {
        let place: String, words: String?
        switch await look() {
        case .notAsked: return .notNeeded
        case .needsPerson(let why): return .needsPerson(why)
        case .confirms(let title, let button, let headings, let seen):
            guard entry.isButton(button) else { return .needsPerson("the page's button is another one than the user allowed") }
            guard title == entry.title else { return .needsPerson("the page's title is another one than the user allowed") }
            guard headings == entry.headings else { return .needsPerson("the page has other headings than the user allowed") }
            guard StandingSignIn.route(ofPlace: seen) == entry.route else { return .needsPerson("the page is at another address, or sends the password to another one, than the user allowed") }
            (words, place) = (button, seen)
        }
        let sentFrom = commits, addressesBefore = SignInGuard.addresses(of: page)
        guard begin() else { return .needsPerson("cmds could not note it in the Keychain") }
        isStillSignedIn = false // until the site shows it again
        signInGuard = SignInGuard(site: site, page: page.url, username: entry.username, password: password, onlySite: true)
        let answer = await script(BrowserPasswords.signInScript, ["origin": site.origin, "username": entry.username, "password": password,
                                                                  "named": words.map { $0 as Any } ?? NSNull(), "seen": place, "unseen": true, "headed": entry.headings], within: 7) as? [String: Any]
        if let problem = (answer?["problem"] as? String).flatMap(BrowserPasswords.SignInProblem.init) {
            return answer?["filled"] == nil ? .needsPerson(problem.message) : .failed(problem.message)
        }

        // Taken: another page, or the same one without its password field, for a moment.
        var goneSince: Date?, askedSince: Date?
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            if let refusal = signInGuard?.refusal { return .failed(refusal.message) }
            if leftSite { return .failed("the site went on to another site") }
            if loadFailed { return .failed("the page after it did not load") }
            guard !loading else { goneSince = nil; continue }
            if let errorStatus { return .failed("the site answered with error \(errorStatus)") }
            guard let state = await state() else { goneSince = nil; continue }
            guard !state.password else {
                goneSince = nil
                // A new page that asks again, and not just while it moves on.
                let since = askedSince ?? Date()
                askedSince = commits > sentFrom ? since : nil
                if commits > sentFrom, Date().timeIntervalSince(since) >= 3 {
                    // The password alone: the login stands. With a user name it has ended.
                    if let answer = await script(BrowserPasswords.signInPreviewScript, ["origin": site.origin, "unseen": true]) as? [String: Any],
                       case .confirms = StandingSignIn.seen(answer, hasPassword: true, on: site) { isStillSignedIn = true }
                    return .failed("the site asked for the password again: it may be wrong")
                }
                continue
            }
            askedSince = nil
            if state.code { return .failed("the site asks for a code or a picture test") }
            if StandingSignIn.saysTooMany(state.text) { return .failed("the site says that there were too many tries") }
            let since = goneSince ?? Date()
            goneSince = since
            guard Date().timeIntervalSince(since) >= (commits > sentFrom ? 1 : 10) else { continue } // on the same page the answer may still be on its way
            if let answer = await script(BrowserPasswords.signInPreviewScript, ["origin": site.origin, "unseen": true]) as? [String: Any],
               StandingSignIn.seen(answer, hasPassword: false, on: site) == .signIn { return .failed("the site asks to sign in again") }
            guard let signInGuard else { return .failed("the sign-in was not watched") }
            if signInGuard.isPasswordInAddresses(of: page, before: addressesBefore) { return .failed("the page wrote the password into its own address") }
            isStillSignedIn = true // another page, and not the sign-in: what the site gave out counts, also when the look that follows fails
            let after = await lookAgain()
            if case .stillAsks(let why) = after { return .failed(why) }
            if let refusal = signInGuard.refusal { return .failed(refusal.message) }
            if case .elsewhere = after { return .sent }
            return .done
        }
        return .failed("the page did not take it in time")
    }

    /// Whether the page shows a password field, or asks for something only a person has, whether it was drawn since it was first asked, and its first words.
    private func state() async -> (password: Bool, code: Bool, drawn: Bool, text: String)? {
        let answer = await script("""
            const shown = (el) => el.getClientRects().length > 0 && getComputedStyle(el).visibility !== "hidden";
            const any = (what) => [...document.querySelectorAll(what)].some(shown);
            if (!window.__cmdsLooked) {
              window.__cmdsLooked = true;
              requestAnimationFrame(() => { window.__cmdsDrawn = true; });
            }
            return { text: (document.body ? document.body.innerText : "").slice(0, 4000), drawn: window.__cmdsDrawn === true, password: any("input[type=password]"),
                     code: any("input[autocomplete~=one-time-code], iframe[src*='recaptcha/api2/bframe'], iframe[src*='hcaptcha.com'], iframe[src*='challenges.cloudflare.com']") };
            """, [:]) as? [String: Any]
        guard let password = answer?["password"] as? Bool, let code = answer?["code"] as? Bool else { return nil }
        return (password, code, answer?["drawn"] as? Bool == true, answer?["text"] as? String ?? "")
    }

    private func script(_ body: String, _ arguments: [String: Any], within limit: TimeInterval = 3) async -> Any? {
        try? await page.callScript(body, arguments: arguments, in: PanePasswords.world, until: Date().addingTimeInterval(limit))
    }

    // MARK: Where it may go

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard signInGuard?.allows(action, in: webView, page: page) != false, let frame = action.targetFrame else { return decisionHandler(.cancel) } // nil: a new window
        guard frame.isMainFrame else { return decisionHandler(.allow) }
        guard let to = PasswordSite(url: action.request.url), StandingSignIn.isSafe(to), entry.covers(cookieDomain: to.host) else {
            if action.request.url?.scheme != "about" { leftSite = true }
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame { errorStatus = (response.response as? HTTPURLResponse).map(\.statusCode).flatMap { $0 >= 400 ? $0 : nil } }
        decisionHandler(response.canShowMIMEType ? .allow : .cancel) // no downloads
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        commits += 1
        signInGuard?.pageCame()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { ended(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { ended(error) }

    private func ended(_ error: Error) {
        loading = false
        // A load that another one replaced, or that cmds refused, is no failure of the page.
        let error = error as NSError
        if !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled), !(error.domain == "WebKitErrorDomain" && error.code == 102) { loadFailed = true }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loading = false; loadFailed = true }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
}
