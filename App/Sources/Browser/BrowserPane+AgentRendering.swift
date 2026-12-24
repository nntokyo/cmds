import AppKit
import ObjectiveC
import WebKit

/// While an agent works on a browser pane (`readyBrowser`: eval, click, fill, wait_for, the page tree, snapshots; and
/// navigate), the page keeps rendering although the pane is not on screen. Otherwise WebKit treats a page in a covered
/// window, a background workspace or a sleeping Mac's display as hidden: `document.visibilityState` is "hidden",
/// `requestAnimationFrame` stops and timers slow down, and pages such as X render nothing, so posting failed and agents
/// switched the shown workspace to get it drawn. For `AgentRendering.linger` after the last such call:
/// - the web view ignores its window being covered (WebKit's `_setWindowOcclusionDetectionEnabled:`, used only when
///   WebKit has it, like `_webProcessIdentifier`), and
/// - a pane in no window (its workspace not shown) is hosted in an off-screen window (`OffscreenRenderHost`), also
///   when it leaves its window meanwhile (`webViewLeftWindow`).
/// Then WebKit's normal throttling returns, so panes nobody works on cost nothing.
@MainActor
final class AgentRendering {
    static let linger: TimeInterval = 20

    private weak var webView: WKWebView?
    private var host: OffscreenRenderHost?
    /// When the page was last put into an off-screen window.
    private var hostedAt: Date?
    private var endTimer: Timer?
    private(set) var until: Date?
    /// The page is no longer kept rendering (`BrowserPane.settleHiddenPage`).
    var onEnd: (() -> Void)?
    /// Agent calls still running on the page (`whileAgentWorks`): a script waiting longer than `linger` keeps the page
    /// rendering until it returns, and `linger` counts from then.
    private var running = 0

    var isActive: Bool { until.map { Date() < $0 } ?? false }

    /// Keeps `webView` rendering for `linger` from now. Returns true when it was put into an off-screen window just now,
    /// here or as it left its window
    /// (give it a moment to paint).
    @discardableResult
    func begin(_ webView: WKWebView) -> Bool {
        if self.webView !== webView { end() }
        self.webView = webView
        if until == nil { Self.setOcclusionDetection(webView, enabled: false) }
        hostOffScreen(webView)
        until = Date().addingTimeInterval(Self.linger)
        endTimer?.invalidate()
        endTimer = Timer.scheduledTimer(withTimeInterval: Self.linger, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.running > 0, let webView = self.webView { self.begin(webView) } else { self.end() }
            }
        }
        return host != nil && hostedAt.map { Date().timeIntervalSince($0) < 0.5 } ?? false  // `paintDelay`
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
        let wasInNoWindow = webView.window == nil
        if host == nil { host = OffscreenRenderHost(hosting: webView) }
        if wasInNoWindow { hostedAt = Date() }
    }

    /// The page left its window. When that was its workspace being left during an agent's call or `linger`, it is hosted
    /// again, for what is left of that time (#1273). A turn of the main queue later: a pane that only moves within the
    /// window is back in it by then, and one that was closed, or taken out by `end`, no longer renders for an agent.
    func webViewLeftWindow() {
        guard until != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.until != nil, let webView = self.webView, webView.window == nil else { return }
                self.hostOffScreen(webView)
            }
        }
    }

    func callStarted() { running += 1 }

    func callEnded() {
        running = max(0, running - 1)
        if running == 0, until != nil, let webView { begin(webView) }
    }

    func end() {
        endTimer?.invalidate()
        endTimer = nil
        host?.release()
        host = nil
        guard until != nil else { return }
        if let webView { Self.setOcclusionDetection(webView, enabled: true) }
        until = nil
        onEnd?()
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
    /// off-screen window, so it has painted before the agent looks.
    func keepRenderingForAgent() async {
        noteAgentAction()
        if agentRendering.begin(webView) { try? await Task.sleep(for: OffscreenRenderHost.paintDelay) }
    }

    /// Runs an agent's call on the page (a script, a wait), keeping the page rendering until it returns, however long.
    func whileAgentWorks<T>(_ body: () async throws -> T) async rethrows -> T {
        agentRendering.callStarted()
        defer { agentRendering.callEnded() }
        return try await body()
    }
}
