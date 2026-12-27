import CmdsCore
import Foundation
import Security
import WebKit

/// Carries the undated cookies of browser panes over a restart of cmds (#1314, `SessionCookieCopy`): over the restart of
/// cmds' own update, and, when the person has chosen so, over every quit. A crash or a forced end carries nothing.
///
/// Written once while cmds quits (`saveBeforeQuit`). At the next launch file and key are deleted first and the cookies put
/// back then; until that is done no web page loads (`PaneWebView`, `whenReady`). Whatever fails, and after
/// the time limit, the pages load without them, as before. Cookies' names and values are never logged.
@MainActor
final class SessionCookies {
    static let shared = SessionCookies()

    /// Settings › Browser. Only the settings window changes it: no command, socket method or agent's tool does.
    typealias Choice = SessionCookieVault.Choice

    /// A launch waits no longer; a quit: `SessionCookieCopy.longestWait`.
    private static let timeLimit: TimeInterval = 3
    /// Isolated instances and Debug builds share WebKit's data with the cmds in use, so they carry nothing over; a test
    /// turns it on for the login profiles it made (never for the shared data).
    private static let testVariable = "CMDS_TEST_SESSION_COOKIES"

    private let testChoice: Choice?
    /// Whether this is the installed cmds, or a test that asked for it.
    let isAvailable: Bool
    private let vault: SessionCookieVault
    /// This process holds the folder of the copy; with two cmds on one folder the other one carries nothing over.
    private var isHolder = false
    /// Nil until it is read, or when the Keychain cannot be read: nothing is carried over then.
    private(set) var choice: Choice?
    /// Whether web pages may load.
    private(set) var isReady = false
    private var waiting: [() -> Void] = []
    /// The cookies put back at this launch: since when they are kept, and a digest of their value.
    private var kept: [SessionCookieCopy.Identity: [SessionCookieCopy.Kept]] = [:]
    /// cmds is ending and waits for the copy.
    private(set) var isSaving = false
    private var quitFinished: (() -> Void)?
    /// WebKit has answered; the copy is being written.
    private var isWriting = false

    private init() {
        let isolated = CmdsEnv.supportDirectoryOverride() != nil
        testChoice = isolated ? ProcessInfo.processInfo.environment[Self.testVariable].flatMap(Choice.init) : nil
        isAvailable = isolated ? testChoice != nil : !CmdsEnv.isDevelopmentBuild
        vault = SessionCookieVault(directory: CmdsEnv.supportDirectoryURL().appendingPathComponent("session-cookies", isDirectory: true),
                                   namespace: BrowserPasswordStore.namespace, keychain: QuietVaultKeychain())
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
        isHolder = vault.lock() != nil
        guard isHolder else {
            NSLog("cmds: another cmds uses this support folder; browser sign-ins are not kept over a restart")
            return open()
        }
        let vault = vault, test = testChoice
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        // Without a copy nothing has to wait.
        if !vault.hasCopy { open() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeLimit) { [weak self] in self?.open() }
        Task.detached(priority: .userInitiated) {
            var choice: Choice?
            let cookies = vault.take(build: build) {
                choice = test ?? vault.choice()
                return choice
            }
            await self.putBack(cookies, choice: choice)
        }
    }

