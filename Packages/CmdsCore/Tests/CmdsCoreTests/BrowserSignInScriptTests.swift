#if os(macOS)
import WebKit
import XCTest
@testable import CmdsCore

/// The sign-in scripts on made-up pages in WebKit, with made-up values (#1343). No network: a form that is sent is noted
/// and stopped.
@MainActor
final class BrowserSignInScriptTests: XCTestCase {
    private let password = "made-up&pass word"

    private final class Page: NSObject, WKNavigationDelegate {
        let view: WKWebView
        var sent: [URLRequest] = []
        private var loaded: CheckedContinuation<Void, Never>?

        override init() {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
            super.init()
            view.navigationDelegate = self
        }

        func load(_ html: String) async {
            await withCheckedContinuation { loaded = $0; view.loadHTMLString(html, baseURL: URL(string: "https://site.test/page")!) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .formSubmitted || action.request.url?.absoluteString.contains("made-up") == true else {
                return decisionHandler(.allow)
            }
            sent.append(action.request)
            decisionHandler(.cancel)
        }
    }

    private struct Outcome {
        var problem: String?
        var submitted: Bool
        /// What the page's own scripts saw: `submit`, `click <id>`.
        var log: [String]
        var values: [String: String]
        var sent: [String]
    }

    /// Notes clicks and submits; `takes`: the page's script answers the form itself, as most sign-in pages do.
    private func page(_ html: String, takes: Bool = false) async -> Page {
        let page = Page()
        await page.load("""
            <script>window.log = [];
            document.addEventListener("click", (e) => log.push("click " + e.target.id), true);
            document.addEventListener("submit", (e) => { log.push("submit"); if (\(takes)) e.preventDefault(); });</script>
            """ + html)
        return page
    }

    private func signIn(_ html: String, takes: Bool = false) async throws -> Outcome {
        let page = await page(html, takes: takes)
        let answer = try await page.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password], in: nil,
            contentWorld: .world(name: BrowserPasswords.worldName)) as? [String: Any]
        try await Task.sleep(for: .milliseconds(250)) // a form that is sent asks its navigation delegate a moment later
        let state = try await page.view.callAsyncJavaScript("""
            return { log: window.log, values: Object.fromEntries([...document.querySelectorAll("input[id]")].map((i) => [i.id, i.value])) };
            """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
        return Outcome(problem: answer?["problem"] as? String, submitted: answer?["submitted"] as? Bool ?? false,
                       log: state?["log"] as? [String] ?? [], values: state?["values"] as? [String: String] ?? [:],
                       sent: page.sent.map { "\($0.httpMethod ?? "") \($0.url?.absoluteString ?? "")" })
    }

