import CmdsCore
import Foundation
import Security
import WebKit

/// Carries the undated cookies of browser panes over a restart of cmds (#1314, `SessionCookieCopy`): over the restart of
/// cmds' own update, and, when the person has chosen so, over every quit. A crash or a forced end carries nothing.
///
/// Written while cmds quits (`saveBeforeQuit`), at a logout or shutdown once more after the administrator dialog. At the next launch file and key are deleted first and the cookies put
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
    private static let testVariable = SessionCookieSteps.testVariable

    private let testChoice: Choice?
    /// Whether this is the installed cmds, or a test that asked for it.
    let isAvailable: Bool
    private let vault: SessionCookieVault
    /// Nil but in a test (`SessionCookieSteps`).
    private let steps: SessionCookieSteps?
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
    private var rounds = SessionCookieRounds()
    private var limit: Timer?
    /// What the copy of this quit was asked with; nil: none was made.
    private var asked: (reason: SessionCookieCopy.Reason, atLogout: Bool)?
    /// cmds waits for the copy now. False again before AppKit is told: after a quit by Apple event (the Dock, a logout) AppKit calls `terminate` only then.
    var isAwaitingCopy: Bool { quitFinished != nil }
    /// The copy is made, or its time is over: nothing holds the quit any more.
    var isCopyOver: Bool { isSaving && quitFinished == nil }
    /// WebKit has answered; the copy is being written.
    private var isWriting = false
    /// The first copy of this quit has been written, or tried: the second takes its place only once it is complete.
    private var hasWritten = false
    /// Keeps WebKit awake while cmds waits for its answer (`wakeWebKit`).
    private var wakePage: WKWebView?
    /// The pages of the panes that are open.
    private let pages = NSHashTable<WKWebView>.weakObjects()
    private var wakeConfiguration: WKWebViewConfiguration?

    private init() {
        let isolated = CmdsEnv.supportDirectoryOverride() != nil
        testChoice = isolated ? ProcessInfo.processInfo.environment[Self.testVariable].flatMap(Choice.init) : nil
        isAvailable = isolated ? testChoice != nil : !CmdsEnv.isDevelopmentBuild
        steps = SessionCookieSteps()
        vault = SessionCookieVault(directory: CmdsEnv.supportDirectoryURL().appendingPathComponent("session-cookies", isDirectory: true),
                                   namespace: BrowserPasswordStore.namespace, keychain: QuietVaultKeychain(), steps: steps)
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
        let vault = vault, test = testChoice, steps = steps
        steps?.mark(.launched)
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        // Without a copy nothing has to wait.
        if !vault.hasCopy { open() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeLimit) { [weak self] in
            guard let self, !self.isReady else { return }
            self.steps?.mark(.launchLimit)
            self.open()
        }
        Task.detached(priority: .userInitiated) {
            var choice: Choice?
            let cookies = vault.take(build: build) {
                steps?.mark(.copyTaken)
                // A test's own choice comes from its variable; how long the Keychain takes to answer is measured all the same.
                let read = vault.choice()
                steps?.mark(.choiceRead)
                choice = test ?? read
                return choice
            }
            await self.putBack(cookies, choice: choice)
        }
    }

    private func putBack(_ cookies: [SessionCookieCopy.Cookie], choice read: Choice?) async {
        // Not over a choice made in the settings window meanwhile.
        choice = choice ?? read
        steps?.mark(isReady && !cookies.isEmpty ? .putBackTooLate : .putBack)
        let sites = SessionCookieCopy.bySite(cookies)
        var written = 0
        // Too late once pages load: one may have signed in anew meanwhile.
        if !isReady {
            // All at once, with no wait between them: the launch can keep the main thread longer than the time limit, which then
            // comes at the first wait (#1392). So the limit cannot let a page load, or website data be deleted, with half of them
            // put back (#1338): WebKit does what is asked of it later, a load or a deletion, after them.
            let group = DispatchGroup()
            for site in sites {
                let values = site.compactMap(\.httpCookie)
                // A profile removed since has no store to fill.
                guard values.count == site.count, let store = BrowserProfiles.openStore(withID: site[0].identity.store) else { continue }
                for cookie in site { kept[cookie.identity, default: []].append(.init(cookie)) }
                for value in values {
                    group.enter()
                    store.httpCookieStore.setCookie(value) { group.leave() }
                }
                written += 1
            }
            await withCheckedContinuation { (all: CheckedContinuation<Void, Never>) in
                group.notify(queue: .main) { all.resume() }
            }
            if written > 0 { steps?.mark(.allPutBack) }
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

    /// Whether `saveBeforeQuit` is going to make a copy, as far as can be told before; it decides for itself.
    var copiesAtQuit: Bool {
        guard isAvailable, isHolder, isReady else { return false }
        switch choice {
        case .always: return true
        case .afterUpdates: return Updater.shared.installsAtQuit
        case .never, nil: return false
        }
    }

    /// Writes the copy when this quit is one to carry sign-ins over. True: `finished` runs once it is written, at most
    /// `SessionCookieCopy.longestWait` later, and cmds must not end before.
    ///
    /// Nothing here goes through the main queue or a main-actor task: AppKit waits for the answer in a run loop of its own,
    /// and when a block of the main queue asked cmds to quit, that queue stands still until the answer is there.
    func saveBeforeQuit(atLogout: Bool, afterDialog: Bool = false, _ finished: @escaping () -> Void) -> Bool {
        // Once it is over nobody would answer AppKit a second time.
        if isSaving { return isAwaitingCopy }
        if isAvailable, !isHolder, vault.lock() != nil {
            // The other cmds has ended: its copy is older than what the person did in this one.
            vault.discardFile()
            return false
        }
        guard isAvailable, isHolder, isReady else {
            steps?.mark(!isAvailable ? .notAvailable : !isHolder ? .notHolder : .notReady)
            return false
        }
        let reason: SessionCookieCopy.Reason
        switch choice {
        case .never, nil:
            steps?.mark(choice == nil ? .noChoice : .never)
            return false
        case .always: reason = .quit
        case .afterUpdates:
            guard Updater.shared.installsAtQuit else {
                steps?.mark(.noUpdate)
                return false
            }
            reason = .update
        }
        // The shared data is the cmds in use's as well: a test leaves it alone.
        let stores = BrowserProfiles.openStores(withShared: testChoice == nil)
        guard !stores.isEmpty else {
            steps?.mark(.noStores)
            return false
        }
        isSaving = true
        asked = (reason, atLogout)
        copy(stores, reason: reason, atLogout: atLogout, afterDialog: afterDialog, finished)
        return true
    }

    /// At a logout or shutdown the administrator dialog comes after the copy, when all else is saved, and pages go on meanwhile (#1463): a
    /// sign-in renewed at it would be old at the next launch. So the copy is made once more, in `applicationWillTerminate`: nobody
    /// waits for an answer there, and this returns once it is over. What WebKit does not answer in time leaves the first copy as it is.
    func copyAgainAfterDialog() {
        // A first copy still being written past its limit: two writers would take each other's file away. Its end is told in this run loop.
        let written = Date(timeIntervalSinceNow: 3)
        // `.modalPanel`: the timers and answers of `.common` come in it, and no question that waits for the usual mode opens and holds the quit.
        while isWriting, Date() < written { RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.1)) }
        guard isCopyOver, !isWriting, let asked else { return }
        let stores = BrowserProfiles.openStores(withShared: testChoice == nil)
        guard !stores.isEmpty else { return }
        var isOver = false
        copy(stores, reason: asked.reason, atLogout: asked.atLogout, afterDialog: true) { isOver = true }
        // One that is being written is waited for past the limit too, as the first is older, but not for ever.
        let end = Date(timeIntervalSinceNow: 30)
        while !isOver || isWriting, Date() < end { RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.1)) }
    }

    private func copy(_ stores: [(id: UUID?, store: WKWebsiteDataStore)], reason: SessionCookieCopy.Reason, atLogout: Bool, afterDialog: Bool,
                      _ finished: @escaping () -> Void) {
        steps?.mark(.asked)
        quitFinished = finished
        let round = rounds.begin()
        let pause = afterDialog ? SessionCookieCopy.pauseAfterDialog : 0
        let seconds = pause + SessionCookieCopy.longestWait(installsUpdate: Updater.shared.installsAtQuit, atLogout: atLogout)
        let limit = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.rounds.isRunning(round) else { return }
                self.steps?.mark(self.isWriting ? .limitInWriting : .limitInWebKit)
                NSLog("cmds: browser sign-ins may not be kept: \(self.isWriting ? "the copy is still being written" : "WebKit did not answer") when the time was over")
                self.finishQuit(round)
            }
        }
        self.limit = limit
        RunLoop.main.add(limit, forMode: .common)
        if pause > 0 {
            RunLoop.main.add(Timer(timeInterval: pause, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.collect(stores[...], found: [], reason: reason, round: round) }
            }, forMode: .common)
        } else {
            collect(stores[...], found: [], reason: reason, round: round)
        }
        wakeWebKit(for: seconds, round: round)
    }

    /// Two seconds after the pages last did something macOS gives WebKit's network process the lowest priority (seen on macOS
    /// 27.4); on a busy Mac its answer then took up to a minute (#1392). A page with a script at work gives it back its usual
    /// one, for all stores, as they share the process: any page there is, apart from its own scripts. Without one an
    /// empty page is made, with a store of its own in memory; that can hold the main thread, so WebKit has been asked before, but for the
    /// pause after the dialog (#1463).
    private func wakeWebKit(for seconds: TimeInterval, round: SessionCookieRounds.Round, withOpenPage: Bool = true) {
        let page: WKWebView
        let open = withOpenPage ? pages.allObjects.first(where: { $0.url != nil && !$0.isLoading }) ?? pages.anyObject : nil
        if let open {
            page = open
            steps?.mark(.wakesWithPage)
        } else if let wakeConfiguration {
            page = PaneWebView(frame: .zero, configuration: wakeConfiguration)
            steps?.mark(.wakesWithNewPage)
        } else {
            // No pane was made in this run: WebKit answers at its own pace.
            steps?.mark(.wakesNothing)
            return
        }
        // Before the call: a page without its process may answer at once, and the empty one takes its place then.
        wakePage = page
        page.callAsyncJavaScript("await new Promise(done => setTimeout(done, time))", arguments: ["time": seconds * 1000],
                                 in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                // The page crashed or went elsewhere: the empty one instead, once.
                guard case .failure = result, let self, self.rounds.isRunning(round), !self.isWriting else { return }
                self.steps?.mark(.wakeFailed)
                if open != nil { self.wakeWebKit(for: seconds, round: round, withOpenPage: false) }
            }
        }
    }

    /// A pane made its page. Of the first one the configuration is kept for the empty page, without its data and scripts: a new
    /// configuration starts more of WebKit, which once held the main thread for 36 s on a busy Mac, and no time limit ends that.
    func pageMade(_ page: WKWebView) {
        guard isAvailable else { return }
        pages.add(page)
        guard wakeConfiguration == nil else { return }
        let configuration = page.configuration
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController = WKUserContentController()
        wakeConfiguration = configuration
    }

    /// The undated cookies of one store after the other, then the file.
    private func collect(_ stores: ArraySlice<(id: UUID?, store: WKWebsiteDataStore)>,
                         found: [(identity: SessionCookieCopy.Identity, properties: Data?)], reason: SessionCookieCopy.Reason,
                         round: SessionCookieRounds.Round) {
        // After the limit cmds is ending: half a copy helps nobody.
        guard rounds.isRunning(round) else { return }
        guard let (id, store) = stores.first else {
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
            let copy = SessionCookieCopy(header: .init(reason: reason, build: build), found: found, earlier: kept)
            let vault = vault
            let replacing = hasWritten
            isWriting = true
            steps?.mark(.cookiesRead)
            let left = SessionCookieCopy.siteCount(found.map(\.identity)) - SessionCookieCopy.siteCount(copy.cookies.map(\.identity))
            DispatchQueue.global(qos: .userInitiated).async {
                // Numbers only, never which sites.
                if left > 0 { NSLog("cmds: short sign-ins of \(left) sites are not kept") }
                vault.write(copy, replacing: replacing)
                RunLoop.main.perform(inModes: [.common]) {
                    MainActor.assumeIsolated {
                        SessionCookies.shared.isWriting = false
                        SessionCookies.shared.hasWritten = true
                        SessionCookies.shared.finishQuit(round)
                    }
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
            return
        }
        store.httpCookieStore.getAllCookies { cookies in
            MainActor.assumeIsolated {
                self.steps?.mark(.storeRead)
                let found = found + SessionCookieCopy.found(in: cookies, store: id)
                self.collect(stores.dropFirst(), found: found, reason: reason, round: round)
            }
        }
    }

    /// Tests only (`SessionCookieSteps`).
    func mark(_ step: SessionCookieSteps.Step) { steps?.mark(step) }

    /// Once: the copy is written, or the time is over.
    private func finishQuit(_ round: SessionCookieRounds.Round) {
        // The limit was first when this comes from the writer.
        guard rounds.end(round), let finished = quitFinished else { return }
        quitFinished = nil
        limit?.invalidate()
        limit = nil
        steps?.mark(.told)
        // Letting an empty page go took less than 0.01 s in four quits, at a load of 28 to 323 (#1392).
        wakePage = nil
        steps?.mark(.wakePageGone)
        finished()
    }
}

/// The login Keychain, without a dialog of macOS.
struct QuietVaultKeychain: SessionCookieKeychain {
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

    func delete(_ service: String, _ account: String) -> Bool {
        let status = QuietKeychain.run { SecItemDelete(query(service, account) as CFDictionary) }
        return status == errSecSuccess || status == errSecItemNotFound
    }

    func deleteAll(_ service: String) -> Bool {
        var query = query(service, nil)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        let status = QuietKeychain.run { SecItemDelete(query as CFDictionary) }
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
