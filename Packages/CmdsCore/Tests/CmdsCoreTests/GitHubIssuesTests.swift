@testable import CmdsCore
import XCTest

/// The issues pane's reading and pages (#1119), from JSON as `gh issue list/view --json` gives it.
final class GitHubIssuesTests: XCTestCase {
    private let list = """
    [{"author":{"id":"U1","is_bot":false,"login":"alice","name":"Alice"},"assignees":[{"id":"U2","login":"bob","name":"Bob"}],
      "createdAt":"2026-12-01T09:00:00Z","labels":[{"id":"L1","name":"bug","description":"","color":"d73a4a"},
      {"id":"L2","name":"odd","color":"red"}],"number":12,"state":"OPEN","stateReason":"","title":"Crash on <launch>",
      "updatedAt":"2026-12-19T09:00:00Z","url":"https://github.com/acme/tool/issues/12"},
     {"author":{"login":"carol"},"assignees":[],"createdAt":"2026-11-01T09:00:00Z","labels":[],"number":3,"state":"CLOSED",
      "stateReason":"NOT_PLANNED","title":"Old idea","updatedAt":"2026-12-19T11:00:00Z","url":"https://github.com/acme/tool/issues/3"}]
    """

    private let view = """
    {"author":{"login":"alice"},"assignees":[],"body":"Steps:\\n\\n1. Open it\\n2. <script>alert(1)</script>\\n\\n[x](cmds-issue:abc-n-5) [site](https://example.org)",
     "comments":[{"id":"C1","author":{"login":"bob"},"authorAssociation":"MEMBER","body":"Seen it **too**.","createdAt":"2026-12-02T09:00:00Z"}],
     "createdAt":"2026-12-01T09:00:00Z","labels":[{"name":"bug","color":"d73a4a"}],"number":12,"state":"OPEN","stateReason":"",
     "title":"Crash on <launch>","updatedAt":"2026-12-19T09:00:00Z","url":"https://github.com/acme/tool/issues/12"}
    """

    private let now = Date(timeIntervalSince1970: 1_797_682_800) // 2026-12-19T12:20:00Z

    func testArguments() {
        XCTAssertEqual(GitHubIssues.listArguments(repository: "acme/tool", filter: .open),
                       ["issue", "list", "--repo", "acme/tool", "--state", "open", "--search", "sort:updated-desc",
                        "--limit", "100", "--json",
                        "number,title,state,stateReason,author,labels,assignees,createdAt,updatedAt,url"])
        XCTAssertEqual(GitHubIssues.viewArguments(repository: "acme/tool", number: 12).prefix(5),
                       ["issue", "view", "12", "--repo", "acme/tool"])
        XCTAssertTrue(GitHubIssues.viewArguments(repository: "acme/tool", number: 12).last?.hasSuffix(",body,comments") == true)
    }

