import XCTest
@testable import CmdsCore

final class SignInGuardTests: XCTestCase {
    private let site = PasswordSite(scheme: "https", host: "site.test", port: nil)!
    private func holds(_ password: String, _ address: String) -> Bool {
        SignInGuard(site: site, password: password).holdsPassword(URL(string: address)!)
    }

    func testThePasswordInAnAddress() {
        let long = "made-up&pass word"
        for address in ["https://site.test/in?user=me&password=made-up%26pass+word", "https://site.test/in?p=made-up%26pass%20word", "https://site.test/in#made-up%26pass%20word",
                        "https://site.test/in#t=made-up%26pass+word", "https://site.test/made-up%26pass%20word/x", "https://site.test/in?made-up%26pass+word",
                        "https://site.test/in?q=x-made-up%26pass+word-y", "https://site.test/in?made-up&pass%20word", "https://other.test/#/a?p=made-up%26pass%20word"] {
            XCTAssertTrue(holds(long, address), address)
        }
        for address in ["https://site.test/in", "https://site.test/in?p=made-up", "https://site.test/in?p=MADE-UP%26pass+word", "https://site.test/made-up/pass/word"] {
            XCTAssertFalse(holds(long, address), address)
        }
        XCTAssertTrue(holds("a+b%c/é", "https://site.test/?p=a%2Bb%25c%2F%C3%A9"))
        XCTAssertTrue(holds("a+b%c/é", "https://site.test/?p=a%2bb%25c%2f%c3%a9"), "small letters in the escapes")
        XCTAssertTrue(holds("パスワード", "https://site.test/?p=%83p%83X%83%8F%81%5B%83h"), "Shift_JIS")
        XCTAssertTrue(holds("パスワード", "https://site.test/?p=%A5%D1%A5%B9%A5%EF%A1%BC%A5%C9"), "EUC-JP")
        XCTAssertTrue(holds("pässwörd1", "https://site.test/?p=p%E4ssw%F6rd1"), "Latin-1")
        XCTAssertFalse(holds("made-up1", "data:text/plain,made-up1"))
    }

    /// Joined to the address by the page as it is, or escaped twice.
    func testAPasswordThatIsNotEscapedOnce() {
        for (password, address) in [("abcd#efgh1", "https://site.test/in?p=abcd#efgh1"), ("ab%20cdef1", "https://site.test/in?p=ab%20cdef1"),
                                    ("abcd/efgh1", "https://site.test/in/abcd/efgh1"), ("abcd?efgh1", "https://site.test/abcd?efgh1"),
                                    ("made&up pass", "https://site.test/sso?next=%2Fin%3Fp%3Dmade%2526up%2520pass"),
                                    ("made&up pass", "https://site.test/sso?next=%2Fgo%3Fto%3D%252Fin%253Fp%253Dmade%252526up%252520pass"),
                                    ("ab%20c def", "https://site.test/in?p=ab%20c%20def")] {
            XCTAssertTrue(holds(password, address), address)
        }
        XCTAssertFalse(holds("abcd#efgh1", "https://site.test/in?p=abcd#efgh2"))
        XCTAssertFalse(holds("%61%62%63", "https://site.test/abcdef"), "3 letters once it is read")
    }

    /// Up to 7 letters: only a part that is the password as a whole.
    func testAShortPasswordIsAUsualWordToo() {
        XCTAssertFalse(holds("login", "https://site.test/login-done?next=/relogin&from=mylogin"))
        XCTAssertTrue(holds("login", "https://site.test/?p=login"))
        XCTAssertTrue(holds("login", "https://site.test/x/login"))
        XCTAssertFalse(holds("1234567", "https://site.test/?p=a1234567"))
        XCTAssertTrue(holds("12345678", "https://site.test/?p=a12345678"))
        XCTAssertFalse(holds("", "https://site.test/?p="))
        XCTAssertTrue(holds("login", "https://site.test/?user=me&p=login&x=1"))
        XCTAssertTrue(holds("login", "https://site.test/?login=1"))
        XCTAssertTrue(holds("login", "https://site.test/#/a?p=login"))
        XCTAssertFalse(holds("日本語", "https://site.test/?q=%E6%97%A5%E6%9C%AC%E8%AA%9E%E3%83%9A"), "3 letters, though 9 bytes")
        XCTAssertFalse(holds("site.test", "https://site.test/in"), "the site's own name")
        XCTAssertTrue(holds("login", "https://me:login@site.test/"))
    }

