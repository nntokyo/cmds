#if os(macOS)
import Network
import WebKit
import XCTest
@testable import CmdsCore

/// The guard in WebKit, with two servers on this Mac as two sites, and made-up values.
@MainActor
final class SignInGuardWebTests: XCTestCase {
    private nonisolated static let password = "made-up&pass"

    /// Answers `/302` and `/307` with the other server's `/idp`, `/saml` with a page that posts there by itself, the rest with a page.
    private final class Server: @unchecked Sendable {
        let listener: NWListener
        private let lock = NSLock()
        private var lines: [String] = []
        private var otherPort: UInt16 = 0
        var port: UInt16 { listener.port?.rawValue ?? 0 }
        var seen: [String] { lock.withLock { lines } }

        init() throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }

        func start() async {
            await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
                listener.stateUpdateHandler = { [listener] in
                    switch $0 {
                    case .ready, .failed:
                        listener.stateUpdateHandler = nil
                        ready.resume()
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] in $0.start(queue: .global()); self?.read($0, Data()) }
                listener.start(queue: .global())
            }
        }

        func passOn(to other: Server) { lock.withLock { otherPort = other.port } }

        private func read(_ connection: NWConnection, _ before: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isDone, error in
                let all = before + (data ?? Data()), text = String(decoding: all, as: UTF8.self)
                guard let self, let head = text.range(of: "\r\n\r\n") else {
                    return isDone || error != nil ? connection.cancel() : self?.read(connection, all) ?? ()
                }
                let length = text.lowercased().components(separatedBy: "content-length: ").dropFirst().first
                    .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
                guard text[head.upperBound...].utf8.count >= length || isDone else { return self.read(connection, all) }
                self.answer(connection, text.components(separatedBy: " ").prefix(2).joined(separator: " "), String(text[head.upperBound...]))
            }
        }

        private func answer(_ connection: NWConnection, _ request: String, _ body: String) {
            let other = lock.withLock {
                lines.append(request + (body.contains("made-up") ? " with the password" : ""))
                return "http://127.0.0.1:\(otherPort)/idp"
            }
            let path = request.components(separatedBy: " ").last ?? ""
            let page = path == "/risk" ? "<body onload='f.submit()'><form id=f method=post action='/collect'><input name=a value=b></form>"
                : path == "/saml" ? "<body onload='f.submit()'><form id=f method=post action='\(other)'><input name=a value=b></form>" : "<p>page"
            let head = ["/302", "/307"].contains(path) ? "HTTP/1.1 \(path.dropFirst()) x\r\nLocation: \(other)" : "HTTP/1.1 200 OK"
            connection.send(content: Data("\(head)\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8),
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private final class Browser: NSObject, WKNavigationDelegate, WKUIDelegate {
        let view: WKWebView
        var guardian: SignInGuard?
        var popups: [WKWebView] = []
        private var loaded: CheckedContinuation<Void, Never>?

        override init() {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
            view = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 500), configuration: configuration)
            super.init()
            view.navigationDelegate = self
            view.uiDelegate = self
        }

        func load(_ html: String, at url: URL) async {
            await withCheckedContinuation { loaded = $0; view.loadHTMLString(html, baseURL: url) }
        }

        func load(_ url: URL) async {
            await withCheckedContinuation { loaded = $0; view.load(URLRequest(url: url)) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { if webView === view { guardian?.pageCame() } }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(guardian?.allows(action, in: webView, page: view) == false ? .cancel : .allow)
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            let popup = WKWebView(frame: view.frame, configuration: configuration)
            popup.navigationDelegate = self
            popups.append(popup)
            return popup
        }
    }

    /// Sends a filled form to `path` (`OTHER`: the other server) in `target`. `first`: a script that runs before.
    private func send(_ path: String, target: String = "", first: String = "", script: String = "f.submit()", onlySite: Bool = false,
                      until: (_ own: [String], _ other: [String]) -> Bool) async throws -> (own: [String], other: [String], refusal: BrowserPasswords.SignInProblem?) {
        let own = try Server(), other = try Server()
        await own.start()
        await other.start()
        XCTAssertNotEqual(own.port, 0)
        XCTAssertNotEqual(other.port, 0)
        own.passOn(to: other)
        defer { own.listener.cancel(); other.listener.cancel() }
        let browser = Browser(), page = URL(string: "http://127.0.0.1:\(own.port)/page")!
        let action = path.replacingOccurrences(of: "OTHER", with: "http://127.0.0.1:\(other.port)")
        await browser.load("""
            <iframe name=fr></iframe><form id=g method=post action=/ping target=fr></form>
            <form id=f method=post action="\(action)" target="\(target)"><input name=p type=password id=pw></form>
            """, at: page)
        browser.guardian = SignInGuard(site: PasswordSite(url: page)!, page: page, username: "me", password: Self.password, onlySite: onlySite)
        let first = first.replacingOccurrences(of: "OTHER", with: "http://127.0.0.1:\(other.port)")
        _ = try await browser.view.callAsyncJavaScript("pw.value = password; \(first)", arguments: ["password": Self.password], in: nil, contentWorld: .page)
        if !first.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
        let script = script.replacingOccurrences(of: "OTHER", with: "http://127.0.0.1:\(other.port)")
        _ = try? await browser.view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        let end = Date().addingTimeInterval(5)
        while Date() < end, browser.guardian?.refusal == nil, !until(own.seen, other.seen) { try await Task.sleep(for: .milliseconds(20)) }
        // What was refused does not come a moment later either.
        if browser.guardian?.refusal != nil { try await Task.sleep(for: .milliseconds(200)) }
        return (own.seen, other.seen, browser.guardian?.refusal)
    }

    func testTheServerPassesTheSignInOn() async throws {
        for target in ["", "fr", "_blank"] {
            for (path, arrives) in [("/302", "GET /idp"), ("/307", "POST /idp with the password"), ("/saml", "POST /idp")] {
                let result = try await send(path, target: target) { $1.contains(arrives) }
                XCTAssertTrue(result.own.contains("POST \(path) with the password"), "\(path) \(target) \(result)")
                XCTAssertTrue(result.other.contains(arrives), "\(path) \(target) \(result)")
                XCTAssertNil(result.refusal, "\(path) \(target)")
            }
        }
    }

    /// cmds' own page (#1342): what the server passes on with the password does not arrive at the other one.
    func testWithOnlyTheSiteTheServerCannotPassThePasswordOn() async throws {
        for target in ["", "fr"] {
            let result = try await send("/307", target: target, onlySite: true) { !$1.isEmpty }
            XCTAssertTrue(result.own.contains("POST /307 with the password"), "\(target) \(result)")
            XCTAssertEqual(result.refusal, .otherSite, target)
            XCTAssertEqual(result.other, [], target)
        }
    }

    func testAFormStraightToAnotherSiteIsRefused() async throws {
        for target in ["", "fr", "_blank"] {
            let result = try await send("OTHER/x", target: target) { !$1.isEmpty }
            XCTAssertEqual(result.refusal, .otherSite, target)
            XCTAssertEqual(result.other, [], target)
        }
        // Another form of the page went to the site before.
        let result = try await send("OTHER/x", first: "g.submit()") { !$1.isEmpty }
        XCTAssertTrue(result.own.contains("POST /ping"), "\(result)")
        XCTAssertEqual(result.refusal, .otherSite)
        XCTAssertEqual(result.other, [])
    }

    /// What a frame or popup of another site posts to itself is not the sign-in (here the page answers its form by itself).
    func testAnotherSitesOwnFormPasses() async throws {
        for script in ["document.querySelector('iframe').src = 'OTHER/risk'",
                       "const i = document.querySelector('iframe'); i.sandbox = 'allow-forms allow-scripts'; i.src = 'OTHER/risk'",
                       "window.open('OTHER/risk')"] {
            let result = try await send("/in", first: script, script: "fetch('/api', { method: 'POST', body: pw.value })") { own, other in
                own.contains("POST /api with the password") && other.contains("POST /collect")
            }
            XCTAssertTrue(result.other.contains("POST /collect"), "\(script) \(result)")
            XCTAssertNil(result.refusal, script)
        }
        // An empty frame the page itself made is the page.
        let result = try await send("/in", script: """
            const d = document.body.appendChild(document.createElement("iframe")).contentDocument, g = d.createElement("form");
            g.method = "post"; g.action = "OTHER/x"; g.innerHTML = "<input name=p>"; g.p.value = pw.value; d.body.append(g); g.submit()
            """) { !$1.isEmpty }
        XCTAssertEqual(result.refusal, .otherSite)
        XCTAssertEqual(result.other, [])
    }

    /// The page changes its own address, which no load asks for: found afterwards, also behind a later page.
    func testThePasswordInTheAddressThePageShows() async throws {
        let server = try Server()
        await server.start()
        defer { server.listener.cancel() }
        let page = URL(string: "http://127.0.0.1:\(server.port)/page")!
        for (script, isFound) in [("history.pushState({}, '', '/x?p=' + encodeURIComponent(pw.value))", true),
                                  ("history.replaceState({}, '', '/x?p=' + encodeURIComponent(pw.value))", true),
                                  ("history.replaceState({}, '', '#' + pw.value)", true),
                                  ("location.hash = pw.value", nil),
                                  ("history.pushState({}, '', '/x#' + pw.value); history.pushState({}, '', '/home')", true),
                                  ("history.pushState({}, '', '/x#' + pw.value); history.back()", true),
                                  ("history.pushState({}, '', '/home#signed-in')", false)] as [(String, Bool?)] {
            let browser = Browser()
            // Seen before the sign-in: that it has the password as a word is no reason.
            await browser.load(page.deletingLastPathComponent().appending(path: Self.password))
            await browser.load(page)
            let before = SignInGuard.addresses(of: browser.view)
            let guardian = SignInGuard(site: PasswordSite(url: page)!, page: page, username: "me", password: Self.password)
            browser.guardian = guardian
            XCTAssertFalse(guardian.isPasswordInAddresses(of: browser.view, before: before))
            XCTAssertTrue(guardian.isPasswordInAddresses(of: browser.view, before: []))
            _ = try await browser.view.callAsyncJavaScript("const pw = { value: password }; \(script)", arguments: ["password": Self.password], in: nil, contentWorld: .page)
            // A step to another `#` on the same page is a load WebKit asks about: refused, and so never shown.
            guard let isFound else {
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertEqual(browser.guardian?.refusal, .notReady, script)
                XCTAssertFalse(guardian.isPasswordInAddresses(of: browser.view, before: before), script)
                continue
            }
            let end = Date().addingTimeInterval(isFound ? 3 : 0.3)
            while Date() < end, !guardian.isPasswordInAddresses(of: browser.view, before: before) { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(guardian.isPasswordInAddresses(of: browser.view, before: before), isFound, "\(script) \(browser.view.url?.path ?? "") \(browser.view.backForwardList.backList.count)")
        }
    }

    func testThePasswordInAnAddressIsRefused() async throws {
        for (target, script) in [("", "f.method = 'get'; f.submit()"), ("fr", "f.method = 'get'; f.submit()"), ("_blank", "f.method = 'get'; f.submit()"),
                                 ("", "location = '/x#' + pw.value"), ("", "window.open('/x?p=' + encodeURIComponent(pw.value))")] {
            let result = try await send("/in", target: target, script: script) { own, _ in !own.filter { $0 != "GET /favicon.ico" }.isEmpty }
            XCTAssertEqual(result.refusal, .notReady, "\(target) \(script)")
            XCTAssertEqual(result.own.filter { $0 != "GET /favicon.ico" }, [], "\(target) \(script)")
        }
    }
}
#endif
