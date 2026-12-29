import CmdsCore
import Foundation

/// The entries of Confirm Password Without Asking (#1342; rules: `StandingSignIn`), in the login Keychain. Only the settings window and the sheet of a browser pane
/// add, widen or resume one, each after Touch ID or the Mac's password: no command, socket method or agent's tool does.
@MainActor
final class StandingSignIns {
    static let shared = StandingSignIns()
    static let didChange = Notification.Name("StandingSignInsDidChange")

    private static let account = "entries"
    let service = "cmds sign-ins without asking (\(BrowserPasswordStore.namespace))"
    private let keychain = QuietVaultKeychain()
    /// Nil until it is read, and while the Keychain cannot be read: nothing is used or changed then.
    private var stored: [StandingSignIn]?
    private var running: Set<UUID> = []
    /// When cmds last opened an entry's page and filled nothing in: not again at once, however often it is asked.
    private var looked: [UUID: Date] = [:]
    private static let lookPause: TimeInterval = 15

    var entries: [StandingSignIn] { load() ?? [] }
    var isReadable: Bool { load() != nil }

    private func load() -> [StandingSignIn]? {
        if stored == nil {
            switch keychain.read(service, Self.account) {
            case .missing: stored = []
            case .unreadable: break
            case .found(let data): stored = StandingSignIn.list(from: data)
            }
        }
        return stored
    }

    /// Whether its password is still the one it was allowed with; nil: the Keychain does not say now.
    nonisolated static func isGenuine(_ entry: StandingSignIn) -> Bool? {
        switch BrowserPasswordStore.read(entry.site, username: entry.username) {
        case .missing: false
        case .unreadable: nil
        case .found(let data): String(data: data, encoding: .utf8).map { entry.isGenuine(password: $0) } ?? false
        }
    }

    /// A try that is not running any more was cut off by the end of cmds.
    func isStopped(_ entry: StandingSignIn) -> StandingSignIn.Stop? {
        switch entry.state {
        case .ready: nil
        case .stopped(let why): why
        case .trying: running.contains(entry.id) ? nil : .interrupted
        }
    }

    private func isUnsure(_ id: UUID) -> Bool { entries.first { $0.id == id }?.state == .stopped(.unsure) }

    /// False: the Keychain did not take it, and everything stays as it was.
    private func store(_ entries: [StandingSignIn]) -> Bool {
        guard let data = try? JSONEncoder().encode(entries), keychain.write(service, Self.account, data) else { return false }
        stored = entries
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return true
    }

    /// One entry changed, with a new mark. False: it is gone, its password cannot be read, or the Keychain did not take it.
    private func update(_ id: UUID, _ change: (inout StandingSignIn) -> Void) -> Bool {
        guard var entries = load(), let index = entries.firstIndex(where: { $0.id == id }),
              let password = BrowserPasswordStore.password(for: entries[index].site, username: entries[index].username), entries[index].isGenuine(password: password) else { return false }
        change(&entries[index])
        entries[index].sign(password: password)
        return store(entries)
    }

    // MARK: By a person, after Touch ID

    /// The entry the new one takes the place of: the same page and account in the same profile.
    func existing(page: URL, username: String, profile: UUID) -> StandingSignIn? {
        entries.first { $0.isPage(page) && $0.username == username && $0.profile == profile }
    }

    func add(_ entry: StandingSignIn) -> Bool {
        guard var entries = load(), let password = BrowserPasswordStore.password(for: entry.site, username: entry.username) else { return false }
        var entry = entry
        entry.sign(password: password)
        let replaced = entries.filter { $0.isPage(entry.page) && $0.username == entry.username && $0.profile == entry.profile }
        guard !replaced.contains(where: { running.contains($0.id) }) else { return false }
        entries.removeAll { old in replaced.contains { $0.id == old.id } }
        return store(entries + [entry])
    }

    func resume(_ id: UUID) -> Bool {
        guard !running.contains(id), update(id, { $0.resume() }) else { return false }
        looked[id] = nil
        return true
    }

    /// Without asking: it only takes away.
    func remove(_ id: UUID) -> Bool {
        guard let entries = load() else { return false }
        return store(entries.filter { $0.id != id })
    }

    /// Before a login profile is removed: a new one with its name would get its store's identifier, and with it these entries. False: the Keychain does not
    /// say now, or did not take it.
    func removeAll(ofProfile store: UUID) -> Bool {
        guard let entries = load() else { return false }
        let kept = entries.filter { $0.profile != store }
        guard kept.count != entries.count, !self.store(kept) else { return true }
        stored = nil // read anew next time: a person may have deleted the item meanwhile
        return false
    }

    // MARK: A request

    enum Answer {
        /// `first`: the person has not been told about this entry's use yet.
        case done(StandingSignIn, first: Bool)
        /// Sent; whether it got through is not known. `stopped`: so often in a row that the entry stopped.
        case sent(StandingSignIn, first: Bool, stopped: Bool)
        case notNeeded(StandingSignIn)
    }