    /// The page was at `/login` before anything was filled in: no reason to refuse its own path, but a value after `?` or `#` is.
    func testAPasswordThatIsAWordOfThePagesOwnPath() {
        let guardian = SignInGuard(site: site, page: URL(string: "https://site.test/en/login?p=other"), password: "login")
        for address in ["https://site.test/login", "https://site.test/en/login?error=1", "https://other.test/login"] {
            XCTAssertFalse(guardian.holdsPassword(URL(string: address)!), address)
        }
        for address in ["https://site.test/login?p=login", "https://site.test/login#login", "https://me:login@site.test/login"] {
            XCTAssertTrue(guardian.holdsPassword(URL(string: address)!), address)
        }
        let same = SignInGuard(site: site, page: nil, username: "demo", password: "demo")
        XCTAssertFalse(same.holdsPassword(URL(string: "https://site.test/users/demo")!))
        XCTAssertFalse(same.holdsPassword(URL(string: "https://site.test/?user=demo")!), "it is the user name")
        let other = SignInGuard(site: site, page: URL(string: "https://site.test/en/login?p=other"), password: "other")
        XCTAssertTrue(other.holdsPassword(URL(string: "https://site.test/other")!), "only its path")
    }

    /// Words that stood after `?` and `#` before anything was filled in. The same value again is no reason, a new or changed one is.
    func testAPasswordThatIsAWordAfterThePagesOwnPath() {
        for (page, password) in [("http://localhost:8000/admin/login/?next=/admin/", "admin"), ("https://site.test/login?next=/test/", "test"),
                                 ("https://site.test/login?return=/reset-password", "password"), ("https://site.test/app#/in?next=/test/", "test"),
                                 ("https://site.test/login?a=b/c%3Bd&next=/abcd/efgh", "abcd/efgh")] {
            let url = URL(string: page)!, guardian = SignInGuard(site: PasswordSite(url: url)!, page: url, username: "me", password: password)
            XCTAssertFalse(guardian.holdsPassword(url), page)
            XCTAssertFalse(guardian.holdsPassword(URL(string: page.replacingOccurrences(of: "=/", with: "=%2F"))!), page)
            let escaped = password.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            for added in ["p=\(escaped)", "x=/\(password)", escaped] {
                XCTAssertTrue(guardian.holdsPassword(URL(string: page + "&" + added)!), "\(page)&\(added)")
            }
        }
    }

    /// What is left out does not change what separates the rest.
    func testAPasswordWithASeparatorBesideAUsualPair() {
        for password in ["Tr0ub;dor3x", "Tr0ub?dor3x", "Tr0ub&dor3x"] {
            let guardian = SignInGuard(site: site, page: URL(string: "https://site.test/login?next=/home"), username: "me", password: password)
            for address in ["/in?user=me&p=\(password)", "/login?next=/home&p=\(password)", "/in#user=me&p=\(password)", "/in?p=\(password)&user=me"] {
                XCTAssertTrue(guardian.holdsPassword(URL(string: "https://site.test" + address)!), address)
            }
        }
    }

