import CryptoKit
import Foundation

/// The copy of browser panes' undated cookies that carries sign-ins over a restart of cmds (#1314). WebKit forgets a
/// cookie without a date when cmds ends, and many sites keep their sign-in in one. The copy is written once while cmds
/// quits and used at most once, at the next launch: file and key are deleted before a cookie is put back, so an old copy
/// can never bring back a sign-in the person has ended since.
///
/// The file: a line with the format, a line with the header (JSON), then the cookies, encrypted (AES-GCM) with a key made
/// for this copy alone. Both lines are authenticated with the cookies.
public struct SessionCookieCopy: Equatable, Sendable {
    /// Why the copy may be used at the next launch.
    public enum Reason: String, Codable, Sendable {
        /// A new version of cmds replaces this one now: only that version uses it, within the hour.
        case update
        /// The person chose to keep sign-ins whenever cmds quits (Settings › Browser).
        case quit
    }

    /// The longest cmds waits for the copy while it quits. An update has more time, also when the person keeps sign-ins at every
    /// quit (#1392): on a very busy Mac (load 546) it once took 15 s, 12 of them for the key in the Keychain. Usually it is a tenth of a second.
    /// A logout or shutdown is not held up as long.
    public static func longestWait(installsUpdate: Bool, atLogout: Bool) -> TimeInterval {
        installsUpdate ? (atLogout ? 8 : 20) : 3
    }

    /// Before the copy, when macOS' administrator dialog came first (#1463): it stops cmds' main thread, and what pages asked for meanwhile goes out
    /// when it closes. A sign-in renewed then is to be in the copy: in trials it was with 1 s, and never without.
    public static let pauseAfterDialog: TimeInterval = 1

    public struct Header: Codable, Equatable, Sendable {
        /// Names the copy; its key is kept under it.
        public let id: UUID
        public let reason: Reason
        /// The build that wrote it (`CFBundleVersion`).
        public let build: String
        public let created: Date

        public init(id: UUID = UUID(), reason: Reason, build: String, created: Date = Date()) {
            (self.id, self.reason, self.build, self.created) = (id, reason, build, created)
        }
    }

    /// Which cookie it is, whatever its value.
    public struct Identity: Hashable, Codable, Sendable {
        /// The data store of a login profile; nil: the shared data.
        public let store: UUID?
        public let name: String
        public let domain: String
        public let path: String

        public init(store: UUID?, name: String, domain: String, path: String) {
            (self.store, self.name, self.domain, self.path) = (store, name, domain, path)
        }

        /// The site it belongs to, in its store.
        var site: Site { Site(store: store, name: Site.name(of: domain)) }
    }

    /// The hosts that may share one sign-in, in one store. A sign-in is often several cookies on several hosts of a site, so a
    /// site's cookies are kept together or not at all: with only some of them the site can take the person for signed in and
    /// still show nothing, and not even offer to sign in again (#1338).
    struct Site: Hashable {
        let store: UUID?
        let name: String

        /// Endings under which names are registered. One that is missing here only makes more hosts count as one site; a wrong
        /// one would tear a site apart.
        private static let longEndings: Set<String> = [
            "ac.jp", "co.jp", "ed.jp", "go.jp", "gr.jp", "lg.jp", "ne.jp", "or.jp", "ac.uk", "co.uk", "gov.uk", "org.uk",
            "com.au", "net.au", "org.au", "co.nz", "co.kr", "or.kr", "com.br", "com.cn", "com.hk", "com.mx", "com.sg", "com.tr", "com.tw",
            "co.id", "co.il", "co.in", "co.th", "co.za",
        ]

        static func name(of domain: String) -> String {
            let host = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let labels = host.split(separator: ".")
            if labels.last == "localhost" { return "localhost" }
            // An address in numbers is a host of its own.
            guard labels.count > 2, !host.contains(":"), labels.last?.allSatisfy(\.isNumber) == false else { return host }
            return labels.suffix(longEndings.contains(labels.suffix(2).joined(separator: ".")) ? 3 : 2).joined(separator: ".")
        }
    }

