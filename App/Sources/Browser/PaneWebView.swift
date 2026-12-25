import WebKit

/// Every web view with a login profile's (or the shared) data: a page asked for before the sign-ins of the last run are
/// back (`SessionCookies`) loads once they are, so no site sees the pane signed out and ends its sign-in.
/// `scripts/ci/repeats_check.py` refuses a plain `WKWebView` in the browser's sources.
final class PaneWebView: WKWebView {
    /// The page to load then; the last one asked for wins.
    private var waitingLoad: (() -> Void)?

    private func load(whenReady body: @escaping (PaneWebView) -> WKNavigation?) -> WKNavigation? {
        guard !SessionCookies.shared.isReady else { return body(self) }
        let isFirst = waitingLoad == nil
        waitingLoad = { [weak self] in
            guard let self else { return }
            _ = body(self)
        }
        if isFirst {
            SessionCookies.shared.whenReady { [weak self] in
                let load = self?.waitingLoad
                self?.waitingLoad = nil
                load?()
            }
        }
        return nil
    }

    private func loadNow(_ request: URLRequest) -> WKNavigation? { super.load(request) }
    private func loadFileNow(_ url: URL, _ folder: URL) -> WKNavigation? { super.loadFileURL(url, allowingReadAccessTo: folder) }

    override func load(_ request: URLRequest) -> WKNavigation? { load { $0.loadNow(request) } }

    override func loadFileURL(_ url: URL, allowingReadAccessTo folder: URL) -> WKNavigation? {
        load { $0.loadFileNow(url, folder) }
    }

    /// cmds' own start page: nothing to wait for, and it replaces a page that waits.
    override func loadHTMLString(_ string: String, baseURL: URL?) -> WKNavigation? {
        if waitingLoad != nil { waitingLoad = {} }
        return super.loadHTMLString(string, baseURL: baseURL)
    }

    override func stopLoading() {
        if waitingLoad != nil { waitingLoad = {} }
        super.stopLoading()
    }
}
