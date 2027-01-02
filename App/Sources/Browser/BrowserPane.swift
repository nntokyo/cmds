import AppKit
import WebKit
import CoreServices
import CmdsAppKit
import CmdsCore

/// In-app browser pane: compact toolbar + WKWebView. Also the scripting surface for `browser.*` socket methods.
@MainActor
final class BrowserPane: NSView {
    /// Title or URL changed.
    var onStateChange: (() -> Void)?
    /// The user clicked into the page or the address field.
    var onFocus: (() -> Void)?

    /// Replaced only when its page stopped responding (`replaceStuckWebView`).
    private(set) var webView: WKWebView
    /// Rendering kept on while an agent works on the pane (BrowserPane+AgentRendering).
    let agentRendering = AgentRendering()
    var showsStartPage = false
    private var startPageIsDark = true
    /// Saved passwords of the page (BrowserPane+Passwords, #503).
    let passwords = PanePasswords()
    let passwordButton = BrowserPane.toolbarButton("key", label: String(localized: "Fill Saved Password"))
    /// The site signed in in the shared data that this page uses (BrowserPane+SharedSignIn); nil otherwise.
    var sharedSignIn: String?
    var sharedSignInWarned: Set<String> = []
    /// The site shown whose sign-in is missing in the pane's profile (`SharedSignIn.sites` only), and those the person was
    /// told about (#1314).
    var signedOutSite: String? {
        didSet {
            // Its offer to switch is about that site only.
            if case .signedInElsewhere(let site, _)? = noticeBanner?.notice, site != signedOutSite { showNotice(nil) }
        }
    }
    var signedOutWarned: Set<String> = []
    /// Moves the pane to its workspace's profile; nil when there is none (the setting is off).
    var onUseWorkspaceProfile: (() -> Void)?
    let addressField = AddressField()
    /// The field of the pane that is typed in (the address, Find in Page, the console's line, the comment on an element), while the layout
    /// is built again under the person (#1374).
    private(set) lazy var editedField = {
        let edited = EditedField(in: self)
        edited.onForgotten = { [weak self] in if self?.addressIsBehind == true { self?.refreshAddress() } }
        return edited
    }()
    /// The page moved on while its address could not be written to the field.
    private var addressIsBehind = false
    private let backButton = BrowserPane.toolbarButton("chevron.left", label: String(localized: "Back"))
    private let forwardButton = BrowserPane.toolbarButton("chevron.right", label: String(localized: "Forward"))
    private let reloadButton = BrowserPane.toolbarButton("arrow.clockwise", label: String(localized: "Reload"))
    /// Before the address: the page is plain http on the internet (what is typed there can be read on the way).
    private let notSecureIcon: NSImageView = {
        let label = String(localized: "Not Secure: this page is not encrypted, so what you type here can be read on the way",
                           comment: "Browser toolbar: icon before the address of an http page")
        let view = NSImageView(image: NSImage(systemSymbolName: "lock.open.trianglebadge.exclamationmark", accessibilityDescription: label)
                               ?? NSImage(systemSymbolName: "lock.open", accessibilityDescription: label) ?? NSImage())
        view.contentTintColor = ChromeColors.caution
        view.toolTip = label
        view.isHidden = true
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }()
    private var observations: [NSKeyValueObservation] = []
    /// Settings default the page zoom was last set to.
    private var appliedDefaultZoom = AppSettings.shared.browserZoom

