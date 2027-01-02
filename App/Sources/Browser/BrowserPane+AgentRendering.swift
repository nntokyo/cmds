import AppKit
import CmdsCore
import ObjectiveC
import WebKit

/// While an agent works on a browser pane (`readyBrowser`: eval, click, fill, wait_for, the page tree, snapshots,
/// source, SEO; and navigate), the page keeps rendering although the pane is not on screen. Otherwise WebKit treats a
/// page in a covered window, a background workspace or a sleeping Mac's display as hidden: `document.visibilityState` is "hidden",
/// `requestAnimationFrame` stops and timers slow down, and pages such as X render nothing, so posting failed and agents
/// switched the shown workspace to get it drawn. For `AgentRendering.linger` after the last such call:
/// - the web view, and in the responsive view every frame, ignores its window being covered (WebKit's
///   `_setWindowOcclusionDetectionEnabled:`, used only when WebKit has it, like `_webProcessIdentifier`), and
/// - a pane in no window (its workspace not shown) is hosted in an off-screen window (`OffscreenRenderHost`), also
///   when it leaves its window meanwhile (`webViewLeftWindow`).
/// Then WebKit's normal throttling returns, so panes nobody works on cost nothing.
@MainActor
final class AgentRendering {
    static let linger = AgentCallSpan.linger

    private weak var webView: WKWebView?
    private var host: OffscreenRenderHost?
    /// The pages told to ignore that their window is covered: `webView` and the responsive view's other frames.
    private let uncovered = NSHashTable<WKWebView>.weakObjects()
    /// When a page in a covered window was last told so: it draws again from then, as in a new off-screen window.
    private var uncoveredAt: TimeInterval?
    /// The pane was closed: a call that was still waiting for its page must not host it again (#1274).
    private var closed = false
    private var endTimer: Timer?
    /// The page draws also behind the operations view (#1488).
    private var behindCover: PageBehindCover?
    /// Agent calls still running on the page (`whileAgentWorks`): one longer than `linger` keeps the page rendering until
    /// it returns, and `linger` counts from then.
    private var span = AgentCallSpan()
    /// The page is kept rendering now.
    var isRendering: Bool { endTimer != nil }

    /// An agent works on the pane (`AgentCallSpan`).
    var isActive: Bool { span.isActive(at: Date()) }

    /// Keeps `webView` and `frames` (the responsive view's other ones, beside it in the same window) rendering for
    /// `linger` from now. Returns how long to wait before looking at the page: what is left of `paintDelay` when its
    /// off-screen window was opened just now, here, as the page left its window or for the phone's picture of it, or
    /// when the page's window is covered and it was told to ignore that just now.
    @discardableResult
    func begin(_ webView: WKWebView, frames: [WKWebView] = []) -> TimeInterval {
        guard !closed else { return 0 }
        if self.webView !== webView { end() }
        self.webView = webView
        uncover([webView] + frames)
        if behindCover == nil {
            // Hidden in its window until now: it begins to draw.
            if webView.window != nil, webView.isHiddenOrHasHiddenAncestor { uncoveredAt = ProcessInfo.processInfo.systemUptime }
            behindCover = PageBehindCover(webView)
        }
        hostOffScreen(webView)
        endTimer?.invalidate()
        endTimer = Timer.scheduledTimer(withTimeInterval: Self.linger, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.span.running > 0, let webView = self.webView { self.begin(webView) } else { self.end() }
            }
        }
        return max(host?.paintTimeLeft ?? 0, uncoveredAt.map(OffscreenRenderHost.paintTimeLeft(since:)) ?? 0)
    }

    /// The responsive view's new `frames`, chosen by the person or the agent: they render for what is left of the time.
    func framesAdded(_ frames: [WKWebView]) {
        guard isRendering else { return }
        uncover(frames)
    }

    /// `pages` render although their window is covered.
    private func uncover(_ pages: [WKWebView]) {
        for page in pages where !uncovered.contains(page) {
            uncovered.add(page)
            if let window = page.window, !window.occlusionState.contains(.visible) {
                uncoveredAt = ProcessInfo.processInfo.systemUptime
            }
            Self.setOcclusionDetection(page, enabled: false)
        }
    }

    /// Puts `webView` into an off-screen window when it is in none.
    private func hostOffScreen(_ webView: WKWebView) {
        // The page is no longer in this host's window, as its workspace was shown: it is in the main window, in none (the
        // workspace was left again) or in the one a picture for the phone opened (#1270).
        if let old = host, !old.holds(webView) {
            old.release()
            host = nil
        }
        // In the window such a picture opened: share it, so the page stays there when the picture is done.
        if host == nil { host = OffscreenRenderHost(hosting: webView) }
    }

    /// The page left its window. When that was its workspace being left during an agent's call or `linger`, it is hosted
    /// again, for what is left of that time (#1273). A turn of the main queue later: a pane that only moves within the
    /// window is back in it by then, and one that was closed, or taken out by `end`, no longer renders for an agent.
    func webViewLeftWindow() {
        guard isRendering else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isRendering, let webView = self.webView, webView.window == nil else { return }
                self.hostOffScreen(webView)
            }
        }
    }

    func callStarted() { span.callStarted() }

    /// Agents' calls on the page that have not returned.
    var runningCalls: Int { span.running }

    func callEnded() {
        span.callEnded(at: Date())
        if span.running == 0, isRendering, let webView { begin(webView) }
    }

    func end() {
        endTimer?.invalidate()
        endTimer = nil
        behindCover?.end()
        behindCover = nil
        host?.release()
        host = nil
        for page in uncovered.allObjects { Self.setOcclusionDetection(page, enabled: true) }
        uncovered.removeAllObjects()
        uncoveredAt = nil
    }

    /// The pane is closed: ends, for good.
    func close() {
        closed = true
        end()
    }

    /// WebKit's own switch; nothing happens when this WebKit does not have it.
    static func setOcclusionDetection(_ webView: WKWebView, enabled: Bool) {
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard webView.responds(to: selector), let method = class_getInstanceMethod(type(of: webView), selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(webView, selector, enabled)
        // WebKit reads it when the window's state changes: have it look again now.
        if webView.window != nil { webView.viewDidMoveToWindow() }
    }
}

extension BrowserPane {
    /// An agent works on this pane now (see `AgentRendering`). Waits a moment when the page was just put into an
    /// off-screen window, or told to ignore that its window is covered, so it has painted before the agent looks.
    func keepRenderingForAgent() async {
        noteAgentAction()
        // Again after a wait: devices chosen meanwhile brought new frames.
        for _ in 0..<3 {
            let wait = agentRendering.begin(webView, frames: responsiveView?.webViews ?? [])
            guard wait > 0 else { return }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    /// Runs an agent's call on the page (a script, a wait, a snapshot), keeping the page rendering until it returns,
    /// however long; the pane counts as worked on by an agent all that time (`AgentRendering.isActive`, #1286).
    func whileAgentWorks<T>(_ body: () async throws -> T) async rethrows -> T {
        agentRendering.callStarted()
        defer {
            agentRendering.callEnded()
            noteAgentAction() // what the person did meanwhile is not a passkey's click
        }
        return try await body()
    }
}
