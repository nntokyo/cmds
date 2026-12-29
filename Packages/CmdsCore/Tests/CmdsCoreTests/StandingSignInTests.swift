import XCTest
@testable import CmdsCore

/// "Use without asking" (#1342), with made-up sites and values.
final class StandingSignInTests: XCTestCase {
    private let profile = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
    private let route = StandingSignIn.Route(page: "/confirm", sendsTo: "/check")
    private let site = PasswordSite(url: URL(string: "https://site.test/"))!

    private func entry(_ page: String = "https://site.test/confirm", user: String = "me", outside: Bool = false) -> StandingSignIn? {
        URL(string: page).flatMap { StandingSignIn(page: $0, username: user, profile: profile, workspaces: ["w1", "w2"], outsideTerminals: outside, title: "Confirm your password", button: "Confirm", route: route) }
    }

    private func answer(_ entries: [StandingSignIn], page: String? = "https://site.test/account", profile: UUID?? = nil, workspace: String? = "w1", terminal: Bool = true, running: Set<UUID> = [], at: Date? = nil) -> StandingSignIn.Refusal? {
        let request = StandingSignIn.Request(page: page.flatMap(URL.init), profile: profile ?? self.profile, workspace: workspace, fromTerminal: terminal)
        switch StandingSignIn.entry(for: request, in: entries, running: running, now: at ?? now) {
        case .success: return nil
        case .failure(let error): return error.reason
        }
    }

    func testWhatCanBeAllowed() {
        XCTAssertNotNil(entry())
        for page in ["http://site.test/login", "http://localhost:3000/", "https://me@site.test/", "https://me:x@site.test/", "file:///login", "https://www.amazon.co.jp/ap/signin", "https://accounts.google.com/"] {
            XCTAssertNil(entry(page), page)
        }
        XCTAssertNil(StandingSignIn(page: URL(string: "https://site.test/")!, username: "me", profile: profile, workspaces: [], title: "", button: nil, route: route), "for no workspace")
    }

    func testOnlyTheSameSiteProfileAndWorkspace() throws {
        let one = try XCTUnwrap(entry())
        XCTAssertNil(answer([one]))
        for page in [nil, "http://site.test/", "https://site.test:8443/", "https://www.site.test/", "https://site.test.evil.test/", "about:blank"] { XCTAssertEqual(answer([one], page: page), .notAllowed, page ?? "none") }
        XCTAssertEqual(answer([one], profile: .some(UUID())), .notAllowed)
        XCTAssertEqual(answer([one], profile: .some(nil)), .notAllowed, "the shared or temporary data")
        XCTAssertEqual(answer([one], workspace: "w3"), .notAllowed)
        XCTAssertEqual(answer([one], workspace: nil), .notAllowed, "a workspace nothing was allowed in")
        XCTAssertEqual(answer([one], terminal: false), .notAllowed)
        XCTAssertNil(answer([try XCTUnwrap(entry(outside: true))], terminal: false))
        let other = try XCTUnwrap(entry(user: "other")), elsewhere = try XCTUnwrap(entry("https://site.test/payout"))
        for page in ["https://site.test/account", "https://site.test/confirm"] { XCTAssertEqual(answer([one, other], page: page), .unclear) }
        XCTAssertEqual(answer([one, elsewhere]), .unclear)
        XCTAssertNil(answer([one, elsewhere], page: "https://site.test/confirm?next=%2Fpayout#top"), "the page the pane is on")
        XCTAssertEqual(answer([]), .notAllowed)
    }

