import CmdsCore
import CryptoKit
import Foundation
import Security
import WebKit

/// Carries the undated cookies of browser panes over a restart of cmds (#1314, `SessionCookieCopy`): over the restart of
/// cmds' own update, and, when the person has chosen so, over every quit. A crash or a forced end carries nothing.
///
/// Written once while cmds quits (`saveBeforeQuit`). At the next launch file and key are deleted first and the cookies put
/// back then; until that is done no web page loads (`PaneWebView`, `whenReady`). Whatever fails, and after
/// `timeLimit`, the pages load without them, as before. Cookies' names and values are never logged.
@MainActor
final class SessionCookies {
    static let shared = SessionCookies()

    /// Settings › Browser. Only the settings window changes it: no command, socket method or agent's tool does.
    enum Choice: String, CaseIterable {
        case never, afterUpdates, always
    }

    /// Neither a launch nor a quit waits longer.
    private static let timeLimit: TimeInterval = 3
    /// Isolated instances and Debug builds share WebKit's data with the cmds in use, so they carry nothing over; a test
    /// turns it on for the login profiles it made (never for the shared data).
    private static let testVariable = "CMDS_TEST_SESSION_COOKIES"

    private let testChoice: Choice?
    /// Whether this is the installed cmds, or a test that asked for it.
    let isAvailable: Bool
    private let vault: SessionCookieVault
    /// Nil until it is read, or when the Keychain cannot be read: nothing is carried over then.
    private(set) var choice: Choice?
    /// Whether web pages may load.
    private(set) var isReady = false
    private var waiting: [() -> Void] = []
    /// When the cookies put back at this launch were first kept.
    private var firstKept: [SessionCookieCopy.Identity: Date] = [:]
    private var isSaving = false

    private init() {
        let isolated = CmdsEnv.supportDirectoryOverride() != nil
        testChoice = isolated ? ProcessInfo.processInfo.environment[Self.testVariable].flatMap(Choice.init) : nil
        isAvailable = isolated ? testChoice != nil : !CmdsEnv.isDevelopmentBuild
        vault = SessionCookieVault(directory: CmdsEnv.supportDirectoryURL().appendingPathComponent("session-cookies", isDirectory: true),
                                   namespace: BrowserPasswordStore.namespace)
        choice = testChoice
    }

    /// Saves the person's choice; the caller has asked for Touch ID or the password before `always`.
    /// False: the Keychain did not take it, and the choice stays as it was.
    func choose(_ new: Choice) async -> Bool {
        guard testChoice == nil, isAvailable else { return false }
        let vault = vault
        guard await Task.detached(operation: { vault.setChoice(new) }).value else { return false }
        choice = new
        return true
    }

    // MARK: - Launch

    /// Before the first pane is made. Returns at once.
    func restoreAtLaunch() {
        guard isAvailable else { return open() }
        let vault = vault, test = testChoice
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        // Without a copy nothing has to wait.
        if !vault.hasCopy { open() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeLimit) { [weak self] in self?.open() }
        Task.detached(priority: .userInitiated) {
            let choice = test ?? vault.choice()
            let cookies = vault.take(build: build, choice: choice)
            await self.putBack(cookies, choice: choice)
        }
    }

    private func putBack(_ cookies: [SessionCookieCopy.Cookie], choice read: Choice?) async {
        // Not over a choice made in the settings window meanwhile.
        choice = choice ?? read
        for cookie in cookies {
            // Too late: a page may have signed in anew meanwhile.
            guard !isReady else { break }
            // A profile removed since has no store to fill.
            guard let store = BrowserProfiles.openStore(withID: cookie.identity.store),
                  let properties = try? PropertyListSerialization.propertyList(from: cookie.properties, format: nil) as? [String: Any],
                  let value = HTTPCookie(properties: Dictionary(uniqueKeysWithValues: properties.map { (HTTPCookiePropertyKey($0.key), $0.value) })),
                  SessionCookieCopy.belongs(isSessionOnly: value.isSessionOnly, isSecure: value.isSecure) else { continue }
            await store.httpCookieStore.setCookie(value)
            firstKept[cookie.identity] = cookie.firstKept
        }
        open()
    }

    private func open() {
        guard !isReady else { return }
        isReady = true
        let bodies = waiting
        waiting = []
        for body in bodies { body() }
    }

    /// Runs `body` once web pages may load: at once, but for a moment after a launch with a copy.
    func whenReady(_ body: @escaping () -> Void) {
        if isReady { body() } else { waiting.append(body) }
    }

    /// Before website data is deleted: nothing may be put back after it.
    func ready() async {
        await withCheckedContinuation { continuation in whenReady { continuation.resume() } }
    }

    // MARK: - Quit

