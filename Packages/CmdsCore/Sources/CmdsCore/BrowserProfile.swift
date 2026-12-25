import CryptoKit
import Foundation

/// Login profiles of browser panes (docs/guide/workspaces-and-panes.md "Login profiles"): each named profile keeps its
/// own cookies, storage and sign-ins; panes without one share the default data, as before. Panes of the same profile
/// share its sign-ins, so separate agent sessions can sign in as different users, or share one by naming the same
/// profile.
public enum BrowserProfile {
    /// The longest name accepted.
    public static let maxLength = 64

    /// `raw` checked as a profile name: surrounding spaces dropped; nil for none (the shared default data). Throws for
    /// a name that is too long or has control characters.
    public static func validated(_ raw: String?) throws -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        guard name.count <= maxLength else {
            throw RPCError.invalidParams("a profile name is at most \(maxLength) characters")
        }
        guard !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw RPCError.invalidParams("a profile name cannot have control characters")
        }
        return name
    }

    /// A requested change: `""` is the shared data (nil); anything else must be a valid name (a name of spaces alone
    /// is refused, so a typo never drops a session's sign-ins apart silently).
    public static func change(_ raw: String) throws -> String? {
        guard !raw.isEmpty else { return nil }
        guard let name = try validated(raw) else {
            throw RPCError.invalidParams("a profile name cannot be only spaces; use \"\" for the shared data")
        }
        return name
    }

    /// The identifier of the profile's WebKit data store: a name-based UUID (version 5), so a profile finds its data
    /// again from its name alone, even if the list of profiles is lost.
    public static func identifier(for name: String) -> UUID {
        // RFC 4122 name-based UUID; the namespace is the bytes of "cmds-browser-prf" (never change it: profiles would
        // lose their data).
        let namespace: [UInt8] = [0x63, 0x6d, 0x64, 0x73, 0x2d, 0x62, 0x72, 0x6f, 0x77, 0x73, 0x65, 0x72, 0x2d, 0x70, 0x72, 0x66]
        var bytes = Array(Insecure.SHA1.hash(data: Data(namespace + Array(name.utf8))).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// How a profile is named to people: the name, or "shared" for none.
    public static func label(_ name: String?) -> String { name.map { "\"\($0)\"" } ?? "shared (default)" }

    // MARK: - Temporary data (#1331)

    /// Names that stand for data kept only in memory: never listed, gone when the last pane using it closes, and empty
    /// after a relaunch. A name, so that panes, tabs and the saved session carry it like any profile's.
    public static let temporaryPrefix = "temporary:"

    /// A name nobody uses yet: `temporary:` and 8 hex digits.
    public static func newTemporaryName() -> String {
        temporaryPrefix + String(format: "%08x", UInt32.random(in: .min ... .max))
    }

    public static func isTemporary(_ name: String?) -> Bool {
        guard let name, name.hasPrefix(temporaryPrefix) else { return false }
        let digits = name.dropFirst(temporaryPrefix.count)
        return digits.count == 8 && digits.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// Refuses a temporary name where a profile that is kept is made or renamed.
    public static func checkCanBeKept(_ name: String) throws {
        guard isTemporary(name) else { return }
        throw RPCError.invalidParams("\"\(name)\" stands for temporary data; choose another name for a profile")
    }

    /// What `browser.open` / `browser.profile` ask for: nil: nothing (the pane's own); `.some(nil)`: the shared data; else
    /// a name. `newProfile`: whether an unknown name may make a profile; nil (scripts, clients from before #1331) may,
    /// `false` (agents, `cmds mcp`) gets an error that says what to do instead. It does not list the profiles.
    public static func requested(_ raw: String?, temporary: Bool, newProfile: Bool?,
                                 isKnown: (String) -> Bool) throws -> String?? {
        if temporary {
            guard raw == nil else { throw RPCError.invalidParams("give either profile or temporary, not both") }
            return .some(newTemporaryName())
        }
        guard let raw else { return nil }
        guard let name = try change(raw) else { return .some(nil) }
        guard newProfile != false || isTemporary(name) || isKnown(name) else {
            throw RPCError.invalidParams("there is no login profile \"\(name)\", and none was made. For a check or a page that needs no "
                + "sign-in kept, pass temporary: true instead of profile. To keep sign-ins under this name from now on, pass "
                + "newProfile: true too. If you meant a profile that exists, check its name")
        }
        return .some(name)
    }
}

/// `browser.profile`'s answer: the profile of a browser pane or of the pages a terminal opens, and the known profiles.
public struct BrowserProfileState: Codable, Equatable, Sendable {
    /// The pane asked about.
    public var pane: String
    /// Its profile (nil: the shared default data).
    public var profile: String?
    /// Every profile created so far, sorted.
    public var profiles: [String]
    /// True: nobody set a profile for this terminal, so its pages open in the one its workspace uses, not in the shared
    /// data as a missing `profile` reads (#1331). Absent otherwise, and from older apps.
    public var automatic: Bool?

    public init(pane: String, profile: String?, profiles: [String], automatic: Bool? = nil) {
        self.pane = pane
        self.profile = profile
        self.profiles = profiles
        self.automatic = automatic
    }
}

/// The login profiles and the WebKit data store each one uses (Settings › Browser › Login Profiles…). A profile's store
/// is `BrowserProfile.identifier(for:)` of the name it was created with; renaming keeps the store, so its sign-ins
/// stay. No two names ever share a store: a name whose own identifier is already another profile's store (it was
/// renamed away from that name) gets a new random store, at creation and when the lists are read back, so a profile
/// made with an old name never sees the renamed profile's sign-ins.
public struct BrowserProfileCatalog: Equatable, Sendable {
    public private(set) var stores: [String: UUID]

    /// `map`: every profile's store (`browser-profile-stores.json`, written first and atomically); `names`: the names
    /// in `browser-profiles.json` (what older versions read and write), for names the map lacks (made by an older
    /// version, or a lost map). A store listed twice keeps its first name (sorted); the others get new stores.
    public init(map: [String: UUID] = [:], names: [String] = []) {
        stores = [:]
        var used = Set<UUID>()
        for name in map.keys.sorted() {
            var store = map[name]!
            if used.contains(store) { store = UUID() }
            used.insert(store)
            stores[name] = store
        }
        for name in names.sorted() where stores[name] == nil {
            _ = store(for: name)
        }
    }

    public var names: [String] { stores.keys.sorted() }

    public func contains(_ name: String) -> Bool { stores[name] != nil }

    /// The store of `name`, listing it first when it is new.
    public mutating func store(for name: String) -> UUID {
        if let store = stores[name] { return store }
        var store = BrowserProfile.identifier(for: name)
        if stores.values.contains(store) { store = UUID() }
        stores[name] = store
        return store
    }

    /// Gives the profile `old` the name `new` (validated by the caller), keeping its store.
    public mutating func rename(_ old: String, to new: String) throws {
        guard let store = stores[old] else { throw RPCError.notFound("no profile named \"\(old)\"") }
        guard old != new else { return }
        guard stores[new] == nil else { throw RPCError.invalidParams("a profile named \"\(new)\" already exists") }
        stores[old] = nil
        stores[new] = store
    }

    @discardableResult
    public mutating func remove(_ name: String) -> UUID? { stores.removeValue(forKey: name) }
}