    // Device sizes, user agent and color scheme (BrowserPane+Device.swift, #168).
    /// Settings changed by the user or the API (the session saves them).
    var onEmulationChange: (() -> Void)?
    var emulation: BrowserEmulation
    /// The login profile (`BrowserProfile`, docs/guide/workspaces-and-panes.md "Login profiles"): its own cookies,
    /// storage and sign-ins; nil for the shared default data. Pop-ups and the responsive view's frames use the pane's.
    /// Changed only by `setProfile`.
    var profile: String?
    /// The pane's profile (an icon alone for the shared data); its menu switches profiles.
    let profileButton: NSButton = {
        let button = NSButton(title: "", image: NSImage(systemSymbolName: "person.crop.circle",
                                                        accessibilityDescription: String(localized: "Login Profile")) ?? NSImage(),
                              target: nil, action: nil)
        button.bezelStyle = .accessoryBarAction
        button.imagePosition = .imageLeading
        button.font = .systemFont(ofSize: 11)
        button.lineBreakMode = .byTruncatingTail
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }()
    /// Page zoom while the page fills the pane; a device size scales the page to fit instead.
    var fillZoom = AppSettings.shared.browserZoom
    /// Holds the web view: the whole area, or a device-sized frame scaled to fit.
    let viewportHost = ViewportHostView()
    /// CSS width, breakpoint range and scale.
    let breakpointLabel = NSTextField(labelWithString: "")
    let deviceButton = BrowserPane.toolbarButton("ipad.and.iphone", label: String(localized: "Device Size"))
    var breakpointRefresh: DispatchWorkItem?
    /// The responsive view while it is on (BrowserPane+Responsive.swift, #170); `webView` is then its first frame.
    var responsiveView: ResponsiveView?
    /// Console messages and errors of the page (BrowserPane+DevTools.swift, #167).
    var consoleBuffer = ConsoleBuffer()
    /// The DOM event the page-world console hook hands messages over with (random, so pages cannot fake it).
    let consoleEventName = "cmds-console-" + UUID().uuidString
    let passkeyEventName = "cmds-passkey-" + UUID().uuidString
    /// The pane's id (`Pane.init`), for the passkey log.
    var paneID: String?
    /// The last browser API call on this pane (`noteAgentAction`, BrowserPane+Passkeys.swift).
    var lastAgentAction: Date?
    /// The page's fetch, XHR and other requests (BrowserNetwork.swift in CmdsCore; `browser.network`).
    var networkBuffer = NetworkBuffer()
    /// Copies of files an agent chose in this page's file dialogs (`BrowserUploadStaging`), removed with the pane.
    var uploadFolders: [URL] = []
    /// `tearDown()` ran: nothing more is kept for the page.
    private(set) var isTornDown = false
    let networkEventName = "cmds-network-" + UUID().uuidString
    // Pop-ups, `_blank` links, dialogs, uploads and downloads (BrowserPageDelegate.swift, #235).
    /// Opens a `target="_blank"` link in a new browser pane beside this one; nil: none could be opened.
    var onOpenInNewPane: ((URL) -> BrowserPane?)?
    /// Opens a page in a new tab beside this pane, in the background (a ⌘-click on a Chrome bookmark).
    var onOpenInNewTab: ((URL) -> Void)?
    // Developer tools (BrowserPane+WebDev.swift).
    let developerButton = BrowserPane.toolbarButton("chevron.left.forwardslash.chevron.right",
                                                    label: String(localized: "Developer"))
    /// The page source or SEO report asked for (the owner opens it in a tab beside the pane).
    var onDeveloperAction: ((BrowserDeveloperAction) -> Void)?
    /// The console drawer while it is open, in `consoleHost` under the page.
    var consoleDrawer: BrowserConsoleView?
    let consoleHost = NSView()
    var consoleDrawerHeight: NSLayoutConstraint?
    // Tabs (BrowserPane+Favicon.swift).
    /// A page not loaded yet: a background tab restored with the session loads when it is first shown (or asked for).
    var pendingURL: URL?
    /// Since when the pane is out of the window (a background tab or a hidden workspace); nil while on screen. A new
    /// pane starts outside one.
    var hiddenSince: Date? = Date()
    /// Last shown, clicked or used by a command (`AppController.browser(paneID:)`).
    var lastUsed = Date()
    /// The page was unloaded to save memory (`suspend`): its title is kept for the tab.
    var suspendedTitle: String?
    /// The shown page is the answer to a form (`BrowserPageDelegate`): not suspended.
    var loadedFromForm = false
    /// `loadIfPending` started the page and no command waited for it yet (`waitForPendingLoad`).
    var loadingFromPending = false
    /// The address last asked for (`navigate`): what an agent asked to open, before or whatever the server redirects to.
    var requestedURL: URL?
    /// The page's icon for its tab (nil: none found yet, the globe is drawn).
    var favicon: NSImage?
    /// The page the icon belongs to (a new page of the same site keeps it until its own is known).
    var faviconHost: String?
    var faviconTask: Task<Void, Never>?
    /// The user typed an address: the tab is theirs now (an agent's tab is no longer reused or closed for it).
    var onUserNavigated: (() -> Void)?
    /// The icon changed (the owner redraws its tab).
    var onFaviconChange: (() -> Void)?
    /// Chrome's bookmarks under the toolbar (Settings › Browser).
    let bookmarksBar = ChromeBookmarksBarView()
    private var bookmarksBarHeight: NSLayoutConstraint?
    let pageDelegate = BrowserPageDelegate()
    private(set) var noticeBanner: BrowserNoticeView?
    private var noticeHide: DispatchWorkItem?
    // Reload on file changes (BrowserPane+Watch.swift, #252).
    /// The folder watched and whether remote pages reload too; nil: off.
    var watch: BrowserWatch?
    /// Running while the pane is in a window and its page may reload.
    var directoryWatcher: DirectoryWatcher?
    /// Why the watcher wanted on screen is not watching (FSEvents did not start, or the folder is gone).
    var watchProblem: BrowserWatch.Problem?
    /// When the watcher stopped for the pane going off screen: what changed since is replayed when it is back.
    var watchEventID: FSEventStreamEventId?
    var watchDebounce = WatchDebounce()
    var watchReload: DispatchWorkItem?
    /// Ends reloads that set themselves off (#1209).
    var reloadGuard = ReloadGuard()
    /// A reload of a held page waits (`catchUp(after:)`), or waits for the pane to be shown again.
    var catchUpOwed = false
    let watchButton = BrowserPane.toolbarButton("eye", label: BrowserPane.watchTitle)
    /// The folder watching starts with: the workspace's folder (set by the pane's owner).
    var defaultWatchFolder: (() -> String?)?
    #if DEBUG
    /// Reloads the watcher made (`debug.browser`).
    var watchReloadCount = 0
    /// The paths of the last changes that were not ignored (`debug.browser`).
    var watchCountedPaths: [String] = []
    #endif
    /// How long a finished download's notice stays.
    static let noticeTime: TimeInterval = 10
    /// Space between the notice and the page area's edges.
    static let noticeInset: CGFloat = 8

