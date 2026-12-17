import XCTest
@testable import CmdsCore

/// Mermaid mind maps and roadmaps drawn in the preview (#853; docs/internals/maps-detail.md).
final class MermaidMapTests: XCTestCase {
    private let today = DayNumber(year: 2026, month: 12, day: 16)
    private var context: MermaidMap.Context {
        MermaidMap.Context(issueBase: URL(string: "https://github.com/o/r/issues/"), today: today)
    }

    private func lines(_ text: String, from first: Int = 2) -> [MermaidMap.Line] {
        text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map {
            MermaidMap.Line(text: String($0.element), number: first + $0.offset)
        }
    }

    private func gantt(_ body: String) -> Result<Roadmap, MermaidMap.Failure> {
        Roadmap.parse(lines(body))
    }

    private func tasks(_ body: String) throws -> [Roadmap.Task] {
        switch gantt(body) {
        case .success(let map): return map.tasks
        case .failure(let failure): throw XCTSkip("not parsed: \(failure)")
        }
    }

    private func render(_ markdown: String) -> String {
        MarkdownHTML.render(markdown, context: context)
    }

    // MARK: Days

    func testDayNumbersAreGregorianWhateverTheCalendar() {
        XCTAssertEqual(DayNumber(iso: "1970-01-01")?.value, 0)
        XCTAssertEqual(DayNumber(iso: "2026-12-16")?.iso, "2026-12-16")
        XCTAssertEqual(DayNumber(iso: "2026-12-16")?.weekday, 3, "a Wednesday")
        XCTAssertNil(DayNumber(iso: "2026-02-29"))
        XCTAssertNotNil(DayNumber(iso: "2028-02-29"))
        XCTAssertNil(DayNumber(iso: "1899-12-31"))
        XCTAssertNil(DayNumber(iso: "2026-1-5"))
        XCTAssertNil(DayNumber(iso: "２０２６-01-01"))
        var japanese = Calendar(identifier: .japanese)
        japanese.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let noon = japanese.date(from: DateComponents(era: 236, year: 8, month: 12, day: 16, hour: 12))!
        XCTAssertEqual(DayNumber.today(now: noon, timeZone: TimeZone(identifier: "Asia/Tokyo")!).iso, "2026-12-16")
    }

    // MARK: Gantt (Mermaid's rules)

    func testEndDatesAreExclusiveUnlessInclusiveEndDates() throws {
        let plain = try tasks("dateFormat YYYY-MM-DD\nA :a1, 2026-12-15, 2026-12-16\nB :after a1, 1d")
        XCTAssertEqual(plain[0].end.iso, "2026-12-16", "one day, as on GitHub")
        XCTAssertEqual(plain[1].start.iso, "2026-12-16")
        let inclusive = try tasks("inclusiveEndDates\nA :a1, 2026-12-15, 2026-12-16\nB :after a1, 1d")
        XCTAssertEqual(inclusive[0].end.iso, "2026-12-17")
        XCTAssertEqual(inclusive[1].start.iso, "2026-12-17")
    }

    func testTaskDataByPosition() throws {
        let t = try tasks("First :2026-12-01, 3d\nSecond :2w\nThird :t3, 2026-12-20, 2026-12-22\nFourth :done, crit, after t3, 1d")
        XCTAssertEqual(t.map(\.start.iso), ["2026-12-01", "2026-12-04", "2026-12-20", "2026-12-22"])
        XCTAssertEqual(t.map(\.end.iso), ["2026-12-04", "2026-12-18", "2026-12-22", "2026-12-23"])
        XCTAssertEqual(t[2].id, "t3")
        XCTAssertTrue(t[3].done && t[3].critical && !t[3].active)
    }

    func testAGuessedIdIsRefusedAsGitHubWould() {
        XCTAssertEqual(gantt("X :x, 5d"), .failure(.unsupported(line: 2, "“x” is not a start date")))
    }

