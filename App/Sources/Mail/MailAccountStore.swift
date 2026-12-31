import CmdsCore
import Foundation
import os
import Security

private let mailLog = Logger(subsystem: "tokyo.n-n.cmds", category: "mail")

/// The mail accounts (#1443): what they are in `mail-accounts.json` of the support folder, each password in the login
/// Keychain, as for browser panes (`BrowserPasswordStore`): cmds' own items, those of another support folder apart, no
/// Keychain dialogs. Nothing here logs an address or a password.
///
/// Off the main thread: the Keychain can take its time.
enum MailAccountStore {
    private static let service = "cmds mail (\(BrowserPasswordStore.namespace))"
    private static let queue = DispatchQueue(label: "tokyo.n-n.cmds.mail-accounts")
    private static var file: URL { CmdsEnv.supportDirectoryURL().appendingPathComponent("mail-accounts.json") }

    enum Problem: Error {
        /// The Keychain did not take or give the password (locked, or refused).
        case keychain
        /// The file is there but could not be read or written: it is not written over.
        case file
    }

    static func all() async throws -> [MailAccount] { try await onQueue { try load() } }

    /// Saves a new account or a changed one. nil: the password stays, good only for the servers and name it was given for.
    static func save(_ account: MailAccount, password: String?) async throws {
        try await onQueue {
            var accounts = try load()
            // The password first: an account without one would ask for it at every start.
            if let password { try keep(password, for: account) }
            if let index = accounts.firstIndex(where: { $0.id == account.id }) { accounts[index] = account } else { accounts.append(account) }
            try write(accounts)
        }
    }

    /// Removes the account with its password.
    static func remove(_ id: MailAccount.ID) async throws {
        try await onQueue {
            let accounts = try load()
            let status = QuietKeychain.run { SecItemDelete(query(id) as CFDictionary) }
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Problem.keychain }
            try write(accounts.filter { $0.id != id })
        }
    }

    /// nil: none is saved for these servers and this name.
    static func password(of account: MailAccount) async throws -> String? {
        try await onQueue {
            var query = query(account.id)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
            var result: CFTypeRef?
            switch QuietKeychain.run({ SecItemCopyMatching(query as CFDictionary, &result) }) {
            case errSecSuccess: return (result as? Data).flatMap { try? JSONDecoder().decode(MailSecret.self, from: $0) }?.password(for: account)
            case errSecItemNotFound: return nil
            default: throw Problem.keychain
            }
        }
    }

    // MARK: On the queue

    private static func load() throws -> [MailAccount] {
        // One that cannot be read (of a newer cmds, for example) stays where it is and is not taken for "no accounts".
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        do { return try JSONDecoder().decode([MailAccount].self, from: Data(contentsOf: file)) } catch {
            mailLog.error("mail accounts could not be read")
            throw Problem.file
        }
    }

    private static func write(_ accounts: [MailAccount]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try PrivateFile.write(try encoder.encode(accounts), to: file) } catch { throw Problem.file }
    }

    private static func query(_ id: MailAccount.ID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrCreator as String: BrowserPasswordStore.creator,
         kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
    }

    private static func keep(_ password: String, for account: MailAccount) throws {
        guard let data = try? JSONEncoder().encode(MailSecret(password: password, for: account)) else { throw Problem.keychain }
        let id = account.id
        let status = QuietKeychain.run { () -> OSStatus in
            let update = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard update == errSecItemNotFound else { return update }
            var add = query(id)
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "cmds mail account"
            return SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem.keychain }
    }

    private static func onQueue<Value>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}
