import AppKit
import CmdsCore
import SwiftUI
import WebKit

/// Shows a `MailPage` (#1444). The page itself forbids what reaches out; here the same holds a second time: no JavaScript, nothing kept,
/// a rule that blocks every request (pictures alone pass, once the person asked for them), and no navigation.
struct MailWebView: NSViewRepresentable {
    var page: MailPage
    var version: Int
    var remotePictures: Bool
    var onLink: (URL) -> Void
    var onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.isElementFullscreenEnabled = false
        let view = MailPageView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.allowsMagnification = true
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onLink = onLink
        coordinator.onFailure = onFailure
        guard coordinator.version != version else { return }
        coordinator.version = version
        coordinator.load(page, remotePictures: remotePictures, in: view)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.loading?.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var version = -1
        var onLink: ((URL) -> Void)?
        var onFailure: (() -> Void)?
        var loading: Task<Void, Never>?

        func load(_ page: MailPage, remotePictures: Bool, in view: WKWebView) {
            loading?.cancel()
            #if DEBUG
            Self.shown = ""
            #endif
            loading = Task {
                // Without the rule nothing is shown.
                let rule = await Self.rule(remotePictures: remotePictures)
                guard !Task.isCancelled else { return }
                guard let rule else { onFailure?(); return }
                view.configuration.userContentController.removeAllContentRuleLists()
                view.configuration.userContentController.add(rule)
                view.loadHTMLString(page.html, baseURL: nil)
            }
        }

        private static func rule(remotePictures: Bool) async -> WKContentRuleList? {
            try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: remotePictures ? "cmds-mail-pictures" : "cmds-mail",
                                                                                     encodedContentRuleList: MailPage.contentRules(remotePictures: remotePictures))
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                decisionHandler(.cancel)
                // A place in the mail itself has nowhere to go: the page has no address.
                if url.scheme != "about" { onLink?(url) }
                return
            }
            decisionHandler(action.navigationType == .other && action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank"
                ? .allow : .cancel)
        }

        #if DEBUG
        /// What the page shows, for `debug.mail_pane`: a page that stayed empty reaches nothing either.
        static var shown = ""

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { Self.shown = await (try? webView.evaluateJavaScript("document.body.innerText.slice(0, 200)")) as? String ?? "" }
        }

        /// Tests in an isolated instance: pictures from a server with the certificate of `scripts/mail-test-server.py`.
        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard CmdsEnv.supportDirectoryOverride() != nil, let file = ProcessInfo.processInfo.environment["CMDS_TEST_MAIL_CERTIFICATE"],
                  ["localhost", "127.0.0.1"].contains(challenge.protectionSpace.host), let trust = challenge.protectionSpace.serverTrust,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let first = chain.first,
                  SecCertificateCopyData(first) as Data == FileManager.default.contents(atPath: file) else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: trust))
        }
        #endif

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
            decisionHandler(response.canShowMIMEType ? .allow : .cancel)
        }
    }
}

/// Without the menu's ways out: a link opens through the question that shows its address, a picture is not loaded by itself.
private final class MailPageView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let kept: Set<String> = ["WKMenuItemIdentifierCopy", "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierLookUp"]
        menu.items = menu.items.filter { $0.identifier.map { kept.contains($0.rawValue) } ?? false }
    }
}