    func testTheListNewestUpdatedFirst() throws {
        let issues = try GitHubIssues.parseList(Data(list.utf8))
        XCTAssertEqual(issues.map(\.number), [3, 12])
        let bug = try XCTUnwrap(issues.last)
        XCTAssertEqual(bug.state, .open)
        XCTAssertNil(bug.stateReason)
        XCTAssertEqual(bug.author, "alice")
        XCTAssertEqual(bug.assignees, ["bob"])
        // A colour that is not six hex digits is left out.
        XCTAssertEqual(bug.labels, [GitHubIssue.Label(name: "bug", color: "d73a4a"), GitHubIssue.Label(name: "odd", color: nil)])
        XCTAssertNil(bug.body)
        XCTAssertNil(bug.comments)
        XCTAssertEqual(issues.first?.state, .closed)
        XCTAssertEqual(issues.first?.stateReason, "NOT_PLANNED")
        XCTAssertThrowsError(try GitHubIssues.parseList(Data(#"{"message":"x"}"#.utf8)))
    }

    func testAnIssueWithItsComments() throws {
        let issue = try GitHubIssues.parseIssue(Data(view.utf8))
        XCTAssertEqual(issue.number, 12)
        XCTAssertTrue(issue.body?.hasPrefix("Steps:") == true)
        XCTAssertEqual(issue.comments, [GitHubIssue.Comment(author: "bob", body: "Seen it **too**.",
                                                            createdAt: GitHubIssues.date("2026-12-02T09:00:00Z"))])
    }

    func testFailuresAsAPersonReadsThem() {
        XCTAssertEqual(GitHubIssues.failure(stderr: "To get started with GitHub CLI, please run:  gh auth login", status: 4),
                       .notSignedIn)
        XCTAssertEqual(GitHubIssues.failure(stderr: "GraphQL: Could not resolve to a Repository with the name 'acme/nope'.", status: 1),
                       .notFound)
        XCTAssertEqual(GitHubIssues.failure(stderr: "the 'acme/tool' repository has disabled issues", status: 1), .issuesOff)
        XCTAssertEqual(GitHubIssues.failure(stderr: "", status: nil), .timedOut)
        XCTAssertEqual(GitHubIssues.failure(stderr: "error connecting to api.github.com: could not resolve host", status: 1), .offline)
        XCTAssertEqual(GitHubIssues.failure(stderr: "something else\nmore", status: 1), .other("something else"))
        XCTAssertEqual(GitHubIssues.failure(stderr: "", status: 1).text, "The GitHub CLI failed.")
    }

    func testTheListPage() throws {
        let issues = try GitHubIssues.parseList(Data(list.utf8))
        let html = IssuesHTML.list(issues, repository: "acme/tool", filter: .all, limited: false, nonce: "abc", now: now)
        // Titles are text.
        XCTAssertTrue(html.contains("Crash on &lt;launch&gt;"))
        XCTAssertFalse(html.contains("<launch>"))
        XCTAssertTrue(html.contains(#"href="cmds-issue:abc-n-12""#))
        XCTAssertTrue(html.contains(#"href="cmds-issue:abc-filter-open""#))
        XCTAssertTrue(html.contains(#"<span class="on">All</span>"#))
        XCTAssertTrue(html.contains(#"href="https://github.com/acme/tool/issues""#))
        // A dark red label with white text; a label without a colour plain.
        XCTAssertTrue(html.contains(#"style="background:#d73a4a;color:#fff">bug</span>"#))
        XCTAssertTrue(html.contains(#"<span class="issue-label">odd</span>"#))
        XCTAssertTrue(html.contains("opened by alice · updated 3 h ago · bob"))
        XCTAssertTrue(html.contains("2 issues"))
        // Pictures only from GitHub's own hosts: an address in an issue cannot learn who read it.
        XCTAssertTrue(html.contains("img-src https://github.com https://user-images.githubusercontent.com "))
        XCTAssertFalse(html.contains("img-src *"))
        // Not GitHub's image proxy, which fetches anyone's address on each view.
        XCTAssertFalse(html.contains("camo"))
        XCTAssertFalse(html.contains("*.githubusercontent.com"))
        let none = IssuesHTML.list([], repository: "acme/tool", filter: .open, limited: false, nonce: "abc", now: now)
        XCTAssertTrue(none.contains("0 open issues"))
        XCTAssertTrue(none.contains("No issues."))
    }

    func testNotes() {
        // While a list is read: its header, so another filter or Refresh is a click away.
        let reading = IssuesHTML.message("Reading…", repository: "acme/tool", filter: .closed, nonce: "abc")
        XCTAssertTrue(reading.contains("cmds-issue:abc-refresh"))
        // An issue that could not be read: back to the list.
        let failed = IssuesHTML.message("<gh> failed", repository: "acme/tool", filter: nil, nonce: "abc")
        XCTAssertTrue(failed.contains("cmds-issue:abc-list"))
        XCTAssertTrue(failed.contains("&lt;gh&gt; failed"))
        // A folder in no repository: no list to go back to.
        let none = IssuesHTML.message("Not a repository", repository: "notes", filter: nil, back: false, nonce: "abc")
        XCTAssertFalse(none.contains("cmds-issue:"))
        XCTAssertTrue(none.contains("Not a repository"))
    }

    func testTheIssuePage() throws {
        let issue = try GitHubIssues.parseIssue(Data(view.utf8))
        let html = IssuesHTML.issue(issue, repository: "acme/tool", nonce: "abc", now: now)
        XCTAssertTrue(html.contains(#"href="cmds-issue:abc-list""#))
        XCTAssertTrue(html.contains(#"href="https://github.com/acme/tool/issues/12""#))
        // The body as Markdown: raw HTML shown as text, a link of the pane's scheme written in it dropped.
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains(#"href="cmds-issue:abc-n-5""#))
        XCTAssertTrue(html.contains(#"href="https://example.org""#))
        XCTAssertTrue(html.contains("<strong>too</strong>"))
        XCTAssertTrue(html.contains("1 comment"))
        // Another host's or a non-https address: no "Open on GitHub".
        var other = issue
        other.url = "javascript:alert(1)"
        XCTAssertFalse(IssuesHTML.issue(other, repository: "acme/tool", nonce: "abc", now: now).contains("Open on GitHub"))
        var closed = issue
        closed.state = .closed
        closed.stateReason = "NOT_PLANNED"
        XCTAssertTrue(IssuesHTML.issue(closed, repository: "acme/tool", nonce: "abc", now: now).contains("Closed as not planned"))
    }

    func testLinksOfThePageOnly() {
        func action(_ text: String) -> IssuesHTML.Action? { IssuesHTML.action(of: URL(string: text)!, nonce: "abc") }
        XCTAssertEqual(action("cmds-issue:abc-n-12"), .show(12))
        XCTAssertEqual(action("cmds-issue:abc-list"), .list)
        XCTAssertEqual(action("cmds-issue:abc-refresh"), .refresh)
        XCTAssertEqual(action("cmds-issue:abc-filter-closed"), .filter(.closed))
        XCTAssertNil(action("cmds-issue:xyz-n-12"))
        XCTAssertNil(action("cmds-issue:abc-n-0"))
        XCTAssertNil(action("cmds-issue:abc-filter-mine"))
        XCTAssertNil(action("https://github.com/acme/tool/issues/12"))
        XCTAssertNil(IssuesHTML.action(of: URL(string: "cmds-issue:-list")!, nonce: ""))
    }

    func testLabelTextColour() {
        XCTAssertEqual(IssuesHTML.textColor(on: "ffffff"), "#000")
        XCTAssertEqual(IssuesHTML.textColor(on: "0e8a16"), "#fff")
        XCTAssertEqual(IssuesHTML.textColor(on: "fbca04"), "#000")
        XCTAssertEqual(IssuesHTML.textColor(on: "zzzzzz"), "#000")
    }

    func testTheRepositoryOfAFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("issues-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "[remote \"origin\"]\n\turl = git@github.com:acme/tool.git\n".write(to: folder.appendingPathComponent(".git/config"),
                                                                              atomically: true, encoding: .utf8)
        XCTAssertEqual(GitRemote.repository(inFolder: folder.path), "acme/tool")
        let sub = folder.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        XCTAssertEqual(GitRemote.repository(inFolder: sub.path), "acme/tool")
        try "[remote \"origin\"]\n\turl = https://gitlab.com/acme/tool.git\n".write(to: folder.appendingPathComponent(".git/config"),
                                                                                    atomically: true, encoding: .utf8)
        XCTAssertNil(GitRemote.repository(inFolder: folder.path))
        // A repository inside another (a submodule, a checkout in a checkout): its own, from its root.
        let inner = folder.appendingPathComponent("vendor/lib")
        try FileManager.default.createDirectory(at: inner.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = https://github.com/acme/lib\n".write(to: inner.appendingPathComponent(".git/config"),
                                                                           atomically: true, encoding: .utf8)
        XCTAssertEqual(GitRemote.repository(inFolder: inner.path), "acme/lib")
        XCTAssertEqual(GitRemote.repository(inFolder: inner.path + "/"), "acme/lib")
    }

    func testGitHubPicturesShow() {
        let tag = #"<img width="640" alt="Screenshot [1]" src="https://github.com/user-attachments/assets/0d9e-a1">"#
        XCTAssertEqual(IssuesHTML.imagesAsMarkdown("Look:\n" + tag + " here"),
                       "Look:\n![Screenshot 1](https://github.com/user-attachments/assets/0d9e-a1) here")
        // Anyone else's address stays a tag (shown as text), also GitHub's image proxy.
        let other = #"<img src="https://tracker.example/p.gif">"#
        XCTAssertEqual(IssuesHTML.imagesAsMarkdown(other), other)
        let proxied = #"<img src="https://camo.githubusercontent.com/abc/def">"#
        XCTAssertEqual(IssuesHTML.imagesAsMarkdown(proxied), proxied)
        // In fenced code: as written.
        let code = "```html\n" + tag + "\n```"
        XCTAssertEqual(IssuesHTML.imagesAsMarkdown(code), code)
        // Drawn as a picture on the page.
        let issue = GitHubIssue(number: 1, title: "t", state: .open, stateReason: nil, author: "a", labels: [], assignees: [],
                                createdAt: nil, updatedAt: nil, url: nil, body: tag, comments: [])
        XCTAssertTrue(IssuesHTML.issue(issue, repository: "acme/tool", nonce: "abc", now: now)
            .contains(#"<img src="https://github.com/user-attachments/assets/0d9e-a1" alt="Screenshot 1">"#))
    }

    func testAVeryLongIssueIsCut() {
        let long = String(repeating: "word ", count: 200_000) // 1 MB a comment
        let comments = (0..<20).map { _ in GitHubIssue.Comment(author: "a", body: long, createdAt: nil) }
        let issue = GitHubIssue(number: 1, title: "t", state: .open, stateReason: nil, author: "a", labels: [], assignees: [],
                                createdAt: nil, updatedAt: nil, url: nil, body: "first", comments: comments)
        let html = IssuesHTML.issue(issue, repository: "acme/tool", nonce: "abc", now: now)
        XCTAssertLessThan(html.utf8.count, 9 << 20)
        XCTAssertTrue(html.contains("The rest is too long to show here"))
    }
}
