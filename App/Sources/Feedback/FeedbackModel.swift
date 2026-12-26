import AppKit
import CmdsCore

/// What the Send Feedback window shows and does (#1352). The rules are in CmdsCore's `Feedback`; `gh` and the network run off the
/// main thread. Nothing is sent without the press of Send, and only one at a time.
@MainActor
final class FeedbackModel: ObservableObject {
    /// How the feedback goes out: the user's own GitHub CLI, else a page of the browser that the user sends.
    enum Way: Equatable { case looking, cli(account: String), browser }

    @Published var item: FeedbackItem
    @Published private(set) var items: [FeedbackItem] = []
    @Published private(set) var way = Way.looking
    @Published private(set) var openIssues: [GitHubIssue] = []
    /// Open or closed, of the issues of `items`.
    @Published private(set) var states: [Int: GitHubIssue.State] = [:]
    @Published private(set) var isSending = false
    @Published var message: Message?

    struct Message: Equatable {
        var text: String
        var url: URL?
        var isProblem = false
    }

    let facts: Feedback.Facts
    private let log: FeedbackLog

    init(log: FeedbackLog = FeedbackLog()) {
        self.log = log
        let info = Bundle.main.infoDictionary ?? [:]
        let system = ProcessInfo.processInfo.operatingSystemVersion
        facts = Feedback.Facts(cmdsVersion: "\(info["CFBundleShortVersionString"] as? String ?? "0") (\(info["CFBundleVersion"] as? String ?? "0"))",
                               macOSVersion: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                               macModel: Self.macModel(), memoryBytes: ProcessInfo.processInfo.physicalMemory,
                               pressure: AppController.shared.systemStats?.pressure ?? .unknown,
                               language: Bundle.main.preferredLocalizations.first ?? "en")
        items = log.items
        // What was being written goes on.
        item = log.items.first { $0.state == .draft } ?? FeedbackItem()
    }

    private static func macModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    var hasText: Bool { !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// The complete text, as it is sent.
    var content: String { item.content(facts: facts) }
    var similar: [GitHubIssue] { Feedback.similar(to: item.shownTitle + "\n" + item.text, in: openIssues) }
    var suspicions: [Feedback.Suspicion] {
        let found = Set(Feedback.findings(in: item.shownTitle + "\n" + item.text).map(\.kind))
        return Feedback.Suspicion.allCases.filter(found.contains)
    }

    // MARK: Drafts

    /// Keeps what was written (when the window closes or loses the keyboard, and before cmds quits).
    func keepDraft() {
        guard !isSending, !item.isSent, item.state != .inBrowser else { return }
        if hasText || item.state == .unsure {
            if log.items.first(where: { $0.id == item.id }) != item {
                item.changedAt = Date()
                log.put(item)
            }
        } else {
            log.remove(id: item.id)
        }
        items = log.items
    }

    func startNew() {
        keepDraft()
        item = FeedbackItem()
    }

    func edit(_ other: FeedbackItem) {
        guard !isSending, !other.isSent else { return }
        keepDraft()
        item = other
        if item.state == .inBrowser { item.state = .draft }
        message = nil
    }

    func delete(_ other: FeedbackItem) {
        guard !isSending else { return }
        log.remove(id: other.id)
        if item.id == other.id { item = FeedbackItem() }
        items = log.items
    }

    // MARK: GitHub

    /// Who sends, the open issues and the states of those sent. Read when the window opens; nothing typed goes out with it.
    func look() {
        Task {
            let found = await Task.detached { Self.look() }.value
            way = found.way
            states = found.states
            openIssues = found.open
            if way == .browser, let url = GitHubIssues.publicListURL(repository: Feedback.repository) {
                var request = URLRequest(url: url, timeoutInterval: 15)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                if let (data, _) = try? await URLSession.shared.data(for: request), let open = try? GitHubIssues.parsePublicList(data) {
                    openIssues = open
                }
            }
        }
    }

    nonisolated private static func look() -> (way: Way, open: [GitHubIssue], states: [Int: GitHubIssue.State]) {
        // Asks GitHub for the account's name; without a network the sign-in on the Mac decides.
        var account = ""
        switch gh(["api", "user", "--jq", ".login"]) {
        case .finished(0, let out, _): account = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        case .finished(let status, _, let stderr) where GitHubIssues.failure(stderr: stderr, status: status) == .offline: break
        case .timedOut: break
        case .finished, .notStarted: return (.browser, [], [:])
        }
        guard case .finished(0, let out, _) = gh(FeedbackSender.statesArguments()), let all = try? GitHubIssues.parseList(out) else {
            return (.cli(account: account), [], [:])
        }
        return (.cli(account: account), all.filter { $0.state == .open }, Dictionary(all.map { ($0.number, $0.state) }) { first, _ in first })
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

    func send() {
        guard !isSending, hasText else { return }
        message = nil
        if way == .browser { return item.state == .unsure ? lookThenOpenInBrowser() : openInBrowser() }
        guard case .cli = way else { return }
        isSending = true
        item.changedAt = Date()
        let item = item, facts = facts, log = log
        Task {
            let result = await Task.detached {
                FeedbackSender(run: { Self.gh($0) }, withFile: Self.withFile).send(item, facts: facts) { log.put($0) }
            }.value
            isSending = false
            items = log.items
            switch result {
            case .success(let sent):
                guard case .sent(let number, let url) = sent.state else { return }
                self.item = FeedbackItem()
                tellSent(number, url, comment: sent.commentOn != nil)
            case .failure(let failure):
                self.item = items.first { $0.id == item.id } ?? item
                message = Message(text: Self.text(failure), isProblem: true)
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
            switch data.flatMap({ FeedbackSender.found(item, inPublic: $0) }) {
            case .some(.some(let found)):
                var sent = item
                sent.state = found
                log.put(sent)
                items = log.items
                self.item = FeedbackItem()
                if case .sent(let number, let page) = found { tellSent(number, page, comment: item.commentOn != nil) }
            case .some(.none): openInBrowser()
            case .none: message = Message(text: Self.text(.unsure(.offline)), isProblem: true)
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

    private static func text(_ failure: FeedbackSender.Failure) -> String {
        switch failure {
        case .notSent(let reason):
            IssuesBrowser.text(reason) + " " + String(localized: "Nothing was sent. The text is kept as a draft.", comment: "Send Feedback (#1352)")
        case .unsure(let reason):
            IssuesBrowser.text(reason) + " " + String(localized: "It is not known whether the text arrived. It is kept; when you press Send again, cmds looks first and sends it only if it is not there.",
                                                      comment: "Send Feedback (#1352)")
        case .notKept:
            String(localized: "The text could not be saved on this Mac, so nothing was sent.", comment: "Send Feedback (#1352)")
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
    func debugSet(text: String?, way: Way?) {
        if let text { item.text = text }
        if let way { self.way = way } else if self.way == .looking { look() }
    }
    #endif
}
