import Foundation

/// A repository's issues as the GitHub CLI gives them (#1119): `gh issue list` and `gh issue view` with `--json`. cmds
/// keeps no token: `gh` signs in.
public struct GitHubIssue: Equatable, Sendable {
    public struct Label: Equatable, Sendable {
        public var name: String
        /// Six hex digits, without `#`; nil when the label has none or another form.
        public var color: String?
    }

    public struct Comment: Equatable, Sendable {
        public var author: String
        public var body: String
        public var createdAt: Date?
    }

    public enum State: String, Sendable {
        case open, closed
    }

    public var number: Int
    public var title: String
    public var state: State
    /// "COMPLETED" or "NOT_PLANNED" for a closed issue.
    public var stateReason: String?
    public var author: String?
    public var labels: [Label]
    public var assignees: [String]
    public var createdAt: Date?
    public var updatedAt: Date?
    public var url: String?
    /// `gh issue view` only.
    public var body: String?
    public var comments: [Comment]?
}

public enum GitHubIssues {
    /// Which issues a list shows.
    public enum Filter: String, CaseIterable, Sendable {
        case open, closed, all
    }

    /// Issues a list asks for (GitHub's own pages show 25; a pane scrolls).
    public static let listLimit = 100

    /// `OWNER/REPO` as GitHub writes it: letters, digits, `.`, `_` and `-`, an owner not starting with `-`, neither part
    /// `.` or `..`.
    public static func isRepositoryName(_ text: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].hasPrefix("-")
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(allowed.contains) }
    }
    /// The most of `gh`'s answer that is read as issues (an issue with thousands of long comments is shown on GitHub).
    public static let maxOutputBytes = 32 << 20

    static let listFields = "number,title,state,stateReason,author,labels,assignees,createdAt,updatedAt,url"
    static let viewFields = listFields + ",body,comments"

    /// `gh` arguments for `repository`'s issues: `filter`, newest updated first.
    public static func listArguments(repository: String, filter: Filter, limit: Int = listLimit) -> [String] {
        // By last update: gh's own order is by creation, so an old issue commented on today would miss the newest 100.
        ["issue", "list", "--repo", repository, "--state", filter.rawValue, "--search", "sort:updated-desc",
         "--limit", String(limit), "--json", listFields]
    }

    /// `gh` arguments for one issue with its body and comments.
    public static func viewArguments(repository: String, number: Int) -> [String] {
        ["issue", "view", String(number), "--repo", repository, "--json", viewFields]
    }

    public struct ParseError: Error, Equatable {
        public var message: String
    }

    /// `gh issue list --json …`, newest updated first.
    public static func parseList(_ data: Data) throws -> [GitHubIssue] {
        guard let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ParseError(message: "not a list of issues")
        }
        return items.compactMap(issue).sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }

    /// The open issues of a public repository without the GitHub CLI: GitHub's API, whose list has pull requests too.
    public static func publicListURL(repository: String) -> URL? {
        guard isRepositoryName(repository) else { return nil }
        return URL(string: "https://api.github.com/repos/\(repository)/issues?state=open&sort=updated&per_page=100")
    }

    /// The answer of `publicListURL`, without the pull requests.
    public static func parsePublicList(_ data: Data) throws -> [GitHubIssue] {
        guard let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ParseError(message: "not a list of issues")
        }
        return items.filter { $0["pull_request"] == nil }.compactMap(issue)
    }

    /// `gh issue view --json …`.
    public static func parseIssue(_ data: Data) throws -> GitHubIssue {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let issue = issue(object) else {
            throw ParseError(message: "not an issue")
        }
        return issue
    }

    /// Why `gh` gave no issues (the app words it in its language).
    public enum Failure: Error, Equatable, Sendable {
        case timedOut, notSignedIn, notFound, issuesOff, offline
        /// The repository is there, the issue is not (deleted, or moved to another repository).
        case issueNotFound
        /// `gh` could not be started.
        case notStarted
        /// `gh`'s own first line (at most 300 characters); empty when it said nothing.
        case other(String)
    }

    /// What `gh` said when it failed: not signed in, not found, no network. `status` nil: it did not end in time.
    public static func failure(stderr: String, status: Int32?) -> Failure {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if status == nil { return .timedOut }
        // gh's messages that name the repository first (a name such as `acme/authentication-api` says nothing of the
        // sign-in). An issue that is gone: "Could not resolve to an issue or pull request with the number of 7".
        if lower.contains("could not resolve to an issue") { return .issueNotFound }
        if lower.contains("could not resolve to a repository") { return .notFound }
        if lower.contains("has disabled issues") || lower.contains("issues are disabled") { return .issuesOff }
        // The rest without what is quoted or an address (where a repository's name could be).
        let plain = lower.replacingOccurrences(of: #"'[^']*'|https?://\S+"#, with: "", options: .regularExpression)
        if plain.contains("gh auth login") || plain.contains("not logged in") || plain.contains("authentication")
            || plain.contains("bad credentials") {
            return .notSignedIn
        }
        if plain.contains("not found") { return .notFound }
        // "error connecting to api.github.com / check your internet connection or https://githubstatus.com".
        if plain.contains("error connecting to") || plain.contains("internet connection") || plain.contains("could not resolve host")
            || plain.contains("network") || plain.contains("timeout") {
            return .offline
        }
        return .other(String((text.split(separator: "\n").first.map(String.init) ?? "").prefix(300)))
    }

    private static func issue(_ object: [String: Any]) -> GitHubIssue? {
        guard let number = object["number"] as? Int, let title = object["title"] as? String else { return nil }
        let state: GitHubIssue.State = (object["state"] as? String)?.uppercased() == "CLOSED" ? .closed : .open
        let labels = (object["labels"] as? [[String: Any]] ?? []).compactMap { label -> GitHubIssue.Label? in
            guard let name = label["name"] as? String else { return nil }
            // Six ASCII hex digits and nothing else (it goes into a style attribute).
            let hex = Set("0123456789abcdefABCDEF".unicodeScalars)
            let color = (label["color"] as? String).flatMap { $0.unicodeScalars.count == 6 && $0.unicodeScalars.allSatisfy(hex.contains) ? $0.lowercased() : nil }
            return GitHubIssue.Label(name: name, color: color)
        }
        let assignees = (object["assignees"] as? [[String: Any]] ?? []).compactMap { $0["login"] as? String }
        let comments = (object["comments"] as? [[String: Any]])?.map { comment in
            GitHubIssue.Comment(author: login(comment["author"]) ?? "ghost", body: comment["body"] as? String ?? "",
                                createdAt: date(comment["createdAt"]))
        }
        let reason = (object["stateReason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return GitHubIssue(number: number, title: title, state: state, stateReason: reason, author: login(object["author"]),
                           labels: labels, assignees: assignees, createdAt: date(object["createdAt"]),
                           updatedAt: date(object["updatedAt"]), url: object["url"] as? String,
                           body: object["body"] as? String, comments: comments)
    }

    private static func login(_ value: Any?) -> String? {
        ((value as? [String: Any])?["login"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