    // Load failures, sign-in and WebContent crashes (BrowserPane+LoadErrors.swift, #338).
    /// The page that did not load (or whose WebContent process ended) while its notice covers the page.
    var loadFailure: BrowserLoadFailure?
    var loadFailureView: BrowserLoadFailureView?
    /// The last page committed in the pane: what a crashed page reloads.
    var lastCommittedURL: URL?
    /// When the pages of crashed web views were last reloaded by themselves (once a minute at most, each): the pane's,
    /// the responsive view's other frames, pop-ups.
    let crashReloads = NSMapTable<WKWebView, CrashReloadsBox>.weakToStrongObjects()
    // Find in page (BrowserPane+Find.swift, #338).
    private(set) lazy var pageFind = {
        let find = PageFind("browser") { [weak self] in self?.webView }
        find.onFocus = { [weak self] in self?.onFocus?() }
        return find
    }()
    // Point at Element (BrowserPane+Point.swift).
    let pointButton = BrowserPane.toolbarButton("scope", label: BrowserPane.pointTitle)
    /// The pick in progress or the element being commented on: the token the page marks it with; nil: not pointing.
    var pointToken: String?
    /// The page the pick started on (another page ends it).
    var pointURL: URL?
    /// The picked element while the composer is open.
    var pointedElement: PointedElement?
    /// The web view the element was picked in: `webView`, or a frame of the responsive view.
    var pointedFrame: WKWebView?
    var pointComposer: ElementComposerBar?
    /// Sends a report to the agent in the terminal (the owner finds it); answers where it went.
    var onPointAtElement: ((ElementPointReport) -> ElementPointDelivery)?
    /// The name of the terminal a report would go to now (nil: none, it would be copied).
    var pointTargetName: (() -> String?)?
    /// An agent asked for the pick (`browser.point`): it gets the element (nil: given up) instead of the composer.
    var pointAgentReply: ((PointedElement?) -> Void)?

    /// The page shown, or the one that failed to load (the address bar and `browser.get_url` keep it).
    /// A page not loaded yet (restored or suspended) is the one shown in the address bar, the API and the session.
    /// While cmds signs in, an address the page wrote the password into is never given out (the API, the address bar, the session
    /// file, a duplicated tab): the last one without it is.
    var currentURL: URL? {
        let url = pendingURL ?? loadFailure?.url ?? (webView as? PaneWebView)?.waitingURL ?? webView.url
        return url.map(isHiddenAddress) == true ? lastCommittedURL : url
    }
    private func isHiddenAddress(_ url: URL) -> Bool { passwords.signInGuard?.holdsPassword(url) == true }
    var pageTitle: String { suspendedTitle ?? (loadFailure != nil ? "" : (webView.title ?? "")) }

