import WebKit

/// Every web view with a login profile's (or the shared) data: a page asked for before the sign-ins of the last run are
/// back (`SessionCookies`) loads once they are, so no site sees the pane signed out and ends its sign-in.
/// `scripts/ci/repeats_check.py` refuses a plain `WKWebView` in the browser's sources.
final class PaneWebView: WKWebView {
    /// The page to load then; the last one asked for wins.
    private var waitingLoad: (() -> Void)?
    /// Its address: the pane's page until then, also for a session saved meanwhile.
    private(set) var waitingURL: URL?

    private func load(_ url: URL?, whenReady body: @escaping (PaneWebView) -> WKNavigation?) -> WKNavigation? {
        guard !SessionCookies.shared.isReady else { return body(self) }
        let isFirst = waitingLoad == nil
        waitingURL = url
        waitingLoad = { [weak self] in
            guard let self else { return }
            _ = body(self)
        }
        if isFirst {
            SessionCookies.shared.whenReady { [weak self] in
                let load = self?.waitingLoad
                self?.waitingLoad = nil
                self?.waitingURL = nil
                load?()
            }
        }
        return nil
    }

    private func loadNow(_ request: URLRequest) -> WKNavigation? { super.load(request) }
    private func loadFileNow(_ url: URL, _ folder: URL) -> WKNavigation? { super.loadFileURL(url, allowingReadAccessTo: folder) }

    override func load(_ request: URLRequest) -> WKNavigation? { load(request.url) { $0.loadNow(request) } }

    override func loadFileURL(_ url: URL, allowingReadAccessTo folder: URL) -> WKNavigation? {
        load(url) { $0.loadFileNow(url, folder) }
    }

    /// cmds' own start page: nothing to wait for, and it replaces a page that waits.
    override func loadHTMLString(_ string: String, baseURL: URL?) -> WKNavigation? {
        dropWaitingLoad()
        return super.loadHTMLString(string, baseURL: baseURL)
    }

    private func dropWaitingLoad() {
        if waitingLoad != nil { waitingLoad = {} }
        waitingURL = nil
    }

    override func stopLoading() {
        dropWaitingLoad()
        super.stopLoading()
    }

    /// The person went on in the page: a field of the pane they had typed in before does not get the keyboard back (#1374).
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        var view = superview
        while let current = view, !(current is BrowserPane) { view = current.superview }
        (view as? BrowserPane)?.editedField.forget()
        return true
    }
}
