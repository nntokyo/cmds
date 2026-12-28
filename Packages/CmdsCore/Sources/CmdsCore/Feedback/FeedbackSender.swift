import Foundation

/// Sends a feedback through the user's own GitHub CLI (#1352). cmds has no token and no server for it. A feedback whose sending had an
/// unknown end is looked for before it is sent again, so a second press, a slow network or a crash never makes a second issue.
public struct FeedbackSender: Sendable {
    public enum RunResult: Sendable {
        case finished(status: Int32, stdout: Data, stderr: String)
        /// It never ran: nothing was sent.
        case notStarted
        /// Stopped before it ended: what it asked for may have happened.
        case timedOut
    }

    public enum Failure: Error, Equatable, Sendable {
        /// Nothing was sent.
        case notSent(GitHubIssues.Failure)
        /// It may have arrived; the next try looks first.
        case unsure(GitHubIssues.Failure)
        /// It may have arrived, and the lists of GitHub no longer go back to when it was sent: only the person can look.
        case tooOld

        /// Trying again may end the same way every time (GitHub refuses the text, its issue is gone): the person may look on GitHub
        /// and write it as new.
        public var offersAgain: Bool {
            switch self {
            case .tooOld, .unsure(.other), .unsure(.issueNotFound): true
            case .notSent, .unsure, .notKept, .otherAccount: false
            }
        }

        /// The browser may get through where the GitHub CLI does not: GitHub answers, but refuses, for example because the CLI's token may
        /// not create issues (#1375). Not without a network, nor where nobody can write.
        public var offersBrowser: Bool {
            switch self {
            case .unsure(.other(let line)) where line.contains("issue is locked"): false
            case .notSent(.other), .notSent(.notFound), .unsure(.other), .unsure(.notFound): true
            case .notSent, .unsure, .tooOld, .notKept, .otherAccount: false
            }
        }

        /// The text could not be handed over, or the draft not be kept: nothing was sent.
        case notKept
        /// The GitHub CLI is signed in to this account now, and the person was shown another one, or none: nothing was sent.
        case otherAccount(String)
    }

    /// Runs `gh` with arguments. The text goes in a file, not in the arguments, which other programs can read; the
    /// title is an argument.
    public typealias Run = @Sendable (_ arguments: [String]) -> RunResult
    /// Writes the text to a private file, gives its path, and removes it after.
    public typealias WithFile = @Sendable (_ text: String, _ body: (_ path: String) -> RunResult) -> RunResult?

    let run: Run
    let withFile: WithFile

    public init(run: @escaping Run, withFile: @escaping WithFile) {
        self.run = run
        self.withFile = withFile
    }

    /// Whose name the post will carry. Asked of GitHub, for the account the GitHub CLI uses now.
    public static let accountArguments = ["api", "user", "--jq", ".login"]

    public static func account(_ result: RunResult) -> Result<String, GitHubIssues.Failure> {
        switch result {
        case .notStarted: return .failure(.notStarted)
        case .timedOut: return .failure(.timedOut)
        case .finished(0, let out, _):
            let name = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? .failure(.other("")) : .success(name)
        case .finished(let status, _, let stderr): return .failure(GitHubIssues.failure(stderr: stderr, status: status))
        }
    }

    /// Sends `item` as `shown`, the account the person was shown (empty: none was). `gh auth switch` may have changed it since, so it is
    /// read again right before. `keep` stores the item's state and is called before anything goes out; when it fails, nothing is sent.
    public func send(_ item: FeedbackItem, facts: Feedback.Facts, shown: String, keep: (FeedbackItem) -> Bool) -> Result<FeedbackItem, Failure> {
        var item = item
        if item.isSent { return .success(item) }
        if item.state == .unsure {
            switch find(item) {
            case .success(let found?):
                item.state = found
                _ = keep(item)
                return .success(item)
            case .success(nil): break
            case .failure(let failure): return .failure(failure)
            }
        }
        switch Self.account(run(Self.accountArguments)) {
        case .failure(let failure): return .failure(item.state == .unsure ? .unsure(failure) : .notSent(failure))
        case .success(let account): guard account == shown else { return .failure(.otherAccount(account)) }
        }
        let before = item
        item.state = .unsure
        item.sentAt = item.sentAt ?? Date()
        guard keep(item) else {
            // In memory too: nothing went out, so it can still be changed.
            _ = keep(before)
            return .failure(.notKept)
        }
        let repository = Feedback.repository
        let result = withFile(item.content(facts: facts)) { path in
            if let number = item.commentOn {
                return run(["issue", "comment", String(number), "--repo", repository, "--body-file", path])
            }
            return run(["issue", "create", "--repo", repository, "--title", item.shownTitle, "--body-file", path])
        }
        func back() { item.state = .draft; item.sentAt = nil; _ = keep(item) } // an earlier try was looked for above
        switch result {
        case nil:
            back()
            return .failure(.notKept)
        case .notStarted?:
            back()
            return .failure(.notSent(.notStarted))
        case .timedOut?: return .failure(.unsure(.timedOut))
        case .finished(let status, let stdout, let stderr)?:
            if status == 0, let sent = Self.sent(String(decoding: stdout, as: UTF8.self)) {
                item.state = sent
                _ = keep(item)
                return .success(item)
            }
            let failure = GitHubIssues.failure(stderr: stderr, status: status)
            // Said before anything is created. Any other end, also a lost connection, may have come after it.
            if status != 0, [.notSignedIn, .notFound, .issuesOff, .issueNotFound].contains(failure) {
                back()
                return .failure(.notSent(failure))
            }
            return .failure(.unsure(failure))
        }
    }