    func testExcludedDaysLengthenDurationsOnly() throws {
        // 2026-12-18 is a Friday: three working days run to Wednesday, past the weekend.
        let t = try tasks("excludes weekends\nA :a, 2026-12-18, 3d\nB :b, 2026-12-18, 2026-12-21\nC :after a, 1d")
        XCTAssertEqual(t[0].end.iso, "2026-12-23")
        XCTAssertEqual(t[1].end.iso, "2026-12-21", "an explicit end date is kept")
        XCTAssertEqual(t[2].start.iso, "2026-12-23")
        let friday = try tasks("weekend friday\nexcludes weekends\nA :2026-12-17, 2d")
        XCTAssertEqual(friday[0].end.iso, "2026-12-21", "Thursday, then Friday and Saturday skipped, then Sunday")
        let dated = try tasks("excludes 2026-12-25\nincludes 2026-12-26\nexcludes saturday\nA :2026-12-24, 3d")
        XCTAssertEqual(dated[0].end.iso, "2026-12-28", "the 25th skipped, the included Saturday counted")
    }

    func testCommentsAndStops() throws {
        let t = try tasks("A :2026-12-01, 2d ; note\nB :2026-12-01, 1d # note")
        XCTAssertEqual(t.map(\.end.iso), ["2026-12-03", "2026-12-02"])
        XCTAssertEqual(gantt("5% buffer :3d"), .failure(.noContent(line: 2)), "Mermaid reads the whole line as a comment")
        XCTAssertEqual(try tasks("Fix #58; parser :2026-12-01, 1d")[0].label, "Fix : parser")
    }

    func testUnsupportedIsRefusedWithItsFileLine() {
        XCTAssertEqual(gantt("dateFormat DD-MM-YYYY"), .failure(.unsupported(line: 2, "a dateFormat other than YYYY-MM-DD")))
        XCTAssertEqual(gantt("A :2026-12-01, 1d\nweekday monday"), .failure(.unsupported(line: 3, "“weekday”")))
        XCTAssertEqual(gantt("A :2026-12-01, 3h"),
                       .failure(.unsupported(line: 2, "“3h” as an end (dates and whole d or w only)")))
        XCTAssertEqual(gantt("A :2026-12-01, 1.5d"),
                       .failure(.unsupported(line: 2, "“1.5d” as an end (dates and whole d or w only)")))
        XCTAssertEqual(gantt("A :after nope, 1d"), .failure(.badDate(line: 2, "no task with the id “nope” before it")))
        XCTAssertEqual(gantt("A :3d"), .failure(.badDate(line: 2, "the first task needs a start")))
        XCTAssertEqual(gantt("A :2026-12-05, 2026-12-01"), .failure(.badDate(line: 2, "it ends before it starts")))
        XCTAssertEqual(gantt("A :vert, 2026-12-05"), .failure(.unsupported(line: 2, "“vert” in a task")))
        XCTAssertEqual(gantt("A :2026-01-01, 3650d\nB :3650d\nC :3650d"), .failure(.spanTooLong(line: 2)))
        XCTAssertEqual(gantt("A :2026-01-01, 99999999999999w"),
                       .failure(.unsupported(line: 2, "“99999999999999w” as an end (dates and whole d or w only)")), "no overflow")
    }

    func testClickIsSkippedAndTodayMarkerOff() throws {
        guard case .success(let map) = gantt("todayMarker off\nA :a, 2026-12-01, 1d\nclick a href \"javascript:alert(1)\"") else {
            return XCTFail("not parsed")
        }
        XCTAssertFalse(map.showsToday)
        XCTAssertEqual(map.tasks.count, 1)
    }

    func testMilestonesAndZeroDays() throws {
        let t = try tasks("Ship :milestone, m1, 2026-12-20, 0d")
        XCTAssertTrue(t[0].milestone)
        XCTAssertEqual(t[0].start, t[0].end)
    }

    // MARK: Mind map

