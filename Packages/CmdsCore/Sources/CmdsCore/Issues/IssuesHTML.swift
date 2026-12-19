import Foundation

/// The issues pane's pages (#1119): a repository's issue list and one issue with its comments, drawn as preview pages
/// (`PreviewHTML.css`, JavaScript off). Its own links are `cmds-issue:NONCE-…`, with the random NONCE of the page
/// shown, so a link written in an issue cannot act (Markdown drops links of other schemes anyway).
public enum IssuesHTML {
    public static let scheme = "cmds-issue"
    /// Where an issue's pictures and videos may load from (`IssueImages.sources`).
    static func media(_ repository: String) -> String { IssueImages.sources(repository: repository) }

    /// The page's title as text, and its pictures' sources only for a repository name as GitHub writes it (`OWNER/REPO`):
    /// a note's title may be a folder's name, which could hold anything.
    static func media(title repository: String) -> String {
        IssueImages.sources(repository: GitHubIssues.isRepositoryName(repository) ? repository : nil)
    }
    /// The most of an issue page drawn: the comments after it are left to GitHub.
    static let maxPageBytes = 8 << 20

    /// What a link of the pane asks for.
    public enum Action: Equatable, Sendable {
        case show(Int)
        case list
        case filter(GitHubIssues.Filter)
        case refresh
    }

    /// The words of the pages, in the app's language (English here for tests).
    public struct Strings: Sendable {
        public var open = "Open"
        public var closed = "Closed"
        public var all = "All"
        public var refresh = "Refresh"
        public var onGitHub = "Open on GitHub"
        public var back = "Issues"
        public var loading = "Loading…"
        public var none = "No issues."
        public var assignees = "Assignees"
        public var notPlanned = "Closed as not planned"
        /// Under the comments shown when the rest would make the page too large.
        public var truncated = "The rest is too long to show here: open the issue on GitHub."
        /// "12 open issues", "12 issues", with the limit reached: "the newest 100".
        public var count: @Sendable (_ count: Int, _ filter: GitHubIssues.Filter, _ limited: Bool) -> String = { count, filter, limited in
            let kind = filter == .all ? "" : filter.rawValue + " "
            return "\(count) \(kind)issue\(count == 1 ? "" : "s")" + (limited ? " (the newest \(count))" : "")
        }
        /// "opened by alice", "alice".
        public var openedBy: @Sendable (_ author: String) -> String = { "opened by \($0)" }
        /// "updated 3 hours ago".
        public var updated: @Sendable (_ relative: String) -> String = { "updated \($0)" }
        public var comments: @Sendable (_ count: Int) -> String = { "\($0) comment\($0 == 1 ? "" : "s")" }
        /// A date as "3 hours ago".
        public var relative: @Sendable (_ date: Date, _ now: Date) -> String = { date, now in
            let seconds = max(0, Int(now.timeIntervalSince(date)))
            switch seconds {
            case ..<60: return "just now"
            case ..<3600: return "\(seconds / 60) min ago"
            case ..<86400: return "\(seconds / 3600) h ago"
            default: return "\(seconds / 86400) d ago"
            }
        }

        public init() {}
    }

    // MARK: Pages

    /// The list of `repository`'s issues shown with `filter`.
    public static func list(_ issues: [GitHubIssue], repository: String, filter: GitHubIssues.Filter, limited: Bool,
                            nonce: String, now: Date, strings: Strings = Strings()) -> String {
        var body = header(repository: repository, filter: filter, nonce: nonce, strings: strings)
        body += "<p class=\"issues-count\">" + escape(strings.count(issues.count, filter, limited)) + "</p>\n"
        if issues.isEmpty {
            body += "<p class=\"issues-none\">" + escape(strings.none) + "</p>\n"
        } else {
            body += "<ul class=\"issues\">\n"
            for issue in issues {
                body += "<li class=\"issue \(issue.state.rawValue)\">"
                body += "<span class=\"issue-state\" title=\"\(escape(issue.state == .open ? strings.open : strings.closed))\">"
                body += issue.state == .open ? "◯" : "✓"
                body += "</span><div class=\"issue-main\"><a class=\"issue-title\" href=\"\(href(.show(issue.number), nonce: nonce))\">"
                body += escape(issue.title) + "</a> <span class=\"issue-number\">#\(issue.number)</span>"
                body += labels(issue.labels)
                var meta: [String] = []
                if let author = issue.author { meta.append(strings.openedBy(author)) }
                if let updated = issue.updatedAt { meta.append(strings.updated(strings.relative(updated, now))) }
                if !issue.assignees.isEmpty { meta.append(issue.assignees.joined(separator: ", ")) }
                if !meta.isEmpty { body += "<div class=\"issue-meta\">" + escape(meta.joined(separator: " · ")) + "</div>" }
                body += "</div></li>\n"
            }
            body += "</ul>\n"
        }
        return PreviewHTML.page(title: repository, bodyClass: "markdown issues-page", body: body, extraCSS: css, media: media(title: repository))
    }

