import AppKit
import CmdsCore

/// What a preview pane showing a GitHub repository's issues does (#1119, `PreviewFormat.issues`): the list (open,
/// closed or all), one issue with its comments, Refresh. Read with the GitHub CLI off the main thread (`gh` signs in;
/// cmds keeps no token). The pages are `IssuesHTML`'s, with a new random part in their links for each page drawn, so
/// only the links of the page shown act.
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
    /// `OWNER/REPO` of its GitHub origin; nil when it has none.
    let repository: String?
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
    var show: ((String) -> Void)?
    #if DEBUG
    /// `gh` runs started (tests).
    private(set) var debugReads = 0
    #endif

    init(folder: String) {
        self.folder = folder
        repository = GitRemote.repository(inFolder: folder)
    }

    /// The repository's issues on GitHub, or the issue shown.
    var webURL: URL? {
        if case .issue = page, let url = shownIssue?.url.flatMap(URL.init(string:)), url.scheme == "https" { return url }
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

    /// A link of the page shown was clicked; false when it is not one of the page's own.
    func open(_ url: URL) -> Bool {
        guard let action = IssuesHTML.action(of: url, nonce: nonce) else { return false }
        switch action {
        case .show(let number): showIssue(number)
        case .list: showList(read: false)
        case .filter(let filter):
            self.filter = filter
            showList(read: false)
        case .refresh: reload()
        }
        return true
    }

    // MARK: Pages

    /// The list with the current filter: as read before when that is recent (`read` false), else read now.
    private func showList(read: Bool) {
        page = .list
        shownIssue = nil
        guard let repository else { return draw(message: Self.strings.notRepository, filter: nil, back: false) }
        if !read, let list = lists[filter], Date().timeIntervalSince(list.readAt) < Self.listFreshFor {
            // A read still on its way (another filter) is not shown over it.
            generation += 1
            return drawList(list.issues, repository: repository)
        }
        // A note while it is read, under the list's header (another filter is a click away).
        draw(message: Self.strings.loading, filter: filter)
        run(.list(filter), repository: repository)
    }

    private func showIssue(_ number: Int) {
        page = .issue(number)
        shownIssue = nil
        guard let repository else { return draw(message: Self.strings.notRepository, filter: nil, back: false) }
        draw(message: Self.strings.loading, filter: nil)
        run(.issue(number), repository: repository)
    }

    private func drawList(_ issues: [GitHubIssue], repository: String) {
        nonce = Self.newNonce()
        show?(IssuesHTML.list(issues, repository: repository, filter: filter,
                              limited: issues.count >= GitHubIssues.listLimit, nonce: nonce, now: Date(), strings: Self.strings))
    }

    /// A note in place of the page: with the list's header when `filter` is given (Refresh is a click away), else with
    /// a link back to the list unless there is none to go back to (`back` false: the folder is in no repository).
    private func draw(message: String, filter: GitHubIssues.Filter?, back: Bool = true) {
        nonce = Self.newNonce()
        show?(IssuesHTML.message(message, repository: repository ?? (folder as NSString).lastPathComponent, filter: filter,
                                 back: back, nonce: nonce, strings: Self.strings))
    }

    private static func newNonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    // MARK: gh

    private enum Request: Equatable {
        case list(GitHubIssues.Filter)
        case issue(Int)
    }

    /// Runs `gh` in the folder, off the main thread. Only the newest run's answer is taken (`finish`).
    private func run(_ request: Request, repository: String) {
        generation += 1
        let generation = generation
        #if DEBUG
        debugReads += 1
        #endif
        guard let gh = PullRequestMonitor.ghPath else { return finish(request, repository: repository, output: nil, failure: nil) }
        let arguments = switch request {
        case .list(let filter): GitHubIssues.listArguments(repository: repository, filter: filter)
        case .issue(let number): GitHubIssues.viewArguments(repository: repository, number: number)
        }
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        let folder = folder
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let completion = CommandOutput.complete(gh, arguments, environment: environment, directory: folder,
                                                    timeout: Self.timeout)
            let output = completion?.status == 0 ? completion?.stdout : nil
            let failure = output != nil ? nil
                : GitHubIssues.failure(stderr: completion.map { String(decoding: $0.stderr, as: UTF8.self) } ?? "",
                                       status: completion?.status)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, generation == self.generation else { return }
                    self.finish(request, repository: repository, output: output, failure: failure)
                }
            }
        }
    }

    /// `gh`'s answer drawn, while the pane still asks for it. `failure` nil without output: `gh` is not installed.
    private func finish(_ request: Request, repository: String, output: Data?, failure: GitHubIssues.Failure?) {
        switch request {
        case .list(let filter):
            guard page == .list, self.filter == filter else { return }
            guard let output else { return draw(message: Self.text(failure), filter: filter) }
            guard let issues = try? GitHubIssues.parseList(output) else { return draw(message: Self.strings.unreadable, filter: filter) }
            lists[filter] = (issues, Date())
            drawList(issues, repository: repository)
        case .issue(let number):
            guard page == .issue(number) else { return }
            guard let output else { return draw(message: Self.text(failure), filter: nil) }
            guard let issue = try? GitHubIssues.parseIssue(output) else { return draw(message: Self.strings.unreadable, filter: nil) }
            shownIssue = issue
            nonce = Self.newNonce()
            show?(IssuesHTML.issue(issue, repository: repository, nonce: nonce, now: Date(), strings: Self.strings))
        }
    }

    // MARK: Words

    /// Why there is no page; nil: `gh` is not installed.
    static func text(_ failure: GitHubIssues.Failure?) -> String {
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
}