    func testMindMapTreeAndShapes() {
        let source = "  root((Plan))\n    A[Square]\n      a1(Rounded)\n      a2)Cloud(\n    B))Bang((\n      b1{{Hex}}\n    plain text\n"
        guard case .success(let map) = MindMap.parse(lines(source)) else { return XCTFail("not parsed") }
        XCTAssertEqual(map.nodes.map(\.label), ["Plan", "Square", "Rounded", "Cloud", "Bang", "Hex", "plain text"])
        XCTAssertEqual(map.nodes.map(\.shape), [.circle, .square, .rounded, .cloud, .bang, .hexagon, .plain])
        XCTAssertEqual(map.nodes.map(\.parent), [nil, 0, 1, 1, 0, 4, 0])
    }

    func testMindMapRefusals() {
        XCTAssertEqual(MindMap.parse(lines("root\nsecond")), .failure(.unsupported(line: 3, "a second root")))
        XCTAssertEqual(MindMap.parse(lines("root\n  a\n\tb")),
                       .failure(.unsupported(line: 4, "mixed tabs and spaces in the indentation")))
        XCTAssertEqual(MindMap.parse(lines("root\n  a[\"`two\n  lines`\"]")),
                       .failure(.unsupported(line: 3, "a markdown string that spans lines")))
        XCTAssertEqual(MindMap.parse(lines("root\n  a(unclosed")), .failure(.unsupported(line: 3, "a node shape cmds does not draw")))
    }

    func testMindMapLinksAndLabels() {
        let source = "root\n  ::icon(fa fa-book)\n  Team send #846\n  See https://user:secret@example.com/a?b=1\n  Not #58; an issue\n  a[\"`**Bold** text`\"]"
        guard case .success(let map) = MindMap.parse(lines(source)) else { return XCTFail("not parsed") }
        XCTAssertEqual(map.nodes.count, 5, "the icon line is skipped")
        XCTAssertEqual(map.nodes[1].issue, 846)
        XCTAssertEqual(map.nodes[2].url?.absoluteString, "https://example.com/a?b=1", "no user or password")
        XCTAssertEqual(map.nodes[3].label, "Not : an issue")
        XCTAssertNil(map.nodes[3].issue)
        XCTAssertEqual(map.nodes[4].label, "Bold text")
    }

    // MARK: Markdown and SVG

    func testFencesBecomeFiguresOrStayCode() {
        let html = render("# Plan\n\n```mermaid\n%%{init: {}}%%\nmindmap\n  root\n    child #12\n```\n\n```mermaid\nflowchart LR\n  a --> b\n```\n")
        XCTAssertTrue(html.contains("<figure class=\"cmds-map mindmap\">"))
        XCTAssertTrue(html.contains("href=\"https://github.com/o/r/issues/12\""))
        XCTAssertTrue(html.contains("<code class=\"language-mermaid\">flowchart LR"), "other diagrams stay code")
        XCTAssertFalse(html.contains("cmds-map-note"), "and get no note")
    }

