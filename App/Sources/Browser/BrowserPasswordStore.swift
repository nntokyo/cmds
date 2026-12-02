import CmdsCore
import Foundation
import Security

/// Passwords of browser panes in the login Keychain (#503): one internet password per site and user name, made by cmds
/// and readable by it without asking (the item's access list is cmds'). Visible and removable in Keychain Access
/// ("<site> (cmds)"). Every query is limited to cmds' items — creator code `cmds` and the security domain of this
/// support folder (`namespace`: the release, Debug builds and each isolated test instance apart) — and runs with the
/// Keychain's dialogs off, so another app's item for the same site is never read and no Keychain dialog ever shows.
/// Nothing here logs a password; callers keep a read password only as long as the fill takes.
enum BrowserPasswordStore {
    /// `'cmds'`.
    static let creator: UInt32 = 0x636D_6473

    /// The security domain of the items: `cmds` (release), `cmds-dev` (Debug), `cmds-test.<suite hash>` (isolated).
    static let namespace: String = {
        if let dir = CmdsEnv.supportDirectoryOverride() {
            return "cmds-test." + AppSettings.isolatedSuiteName(supportDirectory: dir).split(separator: ".").last.map(String.init)!
        }
        return CmdsEnv.supportFolderName
    }()

    struct Entry: Hashable, Comparable {
        let site: PasswordSite
        let username: String
        static func < (a: Entry, b: Entry) -> Bool { (a.site, a.username) < (b.site, b.username) }
    }

    private static func query(_ site: PasswordSite?) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassInternetPassword,
                                    kSecAttrCreator as String: creator,
                                    kSecAttrSecurityDomain as String: namespace]
        if let site {
            query[kSecAttrServer as String] = site.host
            query[kSecAttrPort as String] = site.port
            query[kSecAttrProtocol as String] = site.scheme == "https" ? kSecAttrProtocolHTTPS : kSecAttrProtocolHTTP
        }
        return query
    }

    /// The user names saved for `site`, sorted.
    static func usernames(for site: PasswordSite) -> [String] {
        entries(query(site)).map(\.username).sorted()
    }

    /// Every saved site and user name (Settings › Browser › Saved Passwords…), without the passwords.
    static func all() -> [Entry] { entries(query(nil)).sorted() }

    private static func entries(_ base: [String: Any]) -> [Entry] {
        var query = base
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        guard withoutDialogs({ SecItemCopyMatching(query as CFDictionary, &result) }) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let host = item[kSecAttrServer as String] as? String,
                  let port = item[kSecAttrPort as String] as? Int,
                  let proto = item[kSecAttrProtocol as String] as? String,
                  let site = PasswordSite(scheme: proto == (kSecAttrProtocolHTTP as String) ? "http" : "https", host: host, port: port)
            else { return nil }
            return Entry(site: site, username: item[kSecAttrAccount as String] as? String ?? "")
        }
    }

    /// The password saved for `username` on `site`; nil when there is none or it cannot be read without asking.
    static func password(for site: PasswordSite, username: String) -> String? {
        var query = query(site)
        query[kSecAttrAccount as String] = username
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        guard withoutDialogs({ SecItemCopyMatching(query as CFDictionary, &result) }) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves (or replaces) the password; false when the Keychain refused.
    @discardableResult
    static func save(_ captured: CapturedPassword) -> Bool {
        var item = query(captured.site)
        item[kSecAttrAccount as String] = captured.username
        let data = Data(captured.password.utf8)
        let status = withoutDialogs { () -> OSStatus in
            let update = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard update == errSecItemNotFound else { return update }
            var add = item
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "\(captured.site.display) (cmds)"
            add[kSecAttrComment as String] = "Saved by a cmds browser pane"
            return SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    @discardableResult
    static func delete(_ entry: Entry) -> Bool {
        var item = query(entry.site)
        item[kSecAttrAccount as String] = entry.username
        return withoutDialogs { SecItemDelete(item as CFDictionary) } == errSecSuccess
    }

    /// Runs `body` with the file-based Keychain's dialogs off (they return errSecInteractionNotAllowed), as
    /// `kSecUseAuthenticationUIFail` alone does not promise that for an item's access list.
    private static func withoutDialogs<T>(_ body: () -> T) -> T {
        var allowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&allowed)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        return body()
    }
}
