import AppKit
import CmdsCore

/// What a preview pane showing a GitHub repository's issues does (#1119, `PreviewFormat.issues`): the list (open,
/// closed or all), one issue with its comments, Refresh. Read with the GitHub CLI, and drawn, off the main thread (`gh`
/// signs in; cmds keeps no token; an issue's Markdown and diagrams may be large). The pages are `IssuesHTML`'s, with a
/// new random part in their links for each page drawn, so only the links of the page shown act.
@MainActor
final class IssuesBrowser {
    enum Page: Equatable {
        case list
        case issue(Int)
    }

    /// How long `gh` may take.
    nonisolated static let timeout: TimeInterval = 30
    /// A list read this recently is shown again as it is (back from an issue, another filter and back).
    static let listFreshFor: TimeInterval = 60

    /// The folder the pane was opened on (its path).
    let folder: String
    /// `OWNER/REPO` of its GitHub origin when the browser was made; nil when it had none (the pane makes another
    /// browser when a reload finds it changed).
    let repository: String?
    /// Stops the `gh` run still going when a newer read starts, the pane stops showing issues, or it closes.
    private var running: CommandOutput.Cancellation?
    private(set) var filter: GitHubIssues.Filter = .open
    private(set) var page: Page = .list
    /// The random part of the links of the page drawn last.
    private(set) var nonce = ""
    /// Lists read, by filter.
    private var lists: [GitHubIssues.Filter: (issues: [GitHubIssue], readAt: Date)] = [:]
    /// The issue shown (its GitHub address goes to the header's button).
    private(set) var shownIssue: GitHubIssue?
    /// Reads that finished after a newer one started are dropped.
    private var generation = 0
    /// Draws a page in the pane.
    var show: ((String, Scroll) -> Void)?
    /// The page drawn last (its links: `drawsLink`).
    private var shownHTML = ""

    /// The list's scroll across an issue opened from it.
    enum Scroll {
        /// Leaving the list for an issue: where it is scrolled is kept.
        case keep
        /// The list again as it was: scrolled there again.
        case restore
        case none
    }

    private func present(_ html: String, scroll: Scroll = .none) {
        shownHTML = html
        show?(html, scroll)
    }
    /// The page's Refresh: the pane's reload, which looks the folder's repository up again (nil: this browser's own).
    var onRefresh: (() -> Void)?
    #if DEBUG
    /// `gh` runs started (tests).
    private(set) var debugReads = 0
    #endif

    init(folder: String, repository: String?) {
        self.folder = folder
        self.repository = repository
    }

    deinit {
        running?.cancel()
    }

    /// No read in flight is shown any more, and its `gh` stops (the folder is gone, the pane shows something else).
    func cancel() {
        generation += 1
        running?.cancel()
        running = nil
    }

    /// The repository's issues on GitHub, or the issue shown.
    var webURL: URL? {
        if case .issue = page, let url = shownIssue?.url.flatMap(IssuesHTML.gitHubURL).flatMap(URL.init(string:)) { return url }
        guard let repository, let base = URL(string: "https://github.com/" + repository + "/issues") else { return nil }
        return base
    }

    /// The page shown, read again (the pane's Reload, or its first load).
    func reload() {
        switch page {
        case .list: showList(read: true)
        case .issue(let number): showIssue(number)
        }
    }

    /// The page drawn last has a link to `url` (an address in an `href`, as the page writes it).
    func drawsLink(to url: URL) -> Bool {
        shownHTML.contains("href=\"" + PreviewHTML.escape(url.absoluteString) + "\"")
    }

    /// A link of the page shown was clicked; false when it is not one of the page's own.
    func open(_ url: URL) -> Bool {
        guard let action = IssuesHTML.action(of: url, nonce: nonce) else { return false }
        switch action {
        case .show(let number): showIssue(number)
        case .list: showList(read: false)
        case .filter(let filter):
            self.filter = filter
            showList(read: false)
        case .refresh: if let onRefresh { onRefresh() } else { reload() }
        }
        return true
    }

    // MARK: Pages

    /// The list with the current filter: as read before when that is recent (`read` false), else read now.
    private func showList(read: Bool) {
        let previous = page
        page = .list
        shownIssue = nil
        guard let repository else { return draw(message: Self.strings.notRepository, filter: nil, back: false) }
        if !read, let list = lists[filter], Date().timeIntervalSince(list.readAt) < Self.listFreshFor {
            // A read still on its way (an issue, another filter) is stopped, and not shown over it. Back from an issue,
            // the list as it was scrolled.
            let fromIssue = { if case .issue = previous { true } else { false } }()
            cancel()
            return drawList(list.issues, repository: repository, scroll: fromIssue ? .restore : .none)
        }
        // A note while it is read, under the list's header (another filter is a click away).
        draw(message: Self.strings.loading, filter: filter)
        run(.list(filter), repository: repository)
    }

    private func showIssue(_ number: Int) {
        let fromList = page == .list
        page = .issue(number)
        shownIssue = nil
        guard let repository else { return draw(message: Self.strings.notRepository, filter: nil, back: false) }
        draw(message: Self.strings.loading, filter: nil, scroll: fromList ? .keep : .none)
        run(.issue(number), repository: repository)
    }

