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
    private func signIn(_ html: String, takes: Bool = false, meanwhile: String? = nil) async throws -> Outcome {
        let page = await page(html, takes: takes)
        // As the app does: the button the person is shown first.
        let seen = try await page.view.callAsyncJavaScript(BrowserPasswords.signInPreviewScript, arguments: ["origin": "https://site.test"],
                                                           in: nil, contentWorld: Self.world) as? [String: Any]
        if let meanwhile { _ = try await page.view.callAsyncJavaScript(meanwhile, arguments: [:], in: nil, contentWorld: .page) }
        let answer = try await page.view.callAsyncJavaScript(BrowserPasswords.signInScript,
            arguments: ["origin": "https://site.test", "username": "me", "password": password, "named": seen?["button"] ?? NSNull(),
                        "seen": seen?["place"] ?? ""], in: nil,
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
