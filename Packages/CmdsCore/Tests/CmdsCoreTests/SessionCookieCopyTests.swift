import CryptoKit
import XCTest
@testable import CmdsCore

final class SessionCookieCopyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let key = SymmetricKey(size: .bits256)

    private func identity(_ name: String, store: UUID? = nil) -> SessionCookieCopy.Identity {
        .init(store: store, name: name, domain: "example.com", path: "/")
    }

    private func copy(_ reason: SessionCookieCopy.Reason = .update, names: [String] = ["sid"], created: Date? = nil,
                      earlier: [SessionCookieCopy.Identity: [SessionCookieCopy.Kept]] = [:]) -> SessionCookieCopy {
        SessionCookieCopy(header: .init(reason: reason, build: "205", created: created ?? start),
                          found: names.map { (identity($0), Data("secret-\($0)".utf8)) }, earlier: earlier)
    }

    private func refusal(_ body: () throws -> some Any) -> SessionCookieCopy.Refusal? {
        do { _ = try body(); return nil } catch { return error as? SessionCookieCopy.Refusal }
    }

    func testAnUpdateWaitsLongerForTheCopyThanAUsualQuit() {
        XCTAssertEqual(SessionCookieCopy.longestWait(installsUpdate: true, atLogout: false), 20)
        XCTAssertEqual(SessionCookieCopy.longestWait(installsUpdate: true, atLogout: true), 8)
        for atLogout in [false, true] { XCTAssertEqual(SessionCookieCopy.longestWait(installsUpdate: false, atLogout: atLogout), 3) }
    }

    func testOpensWithItsKeyAndHidesNamesAndValues() throws {
        let store = UUID()
        let copy = SessionCookieCopy(header: .init(reason: .quit, build: "205", created: start),
                                     found: [(identity("sid", store: store), Data("secret".utf8))], earlier: [:])
        let file = try copy.sealed(with: key)
        XCTAssertEqual(try SessionCookieCopy(file: file, key: key), copy)
        XCTAssertEqual(try SessionCookieCopy.header(of: file), copy.header)
        for text in ["secret", "sid", "example.com", store.uuidString] {
            XCTAssertNil(file.range(of: Data(text.utf8)), "\(text) can be read in the file")
        }
    }

    func testAnotherKeyOrAnyChangedByteIsRefused() throws {
        let file = try copy().sealed(with: key)
        XCTAssertEqual(refusal { try SessionCookieCopy(file: file, key: SymmetricKey(size: .bits256)) }, .notAuthentic)
        for index in file.indices {
            var changed = file
            changed[index] ^= 1
            XCTAssertNotNil(refusal { try SessionCookieCopy(file: changed, key: key) }, "byte \(index)")
        }
        // The header of another copy, such as a later time, cannot be put before these cookies.
        let later = try copy(created: start + 5000).sealed(with: key)
        let laterEnd = try XCTUnwrap(later.range(of: Data("}\n".utf8)))
        let ownEnd = try XCTUnwrap(file.range(of: Data("}\n".utf8)))
        XCTAssertEqual(refusal { try SessionCookieCopy(file: later[..<laterEnd.upperBound] + file[ownEnd.upperBound...], key: key) }, .notAuthentic)
    }

    func testWhatIsNotACopy() {
        for file in [Data(), Data("cmds session cookies 1\n".utf8), Data("cmds session cookies 2\n{}\n".utf8), Data("x".utf8),
                     Data(count: SessionCookieCopy.maximumSize + 1)] {
            XCTAssertEqual(refusal { try SessionCookieCopy(file: file, key: key) }, .notACopy)
        }
    }

    func testAnUpdateCopyIsForAnotherBuildWithinTheHour() throws {
        let copy = copy(.update)
        XCTAssertEqual(try copy.usable(now: start + 5, build: "206", keepsAfterQuit: false).count, 1)
        XCTAssertEqual(try copy.usable(now: start + 3599, build: "204", keepsAfterQuit: false).count, 1)
        XCTAssertEqual(refusal { try copy.usable(now: start + 3600, build: "206", keepsAfterQuit: true) }, .tooOld)
        XCTAssertEqual(refusal { try copy.usable(now: start + 5, build: "205", keepsAfterQuit: true) }, .notUpdated)
        XCTAssertEqual(refusal { try copy.usable(now: start - 61, build: "206", keepsAfterQuit: true) }, .fromTheFuture)
    }

    func testAQuitCopyNeedsTheChoiceStillMade() throws {
        let copy = copy(.quit)
        XCTAssertEqual(try copy.usable(now: start + 5, build: "205", keepsAfterQuit: true).count, 1)
        XCTAssertEqual(refusal { try copy.usable(now: start + 5, build: "205", keepsAfterQuit: false) }, .notChosen)
        XCTAssertEqual(refusal { try copy.usable(now: start + 3 * 86400, build: "205", keepsAfterQuit: true) }, .tooOld)
    }

    /// However often cmds restarts, a cookie is kept for 7 days from the first copy on; another one starts anew.
    func testNoCookieIsKeptWithoutAnEnd() throws {
        var earlier: [SessionCookieCopy.Identity: [SessionCookieCopy.Kept]] = [:]
        var now = start
        for day in 0..<7 {
            now = start + Double(day) * 86400
            let kept = try copy(.quit, created: now, earlier: earlier).usable(now: now + 60, build: "205", keepsAfterQuit: true)
            XCTAssertEqual(kept.map(\.firstKept), [start], "day \(day)")
            earlier = Dictionary(uniqueKeysWithValues: kept.map { ($0.identity, [.init($0)]) })
        }
        now = start + 7 * 86400
        let last = copy(.quit, names: ["sid", "new"], created: now, earlier: earlier)
        XCTAssertEqual(last.cookies, [], "a newer cookie of the site ends with the older one (#1338)")
        XCTAssertEqual(copy(.quit, names: ["sid", "new"], created: now).cookies.count, 2, "signed in again: 7 days anew")
        // Written just before the end, opened after it.
        let late = copy(.quit, created: now - 60, earlier: earlier)
        XCTAssertEqual(late.cookies.count, 1)
        XCTAssertEqual(try late.usable(now: now + 60, build: "205", keepsAfterQuit: true), [])
    }

    private func names(_ found: [(domain: String, name: String, copied: Bool)], store: UUID? = nil) -> Set<String> {
        let copy = SessionCookieCopy(header: .init(reason: .update, build: "205", created: start), found: found.map {
            (.init(store: store, name: $0.name, domain: $0.domain, path: "/"), $0.copied ? Data($0.name.utf8) : nil)
        }, earlier: [:])
        return Set(copy.cookies.map(\.identity.name))
    }

    /// A sign-in of two cookies on two hosts of one site: both come back or neither (#1338).
    func testASiteIsKeptWholeOrNotAtAll() {
        XCTAssertEqual(names([("accounts.example.com", "account", true), ("reports.example.com", "reports", true)]), ["account", "reports"])
        XCTAssertEqual(names([("accounts.example.com", "account", true), ("reports.example.com", "reports", false)]), [])
        XCTAssertEqual(names([(".example.com", "account", true), ("reports.example.com", "reports", false)]), [])
        XCTAssertEqual(names([("a.example.co.jp", "account", true), ("b.example.co.jp", "reports", false)]), [])
        XCTAssertEqual(names([("example.com", "account", false), ("example.org", "other", true)]), ["other"], "another site")
        XCTAssertEqual(names([("a.example.co.jp", "account", false), ("another.co.jp", "other", true)]), ["other"], "another site")
        XCTAssertEqual(names([(".go.fr", "account", true), ("www.go.fr", "reports", false)]), [], "no ending of its country")
        XCTAssertEqual(names([("localhost", "account", true), ("app.localhost", "reports", false)]), [])
        XCTAssertEqual(names([("127.0.0.1", "account", false), ("10.0.0.1", "other", true)]), ["other"], "another address")
    }

    func testEachStoreHasItsOwnSites() {
        let one = SessionCookieCopy.Identity(store: UUID(), name: "sid", domain: "example.com", path: "/"), shared = identity("sid")
        let copy = SessionCookieCopy(header: .init(reason: .update, build: "205", created: start),
                                     found: [(one, nil), (shared, Data("x".utf8))], earlier: [:])
        XCTAssertEqual(copy.cookies.map(\.identity), [shared])
    }

    func testCookiesComeBackSiteBySite() {
        let hosts = ["a.example.com", "example.org", ".example.com", "b.example.com"]
        let copy = SessionCookieCopy(header: .init(reason: .update, build: "205", created: start),
                                     found: hosts.map { (.init(store: nil, name: "sid", domain: $0, path: "/"), Data("x".utf8)) }, earlier: [:])
        XCTAssertEqual(SessionCookieCopy.bySite(copy.cookies).map(\.count).sorted(), [1, 3])
    }

    private func cookie(_ name: String, _ more: [String: Any] = ["Discard": "TRUE"]) throws -> HTTPCookie {
        let all = ["Name": name, "Value": "v-\(name)", "Domain": "example.com", "Path": "/"].merging(more) { $1 }
        return try XCTUnwrap(HTTPCookie(properties: Dictionary(uniqueKeysWithValues: all.map { (HTTPCookiePropertyKey($0.key), $0.value) })))
    }

    private func described(_ cookies: [HTTPCookie]) -> Set<String> {
        Set(cookies.map { "\($0.name)=\($0.value) \($0.domain)\($0.path) secure \($0.isSecure) httpOnly \($0.isHTTPOnly) undated \($0.isSessionOnly) "
            + "\($0.sameSitePolicy?.rawValue ?? "-") \($0.properties?[HTTPCookiePropertyKey("StoragePartition")] ?? "-")" })
    }

    /// The cookies the new version puts back when `before` was in the browser as the old one quit.
    private func afterAnUpdate(_ before: [HTTPCookie]) throws -> [HTTPCookie] {
        let copy = SessionCookieCopy(header: .init(reason: .update, build: "205", created: start),
                                     found: SessionCookieCopy.found(in: before, store: nil), earlier: [:])
        return try SessionCookieCopy(file: copy.sealed(with: key), key: key)
            .usable(now: start + 5, build: "206", keepsAfterQuit: false).compactMap(\.httpCookie)
    }

    /// The bug of #1338: only the cookie with Secure came back.
    func testAPairWithAndWithoutSecureComesBackAsItWas() throws {
        let pair = try [cookie("account", ["Discard": "TRUE", "Secure": "TRUE", "HttpOnly": "TRUE", "SameSite": "lax"]),
                        cookie("reports", ["Discard": "TRUE", "HttpOnly": "TRUE"]), cookie("plain", ["Discard": "TRUE", "SameSite": "strict"])]
        XCTAssertEqual(pair.map(\.isSecure), [true, false, false])
        XCTAssertEqual(try described(afterAnUpdate(pair)), described(pair))
    }

    /// A cookie that lost a protection on the way is not taken for the same one, so its site is left out.
    func testALostProtectionIsNoticed() throws {
        let all: [String: Any] = ["Discard": "TRUE", "Secure": "TRUE", "HttpOnly": "TRUE", "SameSite": "strict"]
        let whole = try cookie("a", all)
        XCTAssertTrue(SessionCookieCopy.isSame(whole, try cookie("a", all)))
        for (name, value) in [("Secure", nil), ("HttpOnly", nil), ("SameSite", nil), ("SameSite", "lax"), ("Domain", ".example.com"),
                              ("Path", "/a"), ("Value", "other")] as [(String, String?)] {
            var other = all
            other[name] = value
            XCTAssertFalse(SessionCookieCopy.isSame(whole, try cookie("a", other)), "\(name) \(value ?? "lost")")
        }
    }

    func testPartitionsComeBack() throws {
        let both = try ["https://example.com", "https://example.org"].map {
            try cookie("p", ["Discard": "TRUE", "Secure": "TRUE", "StoragePartition": $0])
        }
        try XCTSkipIf(both[0].properties?[HTTPCookiePropertyKey("StoragePartition")] == nil, "this macOS has no partitioned cookies")
        XCTAssertEqual(try described(afterAnUpdate(both)), described(both))
    }

    func testDatedCookiesAreLeftToWebKit() throws {
        let dated = try cookie("dated", ["Expires": Date(timeIntervalSinceNow: 86400), "Secure": "TRUE"])
        XCTAssertEqual(SessionCookieCopy.found(in: [dated], store: nil).count, 0)
    }

    /// The copy written on `day` with these values, when the cookies of `before` were put back at the launch before.
    private func copy(day: Double, _ values: [String: String], after before: SessionCookieCopy? = nil) throws -> SessionCookieCopy {
        let cookies = try values.map { name, value in
            try XCTUnwrap(HTTPCookie(properties: [.name: name, .value: value, .domain: "example.com", .path: "/", .discard: "TRUE"]))
        }
        return SessionCookieCopy(header: .init(reason: .quit, build: "205", created: start + day * 86400),
                                 found: SessionCookieCopy.found(in: cookies, store: nil),
                                 earlier: Self.kept(before))
    }

    private static func kept(_ before: SessionCookieCopy?) -> [SessionCookieCopy.Identity: [SessionCookieCopy.Kept]] {
        Dictionary(grouping: before?.cookies ?? [], by: \.identity).mapValues { $0.map { .init($0) } }
    }

    /// Signing in again gives the cookie another value: its 7 days start anew (#1349).
    func testASignInRenewedStartsItsTimeAnew() throws {
        let first = try copy(day: 0, ["sid": "a"])
        let renewed = try copy(day: 6, ["sid": "b"], after: first)
        XCTAssertEqual(try copy(day: 8, ["sid": "b"], after: renewed).cookies.map(\.firstKept), [start + 6 * 86400])
        XCTAssertEqual(try copy(day: 13, ["sid": "b"], after: renewed).cookies, [], "7 days after it was renewed")
        XCTAssertEqual(try copy(day: 7, ["sid": "a"], after: try copy(day: 6, ["sid": "a"], after: first)).cookies, [], "never changed")
    }

    /// With only some cookies renewed, the oldest value still ends the whole site, and only while it is there (#1338, #1349).
    func testASiteEndsWithItsOldestValue() throws {
        let first = try copy(day: 0, ["sid": "a", "seen": "x"])
        let renewed = try copy(day: 6, ["sid": "b", "seen": "x"], after: first)
        XCTAssertEqual(renewed.cookies.count, 2)
        XCTAssertEqual(try copy(day: 7, ["sid": "b", "seen": "x"], after: renewed).cookies, [])
        XCTAssertEqual(try copy(day: 7, ["sid": "b"], after: renewed).cookies.map(\.firstKept), [start + 6 * 86400], "the old one is gone")
        XCTAssertEqual(try copy(day: 7, ["sid": "b", "seen": "y"], after: renewed).cookies.count, 2, "all renewed")
    }

    /// A partitioned cookie is there once for each embedding site, with one name: each value has its own time.
    func testEachPartOfACookieEndsWithItsOwnValue() throws {
        func copy(day: Double, _ values: [String], after before: SessionCookieCopy? = nil) throws -> SessionCookieCopy {
            SessionCookieCopy(header: .init(reason: .quit, build: "205", created: start + day * 86400),
                              found: SessionCookieCopy.found(in: try values.map { try cookie("p", ["Discard": "TRUE", "Value": $0]) }, store: nil),
                              earlier: Self.kept(before))
        }
        for order in [["a", "b"], ["b", "a"]] {
            let first = try copy(day: 0, order)
            let changed = try copy(day: 4, order.map { $0 == "b" ? "b2" : $0 }, after: first)
            XCTAssertEqual(changed.cookies.count, 2)
            XCTAssertEqual(try copy(day: 7, order.map { $0 == "b" ? "b3" : $0 }, after: changed).cookies, [], "the one that never changed ends the site")
        }
    }

    /// A clock set back: no time lies after the copy itself.
    func testNoTimeIsLaterThanTheCopy() throws {
        let first = try copy(day: 1, ["sid": "a"])
        XCTAssertEqual(try copy(day: 0.5, ["sid": "a"], after: first).cookies.map(\.firstKept), [start + 0.5 * 86400])
    }

    /// A copy an older version wrote, with a time for each cookie: a site still ends as a whole.
    func testAnOlderCopyEndsSiteBySite() throws {
        let old = SessionCookieCopy(header: .init(reason: .quit, build: "211", created: start), kept: [
            .init(identity: identity("old"), firstKept: start - 7 * 86400 + 10, properties: Data("x".utf8)),
            .init(identity: identity("new"), firstKept: start, properties: Data("x".utf8)),
        ])
        XCTAssertEqual(try old.usable(now: start + 5, build: "212", keepsAfterQuit: true).count, 2)
        XCTAssertEqual(try old.usable(now: start + 20, build: "212", keepsAfterQuit: true).count, 0)
    }
}