    /// One issue with its body and comments.
    public static func issue(_ issue: GitHubIssue, repository: String, nonce: String, now: Date,
                             strings: Strings = Strings()) -> String {
        var body = "<p class=\"issues-nav\"><a href=\"\(href(.list, nonce: nonce))\">← " + escape(strings.back) + "</a>"
        if let url = issue.url.flatMap(gitHubURL) {
            body += " · <a href=\"\(escape(url))\">" + escape(strings.onGitHub) + "</a>"
        }
        body += "</p>\n"
        body += "<h1 class=\"issue-heading\">" + escape(issue.title) + " <span class=\"issue-number\">#\(issue.number)</span></h1>\n"
        let stateText = issue.state == .open ? strings.open : (issue.stateReason == "NOT_PLANNED" ? strings.notPlanned : strings.closed)
        var line = "<p class=\"issue-line\"><span class=\"issue-badge \(issue.state.rawValue)\">" + escape(stateText) + "</span> "
        var meta: [String] = []
        if let author = issue.author { meta.append(strings.openedBy(author)) }
        if let created = issue.createdAt { meta.append(strings.relative(created, now)) }
        if let comments = issue.comments { meta.append(strings.comments(comments.count)) }
        line += escape(meta.joined(separator: " · ")) + "</p>\n"
        body += line
        if !issue.labels.isEmpty { body += "<p>" + labels(issue.labels) + "</p>\n" }
        if !issue.assignees.isEmpty {
            body += "<p class=\"issue-meta\">" + escape(strings.assignees + ": " + issue.assignees.joined(separator: ", ")) + "</p>\n"
        }
        // One budget of Mermaid diagrams for the whole page, as for a file: many comments of large diagrams cannot add
        // up past it.
        var budget = MermaidMap.Budget()
        body += comment(author: issue.author ?? "ghost", date: issue.createdAt, markdown: issue.body ?? "", now: now,
                        strings: strings, repository: repository, budget: &budget)
        var size = body.utf8.count
        for item in issue.comments ?? [] {
            let html = comment(author: item.author, date: item.createdAt, markdown: item.body, now: now, strings: strings,
                               repository: repository, budget: &budget)
            size += html.utf8.count
            guard size <= maxPageBytes else {
                body += "<p class=\"issues-message\">" + escape(strings.truncated) + "</p>\n"
                break
            }
            body += html
        }
        return PreviewHTML.page(title: "#\(issue.number) \(issue.title)", bodyClass: "markdown issues-page", body: body,
                                extraCSS: css, media: media(title: repository))
    }

    /// While `gh` answers, or what went wrong (with the list's header, so another filter or Refresh is a click away).
    public static func message(_ text: String, repository: String, filter: GitHubIssues.Filter?, back: Bool = true,
                               nonce: String, strings: Strings = Strings()) -> String {
        var body = filter.map { header(repository: repository, filter: $0, nonce: nonce, strings: strings) }
            ?? (back ? "<p class=\"issues-nav\"><a href=\"\(href(.list, nonce: nonce))\">← " + escape(strings.back) + "</a></p>\n" : "")
        body += "<p class=\"issues-message\">" + escape(text) + "</p>\n"
        return PreviewHTML.page(title: repository, bodyClass: "markdown issues-page", body: body, extraCSS: css, media: media(title: repository))
    }

    // MARK: Links

    static func href(_ action: Action, nonce: String) -> String {
        let rest: String
        switch action {
        case .show(let number): rest = "n-\(number)"
        case .list: rest = "list"
        case .filter(let filter): rest = "filter-" + filter.rawValue
        case .refresh: rest = "refresh"
        }
        return scheme + ":" + nonce + "-" + rest
    }

    /// What a `cmds-issue:NONCE-…` link of the page rendered with `nonce` asks for; nil for any other link.
    public static func action(of url: URL, nonce: String) -> Action? {
        guard url.scheme?.lowercased() == scheme, !nonce.isEmpty else { return nil }
        let text = url.absoluteString.dropFirst(scheme.count + 1)
        guard text.hasPrefix(nonce + "-") else { return nil }
        let rest = text.dropFirst(nonce.count + 1)
        if rest == "list" { return .list }
        if rest == "refresh" { return .refresh }
        if rest.hasPrefix("filter-"), let filter = GitHubIssues.Filter(rawValue: String(rest.dropFirst(7))) { return .filter(filter) }
        if rest.hasPrefix("n-"), let number = Int(rest.dropFirst(2)), number > 0 { return .show(number) }
        return nil
    }

    // MARK: Parts

