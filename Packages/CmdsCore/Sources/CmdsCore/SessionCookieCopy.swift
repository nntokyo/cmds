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
    }

    public struct Cookie: Codable, Equatable, Sendable {
        public let identity: Identity
        /// When a copy first held it. It stays the same from copy to copy, so no sign-in is kept without an end.
        public let firstKept: Date
        /// `HTTPCookie.properties` as a property list.
        public let properties: Data

        public init(identity: Identity, firstKept: Date, properties: Data) {
            (self.identity, self.firstKept, self.properties) = (identity, firstKept, properties)
        }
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

    /// `earlier`: when the cookies put back at this launch were first kept. Cookies kept too long are left out.
    public init(header: Header, found: [(identity: Identity, properties: Data)], earlier: [Identity: Date]) {
        self.header = header
        cookies = found.compactMap { cookie in
            let first = min(earlier[cookie.identity] ?? header.created, header.created)
            guard header.created.timeIntervalSince(first) < Self.cookieLimit else { return nil }
            return Cookie(identity: cookie.identity, firstKept: first, properties: cookie.properties)
        }
    }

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
        return cookies.filter {
            let kept = now.timeIntervalSince($0.firstKept)
            return kept > -Self.clockTolerance && kept < Self.cookieLimit
        }
    }

    /// Whether a cookie belongs into a copy: without a date, and only ever sent over https.
    public static func belongs(isSessionOnly: Bool, isSecure: Bool) -> Bool { isSessionOnly && isSecure }
}