    func testOneFailureStopsItUntilAPersonResumes() throws {
        var one = try XCTUnwrap(entry())
        one.begin(at: now)
        XCTAssertEqual(answer([one], running: [one.id]), .running)
        XCTAssertEqual(answer([one], at: now + 9999), .needsPerson(.interrupted), "cmds ended while it signed in")
        for why in StandingSignIn.Stop.allCases {
            one.stop(why)
            XCTAssertEqual(answer([one], at: now + 1_000_000), .needsPerson(why))
        }
        one.stop(.interrupted)
        // The site counts by the account: neither another page of it nor another profile tries again.
        let elsewhere = try XCTUnwrap(entry("https://site.test/payout"))
        let inOtherProfile = try XCTUnwrap(StandingSignIn(page: one.page, username: "me", profile: UUID(), workspaces: ["w1"], title: "", button: nil, route: route))
        XCTAssertEqual(answer([elsewhere, one], page: "https://site.test/payout"), .needsPerson(.interrupted))
        XCTAssertEqual(answer([one, inOtherProfile], profile: inOtherProfile.profile), .needsPerson(.interrupted))
        XCTAssertEqual(answer([one, inOtherProfile], profile: inOtherProfile.profile, running: [one.id]), .running)
        one.resume()
        XCTAssertNil(answer([one]))
        XCTAssertNil(answer([one, inOtherProfile], profile: inOtherProfile.profile))
    }

    func testWhenNothingWasFilledInItMayTryAgain() throws {
        var one = try XCTUnwrap(entry())
        one.begin(at: now)
        one.takeBack()
        XCTAssertNil(answer([one]))
        XCTAssertNil(one.lastDone)
    }

    func testOnceInTenMinutes() throws {
        var one = try XCTUnwrap(entry())
        one.begin(at: now)
        one.succeed(at: now + 2)
        XCTAssertEqual(one.lastDone, now + 2)
        XCTAssertEqual(answer([one], at: now + 599), .tooSoon(until: now + 600))
        XCTAssertNil(answer([one], at: now + 600))
        XCTAssertNil(answer([one], at: now - 86_400), "a clock set back does not close it for a day")
        // The site counts by the account: another page of it does not get a turn of its own.
        let elsewhere = try XCTUnwrap(entry("https://site.test/payout"))
        XCTAssertEqual(answer([one, elsewhere], page: "https://site.test/payout", at: now + 599), .tooSoon(until: now + 600))
        XCTAssertNil(answer([one, try XCTUnwrap(entry("https://site.test/payout", user: "other"))], page: "https://site.test/payout", at: now + 599))
    }

    func testLongerWhenItIsNotKnownWhetherItGotThrough() throws {
        var one = try XCTUnwrap(entry())
        one.begin(at: now)
        one.leaveOpen(at: now + 2)
        XCTAssertNil(one.lastDone)
        XCTAssertEqual(one.lastUnsure, now + 2)
        XCTAssertEqual(answer([one], at: now + 3599), .tooSoon(until: now + 3600))
        XCTAssertNil(answer([one], at: now + 3600))
        let other = try XCTUnwrap(entry("https://site.test/payout"))
        XCTAssertEqual(answer([other, one], page: "https://site.test/payout", at: now + 3599), .tooSoon(until: now + 3600), "by the account")
        one.begin(at: now + 3600)
        one.succeed(at: now + 3602)
        XCTAssertEqual(answer([one], at: now + 4199), .tooSoon(until: now + 4200))
        XCTAssertNil(answer([one], at: now + 4200), "it got through since")
    }