    init(emulation: BrowserEmulation = BrowserEmulation(), profile: String? = nil) {
        webView = Self.makeWebView(configuration: Self.webViewConfiguration(websiteDataStore: BrowserProfiles.store(for: profile)))
        self.emulation = emulation
        self.profile = profile
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        wantsLayer = true
        LayerColors.set(self, background: .windowBackgroundColor)
        pageDelegate.pane = self
        pageDelegate.attach(webView)
        buildLayout()
        observe()
        observeZoomSetting()
        startEmulation()
        startDevTools()
        startPasswords()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Public API

    /// Loads `input`: a URL (scheme optional), a file path or, for anything else, a web search
    /// (`BrowserAddress.url(fromUserInput:)`). `mailto:`, `tel:` and the like go to the app that handles them.
    /// Throws for input with nothing to load (empty, or a URL that does not parse).
    /// False when `input` opened in its own app (`mailto:`, `tel:`) instead of loading here.
    @discardableResult
    func navigate(to input: String) throws -> Bool {
        guard let url = Self.url(fromUserInput: input) else {
            throw RPCError.invalidParams("cannot load \"\(input.prefix(200))\": not a valid URL")
        }
        if BrowserAddress.opensExternally(url) {
            NSWorkspace.shared.open(url)
            return false
        }
        pendingURL = nil
        showsStartPage = false
        suspendedTitle = nil
        lastUsed = Date()
        requestedURL = url
        responsiveView?.pageOpened()
        crashReloads.removeAllObjects()
        webView.load(URLRequest(url: url))
        editedField.forget()
        addressField.stringValue = url.absoluteString
        return true
    }

    /// In the main window's look, not the Mac's as web pages (#1106).
    func showStartPage() {
        showsStartPage = true
        startPageIsDark = WindowAppearance.mainWindowIsDark
        webView.loadHTMLString("""
            <html><body style="\(startPageIsDark ? "background:#1c1c1e;color:#8e8e93" : "background:#f5f5f7;color:#6e6e73");font:14px -apple-system;display:flex;\
            align-items:center;justify-content:center;height:90vh">\(String(localized: "Type a URL or search term (⌘L)"))</body></html>
            """, baseURL: nil)
        editedField.forget()
        addressField.stringValue = ""
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStartPageLook()
    }

    /// Only the start page itself: not a page loading, waiting to be loaded or failed.
    func updateStartPageLook() {
        guard showsStartPage, window != nil, startPageIsDark != WindowAppearance.mainWindowIsDark, addressField.stringValue.isEmpty,
              pendingURL == nil, loadFailure == nil, !webView.isLoading,
              webView.url == nil || webView.url?.absoluteString == "about:blank" else { return }
        showStartPage()
    }

    func reload() {
        if pendingURL != nil { return loadIfPending() }
        if loadFailure != nil { return retryFailedLoad() }
        if let responsiveView { responsiveView.reloadAll() } else { webView.reload() }
    }
    func goBack() {
        // The page before the one that failed is still loaded under the notice: back shows it.
        if loadFailure?.crashed == false { return clearLoadFailure() }
        webView.goBack()
    }
    func goForward() { webView.goForward() }

    func focusAddressBar() {
        window?.makeFirstResponder(addressField)
        addressField.currentEditor()?.selectAll(nil)
    }

    func focus() {
        if editedField.takeKeyboard() { return }
        if webView.url == nil || addressField.stringValue.isEmpty { focusAddressBar() } else { window?.makeFirstResponder(webView) }
    }

    /// `userInfo` key of the message of a JavaScript exception in WebKit errors ("Error: …").
    static let javaScriptExceptionMessageKey = "WKJavaScriptExceptionMessage"
    /// Script ending of both evaluation paths: `value` as JSON text, null for undefined.
    /// A page may replace `JSON.stringify` (some large apps do): when its answer is not text, the value is converted
    /// again with the JSON of a new, empty frame, which the page has not touched (#748).
    private static let returnValueAsJSON = """
        if (value === undefined) return null;
        let json = JSON.stringify(value);
        if (json !== undefined && typeof json !== "string") {
          const frame = document.createElementNS("http://www.w3.org/1999/xhtml", "iframe");
          frame.style.display = "none";
          try {
            (document.body || document.documentElement).appendChild(frame);
            json = frame.contentWindow.JSON.stringify(value);
          } catch (e) {
            throw new Error("the page replaced JSON.stringify, and converting the result without it failed: " + e);
          } finally { frame.remove(); }
        }
        return json === undefined ? null : json;
        """

    /// Runs `script` in the page and returns its JSON form (promises are awaited).
    /// An expression may use `await` (`await fetch("/api").then(r => r.json())`); a statement list keeps
    /// eval's completion value (`const a = 1; a + 1`), or, when it uses top-level `await`, runs as an async
    /// function body whose value is what it `return`s. Pages that refuse eval: `evaluateWithoutEval`.
    /// A script still running after `timeout` seconds gets a 408 error; a page that stopped responding (a script that
    /// never yields) is then loaded again in a new web view (`scriptTimedOut`, #338).
    func evaluateJavaScript(_ script: String,
                            timeout: TimeInterval = BrowserEval.defaultTimeout) async throws -> JSONValue {
        let deadline = Date(timeIntervalSinceNow: timeout)
        do {
            return try await evaluateJavaScript(script, until: deadline)
        } catch is PageScriptTimeout {
            throw await scriptTimedOut(after: timeout)
        } catch is PageScriptCutOff where pageDelegate.shownDialog(in: webView) != nil {
            // The fallback for pages that refuse eval (`evaluateWithoutEval`) stops the same way.
            throw dialogWaiting(pageDelegate.shownDialog(in: webView), ran: true)
        }
    }

    private func evaluateJavaScript(_ script: String, until deadline: Date) async throws -> JSONValue {
        // Parse checks use the Function constructors, which compile without running the script.
        let body = """
            try { new Function(""); } catch (e) { if (e instanceof EvalError) return { cmdsNoEval: true }; throw e; }
            const AsyncFunction = (async function () {}).constructor;
            const parses = (make) => {
              try { make(); return true; } catch (e) { if (e instanceof SyntaxError) return false; throw e; }
            };
            const src = __cmdsScript;
            const asExpression = "return (" + src + "\\n);";
            let value;
            if (parses(() => new AsyncFunction(asExpression))) {
              value = await new AsyncFunction(asExpression)();
            } else if (parses(() => new Function(src))) {
              // A top-level `return` fails eval at parse time (nothing has run), so retry it as a function body.
              try {
                value = await (0, eval)(src);
              } catch (e) {
                if (!(e instanceof SyntaxError && /Return statements are only valid inside functions/.test(e.message))) throw e;
                value = await new Function(src)();
              }
            } else {
              value = await new AsyncFunction(src)();
            }
            \(Self.returnValueAsJSON)
            """
        // The page's eval check comes first, so nothing of the script has run when it falls back.
        let commits = pageDelegate.commits
        if let dialog = pageDelegate.shownDialog(in: webView) { throw dialogWaiting(dialog, ran: false) }
        let result: Any?
        do {
            result = try await webView.callScript(body, arguments: ["__cmdsScript": script], in: .page, until: deadline,
                                                  abandonWhen: { [weak self] in
                                                      guard let self else { return true }
                                                      return self.pageDelegate.commits != commits
                                                          || self.pageDelegate.shownDialog(in: self.webView) != nil
                                                  })
        } catch is PageScriptCutOff where pageDelegate.shownDialog(in: webView) != nil {
            throw dialogWaiting(pageDelegate.shownDialog(in: webView), ran: true)
        }
        if let refused = result as? [String: Any], refused["cmdsNoEval"] as? Bool == true {
            return try await evaluateWithoutEval(script, until: deadline)
        }
        return Self.decodeEvaluation(result)
    }

    /// How long a page whose script timed out has to answer a trivial script before it counts as stuck.
    static let responsiveCheckTime: TimeInterval = 2

    /// The error for a script past its deadline. When the page does not answer a trivial script either, its script
    /// never yields and its WebContent process is busy for good (WebKit has no public way to stop it): the pane gets a
    /// new web view and loads the page again.
    func scriptTimedOut(after seconds: TimeInterval) async -> RPCError {
        let stuck = webView
        let answers: Bool
        do {
            _ = try await stuck.callScript("return 1;", in: .defaultClient,
                                           until: Date(timeIntervalSinceNow: Self.responsiveCheckTime))
            answers = true
        } catch {
            answers = !(error is PageScriptTimeout)
        }
        if !answers, webView === stuck { replaceStuckWebView() }
        return RPCError(code: 408, message: BrowserEval.timeoutMessage(seconds: seconds, reloaded: webView !== stuck))
    }

    /// Gives the pane a new web view (its own WebContent process) with the same scripts, settings and data store, and
    /// loads the page again; back/forward history starts over. The stuck web view is freed and its process ended
    /// (`endWebContentProcess`). For a page that stopped responding (`scriptTimedOut`). The old web view's delegate
    /// is detached before its process is killed, so the crash handling (`webContentProcessDidTerminate`) does not
    /// reload the page a second time or show its notice.
    private func replaceStuckWebView() {
        let url = webView.url ?? lastCommittedURL
        replaceWebView()
        if let url, url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else if let url, Self.isWebPage(url) {
            webView.load(URLRequest(url: url))
        } else {
            showStartPage()
        }
        stateDidChange()
    }

    /// A new, empty web view in place of the current one (see `replaceStuckWebView`); its process and history go.
    /// Also how a suspended tab frees its page's memory (`suspend`).
    func replaceWebView(dataStore: WKWebsiteDataStore? = nil) {
        let old = webView
        // An agent's rendering moves to the new view, so the old one is not hosted again when its call ends (#755).
        let agentWasRendering = agentRendering.isRendering
        agentRendering.end()
        let responsiveSettings = responsive
        if responsiveSettings != nil { setResponsive(nil) }
        pageDelegate.tearDown()  // pop-ups share the stuck process
        observations.removeAll()
        breakpointRefresh?.cancel()
        old.stopLoading()
        BrowserPageDelegate.detach(old)
        old.removeFromSuperview()
        Self.endWebContentProcess(of: old)

        let configuration = Self.webViewConfiguration(websiteDataStore: dataStore ?? old.configuration.websiteDataStore)
        configuration.userContentController = old.configuration.userContentController  // console and passkey capture
        webView = Self.makeWebView(configuration: configuration)
        webView.customUserAgent = emulation.userAgent
        pageDelegate.attach(webView)
        viewportHost.addSubview(webView)
        observe()
        applyColorScheme()
        applyInspectable()
        layoutWebView()
        if let responsiveSettings { setResponsive(responsiveSettings) }
        clearLoadFailure()
        if agentWasRendering { agentRendering.begin(webView, frames: responsiveView?.webViews ?? []) }
    }

    /// For pages whose Content Security Policy refuses eval and the Function constructors (no 'unsafe-eval', #88):
    /// WebKit compiles the script itself, which the page's policy does not cover. The script runs as an expression,
    /// else as an async function body whose value is what it `return`s (a statement list's last value is not kept).
    /// Only a failure to parse moves on to the body form; what the script throws is its result, so it runs once.
    private func evaluateWithoutEval(_ script: String, until deadline: Date) async throws -> JSONValue {
        /// The value, or the message of what the script threw. WebKit throws only when the source does not parse.
        let commits = pageDelegate.commits
        func run(_ value: String) async throws -> Result<JSONValue, NSError> {
            let result = try await webView.callScript("""
                let value;
                try { value = \(value); } catch (e) { return { cmdsThrew: String(e) }; }
                \(Self.returnValueAsJSON)
                """, in: .page, until: deadline, abandonWhen: { [weak self] in
                                                      guard let self else { return true }
                                                      return self.pageDelegate.commits != commits
                                                          || self.pageDelegate.shownDialog(in: self.webView) != nil
                                                  })
            if let thrown = result as? [String: Any], let message = thrown["cmdsThrew"] as? String {
                return .failure(NSError(domain: WKError.errorDomain, code: WKError.javaScriptExceptionOccurred.rawValue,
                                        userInfo: [Self.javaScriptExceptionMessageKey: message]))
            }
            return .success(Self.decodeEvaluation(result))
        }
        /// While on, the console hook ignores the error event of the expression form's failure to parse (#201).
        /// Turning it off again gets a little time even after the deadline.
        func quietConsole(_ on: Bool) async {
            _ = try? await webView.callScript(
                "document.dispatchEvent(new CustomEvent(name, { detail: on }));",
                arguments: ["name": consoleEventName + "-quiet", "on": on], in: .page,
                until: on ? deadline : max(deadline, Date(timeIntervalSinceNow: Self.responsiveCheckTime)))
        }
        await quietConsole(true)
        let expression: Result<Result<JSONValue, NSError>, Error>
        do { expression = .success(try await run("await (\n\(script)\n)")) } catch { expression = .failure(error) }
        await quietConsole(false)
        let result: Result<JSONValue, NSError>
        switch expression {
        case .success(let value):
            result = value
        case .failure(let error as WKError) where error.code == .javaScriptExceptionOccurred
                && (error.userInfo[Self.javaScriptExceptionMessageKey] as? String)?.hasPrefix("SyntaxError") == true:
            result = try await run("await (async () => {\n\(script)\n})()")
        case .failure(let error):
            throw error
        }
        return try result.get()
    }

    private static func decodeEvaluation(_ result: Any?) -> JSONValue {
        guard let json = result as? String, let data = json.data(using: .utf8) else { return .null }
        return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .string(json)
    }

    /// PNG of the visible page; with a device size, at that size (not scaled down to the pane).
    func snapshot() async throws -> Data {
        // A pane of a workspace that is not shown has no window; render it off screen meanwhile.
        try await OffscreenRenderHost.rendering(webView) {
            let configuration = WKSnapshotConfiguration()
            if let size = emulation.size { configuration.snapshotWidth = NSNumber(value: size.width) }
            return try await Self.png(of: webView, configuration: configuration)
        }
    }

    /// PNG of `configuration`'s part of `webView` (its rect may reach beyond the visible page: WebKit paints the
    /// document for it).
    static func png(of webView: WKWebView, configuration: WKSnapshotConfiguration) async throws -> Data {
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, error in
                if let image { continuation.resume(returning: image) } else {
                    continuation.resume(throwing: error ?? RPCError(code: 500, message: "snapshot failed"))
                }
            }
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw RPCError(code: 500, message: "PNG encoding failed")
        }
        return png
    }

    func tearDown() {
        agentRendering.close()  // out of the off-screen window
        forgetPasskeyRequests()
        responsiveView?.close()  // frees the extra frames' WebContent processes
        responsiveView = nil
        pageDelegate.tearDown()  // answers open dialogs, closes pop-ups
        isTornDown = true
        for folder in uploadFolders { BrowserUploadStaging.remove(folder) }
        uploadFolders.removeAll()
        stopWatching()
        noticeHide?.cancel()
        observations.removeAll()
        breakpointRefresh?.cancel()
        NotificationCenter.default.removeObserver(self)
        webView.stopLoading()
        BrowserPageDelegate.detach(webView)
        // The content controller keeps its handlers; the callbacks are the owner's. Neither may keep the pane (#338).
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        dropPendingPassword()
        onStateChange = nil
        onFocus = nil
        onEmulationChange = nil
        onOpenInNewPane = nil
        onOpenInNewTab = nil
        onFaviconChange = nil
        onUserNavigated = nil
        faviconTask?.cancel()
        onDeveloperAction = nil
        onPointAtElement = nil
        pointTargetName = nil
        defaultWatchFolder = nil
    }

    #if DEBUG
    /// The text of the notice shown (`debug.browser`).
    var noticeText: String? { noticeBanner?.toolTip }
    #endif

    /// The notice at the bottom of the page area: a download or a passkey request (nil: removes it; the top would cover
    /// the address bar).
    /// `onCancel` stops a running download.
    /// `onShowTerminal`: the Point at Element notices' "Show Terminal".
    /// Tests: the text of the notice shown, if any.
    var debugNoticeText: String? { noticeBanner?.toolTip }
    /// Tests: the notice's "Switch Profile", as a click.
    func debugMoveNotice() { noticeBanner?.onMove?() }
    /// Tests: the notice's Cancel, as a click.
    func debugCancelNotice() { noticeBanner?.debugCancel() }

    func showNotice(_ state: BrowserNoticeView.State?, onCancel: (() -> Void)? = nil, onShowTerminal: (() -> Void)? = nil,
                    onMove: (() -> Void)? = nil, onSave: (() -> Void)? = nil, onNever: (() -> Void)? = nil,
                    onDismiss: (() -> Void)? = nil) {
        noticeHide?.cancel()
        noticeHide = nil
        noticeBanner?.removeFromSuperview()
        noticeBanner = nil
        guard let state else { return }
        let banner = BrowserNoticeView(state: state)
        banner.onDismiss = { [weak self, weak banner] in
            onDismiss?()
            self?.removeNotice(banner)
        }
        banner.onCancel = { [weak self, weak banner] in
            onCancel?()
            self?.removeNotice(banner)
        }
        banner.onShowTerminal = onShowTerminal
        banner.onMove = onMove
        banner.onSave = onSave
        banner.onNever = onNever
        noticeBanner = banner
        banner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(banner)  // above the page and the responsive view
        let inset = Self.noticeInset
        NSLayoutConstraint.activate([
            banner.leadingAnchor.constraint(equalTo: viewportHost.leadingAnchor, constant: inset),
            banner.trailingAnchor.constraint(lessThanOrEqualTo: viewportHost.trailingAnchor, constant: -inset),
            banner.bottomAnchor.constraint(equalTo: viewportHost.bottomAnchor, constant: -inset),
        ])
        switch state {
        case .finished, .pointSent, .pointCopied:  // they go by themselves (a finished report's notice stays)
            let hide = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.showNotice(nil) } }
            noticeHide = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.noticeTime, execute: hide)
        default:
            break
        }
    }

    /// No notice is shown that waits for the person or can stop something.
    var noticeMayGo: Bool {
        switch noticeBanner?.notice {
        case nil, .finished, .failed, .pointSent, .pointCopied, .pointDone, .windowsHeld: true
        default: false
        }
    }

    /// Removes `banner` when it is still the notice shown (a newer download's notice stays).
    private func removeNotice(_ banner: BrowserNoticeView?) {
        guard let banner, noticeBanner === banner else { return }
        showNotice(nil)
    }

    /// Ends the WebContent process of a web view whose page stopped responding. Freeing the web view is not enough:
    /// WebKit closes the page, but the process's main thread never gets to it and spins at 100 % CPU until the app
    /// quits (checked on macOS 27; WebKit's `_killWebContentProcess` did not end it either). WebKit has no public call
    /// for it, so this reads the process id WebKit's `_webProcessIdentifier` reports and kills it: every page in that
    /// process is frozen with it (they share its main thread). Without that property the pane still recovers (a new
    /// web view); only the old process stays.
    private static func endWebContentProcess(of webView: WKWebView) {
        let identifier = NSSelectorFromString("_webProcessIdentifier")
        guard webView.responds(to: identifier),
              let pid = (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value,
              pid > 1, pid != getpid() else { return }
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name).contains("WebContent") else {
            return
        }
        kill(pid, SIGKILL)
    }

    /// The pane's web view (also when a stuck one is replaced).
    private static func makeWebView(configuration: WKWebViewConfiguration) -> WKWebView {
        let webView = PaneWebView(frame: .zero, configuration: configuration)
        SessionCookies.shared.pageMade(webView)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        return webView
    }

    /// A browser pane's web view settings (also the responsive view's extra frames, with the pane's data store).
    static func webViewConfiguration(websiteDataStore: WKWebsiteDataStore) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore
        configuration.preferences.isElementFullscreenEnabled = true
        return configuration
    }

    /// An http, https or file page (what can be loaded again elsewhere, and what a server or file gives).
    static func isWebPage(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return ["http", "https", "file"].contains(scheme)
    }

    static func url(fromUserInput raw: String) -> URL? { BrowserAddress.url(fromUserInput: raw) }

    // MARK: - Layout

    static func toolbarButton(_ symbol: String, label: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.toolTip = label
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    /// A toolbar button's menu (device, watch), opened just below the button.
    func popUpToolbarMenu(_ menu: NSMenu, below button: NSButton) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func buildLayout() {
        backButton.target = self
        backButton.action = #selector(backClicked)
        forwardButton.target = self
        forwardButton.action = #selector(forwardClicked)
        reloadButton.target = self
        reloadButton.action = #selector(reloadClicked)
        watchButton.target = self
        watchButton.action = #selector(watchButtonClicked(_:))
        updateWatchButton()

        addressField.placeholderString = String(localized: "Search or enter address")
        addressField.font = .systemFont(ofSize: 12)
        addressField.bezelStyle = .roundedBezel
        addressField.controlSize = .small
        addressField.lineBreakMode = .byTruncatingTail
        addressField.usesSingleLineMode = true
        addressField.target = self
        addressField.action = #selector(addressSubmitted)
        addressField.onFocus = { [weak self] in self?.onFocus?() }

        developerButton.target = self
        developerButton.action = #selector(developerButtonClicked(_:))
        pointButton.target = self
        pointButton.action = #selector(pointButtonClicked(_:))
        profileButton.target = self
        profileButton.action = #selector(profileButtonClicked(_:))
        updateProfileButton()
        let toolbar = BrowserToolbar(views: [backButton, forwardButton, reloadButton, watchButton, profileButton, notSecureIcon,
                                             addressField, passwordButton, breakpointLabel,
                                             deviceButton, pointButton, developerButton])
        toolbar.orientation = .horizontal
        toolbar.spacing = 6
        toolbar.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addressField = addressField
        toolbar.indicator = breakpointLabel
        toolbar.profileButton = profileButton
        profileButton.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
        // When the room gets short the indicator gives way first (240), then the profile's name (250) down to its icon, then
        // the address (260), the buttons (750) last.
        let addressWidth = addressField.widthAnchor.constraint(greaterThanOrEqualToConstant: BrowserToolbarRoom.minAddressWidth)
        addressWidth.priority = .init(260)
        let profileIcon = profileButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 24)  // less shrinks the icon
        profileIcon.priority = .defaultHigh
        NSLayoutConstraint.activate([addressWidth, profileIcon])
        buildDeviceControls()
        viewportHost.translatesAutoresizingMaskIntoConstraints = false
        viewportHost.addSubview(webView)
        bookmarksBar.translatesAutoresizingMaskIntoConstraints = false
        bookmarksBar.onOpen = { [weak self] url, newTab in
            guard let self else { return }
            if newTab, let open = self.onOpenInNewTab { open(url) } else { try? self.navigate(to: url.absoluteString) }
        }
        bookmarksBar.onVisibilityChange = { [weak self] in self?.updateBookmarksBar() }
        addSubview(toolbar)
        addSubview(bookmarksBar)
        addSubview(viewportHost)
        consoleHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(consoleHost)
        let barHeight = bookmarksBar.heightAnchor.constraint(equalToConstant: 0)
        bookmarksBarHeight = barHeight
        let consoleHeight = consoleHost.heightAnchor.constraint(equalToConstant: 0)
        consoleDrawerHeight = consoleHeight
        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 30),
            bookmarksBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bookmarksBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bookmarksBar.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            barHeight,
            viewportHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewportHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewportHost.topAnchor.constraint(equalTo: bookmarksBar.bottomAnchor),
            viewportHost.bottomAnchor.constraint(equalTo: consoleHost.topAnchor),
            consoleHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            consoleHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            consoleHost.bottomAnchor.constraint(equalTo: bottomAnchor),
            consoleHeight,
        ])
        updateBookmarksBar()
        updateButtons()
    }

    /// Shows the bookmarks bar when it has something to show (the store is empty while the setting is off).
    private func updateBookmarksBar() {
        let shown = bookmarksBar.hasContent
        bookmarksBar.isHidden = !shown
        bookmarksBarHeight?.constant = shown ? ChromeBookmarksBarView.height : 0
    }

    private func observe() {
        observations = [
            webView.observe(\.url) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.stateDidChange() }
            },
            webView.observe(\.title) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.stateDidChange() }
            },
            webView.observe(\.canGoBack) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateButtons() }
            },
            webView.observe(\.canGoForward) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateButtons() }
            },
            webView.observe(\.isLoading) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard !webView.isLoading else { return }
                    self?.checkSharedSignIn()
                    self?.scheduleBreakpointRefresh()
                    self?.refreshFavicon()
                    self?.updateStartPageLook()  // chosen again while it loaded
                }
            },
            NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.applyColorScheme() }
            },
        ]
    }

    func stateDidChange() {
        if let url = webView.url, loadFailure == nil, !isHiddenAddress(url) { lastCommittedURL = url }
        if pointToken != nil, webView.url != pointURL { endPointing() }  // the element is gone with its page
        refreshAddress()
        let shown = currentURL
        notSecureIcon.isHidden = !(shown?.scheme?.lowercased() == "http" && !Favicon.isPrivateHost(shown?.host))
        refreshPasswordButton()
        updateButtons()
        if watch != nil {
            updateWatcher()  // a page that does not reload (remote) pauses the watcher
            updateWatchButton()
        }
        onStateChange?()
    }

    /// Writes the page's address, unless the person types there or the pane is not shown: then once that is over.
    private func refreshAddress() {
        guard window != nil, !editedField.holds(addressField), window?.firstResponder !== addressField.currentEditor() else {
            addressIsBehind = true
            return
        }
        addressIsBehind = false
        let url = currentURL
        addressField.stringValue = url?.scheme == "about" ? "" : (url?.absoluteString ?? "")
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        editedField.ownerWillMove(to: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        editedField.ownerMoved()
        if window != nil {
            if addressIsBehind { refreshAddress() }
            hiddenSince = nil
            lastUsed = Date()
            loadIfPending()
            updateStartPageLook()
        } else {
            if hiddenSince == nil { hiddenSince = Date() }
            agentRendering.webViewLeftWindow()
        }
        guard watch != nil else { return }
        updateWatcher()  // only while on screen; a hidden workspace's panes have no window
        updateWatchButton()
    }

    private func updateButtons() {
        backButton.isEnabled = webView.canGoBack || loadFailure?.crashed == false  // back from a failed load
        forwardButton.isEnabled = webView.canGoForward
    }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        super.mouseDown(with: event)
    }

    @objc private func backClicked() { goBack() }
    @objc private func forwardClicked() { goForward() }
    @objc private func reloadClicked() { reload() }

    @objc private func addressSubmitted() {
        guard (try? navigate(to: addressField.stringValue)) != nil else { return NSSound.beep() }
        pageDelegate.windowChain.acted()
        onUserNavigated?()
        window?.makeFirstResponder(webView)
    }
}

