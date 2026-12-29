import CryptoKit
import Foundation

// "Use without asking" (#1342): a person allows cmds, once and with Touch ID, to answer one page that asks for the password again
// ("Confirm your password") with one saved password whenever it is asked to. Decided here, without the app: what an entry holds, which
// request it covers, and when it stops. Nothing here holds or returns a password.

/// One entry of Settings › Browser › Passwords › Confirm Password Without Asking.
public struct StandingSignIn: Codable, Equatable, Identifiable, Sendable {
    /// Between two sign-ins with the same account; the second when cmds could not see whether the last one got through.
    public static let pause: TimeInterval = 600, unsurePause: TimeInterval = 3600
    /// Left out: Amazon asks for the password before it sells, Google often refuses an app's browser.
    static let leftOut = ["amazon", "google"]
    /// So often in a row cmds may send it without seeing whether it got through.
    static let mostUnsure = 3
    /// The most letters of headings that are kept.
    static let mostHeadings = 4000

    public enum State: Codable, Equatable, Sendable {
        case ready
        /// Written before the password is sent. Found later without an end (cmds stopped meanwhile), it counts as failed.
        case trying(since: Date)
        /// Until a person resumes it with Touch ID.
        case stopped(Stop)
    }

    public enum Stop: String, Codable, Sendable, CaseIterable {
        /// Filled in, and the page did not move on: a wrong password, a code, a picture test. A second try could lock the account.
        case failed
        /// cmds ended while it signed in.
        case interrupted
        /// `mostUnsure` times in a row it was not known whether it got through.
        case unsure
    }

    /// Where the page that asked was, once it had come up, and where its form sends the password: paths on the entry's site, without what follows `?` and `#`.
    /// `sendsNames`: the names (not the values, which may be others each time) of what follows `?` where it is sent, sorted.
    public struct Route: Codable, Equatable, Sendable {
        public let page: String, sendsTo: String, sendsNames: [String]
        public init(page: String, sendsTo: String, sendsNames: [String] = []) { (self.page, self.sendsTo, self.sendsNames) = (page, sendsTo, sendsNames) }
    }

    public let id: UUID
    /// The address the person looked at. The only one that is opened.
    public let page: URL
    public let username: String
    /// The login profile's store. It is made from the name the profile was created with, so removing a profile removes its entries too
    /// (`AppController.removeBrowserProfile`): a new one with the old name would get the same.
    public let profile: UUID
    /// By ids that last over a restart (`Workspace.standingSignInID` in the app).
    public let workspaces: Set<String>
    /// Also for a request from outside cmds' terminals. cmds cannot tell who that is.
    public let outsideTerminals: Bool
    /// What the person saw: the page's title, the words of the button (nil: the form has none).
    public let title: String
    public let button: String?
    /// The headings the page showed (none: empty), as they were: what a page is about is told by its words only in Japanese and English, but other
    /// headings are noticed in any language.
    public let headings: [String]
    public let route: Route
    public internal(set) var state = State.ready
    /// The last time a password was sent. Emptied by `resume`.
    public internal(set) var lastSent: Date?
    /// The last time it got through: for the list, and nil until the first time.
    public internal(set) var lastDone: Date?
    /// The last time it was sent and cmds could not see whether it got through.
    public internal(set) var lastUnsure: Date?
    /// How often in a row that was so.
    public internal(set) var unsureInRow = 0
    /// Over everything above, made with the saved password (`sign`).
    public internal(set) var mark = Data()

    #if DEBUG
    /// Tests only: an isolated instance signs in to a made-up site on this Mac, over http.
    public nonisolated(unsafe) static var testsAllowLoopback = false
    #endif

    /// Https, everywhere but in a test.
    public static func isSafe(_ site: PasswordSite) -> Bool {
        #if DEBUG
        if testsAllowLoopback { return true } // `PasswordSite` has http only on this Mac
        #endif
        return site.scheme == "https"
    }

    /// Nil: such a page cannot be allowed. Only https, no fragment or credentials in the address.
    public init?(id: UUID = UUID(), page: URL, username: String, profile: UUID, workspaces: Set<String>, outsideTerminals: Bool = false, title: String, button: String?, headings: [String] = [], route: Route) {
        guard let site = PasswordSite(url: page), Self.isSafe(site), page.user(percentEncoded: true) == nil,
              page.password(percentEncoded: true) == nil, !workspaces.isEmpty, !Self.isLeftOut(site),
              Self.canKeep(headings) else { return nil }
        self.id = id
        self.page = page
        self.username = username
        self.profile = profile
        self.workspaces = workspaces
        self.outsideTerminals = outsideTerminals
        self.title = title
        self.button = button
        self.headings = headings
        self.route = route
    }