    /// Writes the copy when this quit is one to carry sign-ins over. True: `finished` runs once it is written, at most
    /// `timeLimit` later, and cmds must not end before.
    func saveBeforeQuit(_ finished: @escaping () -> Void) -> Bool {
        if isSaving { return true }
        guard isAvailable, isReady else { return false }
        let reason: SessionCookieCopy.Reason
        switch choice {
        case .never, nil: return false
        case .always: reason = .quit
        case .afterUpdates:
            guard Updater.shared.installsAtQuit else { return false }
            reason = .update
        }
        // The shared data is the cmds in use's as well: a test leaves it alone.
        let stores = BrowserProfiles.openStores(withShared: testChoice == nil)
        guard !stores.isEmpty else { return false }
        isSaving = true
        var done = false
        func finish() {
            guard !done else { return }
            done = true
            finished()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeLimit) { finish() }
        Task { @MainActor in
            var found: [(identity: SessionCookieCopy.Identity, properties: Data)] = []
            for (id, store) in stores {
                for cookie in await store.httpCookieStore.allCookies()
                where SessionCookieCopy.belongs(isSessionOnly: cookie.isSessionOnly, isSecure: cookie.isSecure) {
                    let plain = Dictionary(uniqueKeysWithValues: (cookie.properties ?? [:]).map { ($0.key.rawValue, $0.value) })
                    guard let data = try? PropertyListSerialization.data(fromPropertyList: plain, format: .binary, options: 0) else { continue }
                    found.append((.init(store: id, name: cookie.name, domain: cookie.domain, path: cookie.path), data))
                }
            }
            // After the limit cmds is ending: half a copy helps nobody.
            guard !done else { return }
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
            let copy = SessionCookieCopy(header: .init(reason: reason, build: build), found: found, earlier: firstKept)
            let vault = vault
            await Task.detached(priority: .userInitiated) { vault.write(copy) }.value
            finish()
        }
        return true
    }
}

/// Where the copy lies: a file only the user can read, and its key in the login Keychain, readable by cmds without asking.
/// One copy at a time; its key goes with it.
struct SessionCookieVault: Sendable {
    private let directory: URL
    private let file: URL
    private let keyService: String
    private let choiceService: String

    init(directory: URL, namespace: String) {
        self.directory = directory
        file = directory.appendingPathComponent("copy")
        keyService = "cmds browser sign-in copy (\(namespace))"
        choiceService = "cmds keeps browser sign-ins after quitting (\(namespace))"
    }

    var hasCopy: Bool { (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil }

    /// Deletes the copy and its key, then gives its cookies if they may be used now. Nothing when it cannot be deleted.
    func take(build: String, choice: SessionCookies.Choice?) -> [SessionCookieCopy.Cookie] {
        let data = hasCopy ? try? read() : nil
        let key = data.flatMap { try? SessionCookieCopy.header(of: $0) }.flatMap { secret(keyService, $0.id.uuidString) }
        guard clear(), let data, let key, let choice, choice != .never else { return [] }
        do {
            let copy = try SessionCookieCopy(file: data, key: SymmetricKey(data: key))
            return try copy.usable(build: build, keepsAfterQuit: choice == .always)
        } catch {
            NSLog("cmds: the copy of browser sign-ins is not used: \(error)")
            return []
        }
    }

    func write(_ copy: SessionCookieCopy) {
        guard clear(), !copy.cookies.isEmpty else { return }
        let key = SymmetricKey(size: .bits256)
        do {
            let data = try copy.sealed(with: key)
            guard data.count <= SessionCookieCopy.maximumSize else { return NSLog("cmds: too many browser sign-ins to keep") }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            guard store(keyService, copy.header.id.uuidString, key.withUnsafeBytes { Data($0) }) else {
                return NSLog("cmds: browser sign-ins are not kept: the Keychain did not take the key")
            }
            // Made for the user alone from the start; never over something that is there.
            let descriptor = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            NSLog("cmds: browser sign-ins are not kept: \(error.localizedDescription)")
            _ = clear()
        }
    }

    /// Whether neither a copy nor a key is left.
    private func clear() -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keyService,
                                    kSecMatchLimit as String: kSecMatchLimitAll]
        let status = QuietKeychain.run { SecItemDelete(query as CFDictionary) }
        if hasCopy { try? FileManager.default.removeItem(at: file) }
        return !hasCopy && (status == errSecSuccess || status == errSecItemNotFound)
    }

    private func read() throws -> Data {
        let descriptor = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return try handle.read(upToCount: SessionCookieCopy.maximumSize + 1) ?? Data()
    }

    // MARK: - The person's choice

    /// In the Keychain and not in the defaults, which every `defaults write` changes. Without one: after updates. Nil when the
    /// Keychain cannot be read.
    func choice() -> SessionCookies.Choice? {
        let (status, data) = read(choiceService, "choice")
        if status == errSecItemNotFound { return .afterUpdates }
        return data.flatMap { String(data: $0, encoding: .utf8) }.flatMap(SessionCookies.Choice.init)
    }

    /// A choice that is not `always` also ends a copy still lying there.
    func setChoice(_ choice: SessionCookies.Choice) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: choiceService]
        let status = QuietKeychain.run { SecItemDelete(query as CFDictionary) }
        guard status == errSecSuccess || status == errSecItemNotFound, choice == .always || clear() else { return false }
        return choice == .afterUpdates || store(choiceService, "choice", Data(choice.rawValue.utf8))
    }

    // MARK: - Keychain

    private func secret(_ service: String, _ account: String) -> Data? { read(service, account).data }

    private func read(_ service: String, _ account: String) -> (status: OSStatus, data: Data?) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
        var result: CFTypeRef?
        let status = QuietKeychain.run { SecItemCopyMatching(query as CFDictionary, &result) }
        return (status, status == errSecSuccess ? result as? Data : nil)
    }

    private func store(_ service: String, _ account: String, _ data: Data) -> Bool {
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
                                   kSecValueData as String: data]
        return QuietKeychain.run { SecItemAdd(item as CFDictionary, nil) } == errSecSuccess
    }
}
