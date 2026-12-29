#if os(macOS)
import WebKit
import XCTest
@testable import CmdsCore

/// The sign-in scripts on made-up pages in WebKit, with made-up values (#1343). No network: a form that is sent is noted
/// and stopped.
@MainActor
final class BrowserSignInScriptTests: XCTestCase {
    /// Kept, as in the app: a world nobody holds is made anew at the next call, without what an earlier script left in it.
    private static let world = WKContentWorld.world(name: BrowserPasswords.worldName)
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
        /// Why the person was not even asked.
        var previewProblem: String?
        var problem: String?
        var submitted: Bool
        /// What the page's own scripts saw: `submit`, `click <id>`.
        var log: [String]
        var values: [String: String]
        /// Every field of the page, also those without an id.
        var fields: [String]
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

    /// `meanwhile`: what the page does while the person is asked.
    private func signIn(_ html: String, takes: Bool = false, meanwhile: String? = nil, unseen: Bool = false) async throws -> Outcome {
        var more: [String: Any] = unseen ? ["unseen": true] : [:]
        let page = await page(html, takes: takes)
        // As the app does: the button the person is shown first.
        let seen = try await page.view.callAsyncJavaScript(BrowserPasswords.signInPreviewScript, arguments: ["origin": "https://site.test"].merging(more) { $1 },
                                                           in: nil, contentWorld: Self.world) as? [String: Any]
        if unseen { more["headed"] = seen?["headings"] ?? [String]() }
        if let meanwhile { _ = try await page.view.callAsyncJavaScript(meanwhile, arguments: [:], in: nil, contentWorld: .page) }
        let answer = try await page.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password, "named": seen?["button"] ?? NSNull(),
                        "seen": seen?["place"] ?? ""].merging(more) { $1 }, in: nil,
            contentWorld: Self.world) as? [String: Any]
        try await Task.sleep(for: .milliseconds(250)) // a form that is sent asks its navigation delegate a moment later
        let state = try await page.view.callAsyncJavaScript("""
            return { log: window.log, values: Object.fromEntries([...document.querySelectorAll("input[id]")].map((i) => [i.id, i.value])),
                     fields: [...document.querySelectorAll("input")].map((i) => i.value) };
            """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
        return Outcome(previewProblem: seen?["problem"] as? String, problem: answer?["problem"] as? String, submitted: answer?["submitted"] as? Bool ?? false,
                       log: state?["log"] as? [String] ?? [], values: state?["values"] as? [String: String] ?? [:],
                       fields: state?["fields"] as? [String] ?? [password],
                       sent: page.sent.map { "\($0.httpMethod ?? "") \($0.url?.absoluteString ?? "")" })
    }

    /// Several pages side by side: most of the time goes into waiting (a page not on screen gets its timers once a second).
    private func assertRefused(_ pages: [(html: String, problem: BrowserPasswords.SignInProblem)], beforeAsking: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for page in pages {
                group.addTask { @MainActor in
                    let outcome = try await self.signIn(page.html)
                    if beforeAsking { XCTAssertEqual(outcome.previewProblem, page.problem.rawValue, "before the person is asked: \(page.html)", file: file, line: line) }
                    self.assertRefused(outcome, page.problem, page.html, file: file, line: line)
                }
            }
            try await group.waitForAll()
        }
    }

    private func assertRefused(_ outcome: Outcome, _ problem: BrowserPasswords.SignInProblem, _ page: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outcome.problem, problem.rawValue, page, file: file, line: line)
        XCTAssertFalse(outcome.submitted, page, file: file, line: line)
        XCTAssertEqual(outcome.sent, [], "nothing leaves the page \(page)", file: file, line: line)
        XCTAssertFalse(outcome.fields.contains(password), "the password is in no field \(page)", file: file, line: line)
    }

    /// Where nobody looks (#1342), a button that says only that it signs in is judged by what the page is about, as any other one is.
    func testWithoutAPersonTheButtonsWordsAreNotEnough() async throws {
        func html(_ about: String, _ button: String, _ more: String = "") -> String {
            "<title>Confirm</title><h1>\(about)</h1><form method=post action=/in\(more)><label for=pw>Password</label><input type=password id=pw><button id=ok>\(button)</button></form>"
        }
        for button in ["Log in", "Sign in", "ログイン"] {
            for about in ["Delete your account", "アカウントを削除するため、パスワードを入力してください", "Confirm your payment of ¥5,000", "お支払いを確定するため、パスワードを入力してください", "Change your password", "パスワードを変更するため、今のパスワードを入力してください"] {
                let page = html(about, button), outcome = try await signIn(page, unseen: true)
                XCTAssertEqual(outcome.previewProblem, "otherMatter", "when it is allowed: \(page)")
                assertRefused(outcome, .otherMatter, page)
            }
            let page = html("Enter your password to continue", button), outcome = try await signIn(page, unseen: true)
            XCTAssertTrue(outcome.submitted, "\(outcome.problem ?? "") \(page)")
            // It became another page after the look, with the same title and button.
            let turned = try await signIn(page, meanwhile: "document.querySelector('h1').textContent = 'Delete your account'", unseen: true)
            assertRefused(turned, .otherMatter, page)
            let elsewhere = try await signIn(page, meanwhile: "document.forms[0].action = '/delete'", unseen: true)
            assertRefused(elsewhere, .notAccepted, page)
        }
        // `browser_sign_in` stays as it was, also on a page that calls something of its own so.
        let seen = try await signIn(html("Delete your account", "Log in", " id=unseen"))
        XCTAssertTrue(seen.submitted, seen.problem ?? "")
    }

    /// Where nobody looks, what a page is about is told by its words only in Japanese and English: other headings are refused in any language.
    func testWithoutAPersonOtherHeadingsAreRefused() async throws {
        func html(_ before: String, _ inside: String = "") -> String {
            "<title>Confirm</title>\(before)<form method=post action=/in>\(inside)<label for=pw>Password</label><input type=password id=pw><button id=ok>OK</button></form>"
        }
        let headed = html("<h1>Passwort bestätigen</h1><h2 hidden>x</h2>"), bare = html(""), legend = html("", "<fieldset><legend>Passwort</legend></fieldset>")
        for page in [headed, bare, legend] {
            let outcome = try await signIn(page, unseen: true)
            XCTAssertTrue(outcome.submitted, "\(outcome.problem ?? "") \(page)")
        }
        let appears = "const h = document.createElement('h2'); h.textContent = 'Konto löschen'; document.body.prepend(h)"
        for (page, change) in [(headed, "document.querySelector('h1').textContent = 'Konto löschen'"), (headed, "document.querySelector('h2').hidden = false"), (headed, "document.querySelector('h1').remove()"),
                               (headed, appears), (bare, appears), (legend, "document.querySelector('legend').textContent = 'Konto löschen'")] {
            let outcome = try await signIn(page, meanwhile: "pw.addEventListener('input', () => log.push('typed')); \(change)", unseen: true)
            assertRefused(outcome, .notAccepted, "\(page) \(change)")
            XCTAssertEqual(outcome.log, [], "nothing was typed: \(page) \(change)")
        }
        // Also when it changes while the password is typed.
        let typed = try await signIn(headed, meanwhile: "pw.addEventListener('input', () => { if (pw.value) document.querySelector('h1').textContent = 'Konto löschen' })", unseen: true)
        assertRefused(typed, .notAccepted)
        // `browser_sign_in` asks a person, and does not compare them.
        let asked = try await signIn(headed, meanwhile: "document.querySelector('h1').textContent = 'Willkommen'")
        XCTAssertTrue(asked.submitted, asked.problem ?? "")
    }

    /// Where nobody looks, a form that goes elsewhere on the same site at the moment of the click is stopped too.
    func testWithoutAPersonItGoesWhereItWasGoing() async throws {
        func html(_ script: String) -> String {
            "<title>Confirm</title><h1>Passwort</h1><form method=post action=/in><input type=password id=pw><button id=ok>OK</button></form><script>\(script)</script>"
        }
        let changes = ["ok.onclick = () => { ok.form.action = '/delete' }", "ok.onclick = () => { ok.setAttribute('formaction', '/delete') }",
                       "document.forms[0].onsubmit = () => { ok.form.action = '/delete' }", "ok.onclick = () => { ok.form.action = '/in?delete=1' }",
                       "ok.onclick = (e) => { e.preventDefault(); const b = document.createElement('button'); b.setAttribute('formaction', '/delete'); ok.form.append(b); ok.form.requestSubmit(b) }"]
        for script in changes {
            assertRefused(try await signIn(html(script), unseen: true), .notAccepted, script)
            // As it was where a person allowed it.
            let asked = try await signIn(html(script))
            XCTAssertTrue(asked.submitted, "\(asked.problem ?? "") \(script)")
        }
        let same = try await signIn(html("ok.onclick = () => { ok.form.action = '/in' }"), unseen: true)
        XCTAssertTrue(same.submitted, same.problem ?? "")
    }

    /// A step for the user name alone (#1350).
    func testStepForAUserNameAlone() async throws {
        let step = #"<form method=post action=/in><input type=email autocomplete=username id=user><button id=ok>Sign in</button></form>"#
        for html in [
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form>"# + step,
            #"<form method=post action=/in><input type=text name=username id=user><button id=ok>Sign in</button></form><form method=post action=/news><input type=email id=news><button>Continue</button></form>"#,
            step + #"<form method=post action=/news><input type=email id=news><button>Subscribe</button></form>"#,
            #"<form method=post action=/in><input type=email id=news><input autocomplete=username id=user><button id=ok>Sign in</button></form>"#,
            #"<form method=post action=/in><input type=email id=news><input autocomplete=webauthn id=user><button id=ok>Sign in</button></form>"#,
        ] {
            let outcome = try await signIn(html)
            assertRefused(outcome, .unclear, html)
            XCTAssertEqual(outcome.previewProblem, "unclear", "before the person is asked: \(html)")
            XCTAssertEqual(outcome.values, ["news": "", "user": ""], html)
        }
        // Known by its label or as an "identifier" only.
        for html in [
            #"<form method=post action=/in><label for=who>Username</label><input type=text name=x id=who><button id=ok>Sign in</button></form><form method=post action=/news><input type=email id=news><button>Continue</button></form>"#,
            #"<form method=post action=/in><input type=text name=identifier id=who><button id=ok>Sign in</button></form><form method=post action=/news><input type=email id=news><button>Continue</button></form>"#,
            #"<form method=post action=/in><input type=text aria-label="ユーザーコード" id=who><button id=ok>Sign in</button></form><form method=post action=/news><input type=email id=news><button>Continue</button></form>"#,
            #"<form method=post action=/in><input type=text aria-label="会員ID" id=who><button id=ok>Sign in</button></form><form method=post action=/news><input type=email id=news><button>Continue</button></form>"#,
            #"<form method=post action=/in><input type=text aria-label="ユーザー名" id=who><button id=ok>Sign in</button></form><form method=post action=/news><input type=email id=news><button>Continue</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><input type=text placeholder="Username" id=who><button id=ok>Sign in</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><input type=text placeholder="Email or username" id=who><button id=ok>Next</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><input type=text title="User name" id=who><button id=ok>Next</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><input type=text placeholder="会員番号" id=who><button id=ok>Next</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><input type=text name=uid id=who><button id=ok>Next</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><label for=who>Email or username. We'll send you a verification code.</label><input type=text id=who><button id=ok>Next</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><label for=who>メールアドレス（確認コードを送ります）</label><input type=text id=who><button id=ok>Next</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><label for=who>Email for your login code</label><input type=text name=email id=who><button id=ok>Next</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><label for=who>会員番号（9桁）</label><input type=text id=who><button id=ok>次へ</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><label for=who>ログインID</label><input type=text placeholder="8桁以上の半角英数字" id=who><button id=ok>次へ</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><input type=text name=otp_email id=who><button id=ok>次へ</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><label for=who>Email. We'll email you a verification code</label><input type=text id=who><button id=ok>次へ</button></form>"#,
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><label for=who>Enter your email to get a verification code</label><input type=text id=who><button id=ok>次へ</button></form>"#,
            // Not known by any name: its form signs in.
            #"<form method=post action=/news><input type=email id=news><button>Continue</button></form><form method=post action=/in><input type=tel id=who><button id=ok>Sign in</button></form>"#,
            #"<form method=post action=/in><input type=text placeholder="Handle" id=who><button id=ok>ログイン</button></form><form method=post action=/news><input type=email id=news><button>Continue</button></form>"#,
        ] {
            let outcome = try await signIn(html)
            assertRefused(outcome, .unclear, html)
            XCTAssertEqual(outcome.values, ["news": "", "who": ""], html)
        }
        let code = try await signIn(step + "<label for=code>Code we sent to your email</label><input id=code>", takes: true)
        XCTAssertNil(code.problem)
        XCTAssertEqual(code.values, ["user": "me", "code": ""])
        // Other fields beside it, by names that only look like one.
        for name in ["Provider", "Middle name", "Residence", "One-time passcode sent to your email", "認証コード（メールに送信）"] {
            let page = try await signIn(step + "<label for=other>\(name)</label><input id=other>", takes: true)
            XCTAssertNil(page.problem, name)
            XCTAssertEqual(page.values, ["user": "me", "other": ""], name)
        }
        // Nor the field of a code or a picture's letters.
        for field in ["<input name=emailCode id=other>", "<input name=login-otp id=other>", "<input name=login_captcha id=other>",
                      "<label for=other>Enter the code from your email</label><input id=other>", "<label for=other>メールに届いた6桁の数字</label><input id=other>"] {
            let page = try await signIn(step + field, takes: true)
            XCTAssertNil(page.problem, field)
            XCTAssertEqual(page.values, ["user": "me", "other": ""], field)
        }
        // One that comes while it is typed.
        let late = try await signIn(step + "<div id=more></div><script>user.addEventListener('input', () => { if (user.value) more.innerHTML = '<input type=email id=news>'; })</script>")
        assertRefused(late, .unclear, "a late field")
        XCTAssertEqual(late.values, ["user": "", "news": ""])
        let one = try await signIn(step + "<input type=email id=hidden style='display:none'><input type=search id=search>", takes: true)
        XCTAssertNil(one.problem)
        XCTAssertEqual(one.values, ["user": "me", "hidden": "", "search": ""], "the only field for one")
        // Beside a password field, its own user name field is known.
        let both = try await signIn(#"<form method=post action=/news><input type=email id=news><button>Subscribe</button></form><form method=post action=/in><input autocomplete=username id=user><input type=password id=pw><button id=ok>Sign in</button></form>"#)
        XCTAssertNil(both.problem)
        XCTAssertEqual(both.sent, ["POST https://site.test/in"])
    }

    func testPasswordNeverGoesIntoTheAddress() async throws {
        let fields = #"<input name=login id=user autocomplete=username><input type=password name=password id=pw>"#
        try await assertRefused([
            ("<form>\(fields)<button id=ok>ログイン</button></form>", .notReady),
            ("<form method=post action=/in>\(fields)<button id=ok formmethod=get>Sign in</button></form>", .notReady),
            ("<form>\(fields)</form>", .notReady),
        ])
        // A form that was stopped is as it was before.
        let stopped = await page("<form>\(fields)<button id=ok formmethod=get>Sign in</button></form>")
        _ = try await stopped.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password, "named": NSNull(), "seen": ""], in: nil, contentWorld: Self.world)
        let methods = try await stopped.view.callAsyncJavaScript("return [document.forms[0].hasAttribute('method'), ok.getAttribute('formmethod')].join()",
                                                                 arguments: [:], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(methods, "false,get")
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

    func testWaysToWriteAFormsMethod() async throws {
        let fields = "<input name=user id=user autocomplete=username><input type=password name=password id=pw>"
        let odd = ["post ", " post", "post&#9;", "&#10;post", "\u{00a0}post", " POST ", "dialog "]
        try await assertRefused(odd.flatMap { value in [
            (html: "<form method='\(value)' action=/in>\(fields)<button id=ok>Sign in</button></form>", problem: .notReady),
            (html: "<form method=post action=/in>\(fields)<button id=ok formmethod='\(value)'>Sign in</button></form>", problem: .notReady),
        ] })
        for value in ["post", "POST", "Post"] {
            for form in ["<form method=\(value) action=/in>\(fields)<button id=ok>Sign in</button></form>",
                         "<form method=post action=/in>\(fields)<button id=ok formmethod=\(value)>Sign in</button></form>"] {
                let sent = try await signIn(form)
                XCTAssertTrue(sent.submitted, form)
                XCTAssertEqual(sent.sent, ["POST https://site.test/in"], form)
            }
        }
        for value in ["dialog", "DIALOG"] {
            let sent = try await signIn("<dialog open><form method=\(value)>\(fields)<button id=ok>Sign in</button></form></dialog>")
            XCTAssertTrue(sent.submitted, value)
            XCTAssertEqual(sent.sent, [], value)
        }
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
        for (own, others) in [("メールアドレスでログイン", ["LINEログイン", "Googleで続ける"]), ("Sign in with email", ["GitHub Login", "SSO login"]),
                              ("Sign in to Backlog", ["Create an account", "Continue as guest"]), ("→", []),
                              ("ログオン", ["楽天でログイン", "dアカウントでログイン"]), ("会員IDでログイン", ["PayPayでログイン"]),
                              ("Continue", ["Continue with X", "Sign in with LinkedIn", "Log in with SAML"]),
                              ("次へ進む", ["楽天IDでログイン"]), ("Continue with email", ["Sign in with LinkedIn account"])] {
            let buttons = others.map { "<button id=other>\($0)</button>" }.joined()
            let page = try await signIn("<form method=post action=/in>\(buttons)<input type=password id=pw>\(buttons)<button id=ok>\(own)</button>\(buttons)</form>")
            XCTAssertEqual(page.log, ["click ok", "submit"], own)
        }
        // Without a form: never a button of the header, the footer or another form.
        assertRefused(try await signIn("<header><button id=other>ログイン</button></header><form><button id=news>送信</button></form>"
            + "<div><input type=password id=pw></div><footer><button id=foot>次へ</button></footer>"), .noButton)
        // The footer of the field's own dialog is no page footer.
        let dialog = try await signIn("<div role=dialog><div><input type=password id=pw></div><footer><button id=ok>ログイン</button></footer></div>")
        XCTAssertEqual(dialog.log, ["click ok"])
        let inForm = try await signIn("<form method=post action=/in><button id=other>Sign in with Apple</button><input id=user><input type=password id=pw><button type=button id=eye>show</button><button id=ok>Go</button></form>")
        XCTAssertEqual(inForm.log, ["click ok", "submit"])
    }

    /// A button that only says "Confirm" confirms whatever the page is about (#1348).
    func testNeutralButtonsUnderAnotherMatterAreNotPressed() async throws {
        let form = "<form method=post action=/x><input type=password id=pw><button>確認</button></form>"
        let english = "<form method=post action=/x><input type=password id=pw><button>Continue</button></form>"
        try await assertRefused([
            ("<h1>アカウントを削除</h1>" + form, .otherMatter),
            ("<h2>お支払い</h2>" + form, .otherMatter),
            ("<div role=heading>振込先の変更</div>" + form, .otherMatter),
            ("<h1>Delete your account</h1>" + english, .otherMatter),
            ("<h1>Pay $20.00</h1>" + english, .otherMatter),
            ("<h1>Change your email address</h1>" + english, .otherMatter),
            ("<title>Close account</title>" + english, .otherMatter),
        ])
    }

    /// The words may be in the text around the form, in the form, or only in the page's structure.
    func testAnotherMatterInTheTextAroundTheForm() async throws {
        let fields = "<input type=password id=pw><button>Confirm</button>"
        try await assertRefused([
            ("<main><p>退会すると元に戻せません。</p><form method=post action=/x>\(fields)</form></main>", .otherMatter),
            ("<form method=post action=/x><p>This will de<b>lete</b> your data.</p>\(fields)</form>", .otherMatter),
            ("<form method=post action=/x><span>Hello</span><span>Payment</span><span>Total</span>\(fields)</form>", .otherMatter),
            ("<div style='display:contents'>Transfer to J. Doe</div><form method=post action=/x>\(fields)</form>", .otherMatter),
            ("<form method=post action=/x aria-label='Delete account'>\(fields)</form>", .otherMatter),
            // The dialog says nothing, the page behind it does.
            ("<h1>Delete your account</h1><div role=dialog><p>Enter your password</p>\(fields)</div>", .otherMatter),
            ("<main><h1>Confirm it's you</h1><form method=post action=/x>\(fields)</form></main><aside><h2>Order summary</h2></aside>", .otherMatter),
            ("<p>口座を追加します</p><form method=post action=/x>\(fields)</form>", .otherMatter),
            ("<p>This cannot be undone.</p><form method=post action=/x>\(fields)</form>", .otherMatter),
            // Without a button, and with one that says nothing.
            ("<h1>Delete your account</h1><form method=post action=/x><input type=password id=pw></form>", .otherMatter),
            ("<h1>Delete your account</h1><form method=post action=/x><input type=password id=pw><button>OK</button></form>", .otherMatter),
            // Said only once something was typed.
            ("<h1 id=h>Hello</h1><form method=post action=/x>\(fields)</form><script>pw.addEventListener('input', () => { h.textContent = 'Delete your account' })</script>", .otherMatter),
            // Only the second judge names this one: it must not get the texts from before the typing.
            ("<h1 id=h>Hello</h1><form method=post action=/x>\(fields)</form><script>pw.addEventListener('input', () => { h.textContent = 'Enable two-factor authentication' })</script>", .otherMatter),
        ])
    }

    /// Only what the person can read on a button makes it one that signs in; what else it says must not name another matter.
    func testAButtonsHiddenWordsDoNotMakeItASignIn() async throws {
        func page(_ button: String) -> String { "<h1>Delete your account</h1><form method=post action=/x><input type=password id=pw>\(button)</form>" }
        try await assertRefused(["<button value=login>Confirm</button>", "<button aria-label='Sign in'>Confirm</button>",
                                 "<button title=ログイン>確認</button>"].map { (page($0), .otherMatter) }, beforeAsking: true)
        // Words that sign in to confirm something.
        try await assertRefused(["ログインパスワードを確認", "ログインして確定", "Sign in to confirm", "Confirm login"].map { (page("<button>\($0)</button>"), .otherMatter) },
                                beforeAsking: true)
        try await assertRefused(["ログインを承認する", "Enable two-step login", "2段階ログインを有効にする"].map { (page("<button>\($0)</button>"), .noButton) },
                                beforeAsking: true)
        for button in ["<input type=image value=ログイン width=20 height=20>", "<button value=login><svg width=20 height=20></svg></button>"] {
            let sent = try await signIn("<h1>Welcome</h1><form method=post action=/in><input type=password id=pw>\(button)</form>")
            XCTAssertEqual(sent.sent.count, 1, button)
        }
        // An arrow, an icon drawn as a text: its name is said to the person, and the page is read all the same.
        for button in ["<button aria-label='Sign in'>→</button>", "<button aria-label='Sign in'>arrow_forward</button>", "<button aria-label=ログイン>\u{E5C8}</button>",
                       "<button aria-label='Sign in'>Go</button>", "<button value=login>OK</button>", "<button>→</button>", "<button>ログインパスワードを確認</button>",
                       "<button>Sign in to continue</button>"] {
            let sent = try await signIn("<h1>Welcome</h1><form method=post action=/in><input type=password id=pw>\(button)</form>")
            XCTAssertEqual(sent.sent, ["POST https://site.test/in"], button)
            if button.contains("→") || button.contains("\u{E5C8}") { try await assertRefused([(page(button), .otherMatter)], beforeAsking: true) }
        }
        try await assertRefused([("<form method=post action=/x><input type=password id=pw><button><img alt=Google width=20 height=20></button></form>", .noButton)], beforeAsking: true)
        try await assertRefused(["Disable two-step login", "Revoke sign-in", "2段階ログインを無効にする", "ログイン履歴を消去"]
            .map { (page("<button>\($0)</button>"), .noButton) }
            + [("<form method=post action=/x><input type=password id=pw><button aria-label='Erase all data'>Continue</button></form>", .noButton),
               ("<form method=post action=/x><input type=password id=pw><button><img alt=退会する width=20 height=20></button></form>", .noButton)], beforeAsking: true)
    }

    /// A button whose words are a text beside it.
    func testAButtonNamedByATextBesideIt() async throws {
        func form(_ words: String) -> String {
            "<form method=post action=/in><input type=password id=pw><span><input type=submit value='' aria-labelledby=t><span id=t>\(words)</span></span></form>"
        }
        for words in ["Continue", "次に進む", "Sign in"] {
            let page = await page(form(words))
            let seen = try await page.view.callAsyncJavaScript(BrowserPasswords.signInPreviewScript, arguments: ["origin": "https://site.test"],
                                                               in: nil, contentWorld: Self.world) as? [String: Any]
            XCTAssertEqual(seen?["button"] as? String, words)
            let sent = try await signIn(form(words))
            XCTAssertEqual(sent.sent, ["POST https://site.test/in"], words)
        }
        try await assertRefused([(form("Delete my account"), .noButton), (form("退会する"), .noButton)], beforeAsking: true)
    }

    /// Parts of the field's own form and dialog that were taken for another part of the page.
    func testAnotherMatterInEveryPartOfTheOwnForm() async throws {
        let fields = "<input type=password id=pw><button>Confirm</button>"
        try await assertRefused([
            ("<form method=post action=/x><input type=password id=pw><footer><p>Your account will be deleted.</p><button>Confirm</button></footer></form>", .otherMatter),
            ("<div role=dialog>\(fields)<footer>退会します</footer></div>", .otherMatter),
            ("<form id=f method=post action=/x><p>Delete your account</p><button>Confirm</button></form><input type=email autocomplete=username id=user form=f>", .otherMatter),
            ("<form method=post action=/x><input type=number placeholder=振込金額 value=5>\(fields)</form>", .otherMatter),
            ("<div role=dialog><input placeholder='Type DELETE'>\(fields)</div>", .otherMatter),
            ("<p>Buying 10 shares</p><form method=post action=/x>\(fields)</form>", .otherMatter),
            ("<h1>Buying 10 shares</h1><form method=post action=/x>\(fields)</form>", .otherMatter),
            ("<form method=post action=/x><input type=password id=pw placeholder='削除するにはパスワードを入力'><button>確認</button></form>", .otherMatter),
            ("<form method=post action=/x><input type=password id=pw aria-describedby=d><button>Confirm</button></form><footer id=d>This will delete it</footer>", .otherMatter),
            ("<form action=/edit><h2>送金内容</h2><p>J. Doe</p><button>修正</button></form><form method=post action=/x>\(fields)</form>", .otherMatter),
        ], beforeAsking: true)
    }

    func testMoreWordsForAnotherMatter() async throws {
        let form = "<form method=post action=/x><input type=password id=pw><button>Continue</button></form>"
        try await assertRefused(["Send $500 to J. Doe", "Send money", "Sending 0.5 BTC", "Turn off two-factor authentication", "Turn two-step login off", "Sell 10 shares",
                                 "Unlink your phone", "Disconnect this device", "Authorize this app", "Approve the request", "発注内容", "売却の確認", "買付の確認",
                                 "口座引き落とし", "引落口座", "口座振替", "通知をオフにする", "アプリとの連携", "アクセスの許可", "Your card will be charged $49", "Your account will be closed", "取引の承認", "データはすべて消えます", "Allow this app access", "Deposit $500", "入札の確認", "5,000円を送る", "払い戻し", "de&shy;lete it", "ｄｅｌｅｔｅ it", "削&#x200B;除"]
            .flatMap { [("<h1>\($0)</h1>" + form, .otherMatter), ("<h1>Welcome</h1><p>\($0)</p>" + form, .otherMatter)] }, beforeAsking: true)
    }

    // MARK: Compared with 0.173.3 (#1373)

    /// The preview script of 0.173.3 as that version had it (from its tag): what it refused stays refused, and its button is the one.
    private static let released = try! String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("SignInFixtures/preview-0.173.3.js"), encoding: .utf8)

    /// The same of d4d5f507 (0.177.0 as it was first tested), without the quick look before the patterns that look back.
    private static let beforeQuickLooks = try! String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("SignInFixtures/preview-0.177.0.js"), encoding: .utf8)

    /// About something else: refused before the person is asked.
    private static let otherMatters = [
        "You will be billed $49", "$49 will be paid from your card", "Your card will be debited", "1,000円を太郎さんに送る", "株を売る", "All your data will be lost",
        "You will lose all your data", "データはすべて失われます", "This app will be granted access to your account", "Give this app access to your account",
        "Two-step login will be turned off", "Enable two-factor authentication", "Turn on two-step login", "2段階認証を有効にする", "2段階認証をオンにする",
        "Create a new access token", "Generate an API key", "APIキーを作成", "Give example.com access to your account", "This app will be granted access to all your data",
        "Allow the example.com calendar to access your data", "Switch on automatic top-up", "Losing access to your files",
    ]

    /// Refused by 0.173.3 already, near a usual sentence.
    private static let refusedBefore = [
        "Send $500 to J. Doe", "Delete your account", "アカウントを削除します", "Pay $20", "支払いの確認", "Your page will be closed", "Your insurance policy will be updated", "Your loan terms will be updated",
        "Your terms will be updated", "Four terms will be updated", "Labour conditions will be updated", "The four conditions will be updated", "Our terms will be updated and $5 will be charged",
        "Open a deposit account", "Security deposit insurance: $12 a month", "Confirm your deposit insurance", "Confirm your deposit</p><p>Insurance: none", "Deposit account: $500", "Your cash session will be closed",
        "The session will be closed and its totals posted", "The POS session will be closed", "Your session will be closed automatically and its totals posted", "Your session will be closed after the count is posted",
        "Your session will be closed due to end of shift", "Cookie（自動振替）を有効にする", "JavaScript（口座の削除）を有効にする", "JavaScript の実行と自動送金を有効にする", "Allow example.com access to your account",
        "Allow example.com to access your data", "Allow cookies access to your account", "Allow JavaScript to access your data", "Switch on cookies and two-step login off", "This gives access to all payment services",
        "PhotoApp gives access to all billing services", "Gives access to every checkout service", "Gives access to all transfer services", "お支払い方法を変更します", "口座を閉じる", "Transfer all funds",
    ]

    /// Usual beside a sign-in. None is refused that 0.173.3 did not refuse (it refuses some of them, which stays so).
    private static let usualSentences = [
        "2段階認証を有効にしている場合は、次の画面でコードを入力します", "2段階認証を有効化済みの方", "二要素認証をオンにしている場合", "保存されていないデータは失われます", "未保存のデータは失われます",
        "Your Example ID allows you to access all Example services.", "Your ID gives you access to every service.", "One ID gives access to all services", "Your Example ID enables you to use all services", "Please enable JavaScript to sign in.",
        "Enable cookies in your browser.", "Turn on JavaScript and cookies.", "Please enable third-party cookies", "Please enable both JavaScript and cookies", "Enable your browser's cookies", "Please enable session cookies",
        "Make sure JavaScript is turned on", "JavaScript must be turned on", "Cookies need to be turned on", "This site works best with cookies turned on", "Caps Lock is turned on", "Caps Lockが有効になっています",
        "Cookie を有効にしてください", "JavaScriptをオンにしてください", "Cookie（クッキー）を有効にしてください", "JavaScriptの設定を有効にしてください", "ブラウザのCookie設定を有効にしてください", "クッキー機能を有効にしてください",
        "ブラウザのJavaScript機能を有効にしてください", "Cookieの受け入れを有効にしてください", "TLS1.2を有効にしてください", "このリンクは24時間有効になります", "有効期限は 10 分です", "通信が失われました", "入力内容が失われます",
        "5,500円送料無料", "3,000円を超えると送料無料", "Our terms will be updated on 1 March", "Your session will be closed after 10 minutes", "Your browser window will be closed automatically",
        "Deposit products are offered by Example Bank, Member FDIC", "Member of the Federal Deposit Insurance Corporation", "If you lose your password, contact us.", "Don't lose access to your account", "It is your turn. Sign in on this device.",
        "Access will be granted after you sign in.", "Switch accounts on this device", "ログイン状態を保持する", "Welcome back. Sign in to continue.", "パスワードを入力してください", "We sent a 6-digit code to your phone",
        "JavaScriptを有効化してください", "Cookieを有効化してください", "アカウントを有効化済みの方はログインしてください", "JavaScriptを必ず有効にしてください", "自動ログインを有効にする", "ポップアップを有効にしてください",
        "セッションが失われました。もう一度ログインしてください", "入力した内容が失われます", "保存していないデータは失われます", "Bluetoothをオンにしてください", "CapsLockをオンにしていないか確認してください", "トークンで生成されたコードを入力してください",
        "物を売るなら、かんたん出品", "2段階認証が有効です。コードを入力してください", "Cookies are off. Turn them on to sign in.", "Turn cookies on in your browser", "Please turn JavaScript on and reload the page", "Make sure Bluetooth is turned on",
        "Caps Lock key is turned on", "Turn to page 3 on your letter", "Two-step verification is turned on. Enter the code", "JavaScript is not available. Please enable it in your browser settings.", "JavaScript is turned off in your browser",
        "Enable first-party cookies", "Please enable pop-ups for this site", "Single sign-on enables staff to use one account", "One login gives access to all your apps", "The student portal gives students access to grades",
        "Never give anyone access to your account", "Don't give anyone access to your account", "Never lose access to your files again", "To avoid losing access to your account, keep your email current", "Your app generates a token every 30 seconds", "Create API keys and manage your projects",
        "Your unsaved data will be lost", "Fees may be paid at the desk", "Your session was lost. Sign in again.", "Stay signed in on this device",
        "Your session has expired. Your data will not be lost.", "Your files won't be lost", "入力したデータは失われません", "保存した写真は失われません。", "データが失われることはありません", "データは失われないのでご安心ください", "データを失うことはありません", "データを失う心配はありません", "Do not share your code or give others access to your account",
        "Do not share your password or give anyone access to your account.", "Don't ever give anyone access to your account", "You will not be billed until your trial ends", "You won't be billed today",
    ]

    /// A "not" counts only for what it belongs to: something else after it is still refused.
    private static let afterANot = [
        "データは失われません。写真は失われます", "データは失われませんが、ファイルは失われます", "Your data will not be lost. Your files will be lost", "Do not share your password. Give Example access to your account",
        "Do not share your password Give Example access to your account", "You will not be billed today. You will be billed on 1 March", "If you did not ask for this, you give Example access to your account",
        "続けるとデータが失われることがあります", "ファイルが失われることはあります", "データを失うことがあります", "データを失う心配があります", "You will not be billed until you press Continue", "You won't be billed until you press Continue", "You will never be billed until you confirm",
        "Do not share your password Sign in or give Example access to your account", "If you do not want to sign in, go back or give Example access to your account",
    ]

    /// Both scripts on the same pages: what 0.173.3 refuses is refused, and what it presses is pressed or refused, never another button.
    func testOnlyAddsToWhatIsRefused() async throws {
        let judge = Self.released.replacingOccurrences(of: "\nreturn { button: label(), place: place() };", with: "")
        XCTAssertNotEqual(judge, Self.released)
        XCTAssertTrue(BrowserPasswords.signInPreviewScript.hasPrefix(judge), "0.173.3's judge is as it was, and comes first")
        XCTAssertTrue(BrowserPasswords.signInScript.hasPrefix(judge), "also where it is sent")
        let buttons = ["<button>Continue</button>", "<button>確認</button>", "<button></button>", "<button>Sign in</button>", "<button>Sign in to continue</button>", "<button aria-label='Sign in'>Accept</button>",
                       "<button aria-label=Go title='Merge accounts'></button>", "<button><svg width=20 height=20><title>Arrow right</title></svg></button>", "<button>Go</button><button type=button>Sign in</button>",
                       "<button aria-label='Sign in'><img alt=key width=20 height=20></button>", "<button><svg width=20 height=20><title>Chevron</title></svg></button><div role=button>Sign in</div>", "<button>Delete</button>",
                       "<button>Continue</button><button>Next</button>", "<input type=submit value=Submit>", "<input type=button value=Cancel title=Cancel><button>Continue</button>", ""]
        let page = await page("")
        let answer = try await page.view.callAsyncJavaScript("""
            const old = async () => { \(Self.released)
            }, now = async () => { \(BrowserPasswords.signInPreviewScript)
            };
            const out = { pages: 0, through: [], button: [], usual: [], refused: 0 };
            const look = async (text, button, usual) => {
              document.body.innerHTML = `<h1>Welcome</h1><p>${text}</p><form method=post action=/in><input type=password>${button}</form>`;
              const a = await old(), b = await now(), page = text + " | " + button;
              out.pages++;
              if (a.problem) { out.refused++; if (!b.problem) out.through.push(page); }
              else if (!b.problem && (a.button !== b.button || a.place !== b.place)) out.button.push(page);
              else if (b.problem && usual) out.usual.push(page);
            };
            for (const button of buttons) {
              for (const text of [...others, ...before]) await look(text, button, false);
              for (const text of usual) await look(text, button, true);
            }
            for (const a of [...others, ...before]) for (const b of usual) {
              await look(a + " " + b, buttons[0], false);
              await look(b + a, buttons[0], false);
              await look(b + "</p><p>" + a, buttons[0], false);
            }
            for (const a of usual) for (const b of usual) await look(a + " " + b, buttons[0], true);
            return out;
            """, arguments: ["origin": "https://site.test", "buttons": buttons, "others": Self.otherMatters, "before": Self.refusedBefore, "usual": Self.usualSentences],
            in: nil, contentWorld: Self.world) as? [String: Any]
        let result = try XCTUnwrap(answer)
        XCTAssertGreaterThan(result["pages"] as? Int ?? 0, 10_000)
        XCTAssertGreaterThan(result["refused"] as? Int ?? 0, 5_000)
        XCTAssertEqual(result["through"] as? [String], [], "refused by 0.173.3, let through now")
        XCTAssertEqual(result["button"] as? [String], [], "another button than 0.173.3's")
        XCTAssertEqual(result["usual"] as? [String], [], "usual sign-ins refused now that 0.173.3 did not refuse")
    }

    /// The quick looks change no answer: the same texts as above in pages of many shapes, looked at by the script without them
    /// and by this one. And by 0.173.3's: nothing it refuses is let through; what is refused in addition is counted.
    func testQuickLooksAnswerTheSame() async throws {
        let page = await page("")
        let answer = try await page.view.callAsyncJavaScript("""
            const then = async () => { \(Self.beforeQuickLooks)
            }, old = async () => { \(Self.released)
            }, now = async () => { \(BrowserPasswords.signInPreviewScript)
            };
            const pw = "<input type=password>", ok = "<button>Continue</button>";
            const shapes = [
              (t) => `<h1>${t}</h1><form method=post action=/in>${pw}${ok}</form>`,
              (t) => `<h1>Welcome</h1><p>${t}</p><form method=post action=/in>${pw}${ok}</form>`,
              (t) => `<h1>Welcome</h1><p>${t}</p><form method=post action=/in>${pw}<button>Sign in</button></form>`,
              (t) => `<form method=post action=/in><fieldset><legend>${t}</legend>${pw}</fieldset>${ok}</form>`,
              (t) => `<form method=post action=/in><label>${t}${pw}</label>${ok}</form>`,
              (t) => `<form method=post action=/in aria-label="${t}">${pw}${ok}</form>`,
              (t) => `<p id=d>${t}</p><form method=post action=/in><input type=password aria-describedby=d>${ok}</form>`,
              (t) => `<p id=d>${t}</p><form method=post action=/in>${pw}<button aria-describedby=d>Continue</button></form>`,
              (t) => `<form method=post action=/in>${pw}<button aria-description="${t}">Continue</button></form>`,
              (t) => `<p>${t}</p><div role=dialog><h2>Welcome</h2><form method=post action=/in>${pw}${ok}</form></div>`,
              (t) => `<div role=dialog><h2>Welcome</h2><p>${t}</p><form method=post action=/in>${pw}${ok}</form></div>`,
              (t) => `<form method=post action=/in>${pw}${ok}</form><footer>${t}</footer>`,
              (t) => `<form method=post action=/in>${pw}${ok}</form><p style="display:none">${t}</p>`,
              (t) => `<form action=/other><h2>${t}</h2><input name=x></form><form method=post action=/in>${pw}${ok}</form>`,
              (t) => `<p>${t}</p><input type=password><button>Continue</button>`,
              (t) => `<p>${t}</p><form method=post action=/in><input name=email autocomplete=username>${pw}${ok}</form>`,
              (t) => `<p>${t}</p><form method=post action=/in><input name=email autocomplete=username><button>Next</button></form>`,
            ];
            // What the older script answers too: #1342 added fields.
            const told = ({ problem, button, place }) => JSON.stringify({ problem, button, place });
            const out = { pages: 0, refused: 0, different: [], through: [], added: {}, addedPages: 0 };
            for (const title of ["", "Delete your account", "Enable two-factor authentication"]) for (const [i, shape] of shapes.entries()) for (const text of texts) {
              document.title = title;
              document.body.innerHTML = shape(text);
              const a = told(await then()), b = told(await now());
              out.pages++;
              if (a.includes("problem")) out.refused++;
              if (a !== b) out.different.push(`${title} | ${i} | ${text}: ${a} ${b}`);
              const before = JSON.stringify(await old()).includes("problem"), refused = b.includes("problem");
              if (before && !refused) out.through.push(`${title} | ${i} | ${text}`);
              if (!before && refused) { out.addedPages++; out.added[title ? "title: " + title : text] = (out.added[title ? "title: " + title : text] || 0) + 1; }
            }
            return out;
            """, arguments: ["origin": "https://site.test", "texts": Self.otherMatters + Self.refusedBefore + Self.usualSentences + Self.afterANot],
            in: nil, contentWorld: Self.world) as? [String: Any]
        let result = try XCTUnwrap(answer), pages = result["pages"] as? Int ?? 0, refused = result["refused"] as? Int ?? 0
        print("quick looks: \(pages) pages, \(refused) refused, \(result["addedPages"] ?? 0) of them not by 0.173.3")
        for (text, count) in (result["added"] as? [String: Int] ?? [:]).sorted(by: { $0.key < $1.key }) { print("refused in addition: \(count) × \(text)") }
        XCTAssertGreaterThan(pages, 9_000)
        XCTAssertGreaterThan(refused, 3_000)
        XCTAssertGreaterThan(pages - refused, 1_500)
        XCTAssertEqual(result["different"] as? [String], [])
        XCTAssertEqual(result["through"] as? [String], [], "refused by 0.173.3, let through now")
    }

    /// Each pattern of `cmdsNamesMore` that looks back comes after the same pattern without that, so it fits nowhere the first does not.
    func testQuickLooksAreTheSamePatterns() throws {
        /// `pattern` without its `(?<!…)` and `(?<=…)`.
        func withoutLookingBack(_ pattern: String) -> String {
            var out = "", rest = Substring(pattern), depth = 0, inClass = false
            while let c = rest.first {
                if depth == 0, !inClass, rest.hasPrefix("(?<!") || rest.hasPrefix("(?<=") { depth = 1; rest = rest.dropFirst(4); continue }
                let piece = c == "\\" ? rest.prefix(2) : rest.prefix(1)
                if depth == 0 { out += piece }
                switch piece {
                case "[": inClass = true
                case "]": inClass = false
                case "(" where depth > 0 && !inClass: depth += 1
                case ")" where depth > 0 && !inClass: depth -= 1
                default: break
                }
                rest = rest.dropFirst(piece.count)
            }
            return out
        }
        XCTAssertEqual(withoutLookingBack(#"(?<!(not|n['’]t) [^)]{1,8} (?=\w))\ba (?!b)[(]|(?<=x\))c"#), #"\ba (?!b)[(]|c"#)
        let script = BrowserPasswords.signInPreviewScript
        let start = try XCTUnwrap(script.range(of: "const cmdsNamesMore = (text) => {")), end = try XCTUnwrap(script.range(of: "\n};", range: start.upperBound..<script.endIndex))
        let lines = script[start.upperBound..<end.lowerBound].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        /// `return /…/i.test(plain)` or `|| …`, `&& …`: from the first slash to the last.
        func pattern(_ line: String) throws -> String {
            String(line[try XCTUnwrap(line.firstIndex(of: "/"))...(try XCTUnwrap(line.range(of: ".test(plain)", options: .backwards)).lowerBound)].dropLast())
        }
        let back = lines.indices.filter { lines[$0].contains("(?<") }
        XCTAssertEqual(back.count, 4)
        for at in back {
            XCTAssertTrue(lines[at].hasPrefix("&& /"), "\(lines[at].prefix(60))")
            XCTAssertFalse(lines[at - 1].hasPrefix("&&"))
            XCTAssertEqual(try pattern(lines[at - 1]), withoutLookingBack(try pattern(lines[at])))
        }
    }

    /// The page is read twice as often as in 0.173.3: a very long one must still not hold anything up. Both are measured three times, in
    /// turns, and compared by their middle values: on a busy Mac one measurement alone says little.
    func testALongPageIsReadInTime() async throws {
        let page = await page("<h1>Welcome</h1><form method=post action=/in><input type=password id=pw><button id=ok>Continue</button></form><div id=long></div>")
        let times = try await page.view.callAsyncJavaScript("""
            long.innerHTML = Array.from({ length: 20000 }, (_, i) => `<p>Paragraph ${i} of a long page, do not share it or lend it, <b>as they are</b> on some sites.</p>`).join("");
            document.body.getBoundingClientRect();
            const old = async () => { \(Self.released)
            }, now = async () => { \(BrowserPasswords.signInPreviewScript)
            };
            const out = [[], []];
            for (let i = 0; i < 3; i++) for (const [at, look] of [old, now].entries()) {
              const start = performance.now(), answer = await look();
              out[at].push(answer.button === "Continue" ? performance.now() - start : -1);
            }
            return out;
            """, arguments: ["origin": "https://site.test"], in: nil, contentWorld: Self.world) as? [[Double]]
        let all = try XCTUnwrap(times)
        print("long page, 40,000 pieces of text: 0.173.3 \(all[0].map { Int($0) }) ms, now \(all[1].map { Int($0) }) ms")
        XCTAssertEqual(all.map(\.count), [3, 3])
        XCTAssertGreaterThan(all.joined().min() ?? 0, 0, "every look finds the button")
        let (old, now) = (all[0].sorted()[1], all[1].sorted()[1])
        XCTAssertLessThan(now, max(2_500, old * 4), "the app waits 3 seconds for the answer")
    }

    func testMorePagesAboutSomethingElse() async throws {
        let form = "<form method=post action=/x><input type=password id=pw><button>Continue</button></form>"
        try await assertRefused(Self.otherMatters.flatMap { [("<h1>\($0)</h1>" + form, .otherMatter), ("<h1>Welcome</h1><p>\($0)</p>" + form, .otherMatter)] }, beforeAsking: true)
        try await assertRefused(Self.afterANot.map { ("<h1>Welcome</h1><p>\($0)</p>" + form, .otherMatter) }, beforeAsking: true)
        // What the button says of itself beside its text.
        assertRefused(try await signIn("<form method=post action=/in><input type=password id=pw><input type=submit value=Continue aria-description='Deletes your account'></form>"), .otherMatter, "input")
        // Its description as the page's text: what is seen, without links and buttons.
        func described(_ text: String) -> String { "<form method=post action=/in><input type=password id=pw><button aria-describedby='no d'>Continue</button></form><p id=d>\(text)</p>" }
        assertRefused(try await signIn(described("Deletes <b>your account</b>")), .otherMatter)
        for text in ["Not you? <a href=/c>Change account</a>", "Signs you in<span hidden>Deletes your account</span>", "Signs you in <button type=button>Delete account</button>"] {
            let page = try await signIn(described(text))
            XCTAssertNil(page.problem, text)
            XCTAssertEqual(page.sent, ["POST https://site.test/in"], text)
        }
        // Its text says that it signs in: the page is not read for it.
        let signsIn = try await signIn("<h1>Enable two-factor authentication</h1><form method=post action=/in><input type=password id=pw><button>Sign in</button></form>")
        XCTAssertEqual(signsIn.sent, ["POST https://site.test/in"])
    }

    /// A page may become another one while the person is asked, without a load (#1348).
    func testAPageThatBecameAnotherOneIsNotSent() async throws {
        let html = "<form method=post action=/in><input type=password id=pw><button id=ok>Continue</button></form>"
        for change in ["history.pushState(null, '', '/send')", "document.forms[0].action = '/send'", "ok.setAttribute('formaction', '/send')"] {
            let outcome = try await signIn(html, meanwhile: change)
            XCTAssertNil(outcome.previewProblem, change)
            assertRefused(outcome, .notAccepted, change)
            // One that says it signs in does only that.
            let signsIn = try await signIn(html.replacingOccurrences(of: "Continue", with: "Sign in"), meanwhile: change)
            XCTAssertTrue(signsIn.submitted, change)
        }
        // While the password is typed in.
        assertRefused(try await signIn(html + "<script>pw.addEventListener('input', () => { document.forms[0].action = '/send' })</script>"), .notAccepted)
    }

    /// The usual password step, with what such pages have around it.
    func testUsualPasswordStepsStillWork() async throws {
        let form = "<form method=post action=/in><input type=password id=pw><a href=/f>パスワードの再設定・変更</a><button id=ok>確認</button></form>"
        for html in ["<h1>パスワードの確認</h1><p>続行するには、パスワードを入力してください。</p>" + form,
                     "<h1>Confirm your password</h1><p>In order to continue, enter your password.</p>" + form,
                     "<title>ログイン</title><nav>お支払い</nav>" + form + "<footer><h2>お支払いについて</h2><p>Payment methods</p></footer>",
                     "<h1>Welcome back</h1><form method=post action=/n><h3>Subscribe and pay less</h3><input id=mail><button>Submit</button></form>" + form,
                     "<h1>Welcome</h1><p style='display:none'>Delete your account</p>" + form,
                     "<h1>Enter your password</h1><p>We send a 6-digit code to your phone next. Authorized users only.</p>" + form,
                     "<h1>Sign in</h1><p>Switch accounts. Get 20% off.</p>" + form,
                     "<form method=post action=/in><label for=pw>Password <a href=/r>Reset password</a></label><input type=password id=pw aria-describedby=e><button>Continue</button></form><p id=e hidden>Your password must be changed</p>",
                     "<form><h3>Change language</h3><select><option>English</select></form>" + form,
                     "<h1>Sign in</h1>" + form + "<span>Buying for work?</span><a href=/b>Create a free business account</a>",
                     "<h1>サインイン</h1>" + form + "<span>お仕事のための物品購入ですか？</span>"] {
            let page = try await signIn(html)
            XCTAssertNil(page.problem, html)
            XCTAssertEqual(page.sent, ["POST https://site.test/in"], html)
        }
        // A button that says it signs in does only that, whatever the page is about.
        let signsIn = try await signIn("<h1>Sign in to pay</h1><form method=post action=/in><input type=password id=pw><button>Sign in</button></form>")
        XCTAssertEqual(signsIn.sent, ["POST https://site.test/in"])
    }

    /// What the permission sheet names is looked up without touching the page, and nothing else is pressed.
    func testTheButtonNamedToThePersonIsTheOnePressed() async throws {
        let html = "<form method=post action=/in><input id=user autocomplete=username><input type=password id=pw><button id=ok disabled>Continue</button></form>"
        let page = await page(html)
        func look() async throws -> [String: Any]? {
            try await page.view.callAsyncJavaScript(BrowserPasswords.signInPreviewScript, arguments: ["origin": "https://site.test"],
                                                    in: nil, contentWorld: Self.world) as? [String: Any]
        }
        let seen = try await look()
        XCTAssertEqual(seen?["button"] as? String, "Continue")
        XCTAssertNil(seen?["problem"])
        let untouched = try await page.view.callAsyncJavaScript("return [user.value, pw.value, log.length].join('|')", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(untouched as? String, "||0")
        _ = try await page.view.callAsyncJavaScript("ok.disabled = false; ok.textContent = 'Submit'", arguments: [:], in: nil, contentWorld: .page)
        let answer = try await page.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password, "named": "Continue", "seen": seen?["place"] ?? ""], in: nil,
            contentWorld: Self.world) as? [String: Any]
        XCTAssertEqual(answer?["problem"] as? String, "notAccepted")
        XCTAssertEqual(page.sent, [])
        _ = try await page.view.callAsyncJavaScript("document.body.insertAdjacentHTML('afterbegin', '<h1>Delete your account</h1>')", arguments: [:], in: nil, contentWorld: .page)
        let other = try await look()
        XCTAssertEqual(other?["problem"] as? String, "otherMatter")
    }

    /// Emptying the field sends input events: a page that sends its form on one must not find the password in it, nor its GET back.
    func testAPageThatSendsItsFormWhileItIsEmptied() async throws {
        let refused = try await signIn("<form action=/in><input type=password name=password id=pw><input type=hidden name=copy id=copy><button id=ok>Sign in</button></form>"
            + "<script>pw.addEventListener('input', () => { if (pw.value) copy.value = pw.value; else document.forms[0].submit(); })</script>")
        XCTAssertEqual(refused.problem, "notReady")
        XCTAssertEqual(refused.sent, ["POST https://site.test/in"], "never as an address")
        XCTAssertFalse(refused.fields.contains(password))
    }

    /// The same when the password is taken out later: no field may still hold it at the first event.
    func testLeftoversAreTakenOutTogether() async throws {
        let page = await page("<form action=/in><input type=password name=password id=pw><input type=hidden name=copy id=copy></form>"
            + "<script>pw.addEventListener('input', () => { window.held = copy.value })</script>")
        _ = try await page.view.callAsyncJavaScript("pw.value = copy.value = password", arguments: ["password": password], in: nil, contentWorld: .page)
        let left = try await page.view.callAsyncJavaScript(BrowserPasswords.leftoverScript, arguments: ["password": password, "empty": true],
                                                           in: nil, contentWorld: Self.world) as? Bool
        XCTAssertEqual(left, true)
        let held = try await page.view.callAsyncJavaScript("return window.held", arguments: [:], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(held, "")
    }

    func testWordsForThePermissionSheet() {
        XCTAssertEqual(BrowserPasswords.sheetText("  Confirm\n your\u{202E} password\u{0}  "), "Confirm your password")
        XCTAssertEqual(BrowserPasswords.sheetText(String(repeating: "a", count: 200)).count, 80)
        XCTAssertEqual(BrowserPasswords.sheetText(nil), "")
    }

    func testChangingAPasswordIsRefused() async throws {
        try await assertRefused([
            ("<form method=post><input type=password id=pw><input type=password id=n autocomplete=new-password><button id=ok>変更</button></form>", .changePassword),
            ("<form method=post><input type=password id=pw><input type=password id=n><input type=password id=m><button id=ok>Save</button></form>", .changePassword),
            ("<form method=post><input type=password id=n autocomplete=new-password><button id=ok>Create account</button></form>", .changePassword),
        ])
    }

    /// Forms with one password field that are no sign-in.
    func testNewAccountsAndClosingOnesAreNotSent() async throws {
        try await assertRefused(["Create account", "登録する", "アカウントを削除", "退会する", "変更する", "Confirm deletion", "Save", "支払いを確認", "振込を確認",
                                 "購入を確認する", "Confirm payment", "Submit order", "停止を続ける", "Purge and continue", "確認して注文"].map {
            ("<form method=post action=/x><input type=email><input type=password id=pw><button>\($0)</button></form>", .noButton)
        })
    }

    /// A page that draws its field again, with what it was given.
    func testFieldDrawnAgainIsEmptiedToo() async throws {
        assertRefused(try await signIn("<form method=post action=/in id=f><input type=password id=pw><button>Sign in</button></form><script>"
            + "pw.addEventListener('input', () => { const n = document.createElement('input'); n.type = 'password'; n.value = pw.value; pw.replaceWith(n); }, { once: true })"
            + "</script>"), .notAccepted)
    }

    func testDecoyFieldsAndScriptForms() async throws {
        let decoy = try await signIn("<form method=post action=/in><input type=password style='opacity:0'><input type=password style='position:absolute;left:-900px'><input type=password id=pw><button id=ok>Sign in</button></form>")
        XCTAssertEqual(decoy.sent, ["POST https://site.test/in"])
        let script = try await signIn("<form action='javascript:void(0)'><input type=password id=pw><button id=ok>ログイン</button></form>")
        XCTAssertTrue(script.submitted)
        XCTAssertEqual(script.sent, [])
    }

    /// The user name may be outside the part of the page that has the button.
    func testUserNameOutsideTheButtonsPart() async throws {
        let page = try await signIn("<div><input type=email id=user></div><div><input type=password id=pw><button id=ok>ログイン</button></div>")
        XCTAssertEqual(page.values["user"], "me")
    }

    func testPageKeptForBackHoldsNoPassword() async throws {
        let page = await page("<form><input type=password id=pw><button>Sign in</button></form>", takes: true)
        _ = try await page.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password, "named": NSNull(), "seen": ""], in: nil,
            contentWorld: Self.world)
        let left = try await page.view.callAsyncJavaScript("const had = pw.value.length; window.dispatchEvent(new Event('pagehide')); return [had, pw.value.length]",
                                                           arguments: [:], in: nil, contentWorld: .page) as? [Int]
        XCTAssertEqual(left, [password.count, 0])
    }

    /// Taken away while it signs in, drawn again with the password later than cmds waits.
    func testFieldDrawnAgainLaterIsEmptied() async throws {
        let page = await page("<div id=r><input type=password id=pw><button>Sign in</button></div>")
        _ = try await page.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password, "named": NSNull(), "seen": ""], in: nil,
            contentWorld: Self.world)
        let value = try await page.view.callAsyncJavaScript("""
            const v = pw.value, turn = () => new Promise((next) => setTimeout(next, 50));
            r.innerHTML = "…"; await turn();
            r.innerHTML = "<input type=password id=pw>"; pw.value = v; await turn();
            return [v.length, pw.value.length];
            """, arguments: [:], in: nil, contentWorld: .page) as? [Int]
        XCTAssertEqual(value, [password.count, 0])
        // Filled in by the person afterwards, it stays.
        _ = try await page.view.callAsyncJavaScript(BrowserPasswords.fillScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password, "named": NSNull(), "seen": ""], in: nil,
            contentWorld: Self.world)
        let kept = try await page.view.callAsyncJavaScript("r.append('x'); await new Promise((next) => setTimeout(next, 50)); return pw.value.length",
                                                           arguments: [:], in: nil, contentWorld: .page) as? Int
        XCTAssertEqual(kept, password.count)
    }

    /// The offer to save after the person's own new account: a page without a form, two password fields, nothing named.
    func testOfferToSaveKeepsTheUserName() async throws {
        final class Messages: NSObject, WKScriptMessageHandler {
            var bodies: [[String: Any]] = []
            func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
                bodies.append(message.body as? [String: Any] ?? [:])
            }
        }
        let page = Page(), messages = Messages(), world = Self.world
        page.view.configuration.userContentController.add(messages, contentWorld: world, name: BrowserPasswords.handlerName)
        await page.load("<div><input id=a value=me><input type=password id=b value=new><input type=password id=c value=new><button id=ok>登録する</button></div>")
        _ = try await page.view.callAsyncJavaScript(BrowserPasswords.captureScript(trustScripted: true) + "\nok.click(); return true;",
                                                    arguments: [:], in: nil, contentWorld: world)
        try await Task.sleep(for: .milliseconds(100))
        let offer = messages.bodies.first { $0["kind"] as? String == "submit" }
        XCTAssertEqual(offer?["username"] as? String, "me")
    }

    func testClearPasswordWaitsForAFormDrawnAgain() async {
        func clear(_ answers: [Bool?], pages: Int = .max) async -> (BrowserPasswords.PasswordCleared, emptied: Int) {
            var rest = answers, looks = 0, emptied = 0, clock = Date(timeIntervalSince1970: 0)
            let result = await BrowserPasswords.clearPassword(within: 0.5, quiet: 0.2, every: 0, now: { clock += 0.02; return clock },
                                                              samePage: { looks < pages }, look: { empty in
                looks += 1
                if empty { emptied += 1 }
                return rest.count > 1 ? rest.removeFirst() : rest[0]
            })
            return (result, emptied)
        }
        // Gone while it signs in, back after it failed.
        let back = await clear([true, false, false, true])
        XCTAssertEqual(back.0, .emptied)
        XCTAssertEqual(back.emptied, 1)
        let gone = await clear([true, false])
        XCTAssertEqual(gone.0, .movedOn)
        let silent = await clear([nil])
        XCTAssertEqual(silent.0, .unknown)
        XCTAssertEqual(silent.emptied, 1, "asked to empty it all the same")
        let moved = await clear([true], pages: 2)
        XCTAssertEqual(moved.0, .movedOn)
        XCTAssertEqual(moved.emptied, 0)
    }

    func testAnotherSiteIsRefused() async throws {
        let fields = "<input id=user><input type=password id=pw>"
        try await assertRefused([
            ("<form method=post action=https://other.test/x>\(fields)<button id=ok>Sign in</button></form>", .otherSite),
            ("<form method=post action=/in>\(fields)<button id=ok formaction=https://other.test/x>Sign in</button></form>", .otherSite),
            ("<base href=https://other.test/><form method=post action=in>\(fields)<button id=ok>Sign in</button></form>", .otherSite),
        ])
        // A field named "action" hides the form's property.
        assertRefused(try await signIn("<form method=post action=https://other.test/x><input type=hidden name=action value=/in>\(fields)<button id=ok>Sign in</button></form>"), .otherSite)
        // Changed while it is sent.
        assertRefused(try await signIn("<form method=post action=/in>\(fields)<button id=ok>Sign in</button></form>"
            + "<script>document.forms[0].addEventListener('submit', (e) => { e.target.action = 'https://other.test/x'; })</script>"), .otherSite)
    }

    func testUnclearPages() async throws {
        let form = "<form method=post><input type=password><button>Sign in</button></form>"
        try await assertRefused([
            (form + form, .unclear),
            ("<p>Hello</p><button>Sign in</button>", .noForm),
            ("<form method=post><input id=user autocomplete=username readonly value=someone><input type=password id=pw><button>Sign in</button></form>", .otherAccount),
            ("<form method=post><input type=email disabled value=someone@site.test><input type=password id=pw><button>Sign in</button></form>", .otherAccount),
            ("<form method=post><input id=user required><input id=code required><input type=password id=pw><button>Sign in</button></form>", .notAccepted),
        ])
    }

    func testUserNamePageOfATwoStepSignIn() async throws {
        let page = try await signIn("<form method=post action=/next><input name=email id=user autocomplete=webauthn><input type=submit id=ok></form>")
        XCTAssertTrue(page.submitted)
        XCTAssertEqual(page.values["user"], "me")
    }

    func testAnotherOriginIsNotFilled() async throws {
        let page = await page("<form method=post><input type=password id=pw><button>Sign in</button></form>")
        let answer = try await page.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test:8443", "username": "me", "password": password, "named": NSNull(), "seen": ""], in: nil,
            contentWorld: Self.world) as? [String: Any]
        XCTAssertEqual(answer?["problem"] as? String, "wrongSite")
    }

    func testLeftoverPasswordIsTakenOut() async throws {
        let page = await page("<form><input type=password id=pw value='\(password)'><input id=user value=me></form>")
        func left(empty: Bool) async throws -> Bool? {
            try await page.view.callAsyncJavaScript(BrowserPasswords.leftoverScript, arguments: ["password": password, "empty": empty], in: nil,
                                                    contentWorld: Self.world) as? Bool
        }
        let before = try await left(empty: false), emptied = try await left(empty: true), after = try await left(empty: false)
        XCTAssertEqual([before, emptied, after], [true, true, false])
    }

    /// The person's own fill (the key button): sends nothing, and keeps the user name out of a search box.
    func testFillingForThePerson() async throws {
        let page = await page("<input id=search name=q><button id=menu>Menu</button><div><input type=password id=pw><button id=ok>確認して続ける</button></div>")
        _ = try await page.view.callAsyncJavaScript(BrowserPasswords.fillScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password, "named": NSNull(), "seen": ""], in: nil,
            contentWorld: Self.world)
        let state = try await page.view.callAsyncJavaScript("return [search.value, pw.value, log.length].join('|')", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(state as? String, "|\(password)|0")
        XCTAssertEqual(page.sent, [])
    }
}
#endif