    public var site: PasswordSite { PasswordSite(url: page)! } // checked by `init`; a stored one by `list`

    /// Whether a page with these headings can be allowed.
    public static func canKeep(_ headings: [String]) -> Bool { headings.reduce(0) { $0 + $1.count } <= mostHeadings }

    static func isLeftOut(_ site: PasswordSite) -> Bool { site.host.split(separator: ".").dropLast().contains { leftOut.contains(String($0)) } }

    // MARK: The mark

    /// Whoever can write the entry but does not know the password cannot make one that counts; and a changed password ends it.
    private func code(password: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(password.utf8)), salt: Data(id.uuidString.utf8), info: Data("cmds standing sign-in 1".utf8), outputByteCount: 32)
    }

    private var signed: Data? {
        var copy = self
        copy.mark = Data()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        struct Fields: Encodable { let entry: StandingSignIn, workspaces: [String] }
        // A set has no order of its own: it is signed sorted.
        return try? encoder.encode(Fields(entry: copy.withoutWorkspaces, workspaces: workspaces.sorted()))
    }

    private var withoutWorkspaces: StandingSignIn {
        var copy = StandingSignIn(copying: self, workspaces: [])
        copy.state = state
        copy.lastSent = lastSent
        copy.lastDone = lastDone
        copy.lastUnsure = lastUnsure
        copy.unsureInRow = unsureInRow
        return copy
    }

    private init(copying other: StandingSignIn, workspaces: Set<String>) {
        (id, page, username, profile) = (other.id, other.page, other.username, other.profile)
        self.workspaces = workspaces
        (outsideTerminals, title, button, headings, route) = (other.outsideTerminals, other.title, other.button, other.headings, other.route)
    }

    public mutating func sign(password: String) {
        mark = signed.map { Data(HMAC<SHA256>.authenticationCode(for: $0, using: code(password: password))) } ?? Data()
    }

    public func isGenuine(password: String) -> Bool {
        guard StandingSignIn(page: page, username: username, profile: profile, workspaces: workspaces, title: title, button: button, headings: headings, route: route) != nil,
              let signed else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mark, authenticating: signed, using: code(password: password))
    }

    // MARK: A request

    /// A request names a pane, nothing else: never an address or an account.
    public struct Request: Equatable, Sendable {
        public let page: URL?
        /// Nil: the shared data or temporary data, which no entry covers.
        public let profile: UUID?
        /// The browser pane's workspace, by an id that lasts. Nil: nothing was allowed there yet.
        public let workspace: String?
        /// Whether cmds saw itself that a program in a terminal of that workspace asks, whatever the request says.
        public let fromTerminal: Bool

        public init(page: URL?, profile: UUID?, workspace: String?, fromTerminal: Bool) {
            (self.page, self.profile, self.workspace, self.fromTerminal) = (page, profile, workspace, fromTerminal)
        }
    }

    public enum Refusal: Equatable, Sendable {
        /// No entry covers it: the person is asked as before.
        case notAllowed
        /// Several accounts are allowed for the same page.
        case unclear
        case needsPerson(Stop)
        case running
        case tooSoon(until: Date)
    }

    /// The entry for `request`, or why there is none. The site and the profile have to be the pane's: where on the site the pane is matters only
    /// when several pages of it are allowed, as cmds opens the allowed address itself.
    public static func entry(for request: Request, in entries: [StandingSignIn], running: Set<UUID>, now: Date) -> Result<StandingSignIn, RefusalError> {
        guard let site = PasswordSite(url: request.page), let profile = request.profile, let workspace = request.workspace else { return .failure(.init(.notAllowed)) }
        var covering = entries.filter {
            $0.site == site && $0.profile == profile && $0.workspaces.contains(workspace) && (request.fromTerminal || $0.outsideTerminals)
        }
        if covering.count > 1 { covering = covering.filter { $0.isPage(request.page) } }
        guard let entry = covering.first else {
            return .failure(.init(entries.contains { $0.site == site && $0.profile == profile && $0.workspaces.contains(workspace) && (request.fromTerminal || $0.outsideTerminals) } ? .unclear : .notAllowed))
        }
        guard covering.count == 1 else { return .failure(.init(.unclear)) }
        // The site counts its failures by the account, whichever page or profile asks.
        let account = entries.filter { $0.site == site && $0.username == entry.username }
        guard !account.contains(where: { running.contains($0.id) }) else { return .failure(.init(.running)) }
        for state in [entry.state] + account.map(\.state) {
            switch state {
            case .stopped(let why): return .failure(.init(.needsPerson(why)))
            case .trying: return .failure(.init(.needsPerson(.interrupted)))
            case .ready: break
            }
        }
        // A clock set back does not open it for longer than one pause.
        let until = account.compactMap { one in one.lastSent.flatMap { abs(now.timeIntervalSince($0)) < one.ownPause ? $0.addingTimeInterval(one.ownPause) : nil } }
        if let last = until.max() { return .failure(.init(.tooSoon(until: last))) }
        return .success(entry)
    }

    private var ownPause: TimeInterval { lastUnsure.map { unsure in lastDone.map { $0 < unsure } ?? true } == true ? Self.unsurePause : Self.pause }

    /// Whether `url` is the allowed page, without what follows `?` and `#`: a site often notes there where to go afterwards.
    public func isPage(_ url: URL?) -> Bool {
        guard let url, PasswordSite(url: url) == site else { return false }
        return url.path(percentEncoded: true) == page.path(percentEncoded: true)
    }

    /// Whether `url`, where the allowed address led when it was opened again, is that address, also in what follows `?`: a site may have all its pages at one
    /// path (`/index.php?p=home`).
    public func isSameAddress(_ url: URL?) -> Bool { isPage(url) && url?.query(percentEncoded: true) == page.query(percentEncoded: true) }

    /// Whether `words`, as the page has them, are those of the button the person saw (`button`: as it was shown). Nil: the form has none.
    public func isButton(_ words: String?) -> Bool { words.map { BrowserPasswords.sheetText($0) } == button }

    /// The stored entries. One that cannot be read (of a later version, or no page of a site) is left out: it allows nothing, and the others stay usable.
    public static func list(from data: Data) -> [StandingSignIn] {
        struct Lenient: Decodable {
            let entry: StandingSignIn?
            init(from decoder: Decoder) throws { entry = try? StandingSignIn(from: decoder) }
        }
        return ((try? JSONDecoder().decode([Lenient].self, from: data)) ?? []).compactMap(\.entry).filter { PasswordSite(url: $0.page) != nil }
    }

    public struct RefusalError: Error, Equatable { public let reason: Refusal; init(_ reason: Refusal) { self.reason = reason } }

    /// What cmds sees on its own page, from the answer of `BrowserPasswords.signInPreviewScript`, and whether the page shows a password field at all.
    public enum Seen: Equatable, Sendable {
        /// The page asks for the password alone, and sends it to its own site. The words of its button as the page has them, nil: it has none.
        case confirms(button: String?, headings: [String], place: String)
        /// A user name is asked for too: the login itself has ended.
        case signIn
        /// Something cmds does not fill in without a person.
        case other(BrowserPasswords.SignInProblem)
        /// No such form, or not yet.
        case nothing
    }

    public static func seen(_ answer: [String: Any], hasPassword: Bool, on site: PasswordSite) -> Seen {
        if let problem = (answer["problem"] as? String).flatMap(BrowserPasswords.SignInProblem.init) {
            return problem == .noForm || (problem == .noButton && !hasPassword) ? .nothing : .other(problem)
        }
        guard answer["hasPassword"] as? Bool == true, answer["hasUser"] as? Bool == false else { return .signIn }
        let place = answer["place"] as? String ?? ""
        guard destination(ofPlace: place) == site else { return .other(.otherSite) }
        guard let headings = answer["headings"] as? [String] else { return .other(.notAccepted) }
        return .confirms(button: answer["button"] as? String, headings: headings, place: place)
    }

    /// Where the form of a page sends the password, from the `place` of the preview: the button's destination, else the form's, else the page.
    /// Nil: it cannot be told, or passwords are not sent there.
    static func destination(ofPlace place: String) -> PasswordSite? { addresses(ofPlace: place).flatMap { PasswordSite(url: $0.sendsTo) } }

    private static func addresses(ofPlace place: String) -> (page: URL, sendsTo: URL)? {
        guard let parts = (try? JSONSerialization.jsonObject(with: Data(place.utf8))) as? [Any], parts.count == 3, let page = parts[0] as? String else { return nil }
        // A script's address stays on the page.
        let target = [parts[2], parts[1]].compactMap { $0 as? String }.first { !$0.isEmpty }
        guard let from = URL(string: page), let to = URL(string: target.map { $0.lowercased().hasPrefix("javascript:") ? page : $0 } ?? page) else { return nil }
        return (from, to)
    }

    public static func route(ofPlace place: String) -> Route? {
        func path(_ url: URL) -> String { url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true) }
        func names(_ url: URL) -> [String] { (url.query(percentEncoded: true) ?? "").split(separator: "&").map { String($0.prefix { $0 != "=" }) }.sorted() }
        return addresses(ofPlace: place).map { Route(page: path($0.page), sendsTo: path($0.sendsTo), sendsNames: names($0.sendsTo)) }
    }

    /// The page's address for the question, without what follows `#`.
    public static func address(ofPlace place: String) -> URL? { addresses(ofPlace: place).flatMap { URL(string: String($0.page.absoluteString.prefix { $0 != "#" })) } }

    /// Whether a page without a password field says that there were too many tries: it asks for nothing then, and yet nothing got through. The words are the
    /// site's: each part of the pattern has a fixed length, so that no text takes long.
    public static func saysTooMany(_ text: String) -> Bool {
        text.range(of: #"too many (\w{1,20}[ -]){0,3}(attempts|tries|requests|log-?ins|sign-?ins)|(account|log-?in|sign-?in)[^.]{0,20} (locked|blocked|suspended)\b(?! (users|accounts))|(have|has) been locked out|temporarily (locked|blocked|suspended)|(回数|試行|リクエスト)[^。]{0,12}(多すぎ|超えま|超えた|上限に達)|一時的に[^。]{0,12}(ロック|制限|停止)(され|しま|して)|(アカウント|ログイン)[^。]{0,8}ロック(され|しま|中)"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Cookies

    /// Whether a cookie for `domain` belongs to the page's site: only these go to cmds' own page and back.
    public func covers(cookieDomain domain: String) -> Bool {
        SessionCookieCopy.Site.name(of: site.host) == SessionCookieCopy.Site.name(of: domain)
    }

    /// `give`: the cookies to give to the profile afterwards: new ones, and those with another value or end. Not one with the password in it: agents
    /// read the profile's cookies. Nor one the profile has got another of meanwhile (`now`): a pane signed in or out there. `guarded` is nil when no
    /// password was filled in. `isAll`: false when one the site gave out is kept back, so the profile may not have what was confirmed.
    public func changed(_ after: [HTTPCookie], since before: [HTTPCookie], now: [HTTPCookie], unless guarded: SignInGuard?) -> (give: [HTTPCookie], isAll: Bool) {
        func key(_ cookie: HTTPCookie) -> [String] { [cookie.name, cookie.domain, cookie.path] }
        let known = Dictionary(before.map { (key($0), $0) }, uniquingKeysWith: { $1 }), there = Dictionary(now.map { (key($0), $0) }, uniquingKeysWith: { $1 })
        // Signed out meanwhile, or the site's data deleted: nothing of the old session comes back.
        guard before.allSatisfy({ there[key($0)] != nil || $0.expiresDate.map { $0 <= Date() } == true }) else { return ([], false) }
        let new = after.filter { cookie in
            guard covers(cookieDomain: cookie.domain) else { return false }
            guard let old = known[key(cookie)] else { return true }
            return !SessionCookieCopy.isSame(old, cookie) || old.expiresDate != cookie.expiresDate
        }
        let give = new.filter { cookie in
            guard guarded?.holdsPassword(cookie) != true else { return false }
            guard let old = known[key(cookie)] else { return there[key(cookie)] == nil }
            return there[key(cookie)].map { SessionCookieCopy.isSame(old, $0) } == true
        }
        // One the profile has got with the same value meanwhile is not missing there.
        let isAll = new.allSatisfy { cookie in give.contains { $0 === cookie } || there[key(cookie)].map { SessionCookieCopy.isSame(cookie, $0) } == true }
        return (give, isAll)
    }

    // MARK: Its course

    /// Before the password is filled in; stored before anything else happens.
    public mutating func begin(at now: Date) { state = .trying(since: now); lastSent = now }
    public mutating func succeed(at now: Date) { state = .ready; lastDone = now; unsureInRow = 0 }
    /// It was sent, and cmds could not see whether it got through.
    public mutating func leaveOpen(at now: Date) {
        lastUnsure = now
        unsureInRow += 1
        state = unsureInRow < Self.mostUnsure ? .ready : .stopped(.unsure)
    }
    /// Nothing was filled in after all.
    public mutating func takeBack() { state = .ready; lastSent = nil }
    public mutating func stop(_ why: Stop) { state = .stopped(why) }
    /// By a person, with Touch ID.
    public mutating func resume() { state = .ready; lastSent = nil; unsureInRow = 0 }
}