    struct Refusal: Error {
        /// For the agent.
        let message: String
        /// A person may still do it now, as without an entry.
        var canAsk = true
        /// This request made the entry stop.
        var stopped: StandingSignIn?
        /// The same, because it was not known too often whether it got through.
        var unsure: StandingSignIn?
        /// The password was sent for the first time with this entry, and the person has not been told.
        var firstSent: StandingSignIn?
    }

    /// Answers the page for `request` if an entry covers it. Nil: none does, and the person is asked as before.
    func signIn(_ request: StandingSignIn.Request, userAgent: String?) async throws(Refusal) -> Answer? {
        let locked = Refusal(message: "a person is needed: the Keychain cannot be read now (is it locked?)")
        guard let entries = load() else { throw locked }
        let onSite = entries.filter { $0.site == PasswordSite(url: request.page) }
        guard !onSite.isEmpty else { return nil }
        let here = await Task.detached { onSite.map { ($0, Self.isGenuine($0)) } }.value // the Keychain may take its time
        // From here to `running` nothing waits: two requests cannot both get past it.
        guard stored == entries else { throw Refusal(message: "a person is needed: what is allowed here changed just now, or cmds is at it already. Try again", canAsk: false) }
        if here.contains(where: { $0.1 == nil }) { throw locked }
        let entry: StandingSignIn
        switch StandingSignIn.entry(for: request, in: here.filter { $0.1 == true }.map(\.0), running: running, now: Date()) {
        case .success(let found): entry = found
        case .failure(let error):
            guard let message = error.reason.message else { return nil }
            switch error.reason {
            case .running, .tooSoon: throw Refusal(message: message, canAsk: false)
            default: throw Refusal(message: message)
            }
        }
        guard let password = BrowserPasswordStore.password(for: entry.site, username: entry.username) else { throw locked }
        guard let store = BrowserProfiles.openStore(withID: entry.profile) else { throw Refusal(message: "a person is needed: the login profile could not be opened") }
        if let last = looked[entry.id], abs(last.timeIntervalSinceNow) < Self.lookPause {
            throw Refusal(message: "cmds looked at this page a moment ago and filled nothing in: load the page again, and if it still asks, try again in \(Int(Self.lookPause)) seconds")
        }
        running.insert(entry.id)
        defer { running.remove(entry.id) }
        let page = StandingSignInPage(entry, store: store, userAgent: userAgent)
        defer { page.close() }
        // Noted before the password is filled in, so that a try nobody ends is known at the next launch.
        var hasBegun = false
        let isFirst = entry.lastDone == nil && entry.lastUnsure == nil
        let result = await page.run(password: password) {
            hasBegun = update(entry.id) { $0.begin(at: Date()) }
            return hasBegun
        }
        switch result {
        case .done:
            _ = update(entry.id) { $0.succeed(at: Date()) }
            return .done(entry, first: isFirst)
        case .sent:
            _ = update(entry.id) { $0.leaveOpen(at: Date()) }
            return .sent(entry, first: isFirst, stopped: isUnsure(entry.id))
        case .notGiven(let through):
            _ = update(entry.id) { through ? $0.succeed(at: Date()) : $0.leaveOpen(at: Date()) }
            throw Refusal(message: "a person is needed: cmds sent the password, but could not put everything the site answered with into this login profile (it changed meanwhile, or held the password). The site may still ask here", canAsk: false, unsure: isUnsure(entry.id) ? entry : nil, firstSent: isFirst ? entry : nil)
        case .notNeeded:
            looked[entry.id] = Date()
            return .notNeeded(entry)
        case .needsPerson(let why):
            looked[entry.id] = Date()
            if hasBegun { _ = update(entry.id) { $0.takeBack() } }
            throw Refusal(message: "a person is needed, nothing was filled in: \(why)")
        case .failed(let why):
            _ = update(entry.id) { $0.stop(.failed) }
            throw Refusal(message: "\(why). cmds does not use this password by itself again until the user resumes it in Settings › Browser", canAsk: false, stopped: entry)
        }
    }
}

extension StandingSignIn.Refusal {
    /// For the agent. Nil: the person is asked as before.
    var message: String? {
        switch self {
        case .notAllowed: nil
        case .unclear: "a person is needed: the user allowed more than one page or account here, and which one is meant is not clear"
        case .needsPerson(.failed): "a person is needed: the last try did not get through, so cmds stopped using this password by itself. The user resumes it in Settings › Browser"
        case .needsPerson(.interrupted): "a person is needed: cmds ended during the last try, so it stopped using this password by itself. The user resumes it in Settings › Browser"
        case .needsPerson(.unsure): "a person is needed: cmds could not tell three times in a row whether the password got through, so it stopped using it by itself. The user resumes it in Settings › Browser"
        case .running: "cmds is confirming the password for this account already: wait for it, then load the page again"
        case .tooSoon(let until): "cmds sent the password here a short time ago: load the page again. If it still asks, the user does it; cmds can again at \(until.formatted(.iso8601))"
        }
    }
}