    /// A page that keeps its place after `#`.
    func testAPasswordThatIsAStepAfterTheHash() {
        for prefix in ["#/", "#!/"] {
            let guardian = SignInGuard(site: site, page: URL(string: "https://site.test/app\(prefix)admin/login"), password: "admin")
            XCTAssertFalse(guardian.holdsPassword(URL(string: "https://site.test/app\(prefix)admin/home?a=1")!))
            XCTAssertTrue(guardian.holdsPassword(URL(string: "https://site.test/app\(prefix)admin/home?p=admin")!))
            XCTAssertTrue(guardian.holdsPassword(URL(string: "https://site.test/app#admin")!))
            for end in ["admin/home;p=admin", "admin/home&p=admin", "p=admin", "admin/in&u=me&p=admin;a=1"] {
                XCTAssertTrue(guardian.holdsPassword(URL(string: "https://site.test/app\(prefix)\(end)")!), end)
            }
            XCTAssertTrue(SignInGuard(site: site, password: "admin").holdsPassword(URL(string: "https://site.test/app\(prefix)admin/home")!))
        }
    }

    func testTheUserNameAsAValue() {
        let guardian = SignInGuard(site: site, page: nil, username: "alice2024@x.test", password: "alice2024")
        for address in ["https://site.test/n?login_hint=alice2024@x.test", "https://site.test/n?a=1&u=alice2024%40x.test#alice2024@x.test"] {
            XCTAssertFalse(guardian.holdsPassword(URL(string: address)!), address)
        }
        for address in ["https://site.test/n?login_hint=alice2024@x.test&p=alice2024", "https://site.test/n?u=alice2024@x.test1", "https://site.test/n?alice2024=alice2024@x.test"] {
            XCTAssertTrue(guardian.holdsPassword(URL(string: address)!), address)
        }
    }

    func testRecordsOfThePageThatAreNotKept() {
        let guardian = SignInGuard(site: site, password: "made-up&pass")
        XCTAssertTrue(guardian.hides([nil, "https://site.test/x?p=made-up%26pass"]))
        XCTAssertTrue(guardian.hides(["at https://site.test/x?p=made-up%26pass now"]))
        XCTAssertTrue(guardian.hides(["value made-up&pass"]))
        XCTAssertFalse(guardian.hides(["https://site.test/x", nil, "made up", ""]))
        // Texts and addresses with `://` after a `?` or `#`: they ended the app once.
        for text in ["Did you mean this? See https://react.dev/link", "see #1 at https://a.test/x", "/api/x?u=https://a.test/", "?://", "#://", "://?://"] {
            XCTAssertFalse(guardian.hides([text]), text)
            XCTAssertTrue(guardian.hides([text + "?p=made-up&pass"]), text)
        }
        for address in ["mailto:help@site.test?body=https://site.test/a", "about:blank#https://site.test/", "x:", "https://", "https:///?#", "https://site.test?#&;=%"] {
            guard let url = URL(string: address) else { continue }
            XCTAssertFalse(guardian.holdsPassword(url), address)
        }
        XCTAssertFalse(SignInGuard(site: site, password: "log").hides(["a login page"]), "a short one is within other words")
    }

    func testAFormToAnotherSite() {
        let other = URL(string: "https://other.test/x")!, here = URL(string: "https://site.test/in")!
        var guardian = SignInGuard(site: site, password: "made-up&pass word")
        XCTAssertTrue(guardian.allows(other, method: "GET", isForm: false), "a link")
        XCTAssertTrue(guardian.allows(other, method: "GET", isForm: true), "without the password in it")
        XCTAssertNil(guardian.refusal)
        XCTAssertFalse(guardian.allows(other, method: "post", isForm: true))
        XCTAssertEqual(guardian.refusal, .otherSite)
        // The server passes the sign-in on (302 and 307), until a page has come.
        guardian = SignInGuard(site: site, password: "made-up&pass word")
        XCTAssertTrue(guardian.allows(here, method: "POST", isForm: true))
        XCTAssertTrue(guardian.allows(other, method: "GET", isForm: true))
        XCTAssertTrue(guardian.allows(other, method: "POST", isForm: true))
        XCTAssertNil(guardian.refusal)
        XCTAssertFalse(guardian.allows(other, method: "POST", isForm: true, place: .frame), "only where the form went")
        // A page has come, and hands the sign-in over by itself (SAML, `form_post`).
        guardian = SignInGuard(site: site, password: "made-up&pass word")
        guardian.pageCame()
        XCTAssertTrue(guardian.allows(other, method: "POST", isForm: true))
        XCTAssertFalse(guardian.allows(URL(string: "https://other.test/?p=made-up%26pass+word")!, method: "GET", isForm: false))
        // A search form of the page is no sign-in the server could pass on.
        guardian = SignInGuard(site: site, password: "made-up&pass word")
        XCTAssertTrue(guardian.allows(here, method: "GET", isForm: true))
        XCTAssertFalse(guardian.allows(other, method: "POST", isForm: true))
        for near in ["http://site.test/in", "https://site.test:8443/in", "https://a.site.test/in"] {
            var new = SignInGuard(site: site, password: "made-up&pass word")
            XCTAssertFalse(new.allows(URL(string: near)!, method: "POST", isForm: true), near)
        }
    }

