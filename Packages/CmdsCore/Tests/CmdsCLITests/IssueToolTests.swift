import XCTest
@testable import cmds_cli
import CmdsCore

/// `track_issue` (#545) against a fake gh and git: nothing reaches GitHub.
final class IssueToolTests: XCTestCase {
    private var calls: [(String, [String], String?)] = []
    private var visibility = "PRIVATE"
    private var remote = "git@github.com:acme/shop.git"
    private var linked = true
    private var issuesOn = "true"
    private var kind = "Issue"

    private func fake(_ executable: String, _ arguments: [String], _ directory: String, _ input: String?) throws -> IssueTool.Output {
        calls.append((executable, arguments, input))
        func ok(_ out: String) -> IssueTool.Output { IssueTool.Output(status: 0, out: out, err: "") }
        if executable.hasSuffix("git") {
            return arguments == ["remote"] ? ok("origin\n") : ok(remote + "\n")
        }
        switch Array(arguments.prefix(2)) {
        case ["repo", "view"]: return ok(visibility.isEmpty ? "" : "\(visibility) \(issuesOn)\n")
        case ["issue", "create"]: return ok("https://github.com/acme/shop/issues/12\n")
        case ["issue", "list"]: return ok("#3 Login fails\n")
        case ["api", "graphql"]:
            let query = arguments.first { $0.hasPrefix("query=") } ?? ""
            if query.contains("addProjectV2ItemById") {
                return ok(#"{"data":{"addProjectV2ItemById":{"item":{"id":"ITEM"}}}}"#)
            }
            if query.contains("updateProjectV2ItemFieldValue") { return ok(#"{"data":{}}"#) }
            if query.contains("issueOrPullRequest") {
                return ok(#"{"data":{"repository":{"issueOrPullRequest":{"__typename":""# + kind + #""}}}}"#)
            }
            let projects = linked ? #"[{"id":"P","title":"Shop","closed":false,"fields":{"nodes":[{"id":"S","name":"Status","dataType":"SINGLE_SELECT","options":[{"id":"o1","name":"Todo"},{"id":"o2","name":"In Progress"},{"id":"o3","name":"Done"}]},{"id":"D1","name":"Start date","dataType":"DATE"},{"id":"D2","name":"Target date","dataType":"DATE"},{}]}}]"# : "[]"
            return ok(#"{"data":{"repository":{"issue":{"id":"I"},"projectsV2":{"nodes":"# + projects + "}}}}")
        default: return ok("")
        }
    }

    private func tool() -> IssueTool {
        var tool = IssueTool(directory: "/tmp/shop", gh: "/opt/homebrew/bin/gh", git: "/usr/bin/git") { [unowned self] in
            try self.fake($0, $1, $2, $3)
        }
        tool.now = Date(timeIntervalSince1970: 1_796_000_000)  // 2026-12-01 UTC
        return tool
    }

    private func fields(_ json: String) -> [String: JSONValue] {
        guard case .object(let fields) = try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else { return [:] }
        return fields
    }

    private func values(_ field: String) -> [String] {
        calls.filter { $0.1.contains("field=\(field)") }.compactMap { $0.1.first { $0.hasPrefix("value=") } }
    }

    func testCreateSetsStatusAndDates() throws {
        let result = try tool().perform(fields(#"{"action":"create","title":"Add export","body":"The user asked for CSV."}"#))
        XCTAssertTrue(result.hasPrefix("Created #12 in acme/shop"), result)
        XCTAssertTrue(result.contains("On Shop: status in_progress, start "), result)
        let create = try XCTUnwrap(calls.first { $0.1.starts(with: ["issue", "create"]) })
        XCTAssertEqual(create.1, ["issue", "create", "-R", "acme/shop", "--title", "Add export", "--body-file", "-"])
        XCTAssertEqual(create.2, "The user asked for CSV.", "the body goes on stdin, never as an argument")
        XCTAssertEqual(values("S"), ["value=o2"])
        let start = IssueTracking.day(Date(timeIntervalSince1970: 1_796_000_000))
        XCTAssertEqual(values("D1"), ["value=\(start)"])
        XCTAssertEqual(values("D2"), ["value=\(IssueTracking.day(Date(timeIntervalSince1970: 1_796_000_000), plus: 7))"])
    }

    func testPublicRepositoryNeedsTheUsersYes() throws {
        visibility = "PUBLIC"
        XCTAssertThrowsError(try tool().perform(fields(#"{"action":"create","title":"Add export"}"#))) { error in
            XCTAssertTrue((error as? IssueTool.Failure)?.message.contains("is public") == true)
        }
        XCTAssertFalse(calls.contains { $0.1.starts(with: ["issue", "create"]) })
        XCTAssertNoThrow(try tool().perform(fields(#"{"action":"create","title":"Add export","public":true}"#)))
        // Fails closed: when GitHub cannot say, it is treated as public.
        visibility = ""
        XCTAssertThrowsError(try tool().perform(fields(#"{"action":"create","title":"Add export"}"#))) { error in
            XCTAssertTrue((error as? IssueTool.Failure)?.message.contains("could not tell") == true)
        }
        XCTAssertNil(IssueTracking.repository(fromRemote: "https://github.com/-w/x"))
    }

    func testAProcessThatHangsIsStopped() {
        let start = Date()
        XCTAssertThrowsError(try IssueTool.runProcess("/bin/sleep", ["10"], "/tmp", nil, timeout: 0.5))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testCloseCommentsClosesAndSetsDone() throws {
        let result = try tool().perform(fields(#"{"action":"close","number":12,"comment":"Shipped in 1.2"}"#))
        XCTAssertTrue(result.hasPrefix("Closed #12 in acme/shop (commented)"), result)
        XCTAssertTrue(calls.contains { $0.1 == ["issue", "comment", "12", "-R", "acme/shop", "--body-file", "-"] && $0.2 == "Shipped in 1.2" })
        XCTAssertTrue(calls.contains { $0.1 == ["issue", "close", "12", "-R", "acme/shop"] })
        XCTAssertEqual(values("S"), ["value=o3"])
    }

    func testNeverTouchesAPullRequest() {
        kind = "PullRequest"
        XCTAssertThrowsError(try tool().perform(fields(##"{"action":"close","number":"#12"}"##))) { error in
            XCTAssertTrue((error as? IssueTool.Failure)?.message.contains("pull request") == true)
        }
        XCTAssertFalse(calls.contains { $0.1.first == "issue" })
    }

    func testIssuesTurnedOffAndOtherRemotes() throws {
        issuesOn = "false"
        XCTAssertThrowsError(try tool().perform(fields(#"{"action":"create","title":"x","public":true}"#))) { error in
            XCTAssertTrue((error as? IssueTool.Failure)?.message.contains("turned off") == true)
        }
        XCTAssertFalse(calls.contains { $0.1.starts(with: ["issue", "create"]) })
        XCTAssertThrowsError(try tool().perform(fields(#"{"action":"list","directory":"relative/path"}"#)))
        XCTAssertEqual(IssueTracking.repository(fromRemote: "ssh://git@ssh.github.com:443/acme/shop.git").map { "\($0.owner)/\($0.name)" }, "acme/shop")
    }

    func testWithoutAProjectOrGitHub() throws {
        linked = false
        XCTAssertTrue(try tool().perform(fields(#"{"action":"create","title":"x"}"#)).contains("No GitHub Project is linked"))
        remote = "https://gitlab.com/acme/shop.git"
        XCTAssertThrowsError(try tool().perform(fields(#"{"action":"list"}"#)))
    }

    func testRefusesBadInput() {
        for json in [#"{"action":"delete"}"#, #"{"action":"create","title":"a\nb"}"#, #"{"action":"update"}"#, #"{"action":"update","number":3}"#, #"{"action":"close","number":1.5}"#,
                     #"{"action":"update","number":3,"target":"next week"}"#, #"{"action":"create","title":"x","body":"\u0007"}"#] {
            XCTAssertThrowsError(try tool().perform(fields(json)), json)
        }
        XCTAssertFalse(calls.contains { $0.1.starts(with: ["issue", "create"]) })
    }

    func testListAndRepositoryURLs() throws {
        XCTAssertEqual(try tool().perform(fields(#"{"action":"list"}"#)), "Open issues in acme/shop:\n#3 Login fails")
        XCTAssertEqual(IssueTracking.repository(fromRemote: "https://github.com/acme/shop").map { "\($0.owner)/\($0.name)" }, "acme/shop")
        XCTAssertEqual(IssueTracking.repository(fromRemote: "ssh://git@github.com/acme/shop.git/").map { "\($0.owner)/\($0.name)" }, "acme/shop")
        XCTAssertNil(IssueTracking.repository(fromRemote: "https://github.com/acme/../etc"))
        XCTAssertNil(IssueTracking.repository(fromRemote: "https://github.com/acme/shop/extra"))
        XCTAssertEqual(IssueTracking.createdNumber("https://github.com/Acme/Shop/issues/4\n", owner: "acme", name: "shop"), 4)
        XCTAssertNil(IssueTracking.createdNumber("https://github.com/other/repo/issues/4\n", owner: "acme", name: "shop"))
        XCTAssertEqual(IssueTracking.validDay("2026-02-29"), nil)
        XCTAssertEqual(IssueTracking.validDay("2028-02-29"), "2028-02-29")
    }
}