    private func putBack(_ cookies: [SessionCookieCopy.Cookie], choice read: Choice?) async {
        // Not over a choice made in the settings window meanwhile.
        choice = choice ?? read
        let sites = SessionCookieCopy.bySite(cookies)
        var written = 0
        for site in sites {
            // Too late: a page may have signed in anew meanwhile.
            guard !isReady else { break }
            let values = site.compactMap(\.httpCookie)
            // A profile removed since has no store to fill.
            guard values.count == site.count, let store = BrowserProfiles.openStore(withID: site[0].identity.store) else { continue }
            // All of a site at once, with no wait between them: so the time limit cannot let a page load, or website data be
            // deleted, with half of them put back (#1338). WebKit does what is asked of it later, a load or a deletion, after them.
            for cookie in site { kept[cookie.identity, default: []].append(.init(cookie)) }
            await withCheckedContinuation { (all: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()
                for value in values {
                    group.enter()
                    store.httpCookieStore.setCookie(value) { group.leave() }
                }
                group.notify(queue: .main) { all.resume() }
            }
            written += 1
        }
        // Numbers only, never which sites.
        if !sites.isEmpty { NSLog("cmds: short sign-ins of \(written) of \(sites.count) sites put back\(isReady ? ", time limit reached" : "")") }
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
    /// `SessionCookieCopy.longestWait` later, and cmds must not end before.
    ///
    /// Nothing here goes through the main queue or a main-actor task: AppKit waits for the answer in a run loop of its own,
    /// and when a block of the main queue asked cmds to quit, that queue stands still until the answer is there.
    func saveBeforeQuit(_ finished: @escaping () -> Void) -> Bool {
        if isSaving { return true }
        if isAvailable, !isHolder, vault.lock() != nil {
            // The other cmds has ended: its copy is older than what the person did in this one.
            vault.discardFile()
            return false
        }
        guard isAvailable, isHolder, isReady else { return false }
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
        quitFinished = finished
        let limit = Timer(timeInterval: SessionCookieCopy.longestWait(installsUpdate: Updater.shared.installsAtQuit), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.quitFinished != nil else { return }
                NSLog("cmds: browser sign-ins are not kept: \(self.isWriting ? "the copy was not written" : "WebKit did not answer") in time")
                self.finishQuit()
            }
        }
        RunLoop.main.add(limit, forMode: .common)
        collect(stores[...], found: [], reason: reason)
        return true
    }

    /// The undated cookies of one store after the other, then the file.
    private func collect(_ stores: ArraySlice<(id: UUID?, store: WKWebsiteDataStore)>,
                         found: [(identity: SessionCookieCopy.Identity, properties: Data?)], reason: SessionCookieCopy.Reason) {
        // After the limit cmds is ending: half a copy helps nobody.
        guard quitFinished != nil else { return }
        guard let (id, store) = stores.first else {
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
            let copy = SessionCookieCopy(header: .init(reason: reason, build: build), found: found, earlier: kept)
            let vault = vault
            isWriting = true
            let left = SessionCookieCopy.siteCount(found.map(\.identity)) - SessionCookieCopy.siteCount(copy.cookies.map(\.identity))
            DispatchQueue.global(qos: .userInitiated).async {
                // Numbers only, never which sites.
                if left > 0 { NSLog("cmds: short sign-ins of \(left) sites are not kept") }
                vault.write(copy)
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { SessionCookies.shared.finishQuit() } }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
            return
        }
        store.httpCookieStore.getAllCookies { cookies in
            MainActor.assumeIsolated {
                let found = found + SessionCookieCopy.found(in: cookies, store: id)
                self.collect(stores.dropFirst(), found: found, reason: reason)
            }
        }
    }

    /// Once: the copy is written, or the time is over.
    private func finishQuit() {
        let finished = quitFinished
        quitFinished = nil
        finished?()
    }
}

/// The login Keychain, without a dialog of macOS.
private struct QuietVaultKeychain: SessionCookieKeychain {
    private func query(_ service: String, _ account: String?) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        query[kSecAttrAccount as String] = account
        return query
    }

    func read(_ service: String, _ account: String) -> SessionCookieKeychainAnswer {
        var query = query(service, account)
        query[kSecReturnData as String] = true
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        switch QuietKeychain.run({ SecItemCopyMatching(query as CFDictionary, &result) }) {
        case errSecSuccess: return (result as? Data).map { .found($0) } ?? .unreadable
        case errSecItemNotFound: return .missing
        default: return .unreadable
        }
    }

    func write(_ service: String, _ account: String, _ data: Data) -> Bool {
        let new = [kSecValueData as String: data]
        let status = QuietKeychain.run { SecItemUpdate(query(service, account) as CFDictionary, new as CFDictionary) }
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query(service, account)
        item[kSecAttrSynchronizable as String] = false
        item[kSecValueData as String] = data
        return QuietKeychain.run { SecItemAdd(item as CFDictionary, nil) } == errSecSuccess
    }

    func deleteAll(_ service: String) -> Bool {
        var query = query(service, nil)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        let status = QuietKeychain.run { SecItemDelete(query as CFDictionary) }
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