    public struct Cookie: Codable, Equatable, Sendable {
        public let identity: Identity
        /// When a copy first held it with this value. It stays the same from copy to copy, so no value is kept without an end.
        public let firstKept: Date
        /// `HTTPCookie.properties` as a property list.
        public let properties: Data

        public init(identity: Identity, firstKept: Date, properties: Data) {
            (self.identity, self.firstKept, self.properties) = (identity, firstKept, properties)
        }

        /// The cookie to put back. Nil: it cannot be made again, or would live on by itself.
        public var httpCookie: HTTPCookie? { SessionCookieCopy.cookie(from: properties).flatMap { $0.isSessionOnly ? $0 : nil } }
    }

    /// What is remembered of a cookie put back at launch: since when it is kept, and which value it had then, as a digest (#1349).
    public struct Kept: Sendable {
        let since: Date
        let value: SHA256Digest?

        public init(_ cookie: Cookie) {
            since = cookie.firstKept
            value = SessionCookieCopy.valueDigest(cookie.properties)
        }

        /// Since when the cookie counts as kept, now that it is `properties`; nil: from now on, it has another value.
        /// One whose value cannot be read keeps its time.
        func since(now properties: Data?) -> Date? {
            guard let value, let properties, let current = SessionCookieCopy.valueDigest(properties) else { return since }
            return current == value ? since : nil
        }
    }

    private static func valueDigest(_ properties: Data) -> SHA256Digest? {
        cookie(from: properties).map { SHA256.hash(data: Data($0.value.utf8)) }
    }

    public enum Refusal: Error, Equatable {
        case notACopy
        /// Another key, or a file that was changed.
        case notAuthentic
        case tooOld
        case fromTheFuture
        /// Written for an update, but the same build runs again.
        case notUpdated
        /// Written because the person had chosen so, and no longer does.
        case notChosen
    }

    public static let updateLimit: TimeInterval = 60 * 60
    public static let quitLimit: TimeInterval = 3 * 24 * 60 * 60
    /// How long one cookie may live on in copies.
    public static let cookieLimit: TimeInterval = 7 * 24 * 60 * 60
    /// A clock set back a little between the two launches.
    static let clockTolerance: TimeInterval = 60
    /// More than any set of sign-ins needs; a larger file is not read.
    public static let maximumSize = 8 * 1024 * 1024
    private static let format = Data("cmds session cookies 1\n".utf8)

    public let header: Header
    public let cookies: [Cookie]

    /// The undated cookies among a store's `cookies`, whether they have `Secure` or not (#1338): WebKit forgets just these when
    /// cmds ends. Without `properties`: one that would not come back as it was.
    public static func found(in cookies: [HTTPCookie], store: UUID?) -> [(identity: Identity, properties: Data?)] {
        cookies.filter(\.isSessionOnly).map {
            (Identity(store: store, name: $0.name, domain: $0.domain, path: $0.path), properties(of: $0))
        }
    }

