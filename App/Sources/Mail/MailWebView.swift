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
        var loading: Task<Void, Never>?

        func load(_ page: MailPage, remotePictures: Bool, in view: WKWebView) {
            loading?.cancel()
            loading = Task {
                // Without the rule nothing is shown.
                guard let rule = await Self.rule(remotePictures: remotePictures), !Task.isCancelled else { return }
                view.configuration.userContentController.removeAllContentRuleLists()
                view.configuration.userContentController.add(rule)
                view.loadHTMLString(page.html, baseURL: nil)
            }
        }

        private static func rule(remotePictures: Bool) async -> WKContentRuleList? {
            let pictures = #",{"trigger":{"url-filter":"^https?://","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}"#
            let rules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^(about|data):"},"action":{"type":"ignore-previous-rules"}}"#
                + (remotePictures ? pictures : "") + "]"
            return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: remotePictures ? "cmds-mail-pictures" : "cmds-mail",
                                                                                     encodedContentRuleList: rules)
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