/// A page script gave no answer by its deadline (`WKWebView.callScript`).
struct PageScriptTimeout: Error {}

/// A page script's document was replaced by a navigation while it ran (`WKWebView.callScript` `abandonWhen`): WebKit
/// may keep the old page in its cache and never answer (#743).
struct PageScriptCutOff: Error {}

extension WKWebView {
    /// `callAsyncJavaScript` in the main frame that gives up at `deadline` (nil: waits) with `PageScriptTimeout`.
    /// Unlike WebKit's async form it does not keep the web view while it waits: a page that never answers (a script
    /// that never yields, a document gone with a navigation) would keep it, and its WebContent process, for good
    /// (#338).
    /// `abandonWhen`, checked every 200 ms while it waits: true gives up with `PageScriptCutOff`.
    func callScript(_ body: String, arguments: [String: Any] = [:], in world: WKContentWorld,
                    until deadline: Date?, abandonWhen: (@MainActor () -> Bool)? = nil) async throws -> Any? {
        let answer = ScriptAnswer()
        return try await withCheckedThrowingContinuation { continuation in
            answer.continuation = continuation
            callAsyncJavaScript(body, arguments: arguments, in: nil, in: world) { result in
                MainActor.assumeIsolated {
                    // A script whose document was torn down by a navigation may answer "result type unsupported"
                    // before the commit is seen: look again a moment later (#748).
                    if case .failure(let error as NSError) = result, let abandonWhen, error.domain == WKError.errorDomain,
                       error.code == WKError.javaScriptResultTypeIsUnsupported.rawValue {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            MainActor.assumeIsolated {
                                answer.finish(abandonWhen() ? .failure(PageScriptCutOff()) : .failure(error))
                            }
                        }
                        return
                    }
                    answer.finish(result.map { $0 as Any? })
                }
            }
            if let abandonWhen {
                func check() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        MainActor.assumeIsolated {
                            guard answer.continuation != nil else { return }
                            if abandonWhen() { answer.finish(.failure(PageScriptCutOff())) } else { check() }
                        }
                    }
                }
                check()
            }
            if let deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow)) {
                    MainActor.assumeIsolated { answer.finish(.failure(PageScriptTimeout())) }
                }
            }
        }
    }

    /// Sends `agent` from now on (nil: WebKit's own). A web page shown is reloaded: servers see a new user agent only
    /// with a new request.
    func setUserAgent(_ agent: String?) {
        guard customUserAgent != agent else { return }
        customUserAgent = agent
        if BrowserPane.isWebPage(url) { reload() }
    }
}