    /// `cookie` as a property list, if the same cookie can be made of it again: no protection may get lost.
    private static func properties(of cookie: HTTPCookie) -> Data? {
        let plain = Dictionary(uniqueKeysWithValues: (cookie.properties ?? [:]).map { ($0.key.rawValue, $0.value) })
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plain, format: .binary, options: 0),
              let again = Self.cookie(from: data), isSame(again, cookie) else { return nil }
        return data
    }

    static func isSame(_ one: HTTPCookie, _ other: HTTPCookie) -> Bool {
        one.name == other.name && one.value == other.value && one.domain == other.domain && one.path == other.path
            && one.isSessionOnly == other.isSessionOnly && one.isSecure == other.isSecure && one.isHTTPOnly == other.isHTTPOnly
            && one.sameSitePolicy == other.sameSitePolicy && one.portList == other.portList && partition(one) == partition(other)
    }

    private static func cookie(from data: Data) -> HTTPCookie? {
        guard let plain = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return HTTPCookie(properties: Dictionary(uniqueKeysWithValues: plain.map { (HTTPCookiePropertyKey($0.key), $0.value) }))
    }

    /// The site whose pages a partitioned cookie is kept for: the embedding one. WebKit gives it, and takes it back (tried on
    /// macOS 27.4 only).
    private static func partition(_ cookie: HTTPCookie) -> String? {
        cookie.properties?.first { $0.key.rawValue.localizedCaseInsensitiveContains("partition") }.map { "\($0.key.rawValue)=\($0.value)" }
    }

    /// `found`: every undated cookie; without `properties`, one that would not come back as it was. `earlier`: the cookies put
    /// back at this launch. One with another value since is a new one (#1349): signing in again starts its time anew. A site with a
    /// cookie that cannot be kept, or kept too long, is left out whole.
    public init(header: Header, found: [(identity: Identity, properties: Data?)], earlier: [Identity: [Kept]]) {
        self.header = header
        cookies = Dictionary(grouping: found, by: \.identity.site).values.flatMap { site -> [Cookie] in
            let kept = site.compactMap { cookie in
                cookie.properties.map { properties in
                    // Several with one identity: the parts of a partitioned cookie. The oldest with this value counts.
                    let since = (earlier[cookie.identity] ?? []).compactMap { $0.since(now: properties) }.min() ?? header.created
                    return Cookie(identity: cookie.identity, firstKept: min(since, header.created), properties: properties)
                }
            }
            // Each has its own time, so that the oldest one ends the site only as long as it is there.
            guard kept.allSatisfy({ header.created.timeIntervalSince($0.firstKept) < Self.cookieLimit }) else { return [] }
            return kept.count == site.count ? kept : []
        }
    }

    public static func siteCount(_ identities: [Identity]) -> Int { Set(identities.map(\.site)).count }

    /// `cookies` site by site, to put each site back whole.
    public static func bySite(_ cookies: [Cookie]) -> [[Cookie]] {
        Array(Dictionary(grouping: cookies, by: \.identity.site).values)
    }

    /// Cookies as another version kept them (tests).
    init(header: Header, kept: [Cookie]) { (self.header, cookies) = (header, kept) }

    /// The file's bytes.
    public func sealed(with key: SymmetricKey) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let front = Self.format + (try encoder.encode(header)) + Data("\n".utf8)
        guard let box = try AES.GCM.seal(try encoder.encode(cookies), using: key, authenticating: front).combined else {
            throw Refusal.notACopy
        }
        return front + box
    }

    /// The header alone, not authenticated: which key the file needs.
    public static func header(of file: Data) throws -> Header { try split(file).header }

    /// Decrypts `file`.
    public init(file: Data, key: SymmetricKey) throws {
        let parts = try Self.split(file)
        do {
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: parts.box), using: key, authenticating: parts.front)
            header = parts.header
            cookies = try JSONDecoder().decode([Cookie].self, from: plain)
        } catch {
            throw Refusal.notAuthentic
        }
    }

    private static func split(_ file: Data) throws -> (header: Header, front: Data, box: Data) {
        guard file.count <= maximumSize, file.starts(with: format),
              let end = file.dropFirst(format.count).firstIndex(of: UInt8(ascii: "\n")),
              let header = try? JSONDecoder().decode(Header.self, from: file[file.startIndex + format.count..<end]) else {
            throw Refusal.notACopy
        }
        return (header, Data(file[...end]), Data(file[(end + 1)...]))
    }

    /// The cookies to put back now, in the running `build`. `keepsAfterQuit`: the person's choice as it is now.
    public func usable(now: Date = Date(), build: String, keepsAfterQuit: Bool) throws -> [Cookie] {
        let age = now.timeIntervalSince(header.created)
        guard age > -Self.clockTolerance else { throw Refusal.fromTheFuture }
        switch header.reason {
        case .update:
            guard build != header.build else { throw Refusal.notUpdated }
            guard age < Self.updateLimit else { throw Refusal.tooOld }
        case .quit:
            guard keepsAfterQuit else { throw Refusal.notChosen }
            guard age < Self.quitLimit else { throw Refusal.tooOld }
        }
        return Self.bySite(cookies).filter { site in
            site.allSatisfy {
                let kept = now.timeIntervalSince($0.firstKept)
                return kept > -Self.clockTolerance && kept < Self.cookieLimit
            }
        }.flatMap { $0 }
    }
}