    /// cmds' own page (#1342): the server's 307 passes the password on, also to another host of the same domain.
    func testOnlyTheSiteUntilThePageComes() {
        let here = URL(string: "https://a.site.test/in")!, sibling = URL(string: "https://b.site.test/in")!
        var guardian = SignInGuard(site: PasswordSite(url: here)!, password: "made-up&pass word", onlySite: true)
        XCTAssertTrue(guardian.allows(here, method: "POST", isForm: true))
        XCTAssertTrue(guardian.allows(URL(string: "https://a.site.test/in2")!, method: "POST", isForm: true), "within the site")
        XCTAssertTrue(guardian.allows(sibling, method: "GET", isForm: true), "without the password")
        XCTAssertNil(guardian.refusal)
        XCTAssertFalse(guardian.allows(sibling, method: "POST", isForm: true))
        XCTAssertEqual(guardian.refusal, .otherSite)
        guardian.pageCame()
        XCTAssertTrue(guardian.allows(sibling, method: "POST", isForm: true), "the next page's own")
    }

    func testWhoseFrameItIs() {
        let own = SignInGuard(site: PasswordSite(scheme: "http", host: "::1", port: 8080)!, password: "x")
        func isOther(_ scheme: String, _ host: String, _ port: Int, _ address: String? = nil) -> Bool {
            own.isAnotherSite(scheme: scheme, host: host, port: port, loadedFrom: address.flatMap(URL.init(string:)))
        }
        XCTAssertFalse(isOther("http", "[::1]", 8080), "as WebKit writes it")
        XCTAssertTrue(isOther("http", "[::1]", 8081))
        XCTAssertTrue(isOther("https", "other.test", 0))
        // Sandboxed, without an origin.
        XCTAssertTrue(isOther("", "", 0, "https://other.test/risk"))
        XCTAssertFalse(isOther("", "", 0, "http://[::1]:8080/a"))
        XCTAssertFalse(isOther("", "", 0, "about:srcdoc"))
        XCTAssertFalse(isOther("", "", 0))
    }

    func testTheFirstReasonStaysAndItEnds() {
        let start = Date(timeIntervalSince1970: 0), bad = URL(string: "https://site.test/?p=made-up%26pass+word")!
        var guardian = SignInGuard(site: site, password: "made-up&pass word", now: start)
        XCTAssertFalse(guardian.allows(bad, method: "GET", isForm: false, now: start.addingTimeInterval(59.9)))
        XCTAssertEqual(guardian.refusal, .notReady)
        XCTAssertFalse(guardian.allows(URL(string: "https://other.test/")!, method: "POST", isForm: true, now: start.addingTimeInterval(59.9)))
        XCTAssertEqual(guardian.refusal, .notReady)
        XCTAssertTrue(guardian.allows(bad, method: "GET", isForm: false, now: start.addingTimeInterval(60)))
    }
}