    private func assertRefused(_ outcome: Outcome, _ problem: BrowserPasswords.SignInProblem, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outcome.problem, problem.rawValue, file: file, line: line)
        XCTAssertFalse(outcome.submitted, file: file, line: line)
        XCTAssertEqual(outcome.sent, [], "nothing leaves the page", file: file, line: line)
        XCTAssertFalse(outcome.values.values.contains(password), "the password is in no field", file: file, line: line)
    }

    func testPasswordNeverGoesIntoTheAddress() async throws {
        let fields = #"<input name=login id=user autocomplete=username><input type=password name=password id=pw>"#
        assertRefused(try await signIn("<form>\(fields)<button id=ok>ログイン</button></form>"), .notReady)
        assertRefused(try await signIn("<form method=post action=/in>\(fields)<button id=ok formmethod=get>Sign in</button></form>"), .notReady)
        assertRefused(try await signIn("<form>\(fields)</form>"), .notReady)
        // Nor when the page keeps the event from the last check, or sends the form itself.
        for script in ["document.forms[0].addEventListener('submit', (e) => e.stopImmediatePropagation())",
                       "document.forms[0].addEventListener('submit', (e) => { e.preventDefault(); e.target.submit(); })"] {
            let kept = try await signIn("<form action=/in>\(fields)<button id=ok>Sign in</button></form><script>\(script)</script>")
            XCTAssertEqual(kept.sent, ["POST https://site.test/in"])
        }
    }

    func testFormsThePageAnswersAreSent() async throws {
        let taken = try await signIn("<form><input id=user autocomplete=username><input type=password id=pw><button id=ok>ログイン</button></form>", takes: true)
        XCTAssertNil(taken.problem)
        XCTAssertTrue(taken.submitted)
        XCTAssertEqual(taken.log, ["click ok", "submit"])
        XCTAssertEqual(taken.values, ["user": "me", "pw": password])
        let posted = try await signIn("<form method=post action=/in><input id=user><input type=password id=pw><input type=image id=ok alt=go></form>")
        XCTAssertTrue(posted.submitted)
        XCTAssertEqual(posted.sent, ["POST https://site.test/in"])
    }

    /// "Confirm your password": no user name, a button that turns on a moment after the typing.
    func testPasswordOnlyPageWithALateButton() async throws {
        let late = "<script>pw.addEventListener('input', () => setTimeout(() => { ok.disabled = !pw.value; }, 200))</script>"
        let form = try await signIn("<form method=post action=/c><input type=password id=pw><button id=ok disabled>確認して続ける</button></form>" + late)
        XCTAssertTrue(form.submitted)
        XCTAssertEqual(form.sent, ["POST https://site.test/c"])
        assertRefused(try await signIn("<form method=post action=/c><input type=password id=pw><button id=ok disabled>確認して続ける</button></form>"), .notAccepted)
    }

    func testOnlyTheSignInsOwnButtonIsPressed() async throws {
        let top = "<button id=menu>Menu</button><input id=search placeholder=検索><button id=other>Googleで続ける</button>"
        let page = try await signIn(top + "<div><div><input type=password id=pw><button id=eye>パスワードを表示</button></div><button id=ok>確認して続ける</button></div>")
        XCTAssertTrue(page.submitted)
        XCTAssertEqual(page.log, ["click ok"])
        XCTAssertEqual(page.values["search"], "")
        assertRefused(try await signIn(top + "<div><input type=password id=pw><button id=eye>Show</button></div>"), .noButton)
        let inForm = try await signIn("<form method=post action=/in><button id=other>Sign in with Apple</button><input id=user><input type=password id=pw><button type=button id=eye>show</button><button id=ok>Go</button></form>")
        XCTAssertEqual(inForm.log, ["click ok", "submit"])
    }

    func testChangingAPasswordIsRefused() async throws {
        assertRefused(try await signIn("<form method=post><input type=password id=pw><input type=password id=n autocomplete=new-password><button id=ok>変更</button></form>"), .changePassword)
        assertRefused(try await signIn("<form method=post><input type=password id=pw><input type=password id=n><input type=password id=m><button id=ok>Save</button></form>"), .changePassword)
        assertRefused(try await signIn("<form method=post><input type=password id=n autocomplete=new-password><button id=ok>Create account</button></form>"), .changePassword)
    }

    func testAnotherSiteIsRefused() async throws {
        let fields = "<input id=user><input type=password id=pw>"
        assertRefused(try await signIn("<form method=post action=https://other.test/x>\(fields)<button id=ok>Sign in</button></form>"), .otherSite)
        assertRefused(try await signIn("<form method=post action=/in>\(fields)<button id=ok formaction=https://other.test/x>Sign in</button></form>"), .otherSite)
        assertRefused(try await signIn("<base href=https://other.test/><form method=post action=in>\(fields)<button id=ok>Sign in</button></form>"), .otherSite)
        // A field named "action" hides the form's property.
        assertRefused(try await signIn("<form method=post action=https://other.test/x><input type=hidden name=action value=/in>\(fields)<button id=ok>Sign in</button></form>"), .otherSite)
        // Changed while it is sent.
        assertRefused(try await signIn("<form method=post action=/in>\(fields)<button id=ok>Sign in</button></form>"
            + "<script>document.forms[0].addEventListener('submit', (e) => { e.target.action = 'https://other.test/x'; })</script>"), .otherSite)
    }

    func testUnclearPages() async throws {
        let form = "<form method=post><input type=password><button>Sign in</button></form>"
        assertRefused(try await signIn(form + form), .unclear)
        assertRefused(try await signIn("<p>Hello</p><button>Sign in</button>"), .noForm)
        assertRefused(try await signIn("<form method=post><input id=user autocomplete=username readonly value=someone><input type=password id=pw><button>Sign in</button></form>"), .otherAccount)
        assertRefused(try await signIn("<form method=post><input id=user required><input id=code required><input type=password id=pw><button>Sign in</button></form>"), .notAccepted)
    }

    func testUserNamePageOfATwoStepSignIn() async throws {
        let page = try await signIn("<form method=post action=/next><input name=email id=user autocomplete=webauthn><input type=submit id=ok></form>")
        XCTAssertTrue(page.submitted)
        XCTAssertEqual(page.values["user"], "me")
    }

    func testAnotherOriginIsNotFilled() async throws {
        let page = await page("<form method=post><input type=password id=pw><button>Sign in</button></form>")
        let answer = try await page.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test:8443", "username": "me", "password": password], in: nil,
            contentWorld: .world(name: BrowserPasswords.worldName)) as? [String: Any]
        XCTAssertEqual(answer?["problem"] as? String, "wrongSite")
    }

    func testLeftoverPasswordIsTakenOut() async throws {
        let page = await page("<form><input type=password id=pw value='\(password)'><input id=user value=me></form>")
        func left(empty: Bool) async throws -> Bool? {
            try await page.view.callAsyncJavaScript(BrowserPasswords.leftoverScript, arguments: ["password": password, "empty": empty], in: nil,
                                                    contentWorld: .world(name: BrowserPasswords.worldName)) as? Bool
        }
        let before = try await left(empty: false), emptied = try await left(empty: true), after = try await left(empty: false)
        XCTAssertEqual([before, emptied, after], [true, true, false])
    }

    /// The person's own fill (the key button): sends nothing, and keeps the user name out of a search box.
    func testFillingForThePerson() async throws {
        let page = await page("<input id=search name=q><button id=menu>Menu</button><div><input type=password id=pw><button id=ok>確認して続ける</button></div>")
        _ = try await page.view.callAsyncJavaScript(BrowserPasswords.fillScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password], in: nil,
            contentWorld: .world(name: BrowserPasswords.worldName))
        let state = try await page.view.callAsyncJavaScript("return [search.value, pw.value, log.length].join('|')", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(state as? String, "|\(password)|0")
        XCTAssertEqual(page.sent, [])
    }
}
#endif