    func testWhereItAsksAndSends() {
        func route(_ place: String) -> StandingSignIn.Route? { StandingSignIn.route(ofPlace: place) }
        XCTAssertEqual(route(#"["https://site.test/confirm?next=%2Fa#x","https://site.test/check?t=1",null]"#), route(#"["https://site.test/confirm?next=%2Fb","https://site.test/check?t=2",null]"#))
        XCTAssertEqual(route(#"["https://site.test/confirm?next=1","https://site.test/check",null]"#), .init(page: "/confirm", sendsTo: "/check"))
        XCTAssertEqual(route(#"["https://site.test/confirm",null,null]"#), .init(page: "/confirm", sendsTo: "/confirm"))
        XCTAssertEqual(route(#"["https://site.test/confirm","https://site.test/check","https://site.test/delete"]"#), .init(page: "/confirm", sendsTo: "/delete"), "the button's own")
        XCTAssertEqual(route(#"["https://site.test","javascript:go()",null]"#), .init(page: "/", sendsTo: "/"))
        XCTAssertNil(route(""))
        XCTAssertEqual(StandingSignIn.address(ofPlace: #"["https://site.test/confirm?next=1#x",null,null]"#)?.absoluteString, "https://site.test/confirm?next=1")
    }

    /// What follows `?` where the password is sent may be what is done with it: its names count, its values may be others each time.
    func testTheNamesOfWhatFollowsWhereItIsSent() {
        func route(_ to: String) -> StandingSignIn.Route? { StandingSignIn.route(ofPlace: #"["https://site.test/confirm","https://site.test/check\#(to)",null]"#) }
        XCTAssertEqual(route("?token=1&lang=en")?.sendsNames, ["lang", "token"])
        XCTAssertEqual(route("?token=1&lang=en"), route("?lang=ja&token=2#x"), "the same names in any order")
        for other in ["", "?token=1", "?token=1&lang=en&delete=1", "?token=1&lang=en&delete", "?token=1&lang=en&lang=ja", "?token=1&Lang=en"] { XCTAssertNotEqual(route("?token=1&lang=en"), route(other), other) }
        XCTAssertEqual(route(""), .init(page: "/confirm", sendsTo: "/check"))
    }

    /// A site may have all its pages at one path: another part after `?` is another page when the address is opened again.
    func testTheAddressOpenedAgain() throws {
        let one = try XCTUnwrap(entry("https://site.test/index.php?p=confirm"))
        XCTAssertTrue(one.isSameAddress(URL(string: "https://site.test/index.php?p=confirm#top")))
        for other in ["https://site.test/index.php?p=home", "https://site.test/index.php", "https://site.test/index.php?p=confirm&x=1", "https://site.test/other?p=confirm", "https://www.site.test/index.php?p=confirm"] {
            XCTAssertFalse(one.isSameAddress(URL(string: other)), other)
        }
        XCTAssertFalse(one.isSameAddress(nil))
        XCTAssertTrue(one.isPage(URL(string: "https://site.test/index.php?p=home")), "which entry is meant is told by the path, as before")
        XCTAssertTrue(try XCTUnwrap(entry()).isSameAddress(URL(string: "https://site.test/confirm")))
    }

    func testThreeInARowThatAreNotKnownStopIt() throws {
        var one = try XCTUnwrap(entry())
        func unsure() { one.begin(at: now); one.leaveOpen(at: now) }
        unsure(); unsure()
        XCTAssertEqual(one.state, .ready)
        one.begin(at: now); one.succeed(at: now)
        unsure(); unsure()
        XCTAssertEqual(one.state, .ready, "one that got through starts the count anew")
        one.begin(at: now); one.takeBack()
        XCTAssertEqual(one.state, .ready, "nothing was sent")
        unsure()
        XCTAssertEqual(answer([one], at: now + 1_000_000), .needsPerson(.unsure))
        one.resume()
        XCTAssertNil(answer([one]))
        unsure(); unsure()
        XCTAssertEqual(one.state, .ready, "a person starts it anew too")
    }

    func testTooLongHeadingsCannotBeAllowed() {
        func entry(_ headings: [String]) -> StandingSignIn? {
            StandingSignIn(page: URL(string: "https://site.test/confirm")!, username: "me", profile: profile, workspaces: ["w1"], title: "", button: nil, headings: headings, route: route)
        }
        XCTAssertNotNil(entry([String(repeating: "a", count: 2000), String(repeating: "b", count: 2000)]))
        XCTAssertNil(entry([String(repeating: "a", count: 2000), String(repeating: "b", count: 2001)]))
    }

    func testTooManyTries() {
        for text in ["Too many attempts. Try again later.", "Too many failed login attempts", "Too many sign-in attempts", "Your account has been locked", "Your account has been locked out", "Your account is locked out due to failed attempts", "You have been locked out", "回数が多すぎます。しばらくしてからお試しください", "試行回数の上限に達しました", "アカウントを一時的にロックしました"] { XCTAssertTrue(StandingSignIn.saysTooMany(text), text) }
        for text in ["", "Payout settings", "The door is locked", "Two-factor is on", "支払いの回数：3 回", "アカウントの設定", "アカウントのロック設定", "ログイン画面のロックを解除", "This user has been blocked", "ログイン試行回数の上限を決める"] { XCTAssertFalse(StandingSignIn.saysTooMany(text), text) }
        // The site chooses the text: 4,000 characters of it at most, and never long to look at.
        let clock = ContinuousClock()
        for unit in ["a", "あ", "a ", "too many ", "too many a-", "account ", "一時的に", "回数", "アカウント"] {
            let text = String(("too many " + String(repeating: unit, count: 4000)).prefix(4000))
            XCTAssertLessThan(clock.measure { XCTAssertFalse(StandingSignIn.saysTooMany(text), unit) }, .milliseconds(200), unit)
        }
    }

    func testAForgedOrChangedEntryDoesNotCount() throws {
        var one = try XCTUnwrap(entry())
        XCTAssertFalse(one.isGenuine(password: "made-up"), "without a mark")
        one.sign(password: "made-up")
        XCTAssertTrue(one.isGenuine(password: "made-up"))
        XCTAssertFalse(one.isGenuine(password: "changed"), "another password ends it")
        // As it is stored, any number of times: a set has no order of its own.
        let encoded = try JSONEncoder().encode(one)
        for _ in 0..<20 { XCTAssertTrue(try JSONDecoder().decode(StandingSignIn.self, from: encoded).isGenuine(password: "made-up")) }
        let ids = (0..<40).map { "w\($0)" }, marks = try [0, 100, 1000, 10_000].map { room in
            var roomy = Set<String>(minimumCapacity: room)
            for id in room == 100 ? ids.reversed() : ids { roomy.insert(id) }
            var many = try XCTUnwrap(StandingSignIn(id: one.id, page: one.page, username: "me", profile: profile, workspaces: roomy, title: "", button: nil, route: route))
            many.sign(password: "made-up")
            return many.mark
        }
        XCTAssertEqual(Set(marks).count, 1)
        // Every field counts.
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let changes: [String: Any] = ["id": UUID().uuidString, "page": "https://site.test/other", "username": "you", "profile": UUID().uuidString, "workspaces": ["w1", "w2", "w3"],
                                      "outsideTerminals": true, "title": "x", "button": "x", "lastSent": 5.0, "lastDone": 5.0, "lastUnsure": 5.0, "unsureInRow": 1, "headings": ["Konto löschen"],
                                      "route": ["page": "/confirm", "sendsTo": "/check", "sendsNames": ["do"]]]
        XCTAssertEqual(Set(stored.keys).subtracting(changes.keys), ["state", "mark"])
        for (key, value) in changes {
            var changed = stored
            changed[key] = value
            let entry = try JSONDecoder().decode(StandingSignIn.self, from: JSONSerialization.data(withJSONObject: changed))
            XCTAssertFalse(entry.isGenuine(password: "made-up"), key)
        }
        var stopped = one
        stopped.stop(.failed)
        XCTAssertFalse(stopped.isGenuine(password: "made-up"), "the state counts too")
    }

    func testOnlyTheSitesOwnCookiesComeBack() throws {
        func cookie(_ name: String, _ value: String, _ domain: String, days: Double? = nil) throws -> HTTPCookie {
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: "/"]
            if let days { properties[.expires] = now + days * 86_400 }
            return try XCTUnwrap(HTTPCookie(properties: properties))
        }
        let one = try XCTUnwrap(entry()), guarded = SignInGuard(site: site, password: "made-up secret")
        func changed(_ after: [HTTPCookie], since before: [HTTPCookie], now: [HTTPCookie], unless guarded: SignInGuard?) -> [HTTPCookie] { one.changed(after, since: before, now: now, unless: guarded).give }
        let before = [try cookie("a", "1", ".site.test"), try cookie("b", "1", "site.test", days: 1)]
        let after = [before[0], try cookie("b", "1", "site.test", days: 2), try cookie("c", "1", "www.site.test"), try cookie("d", "1", ".other.test"), try cookie("e", "1", "ads.test"),
                     try cookie("f", "made-up%20secret", ".site.test"), try cookie("g", "x=made-up secret", ".site.test"), try cookie("h", "made-up", ".site.test")]
        XCTAssertEqual(changed(after, since: before, now: before, unless: guarded).map(\.name), ["b", "c", "h"], "not one with the password in it")
        XCTAssertEqual(changed(after, since: before, now: before, unless: nil).map(\.name), ["b", "c", "f", "g", "h"], "nothing was filled in")
        let meanwhile = [before[0], try cookie("b", "9", "site.test", days: 1), try cookie("c", "9", "www.site.test")]
        XCTAssertEqual(changed(after, since: before, now: meanwhile, unless: guarded).map(\.name), ["h"], "a pane signed in there meanwhile")
        XCTAssertEqual(changed(after, since: before, now: [], unless: guarded), [], "or out")
        XCTAssertEqual(changed(after, since: before, now: Array(before.dropFirst()), unless: guarded), [], "or one of its cookies was deleted")
        // Whether the profile has all of it.
        func isAll(_ after: [HTTPCookie], now: [HTTPCookie], unless guarded: SignInGuard?) -> Bool { one.changed(after, since: before, now: now, unless: guarded).isAll }
        XCTAssertTrue(isAll(before, now: before, unless: guarded), "nothing new")
        XCTAssertTrue(isAll(Array(after.prefix(5)), now: before, unless: guarded), "another site's cookie does not count")
        XCTAssertFalse(isAll(after, now: before, unless: guarded), "one with the password")
        XCTAssertFalse(isAll(Array(after.prefix(5)), now: meanwhile, unless: guarded), "a pane signed in there meanwhile")
        XCTAssertFalse(isAll(before, now: [], unless: guarded), "or out")
        XCTAssertTrue(isAll([before[0], before[1], after[2]], now: before + [after[2]], unless: guarded), "the profile got the same one meanwhile")
        // One that ran out meanwhile is no sign-out, but its new one is not given either: the profile has none to compare it with.
        let ranOut = [before[0], try cookie("b", "1", "site.test", days: -10_000)], renewed = [before[0], try cookie("b", "2", "site.test", days: 2), try cookie("c", "1", "www.site.test")]
        let given = one.changed(renewed, since: ranOut, now: [before[0]], unless: guarded)
        XCTAssertEqual(given.give.map(\.name), ["c"], "a new one still is, so this was not taken for a sign-out")
        XCTAssertFalse(given.isAll)
    }

    func testTheButtonAsThePageHasIt() throws {
        let one = try XCTUnwrap(entry())
        XCTAssertTrue(one.isButton("Confirm"))
        XCTAssertTrue(one.isButton("\u{E001} Confirm"), "an icon font's character is not shown")
        for other in [nil, "", "Confirm payment"] { XCTAssertFalse(one.isButton(other)) }
        let long = String(repeating: "word ", count: 40), none = try XCTUnwrap(StandingSignIn(page: one.page, username: "me", profile: profile, workspaces: ["w1"], title: "", button: nil, route: route))
        let shown = try XCTUnwrap(StandingSignIn(page: one.page, username: "me", profile: profile, workspaces: ["w1"], title: "", button: BrowserPasswords.sheetText(long), route: route))
        XCTAssertTrue(shown.isButton(long))
        XCTAssertTrue(none.isButton(nil))
        XCTAssertFalse(none.isButton(""))
    }

    func testAStoredEntryOfALaterVersionDoesNotCloseTheList() throws {
        let one = try XCTUnwrap(entry()), good = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(one)) as? [String: Any])
        func list(_ all: [Any]) throws -> [StandingSignIn] { StandingSignIn.list(from: try JSONSerialization.data(withJSONObject: all)) }
        XCTAssertEqual(try list([good]), [one])
        XCTAssertEqual(try list([good.merging(["state": ["paused": ["until": 5]]]) { $1 }, good, 7, good.merging(["page": "ftp://site.test/"]) { $1 }, good.merging(["page": "about:blank"]) { $1 }]), [one])
        XCTAssertEqual(StandingSignIn.list(from: Data("{}".utf8)), [])
    }

    func testDestination() {
        func origin(_ parts: String) -> String? { StandingSignIn.destination(ofPlace: parts)?.origin }
        XCTAssertEqual(origin(#"["https://site.test/login",null,null]"#), "https://site.test")
        XCTAssertEqual(origin(#"["https://site.test/login","https://id.other.test/in",null]"#), "https://id.other.test")
        XCTAssertEqual(origin(#"["https://site.test/login","https://id.other.test/in","https://site.test/b"]"#), "https://site.test")
        XCTAssertEqual(origin(#"["https://site.test/login","javascript:void(0)",null]"#), "https://site.test")
        for bad in ["", "[]", #"["https://site.test/","http://site.test/in",null]"#, #"["https://site.test/","mailto:a",null]"#] { XCTAssertNil(origin(bad), bad) }
    }

    func testWhatTheOwnPageShows() {
        func seen(_ answer: [String: Any], password: Bool = true) -> StandingSignIn.Seen { StandingSignIn.seen(answer, hasPassword: password, on: site) }
        let place = #"["https://site.test/confirm",null,null]"#, form: [String: Any] = ["button": "Confirm", "headings": ["Confirm your password"], "place": place, "hasUser": false, "hasPassword": true], headings = ["Confirm your password"]
        XCTAssertEqual(seen(form), .confirms(button: "Confirm", headings: headings, place: place))
        XCTAssertEqual(seen(form.merging(["headings": [String]()]) { $1 }), .confirms(button: "Confirm", headings: [], place: place), "none is noted as none")
        XCTAssertEqual(seen(form.filter { $0.key != "headings" }), .other(.notAccepted), "not looked at is not none")
        XCTAssertEqual(seen(form.merging(["button": NSNull()]) { $1 }), .confirms(button: nil, headings: headings, place: place))
        XCTAssertEqual(seen(form.merging(["button": "\u{E001} Confirm"]) { $1 }), .confirms(button: "\u{E001} Confirm", headings: headings, place: place), "as the page has it: the script compares it")
        XCTAssertEqual(seen(form.merging(["hasUser": true]) { $1 }), .signIn)
        XCTAssertEqual(seen(form.merging(["hasUser": true, "hasPassword": false]) { $1 }, password: false), .signIn, "the user name comes first")
        XCTAssertEqual(seen(["button": "Confirm", "place": place]), .signIn, "an answer without the fields")
        XCTAssertEqual(seen(form.merging(["hasPassword": false]) { $1 }, password: false), .signIn, "no password field")
        for to in ["https://id.other.test/in", "http://site.test/in", "https://site.test:8443/"] {
            XCTAssertEqual(seen(form.merging(["place": #"["https://site.test/confirm","\#(to)",null]"#]) { $1 }), .other(.otherSite), to)
        }
        XCTAssertEqual(seen(["problem": "noForm"], password: false), .nothing)
        XCTAssertEqual(seen(["problem": "noButton"], password: false), .nothing, "a settings page with a mail address")
        XCTAssertEqual(seen(["problem": "noButton"]), .other(.noButton))
        for problem in [BrowserPasswords.SignInProblem.otherMatter, .changePassword, .unclear] { XCTAssertEqual(seen(["problem": problem.rawValue]), .other(problem)) }
    }

    func testADialogWithThePasswordInIt() {
        let long = SignInGuard(site: site, password: "made-up secret"), short = SignInGuard(site: site, password: "tiny1")
        for text in ["Is made-up secret right?", "made-up secret", "made-up%20secret"] { XCTAssertTrue(long.hidden(text), text) }
        for text in ["Is tiny1 right?", "tiny1", "Password: “tiny1”", "パスワード「tiny1」でよいですか"] { XCTAssertTrue(short.hidden(text), text) }
        for text in ["", "Leave the page?", "Is made-up right?", "tiny12"] { XCTAssertFalse(long.hidden(text) || short.hidden(text), text) }
    }
}