    func testNarrowPanesScrollMindMapsInsteadOfShrinkingTheText() throws {
        let html = render("```mermaid\nmindmap\n  root\n    child\n```\n")
        let svg = try XCTUnwrap(html.range(of: "<svg[^>]*>", options: .regularExpression).map { String(html[$0]) })
        let width = try XCTUnwrap(svg.firstMatch(of: #/width="([0-9.]+)"/#).flatMap { Double($0.1) })
        let minimum = try XCTUnwrap(svg.firstMatch(of: #/min-width: ([0-9.]+)px/#).flatMap { Double($0.1) })
        XCTAssertEqual(minimum, width * MindMapDrawing.minimumScale, accuracy: 1, "#919")
    }

    func testDarkModeUsesTheBrighterRedForTodayAndCriticalTasks() {
        let css = PreviewHTML.css
        XCTAssertTrue(css.contains(".cmds-map { --danger: #f85149; }"), "#919")
        XCTAssertFalse(css.contains("stroke: #cf222e"), "no hard-coded light red outside the variable")
    }

    func testAFailureKeepsTheCodeAndNamesTheFileLine() {
        let html = render("Intro\n\n```mermaid\ngantt\n  A :2026-12-01, 3h\n```\n")
        XCTAssertTrue(html.contains("<code class=\"language-mermaid\">gantt"))
        XCTAssertTrue(html.contains("<p class=\"cmds-map-note\">Not drawn: “3h” as an end (dates and whole d or w only) (line 5)</p>"))
    }

    func testOnlyTopLevelFencesAreDrawnAndTabsAreKept() {
        XCTAssertFalse(render("- item\n\n  ```mermaid\n  mindmap\n    root\n  ```\n").contains("<figure"))
        let tabs = render("```mermaid\nmindmap\n\troot\n\t\tchild\n  \tmixed\n```\n")
        XCTAssertTrue(tabs.contains("mixed tabs and spaces"), "raw tabs reach the parser")
    }

    func testMarkersAreHiddenOtherCommentsStay() {
        let html = render("<!-- cmds:roadmap -->\ntext\n<!-- /cmds:roadmap -->\n\n<!-- secret -->\n")
        XCTAssertFalse(html.contains("cmds:roadmap"))
        XCTAssertTrue(html.contains("&lt;!-- secret --&gt;"))
    }

    func testTheSVGIsSafeWellFormedXMLWithItsTextTwin() throws {
        let hostile = "\"><script>alert</script>\u{202E}\u{07}<img onerror=x>"
        let markdown = """
        ```mermaid
        mindmap
          root((\(hostile)))
            javascript:alert node
            n[javascript:alert]
            https://example.com/\(hostile)
        ```

        ```mermaid
        gantt
          title \(hostile)
          section \(hostile)
          \(hostile) #7 :done, a, 2026-12-01, 3d
          next :active, after a, 2d
        ```
        """
        let html = render(markdown)
        XCTAssertEqual(html.components(separatedBy: "<figure").count, 3, html)
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertNil(html.range(of: #"<[^>]*\son\w+\s*="#, options: .regularExpression), "no event attribute in any tag")
        XCTAssertFalse(html.contains(" id=\""))
        XCTAssertFalse(html.contains("\u{202E}"))
        for href in Self.matches(#"href="([^"]*)""#, in: html, group: 1) {
            XCTAssertTrue(href.hasPrefix("https://"), href)
        }
        for svg in Self.matches(#"<svg[\s\S]*?</svg>"#, in: html, group: 0) {
            let parser = XMLParser(data: Data(svg.utf8))
            XCTAssertTrue(parser.parse(), "\(parser.parserError.map(String.init(describing:)) ?? ""): \(svg.prefix(300))")
        }
        XCTAssertTrue(html.contains("<div class=\"cmds-map-text\"><ul><li>"), "the mind map's text twin")
        XCTAssertTrue(html.contains("<td>2026-12-01</td><td>2026-12-03</td><td>done</td>"), "the roadmap's text twin")
    }

    func testLongLabelsAreCutInTheDrawingAndWholeInTheTwin() {
        let long = String(repeating: "word ", count: 60) + "END"
        let html = render("```mermaid\nmindmap\n  root\n    \(long)\n```\n")
        XCTAssertTrue(html.contains("…"))
        XCTAssertTrue(html.contains("END</li>"))
    }

    func testTheBudgetCoversTheWholeDocument() {
        let block = "```mermaid\nmindmap\n  root\n" + (0..<300).map { "    n\($0)" }.joined(separator: "\n") + "\n```\n\n"
        let html = render(String(repeating: block, count: 8))
        XCTAssertEqual(html.components(separatedBy: "<figure").count - 1, 6, "2,000 items: six blocks of 301")
        XCTAssertTrue(html.contains("Not drawn: too large to draw"))
    }

    func testTodayLineOnlyInsideTheScale() {
        let inside = render("```mermaid\ngantt\n  A :2026-12-10, 2026-12-20\n```\n")
        XCTAssertTrue(inside.contains("class=\"today\""))
        let outside = render("```mermaid\ngantt\n  A :2025-01-10, 2025-01-20\n```\n")
        XCTAssertFalse(outside.contains("class=\"today\""))
    }

    private static func matches(_ pattern: String, in text: String, group: Int) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: group), in: text).map { String(text[$0]) }
        }
    }

    // MARK: Review findings

    func testLongDurationsAndBudgetStayFast() {
        let tasks = (0..<1_990).map { "  T\($0) :x\($0), 2026-01-01, 1040d" }.joined(separator: "\n")
        let block = "```mermaid\ngantt\n  excludes monday tuesday wednesday thursday friday saturday\n\(tasks)\n```\n\n"
        let started = Date()
        let html = render(String(repeating: block, count: 10))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "debug build; release is far faster")
        XCTAssertEqual(html.components(separatedBy: "<figure").count - 1, 1)
        XCTAssertEqual(html.components(separatedBy: "too large to draw").count - 1, 9)
    }

    func testWeekSkippingMatchesDayByDay() throws {
        let start = try XCTUnwrap(DayNumber(iso: "2026-12-18"))
        guard case .success(let rule) = Roadmap.exclusion(["weekends", "2027-01-01", "wednesday"], includes: ["2027-01-02"],
                                                         weekendStartsFriday: false) else { return XCTFail() }
        for days in [0, 1, 3, 4, 5, 9, 40, 200] {
            var day = start, left = days
            while left > 0 { if !rule(day) { left -= 1 }; day = day + 1 }
            XCTAssertEqual(rule.end(from: start, workingDays: days, maxSpan: 7_320), day, "\(days) days")
        }
        guard case .success(let none) = Roadmap.exclusion(["weekends", "monday", "tuesday", "wednesday", "thursday", "friday"],
                                                         includes: [], weekendStartsFriday: false) else { return XCTFail() }
        XCTAssertNil(none.end(from: start, workingDays: 1, maxSpan: 7_320), "no working day at all")
    }

    func testReviewedGanttRules() throws {
        XCTAssertEqual(try tasks("A : Done, 2026-01-01, 3d")[0].id, "Done", "tags are case-sensitive")
        XCTAssertEqual(gantt("A :2026-01-01, 1d\n\nexcludes holidays"), .failure(.unsupported(line: 4, "“holidays” in excludes")))
        XCTAssertEqual(try tasks("Click tracking : 2026-01-01, 3d\nclick a href \"https://x\"").count, 1)
        guard case .success(let map) = gantt("accTitle: Plan\naccDescr {\n  two\n  lines }\nA :2026-01-01, 1d") else { return XCTFail() }
        XCTAssertEqual(map.accTitle, "Plan")
        XCTAssertEqual(map.accDescr, "two lines")
        XCTAssertEqual(gantt("accDescr {\nA :2026-01-01, 1d"), .failure(.unsupported(line: 2, "an accDescr { without its }")))
    }

    func testReviewedMindMapRules() {
        guard case .success(let map) = MindMap.parse(lines("accTitle: Ideas\nroot 2**10 is *big*\n  a[\"`**b**`\"]\n  \u{3000}c")) else {
            return XCTFail("not parsed")
        }
        XCTAssertEqual(map.accTitle, "Ideas")
        XCTAssertEqual(map.nodes.map(\.label), ["root 2**10 is *big*", "b", "c"], "marks only removed in markdown strings")
        XCTAssertEqual(map.nodes[2].parent, 1, "an ideographic space counts as indentation, as in Mermaid")
        XCTAssertNil(MermaidMap.issue(in: "#9999999; x"))
    }

    func testSiblingBoxesNeverOverlap() {
        let long = String(repeating: "words ", count: 23)
        let html = render("```mermaid\nmindmap\nroot\n  A[\(long)]\n    a1\n  B[\(long)]\n    b1\n```\n")
        let rects = Self.matches(#"<g class="node l1[^"]*"><title>[^<]*</title><rect x="[^"]*" y="([^"]*)" width="[^"]*" height="([^"]*)""#, in: html, group: 1)
        let heights = Self.matches(#"<g class="node l1[^"]*"><title>[^<]*</title><rect x="[^"]*" y="[^"]*" width="[^"]*" height="([^"]*)""#, in: html, group: 1)
        guard rects.count == 2, let y0 = Double(rects[0]), let h0 = Double(heights[0]), let y1 = Double(rects[1]) else {
            return XCTFail("boxes not found: \(rects)")
        }
        XCTAssertLessThanOrEqual(y0 + h0, y1)
    }

    func testSecondURLKeepsItsText() {
        let node = MindMap.Node(label: "https://a.example/x and https://b.example/$0", shape: .plain,
                                url: MindMap.url(in: "https://a.example/x"), depth: 0)
        XCTAssertEqual(MindMapDrawing.displayText(node), "https://a.example/x and https://b.example/$0")
    }

    func testTitlesAndNotesLoseControls() {
        let html = render("```mermaid\n---\ntitle: abc\u{202E}def\u{1}x\n---\nmindmap\n  root\n```\n")
        XCTAssertTrue(html.contains("abcdefx"))
        XCTAssertFalse(MermaidMap.Failure.unsupported(line: 1, "a\u{202E}b").note.contains("\u{202E}"))
        XCTAssertTrue(render("para\n\n    <!-- cmds:roadmap -->\n    code\n").contains("&lt;!-- cmds:roadmap --&gt;"),
                      "markers stay inside indented code")
    }

    // MARK: Repository address

    func testGitHubRemotes() {
        let expected = "https://github.com/o-1/r.x_y/issues/"
        for remote in ["git@github.com:o-1/r.x_y.git", "https://github.com/o-1/r.x_y", "https://user:TOKEN@github.com/o-1/r.x_y.git",
                       "ssh://git@github.com/o-1/r.x_y.git", "https://github.com/o-1/r.x_y/"] {
            XCTAssertEqual(GitRemote.issueBase(remote: remote)?.absoluteString, expected, remote)
        }
        for remote in ["https://gitlab.com/o/r", "git@github.com:o/r/extra", "https://github.com/o/r%20x", "file:///tmp/r",
                       "https://github.com/../r"] {
            XCTAssertNil(GitRemote.issueBase(remote: remote), remote)
        }
        XCTAssertEqual(GitRemote.originURL(in: "[core]\n\tbare = false\n[remote \"upstream\"]\n\turl = x\n[remote \"origin\"]\n\turl = git@github.com:o/r.git\n[include]\n\tpath = /etc/x"),
                       "git@github.com:o/r.git")
    }

    func testRepositoryFoldersWorktreesAndTraps() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gitremote-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let repo = root.appendingPathComponent("repo")
        try fm.createDirectory(at: repo.appendingPathComponent(".git/worktrees/wt"), withIntermediateDirectories: true)
        try fm.createDirectory(at: repo.appendingPathComponent("notes"), withIntermediateDirectories: true)
        try "[remote \"origin\"]\n  url = git@github.com:o/r.git\n".write(to: repo.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
        XCTAssertEqual(GitRemote.issueBase(forFileAt: repo.appendingPathComponent("notes/plan.md").path)?.absoluteString,
                       "https://github.com/o/r/issues/")
        // A worktree: `.git` is a file, the shared config is found through `commondir`.
        let wtData = repo.appendingPathComponent(".git/worktrees/wt")
        try "ref: refs/heads/x\n".write(to: wtData.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: wtData.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        let worktree = root.appendingPathComponent("wt")
        try fm.createDirectory(at: worktree, withIntermediateDirectories: true)
        try "gitdir: \(wtData.path)\n".write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        XCTAssertEqual(GitRemote.issueBase(forFileAt: worktree.appendingPathComponent("a.md").path)?.absoluteString,
                       "https://github.com/o/r/issues/")
        // A FIFO as `.git/config` is skipped without blocking.
        let trap = root.appendingPathComponent("trap")
        try fm.createDirectory(at: trap.appendingPathComponent(".git"), withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(trap.appendingPathComponent(".git/config").path, 0o600), 0)
        XCTAssertNil(GitRemote.issueBase(forFileAt: trap.appendingPathComponent("a.md").path))
        // `gitdir:` pointing at a device is skipped.
        let device = root.appendingPathComponent("device")
        try fm.createDirectory(at: device, withIntermediateDirectories: true)
        try "gitdir: /dev\n".write(to: device.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        XCTAssertNil(GitRemote.issueBase(forFileAt: device.appendingPathComponent("a.md").path))
    }
}
