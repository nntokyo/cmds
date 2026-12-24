import AppKit
import WebKit

/// A page whose layout changes while it is in no window (its workspace or tab is not shown) can leave WebKit waiting for
/// a drawing the page never sends: the page's process does not draw while hidden, and cmds is then woken for every frame
/// of the screen until the page is shown again (#1155). Hidden pages change size whenever the panes are laid out for the
/// window's size (`PaneContainerView.sizeOffscreen`). Asking the page for anything a moment later ends the wait.
extension BrowserPane {
    /// How long after the last change the page is asked: at once, the drawing was still being waited for afterwards.
    static let hiddenPageDelay: TimeInterval = 0.5

    /// Asks a hidden page for nothing, `hiddenPageDelay` after the last call. In cmds' own script world: the page cannot
    /// tell. Not while it is shown or an agent has it rendering (then it is in a window and draws), nor when nothing was
    /// loaded yet: a script would start its process.
    func settleHiddenPage() {
        hiddenPageTimer?.invalidate()
        hiddenPageTimer = nil
        guard window == nil else { return }
        hiddenPageTimer = Timer.scheduledTimer(withTimeInterval: Self.hiddenPageDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hiddenPageTimer = nil
                for webView in self.responsiveView?.webViews ?? [self.webView] where webView.window == nil && webView.url != nil {
                    webView.evaluateJavaScript("0", in: nil, in: .defaultClient) { _ in }
                }
            }
        }
    }
}