    private func drawList(_ issues: [GitHubIssue], repository: String, scroll: Scroll = .none) {
        nonce = Self.newNonce()
        present(IssuesHTML.list(issues, repository: repository, filter: filter,
                              limited: issues.count >= GitHubIssues.listLimit, nonce: nonce, now: Date(), strings: Self.strings),
                scroll: scroll)
    }

    /// A note in place of the page: with the list's header when `filter` is given (Refresh is a click away), else with
    /// a link back to the list unless there is none to go back to (`back` false: the folder is in no repository).
    private func draw(message: String, filter: GitHubIssues.Filter?, back: Bool = true, scroll: Scroll = .none) {
        nonce = Self.newNonce()
        present(IssuesHTML.message(message, repository: repository ?? (folder as NSString).lastPathComponent, filter: filter,
                                 back: back, nonce: nonce, strings: Self.strings), scroll: scroll)
    }

    private static func newNonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    // MARK: gh

    private enum Request: Equatable, Sendable {
        case list(GitHubIssues.Filter)
        case issue(Int)
    }

    /// A read's result, made off the main thread: the page drawn with its issues, or why there is none.
    private enum Outcome: Sendable {
        case list([GitHubIssue], page: String)
        case issue(GitHubIssue, page: String)
        case failed(String)
    }