    private static func header(repository: String, filter: GitHubIssues.Filter, nonce: String, strings: Strings) -> String {
        var html = "<div class=\"issues-head\"><span class=\"issues-repo\">" + escape(repository) + "</span><span class=\"issues-filters\">"
        let names: [(GitHubIssues.Filter, String)] = [(.open, strings.open), (.closed, strings.closed), (.all, strings.all)]
        html += names.map { item in
            item.0 == filter
                ? "<span class=\"on\">" + escape(item.1) + "</span>"
                : "<a href=\"\(href(.filter(item.0), nonce: nonce))\">" + escape(item.1) + "</a>"
        }.joined(separator: " · ")
        html += " · <a href=\"\(href(.refresh, nonce: nonce))\">" + escape(strings.refresh) + "</a>"
        if let url = issuesURL(repository) { html += " · <a href=\"\(escape(url))\">GitHub</a>" }
        html += "</span></div>\n"
        return html
    }

    private static func issuesURL(_ repository: String) -> String? {
        let parts = repository.split(separator: "/")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard parts.count == 2, parts.allSatisfy({ $0.unicodeScalars.allSatisfy(allowed.contains) }) else { return nil }
        return "https://github.com/\(parts[0])/\(parts[1])/issues"
    }

    private static func labels(_ labels: [GitHubIssue.Label]) -> String {
        labels.map { label in
            guard let color = label.color else { return " <span class=\"issue-label\">" + escape(label.name) + "</span>" }
            return " <span class=\"issue-label\" style=\"background:#\(color);color:\(textColor(on: color))\">" + escape(label.name) + "</span>"
        }.joined()
    }

    /// Black or white on the label's colour, as GitHub draws its labels: by the colour's perceived lightness (its sRGB
    /// channels weighted 0.2126, 0.7152, 0.0722) against 0.453 (GitHub's `--lightness-threshold`).
    static func textColor(on hex: String) -> String {
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return "#000" }
        func channel(_ shift: Int) -> Double { Double((value >> shift) & 0xFF) / 255 }
        let lightness = 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        return lightness > 0.453 ? "#000" : "#fff"
    }

    private static func comment(author: String, date: Date?, markdown: String, now: Date, strings: Strings,
                                repository: String, budget: inout MermaidMap.Budget) -> String {
        var html = "<div class=\"issue-comment\"><div class=\"issue-comment-head\">" + escape(author)
        if let date { html += " · " + escape(strings.relative(date, now)) }
        html += "</div><div class=\"issue-comment-body\">"
        if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            html += MarkdownHTML.render(IssueImages.asMarkdown(markdown, repository: repository), context: nil, budget: &budget)
        }
        html += "</div></div>\n"
        return html
    }

    /// An issue's own address on github.com (its `url` from `gh`), for Open on GitHub; nil for any other.
    public static func gitHubURL(_ text: String) -> String? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return PreviewHTML.safeURL(text)
    }

    private static func escape(_ text: String) -> String { PreviewHTML.escape(text) }

    static let css = """
        body.issues-page { max-width: 980px; }
        .issues-head { display: flex; flex-wrap: wrap; gap: 6px 16px; align-items: baseline; margin-bottom: 8px; }
        .issues-repo { font-weight: 600; font-size: 1.1em; }
        .issues-filters .on { font-weight: 600; }
        .issues-count, .issues-meta, .issue-meta, .issues-message, .issues-none { color: var(--muted); }
        ul.issues { list-style: none; padding: 0; margin: 0; border-top: 1px solid var(--border); }
        li.issue { display: flex; gap: 8px; padding: 8px 4px; border-bottom: 1px solid var(--border); margin: 0; }
        li.issue + li.issue { margin-top: 0; }
        .issue-state { flex: none; width: 1.2em; text-align: center; color: #1a7f37; }
        li.issue.closed .issue-state { color: #8250df; }
        .issue-main { min-width: 0; }
        .issue-title { font-weight: 600; color: var(--fg); }
        .issue-number { color: var(--muted); font-weight: 400; }
        .issue-label { display: inline-block; padding: 0 7px; border-radius: 2em; font-size: 12px; line-height: 18px;
          font-weight: 500; border: 1px solid var(--border); white-space: nowrap; }
        .issue-meta { font-size: 12px; margin-top: 2px; }
        .issue-badge { display: inline-block; padding: 2px 10px; border-radius: 2em; color: #fff; font-size: 13px;
          font-weight: 500; background: #1f883d; }
        .issue-badge.closed { background: #8250df; }
        h1.issue-heading { border-bottom: none; margin-bottom: 4px; }
        .issue-comment { border: 1px solid var(--border); border-radius: 6px; margin: 16px 0; }
        .issue-comment-head { padding: 6px 12px; background: var(--meta-bg); border-bottom: 1px solid var(--border);
          border-radius: 6px 6px 0 0; color: var(--muted); font-size: 13px; }
        .issue-comment-body { padding: 4px 16px; } .issue-comment-body:empty { display: none; }
        """
}