/// The first of a script's answer and its deadline (`WKWebView.callScript`).
@MainActor
private final class ScriptAnswer {
    var continuation: CheckedContinuation<Any?, Error>?

    func finish(_ result: Result<Any?, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

/// Address field that reports when it gains keyboard focus.
final class AddressField: NSTextField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }
}

// MARK: - Page zoom (cmds › Settings… default; View › Bigger / Smaller / Actual Size for this pane)

extension BrowserPane: TextSizeActions {
    /// Starts at the default zoom and follows changes of it.
    func observeZoomSetting() {
        webView.pageZoom = AppSettings.shared.browserZoom
        NotificationCenter.default.addObserver(self, selector: #selector(zoomSettingChanged),
                                               name: AppSettings.didChange, object: nil)
    }

    @objc private func zoomSettingChanged() {
        let zoom = AppSettings.shared.browserZoom
        guard zoom != appliedDefaultZoom else { return }
        appliedDefaultZoom = zoom
        setFillZoom(zoom)
    }

    // With a device size the page is scaled to fit the pane, so the zoom applies once it fills the pane again.
    @objc func cmdsTextBigger(_ sender: Any?) { setFillZoom(PageZoomSteps.bigger(fillZoom)) }
    @objc func cmdsTextSmaller(_ sender: Any?) { setFillZoom(PageZoomSteps.smaller(fillZoom)) }
    @objc func cmdsTextActualSize(_ sender: Any?) { setFillZoom(AppSettings.shared.browserZoom) }

    private func setFillZoom(_ zoom: Double) {
        fillZoom = zoom
        layoutWebView()
    }
}