    /// Runs `gh` off the main thread and draws its answer there too. Only the newest run's page is shown (`finish`).
    private func run(_ request: Request, repository: String) {
        generation += 1
        let generation = generation
        #if DEBUG
        debugReads += 1
        #endif
        let strings = Self.strings
        let nonce = Self.newNonce()
        // The run before it is no longer wanted: it stops (its network use and its thread).
        running?.cancel()
        let cancellation = CommandOutput.Cancellation()
        running = cancellation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Self.read(request, repository: repository, nonce: nonce, strings: strings, cancellation: cancellation)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, generation == self.generation else { return }
                    self.finish(request, outcome: outcome, nonce: nonce)
                }
            }
        }
    }

    /// Where `gh` is now (looked up for each read: installed after the pane said it was missing, it is found):
    /// Homebrew's, MacPorts', the system's, a user's own (`~/.local/bin`, Nix, mise and asdf), else on the app's PATH.
    nonisolated static func ghPath() -> String? {
        let home = NSHomeDirectory()
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", home + "/.local/bin",
                       home + "/.nix-profile/bin", "/run/current-system/sw/bin", "/etc/profiles/per-user/\(NSUserName())/bin",
                       home + "/.local/share/mise/shims", home + "/.asdf/shims"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        for folder in folders {
            let path = (folder as NSString).appendingPathComponent("gh")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
               FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// `gh` run (no working folder: `--repo` names the repository, on github.com whatever `GH_HOST` says) and its
    /// answer drawn as a page; stopped at `GitHubIssues.maxOutputBytes`, after `timeout`, or when `cancellation` says.
    nonisolated private static func read(_ request: Request, repository: String, nonce: String,
                                         strings: IssuesHTML.Strings, cancellation: CommandOutput.Cancellation) -> Outcome {
        guard let gh = ghPath() else { return .failed(text(nil)) }
        let arguments = switch request {
        case .list(let filter): GitHubIssues.listArguments(repository: repository, filter: filter)
        case .issue(let number): GitHubIssues.viewArguments(repository: repository, number: number)
        }
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        // The repository is on github.com (`GitRemote` reads no other host): an enterprise host set for gh is not asked.
        environment["GH_HOST"] = "github.com"
        let completion: CommandOutput.Completion
        switch CommandOutput.outcome(gh, arguments, environment: environment, timeout: timeout,
                                     maxOutputBytes: GitHubIssues.maxOutputBytes, cancellation: cancellation) {
        case .finished(let finished): completion = finished
        case .notStarted: return .failed(text(.notStarted))
        case .timedOut: return .failed(text(.timedOut))
        case .tooLarge: return .failed(strings.tooLarge)
        // A newer read replaced it (its page is never shown).
        case .cancelled: return .failed("")
        }
        guard completion.status == 0 else {
            return .failed(text(GitHubIssues.failure(stderr: String(decoding: completion.stderr, as: UTF8.self),
                                                     status: completion.status)))
        }
        switch request {
        case .list(let filter):
            guard let issues = try? GitHubIssues.parseList(completion.stdout) else { return .failed(strings.unreadable) }
            return .list(issues, page: IssuesHTML.list(issues, repository: repository, filter: filter,
                                                       limited: issues.count >= GitHubIssues.listLimit, nonce: nonce,
                                                       now: Date(), strings: strings))
        case .issue:
            guard let issue = try? GitHubIssues.parseIssue(completion.stdout) else { return .failed(strings.unreadable) }
            return .issue(issue, page: IssuesHTML.issue(issue, repository: repository, nonce: nonce, now: Date(), strings: strings))
        }
    }

    /// A read's page shown, while the pane still asks for it.
    private func finish(_ request: Request, outcome: Outcome, nonce: String) {
        switch (request, outcome) {
        case (.list(let filter), .list(let issues, let html)):
            guard page == .list, self.filter == filter else { return }
            lists[filter] = (issues, Date())
            self.nonce = nonce
            present(html)
        case (.issue(let number), .issue(let issue, let html)):
            guard page == .issue(number) else { return }
            shownIssue = issue
            self.nonce = nonce
            present(html)
        case (.list(let filter), .failed(let message)):
            guard page == .list, self.filter == filter else { return }
            draw(message: message, filter: filter)
        case (.issue(let number), .failed(let message)):
            guard page == .issue(number) else { return }
            draw(message: message, filter: nil)
        default:
            break
        }
    }

    // MARK: Words

    /// Why there is no page; nil: `gh` is not installed.
    nonisolated static func text(_ failure: GitHubIssues.Failure?) -> String {
        switch failure {
        case nil:
            String(localized: "The GitHub CLI (gh) is not installed. Install it (brew install gh), then sign in with gh auth login in a terminal.",
                   comment: "issues pane (#1119): gh missing")
        case .timedOut?: String(localized: "The GitHub CLI did not answer in time.", comment: "issues pane (#1119)")
        case .notSignedIn?:
            String(localized: "The GitHub CLI is not signed in. Run gh auth login in a terminal.", comment: "issues pane (#1119)")
        case .notFound?:
            String(localized: "GitHub does not show this repository to the signed-in account.", comment: "issues pane (#1119)")
        case .issuesOff?: String(localized: "Issues are turned off for this repository.", comment: "issues pane (#1119)")
        case .offline?: String(localized: "GitHub could not be reached.", comment: "issues pane (#1119)")
        case .issueNotFound?:
            String(localized: "This issue is not on GitHub any more (deleted, or moved to another repository).",
                   comment: "issues pane (#1119): gh found the repository but not the issue")
        case .notStarted?: String(localized: "The GitHub CLI could not be started.", comment: "issues pane (#1119)")
        case .other(let line)?:
            line.isEmpty ? String(localized: "The GitHub CLI failed.", comment: "issues pane (#1119)") : line
        }
    }

    /// The pages' words in the app's language.
    static let strings: IssuesHTML.Strings = {
        var strings = IssuesHTML.Strings()
        // Its own key: "Open" alone is the verb elsewhere (開く).
        strings.open = String(localized: "issues.filter.open", defaultValue: "Open",
                              comment: "issues pane (#1119): open issues (filter and state)")
        strings.closed = String(localized: "Closed", comment: "issues pane (#1119): closed issues (filter and state)")
        strings.all = String(localized: "All", comment: "issues pane (#1119): all issues (filter)")
        strings.refresh = String(localized: "Refresh", comment: "issues pane (#1119): reads the issues again")
        strings.onGitHub = String(localized: "Open on GitHub", comment: "issues pane (#1119): link to the issue's page")
        strings.back = String(localized: "Issues", comment: "issues pane (#1119): back to the list")
        strings.loading = String(localized: "Reading the issues with the GitHub CLI…", comment: "issues pane (#1119)")
        strings.none = String(localized: "No issues.", comment: "issues pane (#1119): an empty list")
        strings.assignees = String(localized: "Assignees", comment: "issues pane (#1119)")
        strings.notPlanned = String(localized: "Closed as not planned", comment: "issues pane (#1119): a closed issue's state")
        strings.truncated = String(localized: "The rest is too long to show here: open the issue on GitHub.",
                                   comment: "issues pane (#1119): after the comments shown when the others would make the page too large")
        strings.count = { count, _, limited in
            limited ? String(localized: "Issues: the newest \(count)", comment: "issues pane (#1119): the list's size when GitHub has more")
                : String(localized: "Issues: \(count)", comment: "issues pane (#1119): the list's size")
        }
        strings.openedBy = { String(localized: "opened by \($0)", comment: "issues pane (#1119): %@ is a GitHub user") }
        strings.updated = { String(localized: "updated \($0)", comment: "issues pane (#1119): %@ is a time such as 3 hours ago") }
        strings.comments = { String(localized: "Comments: \($0)", comment: "issues pane (#1119): number of comments") }
        strings.relative = { date, now in
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            // "now", not "in 0 seconds" (a time this second, or a clock slightly ahead).
            formatter.dateTimeStyle = .named
            return formatter.localizedString(for: min(date, now), relativeTo: now)
        }
        return strings
    }()
}

extension IssuesHTML.Strings {
    /// The folder is in no GitHub repository.
    var notRepository: String {
        String(localized: "This folder is not in a GitHub repository (its origin is not on github.com).",
               comment: "issues pane (#1119)")
    }

    /// `gh` answered with something that is not issues.
    var unreadable: String {
        String(localized: "The GitHub CLI's answer could not be read.", comment: "issues pane (#1119)")
    }

    /// `gh`'s answer is larger than the pane reads (`GitHubIssues.maxOutputBytes`).
    var tooLarge: String {
        String(localized: "This is too large to show here: open it on GitHub.", comment: "issues pane (#1119): gh's answer is too large")
    }
}
