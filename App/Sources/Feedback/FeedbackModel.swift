import AppKit
import CmdsCore
import SwiftUI

/// What the Send Feedback window shows and does (#1352). The rules are in CmdsCore's `Feedback`; `gh` and the network run off the
/// main thread. Nothing is sent without the press of Send, and only one at a time.
@MainActor
final class FeedbackModel: ObservableObject {
    /// How the feedback goes out: the user's own GitHub CLI, else a page of the browser that the user sends.
    enum Way: Equatable { case looking, cli(account: String), browser }

    @Published var item: FeedbackItem {
        didSet {
            var before = oldValue
            before.changedAt = item.changedAt
            if before != item { textChanged() }
        }
    }
    /// The text as it goes out, with what looks private in it; a moment behind the typing.
    @Published private(set) var preview = Preview()
    @Published private(set) var items: [FeedbackItem] = []
    /// How this text goes out.
    var way: Way { browserChoice.holds(item) ? .browser : foundWay }
    /// As found on this Mac.
    @Published private var foundWay = Way.looking
    @Published private var browserChoice = FeedbackBrowserChoice()
    @Published private(set) var openIssues: [GitHubIssue] = []
    /// Open or closed, of the issues of `items`.
    @Published private(set) var states: [Int: GitHubIssue.State] = [:]
    @Published private(set) var isSending = false
    @Published var message: Message? {
        didSet {
            guard let message, message != oldValue, NSWorkspace.shared.isVoiceOverEnabled else { return }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: message.text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    struct Preview: Equatable, Sendable {
        var title = AttributedString()
        var body = AttributedString()
        var suspicions: [Feedback.Suspicion] = []
        var similar: [GitHubIssue] = []
    }

    struct Message: Equatable {
        var text: String
        var url: URL?
        var isProblem = false
        /// Offers its text as a new one: cmds cannot find out whether this one arrived.
        var offersAgain = false
        /// Offers the browser: GitHub refused the GitHub CLI.
        var offersBrowser = false
    }

    private(set) var facts: Feedback.Facts
    private let log: FeedbackLog

    init(log: FeedbackLog = FeedbackLog()) {
        self.log = log
        Self.removeLeftFiles()
        facts = Self.factsNow()
        items = log.items
        // What was being written goes on.
        item = log.items.first { $0.state == .draft } ?? FeedbackItem()
        textChanged()
    }

    private static func factsNow() -> Feedback.Facts {
        let info = Bundle.main.infoDictionary ?? [:]
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return Feedback.Facts(cmdsVersion: "\(info["CFBundleShortVersionString"] as? String ?? "0") (\(info["CFBundleVersion"] as? String ?? "0"))",
                               macOSVersion: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                               macModel: Self.macModel(), memoryBytes: ProcessInfo.processInfo.physicalMemory,
                               pressure: AppController.shared.systemStats?.pressure ?? .unknown,
                               language: Bundle.main.preferredLocalizations.first ?? "en")
    }

    private static func macModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    var hasText: Bool { item.hasText }
    /// The complete text, as it is sent.
    var content: String { item.content(facts: facts) }
    /// While it is sent, and when it may have arrived: what is written then would be lost.
    var isLocked: Bool { isSending || item.isLocked }
    var isCut: Bool { item.isCut }

    // MARK: Looking at the text

    private var lookTask: Task<Void, Never>?
    private var draftTask: Task<Void, Never>?

    /// The look that runs now.
    private var looking: Task<Preview?, Never>?
    /// The text that `suspicionsNow` looked at: only this one is sent.
    private var lookedAt: String?
    /// One just made of a text that was opened in the browser: no draft until it is changed.
    private var untouched: FeedbackItem?

    /// Off the main thread, since a pasted log takes a while: one at a time, for the text as it was last.
    private func textChanged() {
        lookTask?.cancel()
        lookTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, let preview = await lookAtText(), !Task.isCancelled else { return }
            self.preview = preview
        }
        // A crash loses two seconds of typing.
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.keepDraft() }
        }
    }

    /// The text as it is when the look before it has ended. nil: cancelled.
    private func lookAtText() async -> Preview? {
        while let other = looking {
            _ = await other.value
            if looking == other { looking = nil }
        }
        guard !Task.isCancelled else { return nil }
        let item = item, facts = facts, issues = openIssues
        let work = Task.detached(priority: .userInitiated) { () -> Preview? in
            var found = Set<Feedback.Suspicion>()
            func marked(_ text: String) -> AttributedString {
                var marked = AttributedString(text)
                for finding in Feedback.findings(in: text) {
                    found.insert(finding.kind)
                    if let range = Range(finding.range, in: marked) {
                        marked[range].swiftUI.backgroundColor = .yellow.opacity(0.45)
                        marked[range].swiftUI.underlineStyle = .single
                    }
                }
                return marked
            }
            let title = item.commentOn == nil ? marked(item.shownTitle) : AttributedString()
            let body = marked(item.content(facts: facts))
            let similar = Feedback.similar(to: item.shownTitle + "\n" + item.text.prefix(Feedback.maxTextLength), in: issues)
            return Task.isCancelled ? nil : Preview(title: title, body: body, suspicions: Feedback.Suspicion.allCases.filter(found.contains), similar: similar)
        }
        looking = work
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    /// What looks private in the very text that goes out now; it cannot change until this is known. nil: not looked at.
    func suspicionsNow() async -> [Feedback.Suspicion]? {
        guard !isSending else { return nil }
        isSending = true
        defer { isSending = false }
        lookTask?.cancel()
        var text: String, now: Preview?
        repeat {
            text = item.shownTitle + "\n" + content
            now = await lookAtText()
        } while now != nil && text != item.shownTitle + "\n" + content // an input method may still hand over its last letters
        guard let now else { return nil }
        lookedAt = text
        preview = now
        return now.suspicions
    }

    // MARK: Drafts

    /// Keeps what was written (when the window closes or loses the keyboard, and before cmds quits).
    func keepDraft() {
        guard !isLocked, item != untouched else { return }
        let kept = log.keepDraft(item)
        // Kept is what counts while cmds ends; the window needs nothing new.
        guard !AppDelegate.isTerminating else { return }
        if kept != item { item = kept }
        items = log.items
    }

    func startNew() {
        guard !isSending else { return }
        keepDraft()
        item = FeedbackItem()
        message = nil
    }

    func edit(_ other: FeedbackItem) {
        guard !isSending, !other.isSent else { return }
        let opened = log.edit(other, leaving: item == untouched ? FeedbackItem() : item)
        items = log.items
        untouched = opened.wasInBrowser ? opened.item : nil
        item = opened.item
        message = !opened.wasInBrowser ? nil
            : Message(text: String(localized: "You opened this text in the browser before. Send it again only if you did not send it there.", comment: "Send Feedback (#1352)"))
    }

    /// The text of one that may have arrived, as a new one. The old one stays in the list.
    func writeAgain() {
        guard !isSending, item.state == .unsure else { return }
        let again = item.again()
        browserChoice.carry(from: item, to: again)
        item = again
        message = nil
    }

    /// From now on this text goes out through the browser. Sending is a step of its own, which looks at the text first.
    func chooseBrowser() {
        guard !isSending, hasText else { return }
        browserChoice.choose(item)
    }

    func delete(_ other: FeedbackItem) {
        guard !isSending else { return }
        log.remove(id: other.id)
        if item.id == other.id {
            item = FeedbackItem()
            message = nil // it was about that text
        }
        items = log.items
    }

    // MARK: GitHub

    private var looks = 0

    /// Who sends, the open issues and the states of those sent. Read when the window opens; nothing typed goes out with it.
    func look() {
        facts = Self.factsNow()
        foundWay = .looking
        if !isSending { browserChoice = FeedbackBrowserChoice() } // the token may be another one by now
        // The end of the last try, perhaps with another account. The note about a text that was opened in the browser stays with it.
        if !isSending, message?.isProblem == true || message?.url != nil { message = nil }
        looks += 1
        let mine = looks
        textChanged()
        Task {
            defer { textChanged() } // the similar ones
            let found = await Task.detached { Self.findWay() }.value
            guard mine == looks else { return } // opened again meanwhile: that look says it
            foundWay = found
            if case .cli = found {
                let found = await Task.detached { Self.issues() }.value
                states = found.states
                openIssues = found.open
            }
            if found == .browser, let url = GitHubIssues.publicListURL(repository: Feedback.repository) {
                var request = URLRequest(url: url, timeoutInterval: 15)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                if let (data, _) = try? await URLSession.shared.data(for: request), let open = try? GitHubIssues.parsePublicList(data) {
                    openIssues = open
                }
            }
        }
    }

    nonisolated private static func findWay() -> Way {
        // Asks GitHub for the account's name; without a network the sign-in on the Mac decides.
        let result = gh(FeedbackSender.accountArguments)
        switch FeedbackSender.account(result) {
        case .success(let account): return .cli(account: account)
        case .failure(.offline), .failure(.timedOut): return .cli(account: "")
        case .failure:
            if case .finished(0, _, _) = result { return .cli(account: "") }
            return .browser
        }
    }

    nonisolated private static func issues() -> (open: [GitHubIssue], states: [Int: GitHubIssue.State]) {
        guard case .finished(0, let out, _) = gh(FeedbackSender.statesArguments()), let all = try? GitHubIssues.parseList(out) else {
            return ([], [:])
        }
        return (all.filter { $0.state == .open }, Dictionary(all.map { ($0.number, $0.state) }) { first, _ in first })
    }

    /// `gh` on github.com, without questions of its own.
    nonisolated private static func gh(_ arguments: [String]) -> FeedbackSender.RunResult {
        guard let gh = IssuesBrowser.ghPath() else { return .notStarted }
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        environment["GH_HOST"] = "github.com"
        switch CommandOutput.outcome(gh, arguments, environment: environment, timeout: 30, maxOutputBytes: GitHubIssues.maxOutputBytes) {
        case .finished(let done): return .finished(status: done.status, stdout: done.stdout, stderr: String(decoding: done.stderr, as: UTF8.self))
        case .notStarted: return .notStarted
        case .timedOut, .tooLarge, .cancelled: return .timedOut
        }
    }

    // MARK: Sending

    /// Sends what `suspicionsNow` looked at. False: the text is another one by now.
    func send() -> Bool {
        guard !isSending, hasText, way != .looking else { return true }
        guard lookedAt == item.shownTitle + "\n" + content else { return false }
        lookedAt = nil
        message = nil
        go()
        return true
    }

    private func go() {
        if way == .browser { return item.state == .unsure ? lookThenOpenInBrowser() : openInBrowser() }
        guard case .cli(let shown) = way else { return }
        isSending = true
        item.changedAt = Date()
        let item = item, facts = facts, log = log
        Task {
            let result = await Task.detached {
                FeedbackSender(run: { Self.gh($0) }, withFile: Self.withFile).send(item, facts: facts, shown: shown) { log.put($0) }
            }.value
            isSending = false
            items = log.items
            switch result {
            case .success(let sent):
                guard case .sent(let number, let url) = sent.state else { return }
                self.item = FeedbackItem()
                tellSent(number, url, comment: sent.commentOn != nil)
            case .failure(let failure):
                self.item = item.standing(as: items.first { $0.id == item.id })
                keepDraft()
                // Signed out since the window opened, or the CLI is gone: the browser it is.
                switch failure {
                case .notSent(.notSignedIn), .notSent(.notStarted), .unsure(.notSignedIn), .unsure(.notStarted): foundWay = .browser
                case .otherAccount(let account): foundWay = .cli(account: account)
                default: break
                }
                message = Self.problem(failure)
            }
        }
    }

    /// An earlier attempt with the GitHub CLI may have arrived, and the CLI cannot be asked now: the public lists are.
    private func lookThenOpenInBrowser() {
        guard let url = FeedbackSender.publicLookURL(for: item) else { return }
        isSending = true
        let item = item
        Task {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let data = try? await URLSession.shared.data(for: request).0
            isSending = false
            switch FeedbackSender.found(item, inPublic: data) {
            case .success(let found?):
                var sent = item
                sent.state = found
                log.put(sent)
                items = log.items
                self.item = FeedbackItem()
                if case .sent(let number, let page) = found { tellSent(number, page, comment: item.commentOn != nil) }
            case .success(nil): openInBrowser()
            case .failure(let failure): message = Self.problem(failure)
            }
        }
    }

    private func tellSent(_ number: Int, _ page: String, comment: Bool) {
        if states[number] == nil { states[number] = .open }
        message = Message(text: comment
            ? String(localized: "Added to issue #\(String(number)).", comment: "Send Feedback (#1352): done; argument: the issue's number")
            : String(localized: "Sent as issue #\(String(number)).", comment: "Send Feedback (#1352): done; argument: the issue's number"),
            url: URL(string: page))
    }

    private static func problem(_ failure: FeedbackSender.Failure) -> Message {
        Message(text: text(failure), isProblem: true, offersAgain: failure.offersAgain, offersBrowser: failure.offersBrowser)
    }

    private static func text(_ failure: FeedbackSender.Failure) -> String {
        switch failure {
        case .notSent(let reason):
            IssuesBrowser.text(reason) + " " + String(localized: "Nothing was sent. The text is kept as a draft.", comment: "Send Feedback (#1352)")
        case .unsure(let reason):
            IssuesBrowser.text(reason) + " " + String(localized: "It is not known whether the text arrived. It is kept. When you try again, cmds first checks whether it is there, so it is not posted twice.",
                                                      comment: "Send Feedback (#1352)")
                + (failure.offersAgain ? " " + String(localized: "If you see this message again, look for the text on GitHub. If it is not there, use Write as New.", comment: "Send Feedback (#1352): beside the button of that name") : "")
        case .otherAccount(let account):
            String(localized: "Nothing was sent. The GitHub CLI is signed in to the account \(account) now, and the post would show that name. If that is right, press Send again.",
                   comment: "Send Feedback (#1352): this window showed another account, or none; argument: the account's name")
        case .tooOld:
            String(localized: "It is too long ago for cmds to tell whether this text arrived, so nothing was sent now. Look for it on GitHub.", comment: "Send Feedback (#1352)")
        case .notKept:
            String(localized: "The text could not be saved on this Mac, so nothing was sent.", comment: "Send Feedback (#1352)")
        }
    }

    /// Files of `withFile` that a crash or a quit left.
    private static func removeLeftFiles() {
        let folder = CmdsEnv.supportDirectoryURL()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard name.hasPrefix("feedback-"), name.hasSuffix(".md"), UUID(uuidString: String(name.dropFirst(9).dropLast(3))) != nil else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The text in a file only this user can read, for as long as `gh` runs.
    nonisolated private static let withFile: FeedbackSender.WithFile = { text, body in
        let file = CmdsEnv.supportDirectoryURL().appendingPathComponent("feedback-\(UUID().uuidString).md")
        guard FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        return body(file.path)
    }

    /// Without the GitHub CLI: a new issue in the browser with the text filled in, which the user sends there.
    private func openInBrowser() {
        let text = content
        let url: URL, complete: Bool
        if let number = item.commentOn, let page = URL(string: FeedbackSender.url(number)) {
            (url, complete) = (page, false) // GitHub takes no text for a comment in the address
        } else {
            (url, complete) = Feedback.newIssueURL(title: item.shownTitle, body: text)
        }
        if !complete {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        guard NSWorkspace.shared.open(url) else {
            message = Message(text: String(localized: "The browser could not be opened. The text is kept as a draft.", comment: "Send Feedback (#1352)"),
                              isProblem: true)
            if item.state == .unsure { (item.state, item.sentAt) = (.draft, nil) } // looked for just now: it is not there
            return keepDraft()
        }
        item.state = .inBrowser
        item.changedAt = Date()
        log.put(item)
        items = log.items
        item = FeedbackItem()
        message = Message(text: complete
            ? String(localized: "The text is in your browser: send it there.", comment: "Send Feedback (#1352)")
            : String(localized: "The page is open in your browser. The text is on the clipboard: paste it there, then send it.",
                     comment: "Send Feedback (#1352): the text did not fit into the address"))
    }

    #if DEBUG
    /// Tests only: a text, and the way it would go out (nil: as found on this Mac).
    func debugSet(text: String?, way: Way?, unsure: Bool) {
        if !unsure, item.state == .unsure { item = FeedbackItem() }
        if let text { item.text = text }
        if let way { foundWay = way } else if foundWay == .looking { look() }
        if unsure { item.state = .unsure }
    }
    #endif
}
