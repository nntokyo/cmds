import XCTest
@testable import CmdsCore

/// `cmds roadmap` and `cmds team map` (#852; maps-detail.md Phase 2 "generated diagrams").
final class MapSourcesTests: XCTestCase {
    private let today = DayNumber(year: 2026, month: 12, day: 17)
    private func day(_ iso: String) -> DayNumber { DayNumber(iso: iso)! }

    private func lines(_ output: [String]) -> [MermaidMap.Line] {
        MermaidMap.prepare(Array(output.dropFirst().dropLast()), firstLine: 2)!.lines
    }

    // MARK: MermaidText

    func testLabelsAreTextNeverSyntax() {
        let hostile = "a: b; c # d % e (f) [g] {h} <i> \"j\" `k` |l| \\m *n* ~o =p &q"
        let label = MermaidText.label(hostile, limit: 200)
        let bare = label.replacingOccurrences(of: #"#[0-9]+;"#, with: "", options: .regularExpression)
        for character in ":;#%()[]{}<>\"`|\\*~=&" { XCTAssertFalse(bare.contains(character), "\(character) in \(label)") }
        XCTAssertEqual(MermaidMap.cleanLabel(label), hostile)
        XCTAssertEqual(MermaidText.label("one\ntwo\r\nthree\u{202E}\u{0007}  four"), "one two three four")
        XCTAssertEqual(MermaidText.label("  \n "), "untitled")
        XCTAssertEqual(MermaidText.label(String(repeating: "x", count: 30), limit: 10), String(repeating: "x", count: 9) + "…")
    }

    func testKeywordsAtTheStartAreCoded() {
        let keywords = MermaidText.ganttKeywords
        XCTAssertEqual(MermaidText.label("Section headers", keywords: keywords), "#83;ection headers")
        XCTAssertEqual(MermaidText.label("title bar", keywords: keywords), "#116;itle bar")
        XCTAssertEqual(MermaidText.label("Excludes: weekends", keywords: keywords), "#69;xcludes#58; weekends")
        XCTAssertEqual(MermaidText.label("Fix the title", keywords: keywords), "Fix the title")
        XCTAssertEqual(MermaidText.label("Section headers"), "Section headers")
    }

    // MARK: RoadmapSource

    func testIssuesAndProjectDatesFromGH() throws {
        let list = Data("""
            [{"number":3,"title":"Open one","state":"OPEN","milestone":{"title":"v1"},"labels":[{"name":"bug"}]},
             {"number":4,"title":"Shut","state":"CLOSED","milestone":null,"labels":[]},
             {"title":"no number"}]
            """.utf8)
        guard case .success(let issues) = RoadmapSource.issues(fromIssueList: list) else { return XCTFail("not read") }
        XCTAssertEqual(issues, [IssueRecord(number: 3, title: "Open one", milestone: "v1", labels: ["bug"]),
                                IssueRecord(number: 4, title: "Shut", closed: true)])
        let items = Data("""
            {"items":[
              {"content":{"type":"Issue","number":3,"repository":"o/r"},"start date":"2026-12-01","target date":"2026-12-20"},
              {"content":{"type":"Issue","number":4,"repository":"other/r"},"start date":"2026-12-01"},
              {"content":{"type":"PullRequest","number":5,"repository":"o/r"},"start date":"2026-12-01"},
              {"content":{"type":"Issue","number":6,"repository":"O/R"},"start":"2026-12-02T00:00:00Z"},
              {"content":{"type":"Issue","number":7,"repository":"o/r"},"start date":"soon"}
            ]}
            """.utf8)
        guard case .success(let dates) = RoadmapSource.projectDates(fromItemList: items, repository: "o/r",
                                                                    startFields: ["start date", "start"], targetFields: ["Target date"])
        else { return XCTFail("not read") }
        XCTAssertEqual(Set(dates.keys), [3, 6])
        XCTAssertEqual(dates[3]?.start, day("2026-12-01"))
        XCTAssertEqual(dates[3]?.target, day("2026-12-20"))
        XCTAssertEqual(dates[6]?.start, day("2026-12-02"))
        XCTAssertNil(dates[6]?.target)
        XCTAssertEqual(RoadmapSource.issues(fromIssueList: Data("{}".utf8)), .failure(RoadmapSource.Failure("gh issue list did not answer with a list")))
    }

    func testRoadmapBarsStatusesAndSections() throws {
        let issues = [
            IssueRecord(number: 1, title: "Done thing", closed: true, milestone: "v1", start: day("2026-12-01"), target: day("2026-12-05")),
            IssueRecord(number: 2, title: "Started", milestone: "v2", start: day("2026-12-10"), target: day("2026-12-31")),
            IssueRecord(number: 3, title: "Later", milestone: "v1", start: day("2027-01-05")),
            IssueRecord(number: 4, title: "Only a target", target: day("2027-02-01")),
            IssueRecord(number: 5, title: "Undated"),
            IssueRecord(number: 6, title: "Backwards", start: day("2026-12-20"), target: day("2026-12-01")),
        ]
        guard case .success(let output) = RoadmapSource.write(issues, title: "Plan: Q1", today: today) else { return XCTFail("not written") }
        XCTAssertEqual(output.lines, [
            "```mermaid", "gantt",
            "  title Plan#58; Q1",
            "  dateFormat YYYY-MM-DD",
            "  section v1",
            "    Done thing #1 :done, 2026-12-01, 2026-12-06",
            "    Later #3 :2027-01-05, 2027-01-06",
            "  section v2",
            "    Started #2 :active, 2026-12-10, 2027-01-01",
            "  section Other",
            "    Backwards #6 :2026-12-20, 2026-12-21",
            "    Only a target #4 :2027-02-01, 2027-02-02",
            "  %% no dates: #5",
            "```",
        ])
        XCTAssertEqual(output.items, 5)
        XCTAssertEqual(output.undated, [5])
        let map = try Roadmap.parse(lines(output.lines)).get()
        XCTAssertEqual(map.tasks.map(\.issue), [1, 3, 2, 6, 4])
        XCTAssertEqual(map.tasks.map(\.section), ["v1", "v1", "v2", "Other", "Other"])
        XCTAssertEqual(map.title, "Plan: Q1")
    }

    func testRoadmapLabelSections() throws {
        let issues = [
            IssueRecord(number: 1, title: "A", labels: ["UI", "bug"], start: day("2026-12-01")),
            IssueRecord(number: 2, title: "B", milestone: "v1", labels: ["bug"], start: day("2026-12-02")),
            IssueRecord(number: 3, title: "C", labels: ["docs"], start: day("2026-12-03")),
        ]
        guard case .success(let output) = RoadmapSource.write(issues, labels: ["bug", "ui", "empty"], today: today) else { return XCTFail() }
        let map = try Roadmap.parse(lines(output.lines)).get()
        XCTAssertEqual(map.tasks.map(\.section), ["bug", "bug", "Other"])
        XCTAssertEqual(map.tasks.map(\.issue), [1, 2, 3])
        XCTAssertFalse(output.lines.contains("  section empty"))
        // Without labels or milestones: no sections.
        guard case .success(let plain) = RoadmapSource.write([issues[0], issues[2]], today: today) else { return XCTFail() }
        XCTAssertFalse(plain.lines.contains { $0.contains("section") })
    }

    func testHostileTitlesStayTitles() throws {
        let titles = [
            "Section 9: break the chart", "title hijack", "click x href https://evil.example", "dateFormat DD",
            "a %% comment", "a ; b # c : d", "Fix #12 then #13", "```\n# heading", "excludes weekends",
            "\u{202E}reversed", "x :done, 2020-01-01, 2030-01-01", "<script>alert(1)</script>", "accTitle: x",
        ]
        let issues = titles.enumerated().map { IssueRecord(number: 100 + $0.offset, title: $0.element, start: day("2026-12-01")) }
        guard case .success(let output) = RoadmapSource.write(issues, today: today) else { return XCTFail("not written") }
        let map = try Roadmap.parse(lines(output.lines)).get()
        XCTAssertEqual(map.tasks.count, titles.count)
        XCTAssertNil(map.title)
        XCTAssertTrue(map.tasks.allSatisfy { $0.section == nil && $0.start == self.day("2026-12-01") && $0.end == self.day("2026-12-02") })
        // The issue link is the issue's own number, not a number in its title.
        XCTAssertEqual(map.tasks.map(\.issue), issues.map(\.number))
        XCTAssertTrue(map.tasks.contains { $0.label == "Fix #12 then #13 #106" })
        for line in output.lines.dropFirst(4).dropLast() {
            XCTAssertTrue(line.hasPrefix("    "), line)
            XCTAssertFalse(line.contains("%%"), line)
            XCTAssertEqual(line.filter { $0 == ":" }.count, 1, line)
        }
    }

    func testReviewCases() throws {
        // A leading date is lexed as a date by Mermaid; leading Unicode spaces hide a keyword; labels repeat.
        let titles = ["2026-12-24 launch", "\u{00A0}section evil", "\u{3000}title hijack", "\u{2003}\u{2003}click me"]
        let issues = titles.enumerated().map { IssueRecord(number: $0.offset + 1, title: $0.element, labels: ["bug"], start: day("2026-12-01")) }
        guard case .success(let output) = RoadmapSource.write(issues, labels: ["bug", "Bug", "Other", "other"], today: today) else {
            return XCTFail("not written")
        }
        XCTAssertEqual(output.lines.filter { $0.hasPrefix("  section") }, ["  section bug"])
        XCTAssertTrue(output.lines.contains("    #50;026-12-24 launch #1 :active, 2026-12-01, 2026-12-02"))
        XCTAssertTrue(output.lines.contains("    #115;ection evil #2 :active, 2026-12-01, 2026-12-02"))
        XCTAssertTrue(output.lines.contains("    #116;itle hijack #3 :active, 2026-12-01, 2026-12-02"))
        XCTAssertTrue(output.lines.contains("    #99;lick me #4 :active, 2026-12-01, 2026-12-02"))
        guard case .success(let other) = RoadmapSource.write(issues, labels: ["Other"], today: today) else { return XCTFail() }
        XCTAssertEqual(other.lines.filter { $0.hasPrefix("  section") }, ["  section Other"])
        // A group called "Mindmap…" is not read as the block's first word.
        let board = TeamBoardInfo(members: [member("p1", group: "Mindmap work")], at: now)
        guard case .success(let map) = TeamMapSource.write(board, orders: [], names: true) else { return XCTFail() }
        XCTAssertEqual(map.lines[3], "    #77;indmap work")
        XCTAssertEqual(MermaidText.label("42 things"), "42 things")
    }

    func testRoadmapWithoutDatesFails() {
        XCTAssertEqual(RoadmapSource.write([IssueRecord(number: 1, title: "x")], today: today),
                       .failure(RoadmapSource.Failure("none of the 1 issues has a start or target date")))
        XCTAssertEqual(RoadmapSource.write([], today: today), .failure(RoadmapSource.Failure("no issues")))
    }

    func testManyUndatedAreCounted() throws {
        var issues = (1...60).map { IssueRecord(number: $0, title: "u\($0)") }
        issues.append(IssueRecord(number: 99, title: "dated", start: day("2026-12-01")))
        guard case .success(let output) = RoadmapSource.write(issues, today: today) else { return XCTFail() }
        XCTAssertTrue(output.lines[output.lines.count - 2].hasSuffix("#50 and 10 more"))
    }

    // MARK: TeamMapSource

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func member(_ pane: String, group: String?, title: String = "secret folder", state: MemberState = .working,
                        minutes: Double = 5, isSelf: Bool = false) -> TeamMember {
        TeamMember(pane: pane, tag: "t" + pane, workspace: "w" + pane.dropFirst(), workspaceTitle: title, group: group,
                   kind: .claude, state: state, since: now.addingTimeInterval(-minutes * 60),
                   error: state == .error ? TurnError(kind: .api, line: "pane text") : nil, last: "last line text", isSelf: isSelf)
    }

    /// #861: a member's devices are its children; their names only with `names`.
    func testTeamMapDevices() throws {
        var first = member("p1", group: "Apps")
        first.devices = ["Pixel 9", "mindmap phone"]
        let board = TeamBoardInfo(members: [first, member("p2", group: "Apps")], at: now)
        guard case .success(let named) = TeamMapSource.write(board, orders: [], names: true) else { return XCTFail() }
        XCTAssertEqual(named.items, 6)
        XCTAssertTrue(named.lines.contains("        device · Pixel 9"), named.lines.joined(separator: "\n"))
        guard case .success(let plain) = TeamMapSource.write(board, orders: [], names: false) else { return XCTFail() }
        XCTAssertTrue(plain.lines.contains("        device · device 1"))
        XCTAssertFalse(plain.lines.joined().contains("Pixel"))
    }

    func testTeamMapShapeWithoutNames() throws {
        let board = TeamBoardInfo(members: [
            member("p1", group: "Clients: (A)"), member("p2", group: nil, state: .error, minutes: 125),
            member("p3", group: "Clients: (A)", isSelf: true), member("p4", group: "Ops"),
        ], at: now, paneText: false)
        var waiting = TeamOrder(id: "q1", from: "p3", toTag: "tp1", toPane: "p1", toWorkspace: "w1", text: "do the secret thing",
                                queuedAt: now, checkAt: nil)
        waiting.outcome = .waiting
        var delivered = TeamOrder(id: "q2", from: "p3", toTag: "tp1", toPane: "p1", toWorkspace: "w1", text: "x", queuedAt: now,
                                  checkAt: now.addingTimeInterval(600))
        delivered.outcome = .delivered
        var finished = TeamOrder(id: "q3", from: "p3", toTag: "tp4", toPane: "p4", toWorkspace: "w4", text: "x", queuedAt: now, checkAt: nil)
        finished.outcome = .delivered
        guard case .success(let output) = TeamMapSource.write(board, orders: [waiting, delivered, finished], names: false) else {
            return XCTFail("not written")
        }
        XCTAssertEqual(output.lines, [
            "```mermaid", "mindmap", "  team",
            "    group 1",
            "      p1 · tp1 · w1 · claude · working 5m",
            "        q1 · waiting",
            "        q2 · delivered · check in 10m",
            "      p3 · tp3 · w3 · claude · self",
            "    group 2",
            "      p4 · tp4 · w4 · claude · working 5m",
            "    no group",
            "      p2 · tp2 · w2 · claude · error/api 2h 05m",
            "```",
        ])
        let text = output.lines.joined(separator: "\n")
        for secret in ["secret", "Clients", "last line", "pane text"] { XCTAssertFalse(text.contains(secret), secret) }
        XCTAssertEqual(output.items, 10)
    }

    func testTeamMapNamesOnlyWhenAllowed() throws {
        let board = TeamBoardInfo(members: [member("p1", group: "Clients: (A)", title: "web [beta] {x}")], at: now)
        guard case .success(let output) = TeamMapSource.write(board, orders: [], names: true) else { return XCTFail() }
        XCTAssertEqual(output.lines[3], "    Clients#58; #40;A#41;")
        XCTAssertEqual(output.lines[4], "      p1 · tp1 · web #91;beta#93; #123;x#125; · claude · working 5m")
        let map = try MindMap.parse(lines(output.lines)).get()
        XCTAssertEqual(map.nodes.map(\.label), ["team", "Clients: (A)", "p1 · tp1 · web [beta] {x} · claude · working 5m"])
        XCTAssertEqual(map.nodes.map(\.shape), [.plain, .plain, .plain])
        XCTAssertFalse(output.lines.joined().contains("last line"))
        XCTAssertEqual(TeamMapSource.write(TeamBoardInfo(members: [], at: now), orders: [], names: true),
                       .failure(TeamMapSource.Failure("no panes on the team board")))
    }

    // MARK: Issue links in the preview

    func testCodedHashIsNotAnIssueLink() throws {
        let gantt = "dateFormat YYYY-MM-DD\nFix #35;12 #40 :2026-12-01, 1d\nOnly #35;7 :1d"
        let tasks = try Roadmap.parse(lines(["```", "gantt"] + gantt.split(separator: "\n").map(String.init) + ["```"])).get().tasks
        XCTAssertEqual(tasks.map(\.issue), [40, nil])
        XCTAssertEqual(tasks[0].label, "Fix #12 #40")
        let mind = try MindMap.parse(lines(["```", "mindmap", "root", "  a #35;5", "  b #6", "```"])).get()
        XCTAssertEqual(mind.nodes.map(\.issue), [nil, nil, 6])
    }
}