    static let listLimit = 500

    /// The newest issues, whoever is signed in now, or the comments of the issue: not GitHub's search, which knows new ones only later.
    private func find(_ item: FeedbackItem) -> Result<FeedbackItem.State?, Failure> {
        let arguments = if let number = item.commentOn {
            ["issue", "view", String(number), "--repo", Feedback.repository, "--json", "comments"]
        } else {
            ["issue", "list", "--repo", Feedback.repository, "--state", "all", "--limit", String(Self.listLimit), "--json", "number,url,body,createdAt"]
        }
        switch run(arguments) {
        case .notStarted: return .failure(.unsure(.notStarted))
        case .timedOut: return .failure(.unsure(.timedOut))
        case .finished(let status, let stdout, let stderr):
            guard status == 0 else { return .failure(.unsure(GitHubIssues.failure(stderr: stderr, status: status))) }
            guard let answer = try? JSONSerialization.jsonObject(with: stdout) else { return .failure(.unsure(.other(""))) }
            if let number = item.commentOn {
                guard let comments = (answer as? [String: Any])?["comments"] as? [[String: Any]] else { return .failure(.unsure(.other(""))) }
                let mine = comments.first { ($0["body"] as? String)?.contains("(\(item.id))") == true }
                return .success(mine.map { .sent(number: number, url: $0["url"] as? String ?? Self.url(number)) })
            }
            guard let issues = answer as? [[String: Any]] else { return .failure(.unsure(.other(""))) }
            let mine = issues.first { ($0["body"] as? String)?.contains("(\(item.id))") == true }
            if mine == nil, !Self.goesBack(issues, limit: Self.listLimit, key: "createdAt", to: item) { return .failure(.tooOld) }
            return .success(mine.flatMap { issue in
                (issue["number"] as? Int).map { .sent(number: $0, url: Self.url($0)) }
            })
        }
    }

    /// Whether `list`, newest first, would hold `item` if it had arrived: it is complete, or goes back to before it was sent.
    private static func goesBack(_ list: [[String: Any]], limit: Int, key: String, to item: FeedbackItem) -> Bool {
        guard list.count >= limit else { return true }
        guard let oldest = (list.last?[key] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return false }
        // Ten minutes for a clock that is wrong.
        return oldest < (item.sentAt ?? item.changedAt).addingTimeInterval(-600)
    }

    static let publicLimit = 100

    /// The newest issues, or the newest comments, as anybody can read them: where to look for `item` without the GitHub CLI.
    public static func publicLookURL(for item: FeedbackItem) -> URL? {
        let list = item.commentOn == nil ? "issues?state=all&sort=created" : "issues/comments?sort=created"
        return URL(string: "https://api.github.com/repos/\(Feedback.repository)/\(list)&direction=desc&per_page=\(publicLimit)")
    }

    /// Whether `item` is in the answer of `publicLookURL` (nil: there was none): where it is, or nil when it is not there.
    public static func found(_ item: FeedbackItem, inPublic data: Data?) -> Result<FeedbackItem.State?, Failure> {
        guard let data else { return .failure(.unsure(.offline)) }
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return .failure(.unsure(.other(""))) }
        guard let mine = list.first(where: { ($0["body"] as? String)?.contains("(\(item.id))") == true }) else {
            return goesBack(list, limit: publicLimit, key: "created_at", to: item) ? .success(nil) : .failure(.tooOld)
        }
        guard let number = item.commentOn ?? mine["number"] as? Int else { return .failure(.unsure(.other(""))) }
        // Its page only as GitHub's own address for it.
        let page = (mine["html_url"] as? String).flatMap { $0.hasPrefix(url(number)) ? $0 : nil }
        return .success(.sent(number: number, url: page ?? url(number)))
    }

    public static func url(_ number: Int) -> String { "https://github.com/\(Feedback.repository)/issues/\(number)" }

    /// `gh` prints the address of what it made: `https://github.com/OWNER/REPO/issues/12` (with `#issuecomment-…` for a comment).
    static func sent(_ output: String) -> FeedbackItem.State? {
        let prefix = "https://github.com/\(Feedback.repository)/issues/"
        for line in output.split(whereSeparator: \.isWhitespace) where line.hasPrefix(prefix) {
            if let number = Int(line.dropFirst(prefix.count).prefix(while: \.isNumber)) { return .sent(number: number, url: String(line)) }
        }
        return nil
    }

    /// The open or closed state of the issues sent, by number.
    public static func statesArguments() -> [String] {
        ["issue", "list", "--repo", Feedback.repository, "--state", "all", "--limit", "500", "--json", "number,title,state"]
    }
}
