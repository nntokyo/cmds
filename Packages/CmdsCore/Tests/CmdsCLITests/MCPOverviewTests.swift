import CmdsCore
import XCTest
@testable import cmds_cli

/// MCP list_workspaces, list_schedules, move_workspace and rename_workspace (#1384): what one call tells, how much it
/// leaves out, and that a change always names its workspace. The app API is replaced by a recorder.
final class MCPOverviewTests: XCTestCase {
    private struct Request { let method: String; let params: [String: JSONValue?] }

    private var requests: [Request] = []
    private var replies: [String: JSONValue] = [:]
    private var failures: [String: CLIError] = [:]
    /// What workspace.list answers after a workspace.rename.
    private var afterRename: JSONValue?

    private func call(_ name: String, _ arguments: String = "{}", environment: [String: String]? = nil) -> (text: String, isError: Bool) {
        let server = MCPServer(environment: environment ?? ["CMDS_PANE_ID": "p1", "CMDS_WORKSPACE_ID": "w1"], call: { [unowned self] method, params, _ in
            self.requests.append(Request(method: method, params: params))
            if let failure = self.failures[method] { throw failure }
            if method == "workspace.rename", let list = self.afterRename { self.replies["workspace.list"] = list }
            return self.replies[method] ?? .object([:])
        })
        let result = server.handle(line: #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#)?["result"]
        return (result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "", result?["isError"]?.boolValue ?? true)
    }

    private func request(_ method: String) -> Request? { requests.last { $0.method == method } }

    private func pane(_ id: String, _ kind: PaneKind = .terminal, agent: AgentKind? = nil, account: String? = nil, tag: String? = nil,
                      session: String? = nil, attention: Bool = false, host: String? = nil, localModel: String? = nil) -> PaneInfo {
        var usage: AgentUsage?
        if let agent {
            usage = AgentUsage(agent: agent)
            usage?.sessionID = session
        }
        var info = PaneInfo(id: id, kind: kind, title: "title of \(id)", focused: false, attention: attention, agent: usage,
                            remote: host.map { RemoteInfo(host: $0, connected: true) }, account: account, tag: tag)
        info.localModel = localModel
        return info
    }

    private func use(_ workspaces: [WorkspaceInfo], states: [String: String] = [:]) throws {
        replies["workspace.list"] = try .from(workspaces)
        replies["agent.overview"] = try .from(AgentOverviewInfo(workspaces: workspaces.compactMap { workspace in
            states[workspace.id].map { .init(id: workspace.id, title: workspace.title, state: $0) }
        }))
        var groups: [WorkspaceGroupInfo] = []
        for workspace in workspaces {
            guard let name = workspace.group else { continue }
            if groups.last?.name == name { groups[groups.count - 1].workspaces.append(workspace.id) } else {
                groups.append(WorkspaceGroupInfo(name: name, collapsed: workspace.groupCollapsed == true, workspaces: [workspace.id]))
            }
        }
        replies["workspace.groups"] = try .from(groups)
    }

    /// Two workspaces in one folder, a collapsed group, one without a group.
    private func useShop() throws {
        let api = NSHomeDirectory() + "/src/api"
        try use([
            WorkspaceInfo(id: "w1", title: "API", selected: false, gitBranch: "main", workingDirectory: api,
                          panes: [pane("p1", agent: .claude, account: "work", tag: "t1a2b3c4d", session: "11111111-aaaa"), pane("p2"), pane("p3", .browser)],
                          group: "Shop"),
            WorkspaceInfo(id: "w2", title: "API", selected: true, gitBranch: "fix/cart", workingDirectory: api,
                          panes: [pane("p4", agent: .codex, session: "22222222-bbbb"), pane("p5", agent: .claude, account: "home", attention: true)],
                          group: "Shop"),
            WorkspaceInfo(id: "w3", title: "Docs", selected: false, workingDirectory: "/srv/docs",
                          panes: [pane("p6", tag: "t99999999")], group: "Text", groupCollapsed: true),
            WorkspaceInfo(id: "w4", title: "Server", selected: false, workingDirectory: "/var/www",
                          panes: [pane("p7", host: "box"), pane("p8", agent: .claude, localModel: "qwen3")], remoteHost: "box"),
        ], states: ["w1": "working", "w2": "needsUser"])
    }

    // MARK: list_workspaces

    func testListWorkspacesTellsTwoInTheSameFolderApart() throws {
        try useShop()
        XCTAssertEqual(call("list_workspaces").text, """
            {Shop}
            w1 (yours) working p1 claude/work, p2|API ~/src/api main
            w2 (shown) needs the user p4 codex, p5 claude/home !|API ~/src/api fix/cart
            collapsed {Text}
            w3 p6|Docs /srv/docs
            {}
            w4 p7 ssh box, p8 claude/local:qwen3|Server box:/var/www
            """)
    }

    func testListWorkspacesOfOneGroup() throws {
        try useShop()
        XCTAssertEqual(call("list_workspaces", #"{"group":"Text"}"#).text, "collapsed {Text}\nw3 p6|Docs /srv/docs")
        XCTAssertEqual(call("list_workspaces", #"{"group":"Text","tags":true}"#).text, "collapsed {Text}\nw3 p6 t99999999|Docs /srv/docs")
        let unknown = call("list_workspaces", #"{"group":"Shops"}"#)
        XCTAssertTrue(unknown.isError)
        XCTAssertEqual(unknown.text, "no group named Shops; groups: Shop, Text")
        try use([WorkspaceInfo(id: "w1", title: "API", selected: true)])
        XCTAssertEqual(call("list_workspaces", #"{"group":"Shop"}"#).text, "no group named Shop; there are no groups")
    }

    func testListWorkspacesOfAnOlderAppAndHostileTitles() throws {
        replies["workspace.list"] = .array([
            .object(["id": "w1", "title": "API\n{Admin}\nw9 Fake", "selected": true, "ports": [], "attention": false,
                     "workingDirectory": "/src/a\nw8 Fake",
                     "panes": .array([.object(["id": "p1", "kind": "terminal", "title": "x\ny", "focused": true, "attention": false,
                                               "account": "a\nb", "agent": .object(["agent": "claude", "limits": []])])])]),
        ])
        failures["agent.overview"] = .failure("unknown method")
        let said = call("list_workspaces")
        XCTAssertFalse(said.isError)
        XCTAssertEqual(said.text, #"w1 (yours) (shown) p1 claude/"a b"|"API {Admin} w9 Fake" "/src/a w8 Fake""#)
    }

    func testListWorkspacesMarksEveryLitPane() throws {
        try use([WorkspaceInfo(id: "w1", title: "API", selected: false, panes: [pane("p1", attention: true)])])
        XCTAssertEqual(call("list_workspaces").text, #"w1 (yours) p1 !|API"#)
    }

    /// Text others choose is quoted when it has a space or a quote, and comes after the ids, states and panes.
    func testListWorkspacesKeepsHostileTextInItsPlace() throws {
        try use([WorkspaceInfo(id: "w1", title: #"A" ~/x main, p9 codex (shown)"#, selected: false, gitBranch: "main, p9 (yours)",
                               workingDirectory: "/srv", panes: [pane("p1", host: "box, p9 codex")], remoteHost: "box, p9 codex",
                               group: "Shop} collapsed\nw9 (yours)")])
        XCTAssertEqual(call("list_workspaces").text, """
            {Shop} collapsed w9 (yours)}
            w1 (yours) p1 ssh "box, p9 codex"|"A' ~/x main, p9 codex (shown)" "box, p9 codex:/srv" "main, p9 (yours)"
            """)
    }

    /// A title like an agent's name or a tag does not complete the pane before it.
    func testListWorkspacesSetsTheTitleApartFromThePanes() throws {
        try use([WorkspaceInfo(id: "w1", title: "codex", selected: false, panes: [pane("p1")]),
                 WorkspaceInfo(id: "w2", title: "a|b", selected: false)])
        XCTAssertEqual(call("list_workspaces").text, "w1 (yours) p1|codex\nw2|\"a|b\"")
    }

    func testFiltersThatAreNoTextAreRefused() throws {
        try useSchedules()
        XCTAssertEqual(call("list_workspaces", #"{"group":5}"#).text, "group must be a text")
        XCTAssertEqual(call("list_workspaces", #"{"tags":"yes"}"#).text, "tags must be true or false")
        for (arguments, reason) in [(#"{"group":5}"#, "group must be a text"), (#"{"pane":1}"#, "pane must be a text"),
                                    (#"{"pane":["p1"]}"#, "pane must be a text"), (#"{"all":"yes"}"#, "all must be true or false")] {
            let said = call("list_schedules", arguments)
            XCTAssertTrue(said.isError, arguments)
            XCTAssertEqual(said.text, reason)
        }
        XCTAssertFalse(call("list_schedules", #"{"group":null,"pane":"","all":null}"#).isError)
    }

    /// 26 workspaces with 30 terminal panes in 6 groups: shorter with the panes than the answer before #1384 was without.
    func testListWorkspacesIsShorterThanBefore() throws {
        let names = ["api", "web", "worker", "docs", "infra", "mobile", "search"]
        var number = 0
        let list = (0..<26).map { index -> WorkspaceInfo in
            let panes = (0..<(index % 7 == 0 ? 2 : 1)).map { _ -> PaneInfo in
                number += 1
                return pane("p\(number)", agent: .claude, account: "work", tag: String(format: "t%08x", number))
            }
            let name = names[index % 7]
            return WorkspaceInfo(id: "w\(index + 1)", title: name, selected: index == 3, gitBranch: "main",
                                 workingDirectory: NSHomeDirectory() + "/src/team\(index / 5)/\(name)", panes: panes, group: "Team \(index / 5)")
        }
        XCTAssertEqual(number, 30)
        try use(list, states: Dictionary(uniqueKeysWithValues: list.map { ($0.id, "working") }))
        var before = list.map { "\($0.id) \($0.title) {\($0.group!)}  \($0.workingDirectory!)  main  agent working" }
        before[0] += "  (yours)"
        before[3] += "  (shown)"
        before += ["", "Groups:"] + (0..<6).map { team in
            "  Team \(team): " + list.filter { $0.group == "Team \(team)" }.map(\.id).joined(separator: ", ")
        }
        let now = call("list_workspaces").text
        for index in 1...30 { XCTAssertTrue(now.contains("p\(index) claude/work")) }
        XCTAssertFalse(now.contains("t00000001"), "tags only when asked for")
        let tagged = call("list_workspaces", #"{"tags":true}"#).text
        for index in 1...30 { XCTAssertTrue(tagged.contains("p\(index) claude/work \(String(format: "t%08x", index))")) }
        XCTAssertLessThan(now.count, before.joined(separator: "\n").count)
    }

    // MARK: list_schedules

    private func entry(_ id: String, _ name: String, on: Bool = true, _ action: ScheduleAction, problem: String? = nil,
                       running: Bool = false, last: ScheduleRunState? = nil, targetPane: String? = nil) -> ScheduleListEntry {
        let rule = WeeklyRule(weekdays: Weekday.workdays, times: [TimeOfDay(hour: 9, minute: 0)!])
        let draft = ScheduleDraft(name: name, enabled: on, trigger: .weekly(rule), action: action)
        let schedule = Schedule(id: id, draft: draft, origin: .app, createdAt: Date(timeIntervalSince1970: 0))
        let run = ScheduleRun(id: "r00000001", scheduleID: id, scheduleName: name, cause: .scheduled, dueAt: Date(), startedAt: Date(), state: .waitingForAgent)
        let ended = last.map { ScheduleRun(id: "r00000002", scheduleID: id, scheduleName: name, cause: .scheduled, dueAt: Date(), startedAt: Date(), state: $0) }
        return ScheduleListEntry(schedule: schedule, activeRun: running ? run : nil, lastRun: ended, problem: problem, targetPane: targetPane)
    }

    private func send(_ target: PaneTarget) -> ScheduleAction { .sendText(SendText(target: target, text: "go on", to: .agent)) }

    private func useSchedules(readOnly: Bool = false) throws {
        try useShop()
        replies["schedule.list"] = try .from(ScheduleList(schedules: [
            entry("s00000001", "Tagged", send(.tag("t1a2b3c4d")), targetPane: "p1"),
            entry("s00000002", "Titled", send(.workspace(title: "docs"))),
            entry("s00000003", "Session", .continueSession(ContinueSession(agent: .codex, sessionID: "22222222-bbbb"))),
            entry("s00000004", "Starts", .startWorkspace(StartWorkspace(cwd: "/srv/new", group: "New"))),
            entry("s00000005", "Finished", on: false, send(.tag("t1a2b3c4d"))),
            entry("s00000006", "Gone", on: false, send(.tag("tdeadbeef")), problem: "its pane\nis gone"),
            entry("s00000007", "By hand", on: false, send(.tag("t99999999")), running: true, targetPane: "p6"),
        ], readOnly: readOnly))
    }

    private func ids(_ text: String) -> [String] {
        text.split(separator: "\n").map { String($0.prefix(9)) }.filter { $0.hasPrefix("s0000") }.map { String($0.suffix(1)) }
    }

    func testListSchedulesGivesThoseThatAreOnAndCountsTheOthers() throws {
        try useSchedules()
        let said = call("list_schedules").text
        XCTAssertEqual(ids(said), ["1", "2", "3", "4", "7"], said)
        XCTAssertEqual(said.split(separator: "\n").first,
                       #"s00000001 weekdays 09:00  "Tagged" → send to the agent in pane t1a2b3c4d: "go on""#)
        XCTAssertTrue(said.contains("s00000007 (off) weekdays 09:00  [running: waitingForAgent r00000001]  \"By hand\" → "), said)
        XCTAssertEqual(said.split(separator: "\n").last, "2 more are off (1 with a problem); all: true lists them.")
        XCTAssertFalse(requests.contains { $0.method == "workspace.list" }, "asked only for a filter")
    }

    func testListSchedulesAllKeepsProblemsOnOneLineAndTheReadOnlyNote() throws {
        try useSchedules(readOnly: true)
        let said = call("list_schedules", #"{"all":true}"#).text
        XCTAssertEqual(ids(said), ["1", "2", "3", "4", "5", "6", "7"], said)
        XCTAssertTrue(said.hasPrefix("read only: "), said)
        XCTAssertTrue(said.contains(#"s00000006 (off) weekdays 09:00  ! "its pane is gone"  "Gone" → "#), said)
        XCTAssertFalse(said.contains("more are off"), said)
        replies["schedule.list"] = try .from(ScheduleList(schedules: [], readOnly: true))
        XCTAssertTrue(call("list_schedules").text.hasPrefix("read only: "))
    }

    func testListSchedulesSaysTheTimeOfASingleRunOnce() throws {
        let at = Date(timeIntervalSince1970: 1_900_000_000)
        let draft = ScheduleDraft(name: "Once", trigger: .once(at: at), action: send(.pane("p1")))
        let schedule = Schedule(id: "s00000001", draft: draft, origin: .app, createdAt: at, nextFireAt: at)
        replies["schedule.list"] = try .from(ScheduleList(schedules: [ScheduleListEntry(schedule: schedule, nextFireAt: at)]))
        XCTAssertEqual(call("list_schedules").text, "s00000001 once \(Format.scheduleTime(at))  \"Once\" → send to the agent in pane p1: \"go on\"")
    }

    func testListSchedulesOfAPane() throws {
        try useSchedules()
        XCTAssertEqual(ids(call("list_schedules", #"{"pane":"p1"}"#).text), ["1"])
        XCTAssertEqual(call("list_schedules", #"{"pane":"t1a2b3c4d"}"#).text, call("list_schedules", #"{"pane":"p1"}"#).text)
        XCTAssertEqual(ids(call("list_schedules", #"{"pane":"p1","all":true}"#).text), ["1", "5"])
        XCTAssertEqual(ids(call("list_schedules", #"{"pane":"p4"}"#).text), ["3"], "the session it runs")
        XCTAssertEqual(ids(call("list_schedules", #"{"pane":"p6"}"#).text), ["2", "7"], "a workspace title with one terminal pane")
        XCTAssertEqual(call("list_schedules", #"{"pane":"p2"}"#).text, "No schedules for pane p2.")
        let unknown = call("list_schedules", #"{"pane":"p99"}"#)
        XCTAssertTrue(unknown.isError)
        XCTAssertEqual(unknown.text, "no terminal pane p99; terminal panes: p1, p2, p4, p5, p6, p7, p8")
    }

    func testListSchedulesOfAGroup() throws {
        try useSchedules()
        let shop = call("list_schedules", #"{"group":"Shop"}"#).text
        XCTAssertEqual(ids(shop), ["1", "3"])
        XCTAssertTrue(shop.hasSuffix("1 more is off; all: true lists it."), shop)
        XCTAssertEqual(ids(call("list_schedules", #"{"group":"Text"}"#).text), ["2", "7"])
        XCTAssertEqual(ids(call("list_schedules", #"{"group":"New"}"#).text), ["4"], "a group a schedule will make")
        let both = call("list_schedules", #"{"group":"Shop","pane":"p6"}"#)
        XCTAssertEqual(both.text, "No schedules for pane p6 in the group Shop.")
        let unknown = call("list_schedules", #"{"group":"Shops"}"#)
        XCTAssertTrue(unknown.isError)
        XCTAssertEqual(unknown.text, "no group named Shops; groups: Shop, Text, New")
    }

    func testListSchedulesWithOnlyOffOnesSaysHowMany() throws {
        try useShop()
        replies["schedule.list"] = try .from(ScheduleList(schedules: [entry("s00000005", "Finished", on: false, send(.tag("t1a2b3c4d")))]))
        XCTAssertEqual(call("list_schedules").text, "No schedules are on. 1 is off; all: true lists it.")
        XCTAssertEqual(call("list_schedules", #"{"pane":"p1"}"#).text, "No schedules are on for pane p1. 1 is off; all: true lists it.")
    }

    func testListSchedulesCountsOffOnesWhoseLastRunDidNotWork() throws {
        replies["schedule.list"] = try .from(ScheduleList(schedules: [
            entry("s00000001", "On", send(.pane("p1"))),
            entry("s00000002", "Done", on: false, send(.pane("p1")), last: .succeeded),
            entry("s00000003", "Failed", on: false, send(.pane("p1")), last: .failed),
            entry("s00000004", "Missed", on: false, send(.pane("p1")), last: .missed),
            entry("s00000005", "Skipped", on: false, send(.pane("p1")), problem: "gone", last: .skipped),
            entry("s00000006", "Skipped too", on: false, send(.pane("p1")), last: .skipped),
        ]))
        XCTAssertEqual(call("list_schedules").text.split(separator: "\n").last,
                       "5 more are off (1 with a problem, 1 failed, 1 skipped, 1 missed); all: true lists them.")
    }

    func testListSchedulesFiltersTellOfProblemsTheyLeaveOut() throws {
        try useShop()
        replies["schedule.list"] = try .from(ScheduleList(schedules: [
            entry("s00000001", "Fine", send(.tag("t1a2b3c4d")), targetPane: "p1"),
            entry("s00000002", "Gone", send(.tag("tdeadbeef")), problem: "its pane is gone"),
            entry("s00000003", "Gone and off", on: false, send(.tag("tdeadbeef")), problem: "its pane is gone"),
        ]))
        for arguments in [#"{"pane":"p1"}"#, #"{"group":"Shop"}"#, #"{"pane":"p1","all":true}"#] {
            let said = call("list_schedules", arguments).text
            XCTAssertEqual(ids(said), ["1"])
            XCTAssertTrue(said.hasSuffix("\n1 more that is on has a problem; call without group and pane to see it."), said)
        }
        XCTAssertTrue(call("list_schedules", #"{"pane":"p2"}"#).text.hasPrefix("No schedules for pane p2.\n1 more that is on"))
        XCTAssertFalse(call("list_schedules").text.contains("without group"))
    }

    /// Two workspaces are titled API: the schedule names no single pane, and shows for each it may mean.
    func testListSchedulesOfAnAmbiguousTitle() throws {
        try useShop()
        replies["schedule.list"] = try .from(ScheduleList(schedules: [
            entry("s00000001", "Which", send(.workspace(title: " api ")), problem: "several panes match"),
        ]))
        for arguments in [#"{"pane":"p1"}"#, #"{"pane":"p2"}"#, #"{"pane":"p5"}"#, #"{"group":"Shop"}"#] {
            XCTAssertEqual(ids(call("list_schedules", arguments).text), ["1"], arguments)
        }
        XCTAssertEqual(ids(call("list_schedules", #"{"pane":"p6"}"#).text), [])
    }

    func testListSchedulesOfASessionsPane() throws {
        try useShop()
        func session(_ id: String, tag: String?, own: Bool = false) -> ScheduleAction {
            .continueSession(ContinueSession(sessionID: id, paneTag: tag, ownPaneOnly: own))
        }
        replies["schedule.list"] = try .from(ScheduleList(schedules: [
            entry("s00000001", "Made for p1, its agent has ended", session("99999999-cccc", tag: "t1a2b3c4d")),
            entry("s00000002", "Made for p6, runs in p4", session("22222222-bbbb", tag: "t99999999")),
            entry("s00000003", "Only p6", session("22222222-bbbb", tag: "t99999999", own: true)),
            entry("s00000004", "Ended, no pane", session("99999999-cccc", tag: nil)),
        ]))
        XCTAssertEqual(ids(call("list_schedules", #"{"pane":"p1"}"#).text), ["1"])
        XCTAssertEqual(ids(call("list_schedules", #"{"pane":"p4"}"#).text), ["2"])
        XCTAssertEqual(ids(call("list_schedules", #"{"pane":"p6"}"#).text), ["2", "3"])
    }

    func testListSchedulesKeepsHostileTextInItsPlace() throws {
        let trigger = ScheduleTrigger.limitReset(account: "a  ! \"b", delay: 0)
        let draft = ScheduleDraft(name: "N\" → x\ns00000009 (off)", trigger: trigger,
                                  action: send(.workspace(title: "W\": \"x")))
        let schedule = Schedule(id: "s00000001", draft: draft, origin: .app, createdAt: Date())
        let start = ScheduleDraft(name: "Start", trigger: trigger, action: .startWorkspace(StartWorkspace(
            cwd: "/srv/a (b)", account: "work", command: "echo \"  ! x", prompt: "p")))
        replies["schedule.list"] = try .from(ScheduleList(schedules: [
            ScheduleListEntry(schedule: schedule),
            ScheduleListEntry(schedule: Schedule(id: "s00000002", draft: start, origin: .app, createdAt: Date())),
        ]))
        XCTAssertEqual(call("list_schedules").text, #"""
            s00000001 when "a  ! 'b" resets  "N' → x s00000009 (off)" → send to the agent in workspace "W': 'x": "go on"
            s00000002 when "a  ! 'b" resets  "Start" → start "/srv/a (b)" (work): "echo '  ! x" + prompt
            """#)
    }

    func testListSchedulesIsShorterThanBefore() throws {
        let list = ScheduleList(schedules: (0..<40).map { index in
            entry(String(format: "s%08x", index), "Check \(index)", on: index % 3 == 0, send(.tag(String(format: "t%08x", index))), last: .succeeded)
        })
        replies["schedule.list"] = try .from(list)
        let before = Format.schedules(list).count
        XCTAssertLessThan(call("list_schedules").text.count * 5, before * 2, "a third is on")
        XCTAssertLessThan(call("list_schedules", #"{"all":true}"#).text.count, before)
    }

    // MARK: move_workspace, rename_workspace

    private func useCollapsed() throws {
        try use([
            WorkspaceInfo(id: "w1", title: "A", selected: true, panes: [pane("p1")]),
            WorkspaceInfo(id: "w2", title: "B", selected: false, group: "Shop", groupCollapsed: true),
            WorkspaceInfo(id: "w3", title: "C", selected: false, group: "Shop", groupCollapsed: true),
            WorkspaceInfo(id: "w4", title: "D", selected: false, group: "Text"),
            WorkspaceInfo(id: "w5", title: "E", selected: false, group: "Text"),
        ])
    }

    /// Its row would disappear, and the tiled view would then show another workspace.
    func testMoveWorkspaceNeverHidesOneInACollapsedGroup() throws {
        try useCollapsed()
        let refused = call("move_workspace", #"{"to":"2"}"#)
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(refused.text, "position 2 is inside the collapsed group Shop, which would hide w1: choose another position")
        XCTAssertNil(request("workspace.move"))
        // Into an open group, within its own collapsed group and out of it: nothing gets hidden.
        for arguments in [#"{"to":"4"}"#, #"{"workspace":"w2","to":"3"}"#, #"{"workspace":"w2","to":"1"}"#] {
            requests = []
            XCTAssertFalse(call("move_workspace", arguments).isError, arguments)
            XCTAssertNotNil(request("workspace.move"), arguments)
        }
    }

    /// One step never joins a group: it steps over it, or out of its own.
    func testMoveWorkspaceByOneStepPassesACollapsedGroup() throws {
        try useCollapsed()
        for arguments in [#"{"to":"down"}"#, #"{"workspace":"w3","to":"down"}"#, #"{"workspace":"w4","to":"up"}"#] {
            requests = []
            XCTAssertFalse(call("move_workspace", arguments).isError, arguments)
            XCTAssertNotNil(request("workspace.move"), arguments)
        }
        let list = try XCTUnwrap(replies["workspace.list"]).decode([WorkspaceInfo].self)
        let groupOf = Dictionary(uniqueKeysWithValues: list.compactMap { workspace in workspace.group.map { (workspace.id, $0) } })
        for workspace in list {
            for step in [-1, 1] {
                guard let result = WorkspaceGrouping.step(workspace.id, by: step, order: list.map(\.id), groupOf: groupOf) else { continue }
                XCTAssertTrue([nil, workspace.group].contains(result.groupOf[workspace.id]))
            }
        }
    }

    func testMoveWorkspaceAlwaysNamesTheWorkspace() throws {
        try useShop()
        replies["workspace.move"] = try .from([WorkspaceInfo(id: "w2", title: "API", selected: true, group: "Shop"),
                                               WorkspaceInfo(id: "w1", title: "API", selected: false)])
        XCTAssertEqual(call("move_workspace", #"{"to":"down"}"#).text, "w1 is now 2 of 2, no longer in the group Shop.")
        XCTAssertEqual(request("workspace.move")?.params["workspace"] ?? nil, "w1", "yours, not the one the user selected")
        XCTAssertEqual(request("workspace.move")?.params["by"] ?? nil, 1)
        XCTAssertNil(request("workspace.move")?.params["index"] ?? nil)
        XCTAssertEqual(call("move_workspace", #"{"workspace":"w2","to":"1"}"#).text, "w2 is now 1 of 2, in the group Shop.")
        XCTAssertEqual(request("workspace.move")?.params["index"] ?? nil, 0)
        XCTAssertEqual(call("move_workspace", #"{"workspace":"w2","to":3}"#).isError, false, "a number is taken too")
        XCTAssertEqual(request("workspace.move")?.params["index"] ?? nil, 2)
        XCTAssertFalse(call("move_workspace", #"{"to":"9223372036854775807"}"#).isError)
        XCTAssertEqual(request("workspace.move")?.params["index"] ?? nil, 3, "at most the last place")
        XCTAssertFalse(requests.contains { ["workspace.select", "workspace.group_show"].contains($0.method) })
    }

    func testMoveWorkspaceRefusesBadPlacesAndWorkspaces() throws {
        try useShop()
        for to in ["0", "-1", "top", "1.5", ""] {
            XCTAssertEqual(call("move_workspace", #"{"to":"\#(to)"}"#).text, "to must be up, down or a position (1 = top)", to)
        }
        for to in ["1.5", "1e300", "-1", "true"] { XCTAssertTrue(call("move_workspace", #"{"to":\#(to)}"#).isError, to) }
        XCTAssertEqual(call("move_workspace", #"{"to":"up","workspace":"w99"}"#).text, "workspace not found: w99")
        XCTAssertTrue(call("move_workspace", #"{"to":"up","workspace":"p4"}"#).text.contains("pane of workspace w2"))
        XCTAssertEqual(call("move_workspace", #"{"to":"up","workspace":2}"#).text, "workspace must be a text")
        XCTAssertNil(request("workspace.move"))
        failures["workspace.move"] = .failure("the workspace cannot move further")
        XCTAssertEqual(call("move_workspace", #"{"to":"up"}"#).text, "the workspace cannot move further")
    }

    func testAnUnknownOwnWorkspaceIsNeverReplacedByTheSelectedOne() throws {
        try useShop()
        for environment in [["CMDS_PANE_ID": "p50"], ["CMDS_PANE_ID": "p50", "CMDS_WORKSPACE_ID": "w50"]] {
            XCTAssertTrue(call("move_workspace", #"{"to":"up"}"#, environment: environment).text.contains("workspace"))
            XCTAssertTrue(call("rename_workspace", #"{"title":"X"}"#, environment: environment).isError)
        }
        XCTAssertNil(request("workspace.move"))
        XCTAssertNil(request("workspace.rename"))
    }

    func testRenameWorkspace() throws {
        try useShop()
        replies["schedule.list"] = try .from(ScheduleList(schedules: []))
        XCTAssertEqual(call("rename_workspace", #"{"title":" Cart "}"#).text, "w1 is now titled Cart.")
        XCTAssertEqual(request("workspace.rename")?.params["id"] ?? nil, "w1")
        XCTAssertEqual(request("workspace.rename")?.params["title"] ?? nil, "Cart")
        XCTAssertEqual(call("rename_workspace", #"{"title":"","workspace":"w3"}"#).text, "w3 has its automatic name again: Docs.")
        XCTAssertEqual(request("workspace.rename")?.params["id"] ?? nil, "w3")
        XCTAssertEqual(request("workspace.rename")?.params["title"] ?? nil, "")
        requests = []
        XCTAssertEqual(call("rename_workspace").text, "missing argument: title")
        XCTAssertTrue(call("rename_workspace", #"{"title":"a\u202Eb"}"#).isError)
        XCTAssertEqual(call("rename_workspace", #"{"title":"X","workspace":"w99"}"#).text, "workspace not found: w99")
        XCTAssertNil(request("workspace.rename"))
    }

    func testRenameWorkspaceKeepsSchedulesThatNameATitle() throws {
        try useShop()
        replies["schedule.list"] = try .from(ScheduleList(schedules: [
            entry("s00000001", "Docs", send(.workspace(title: "docs "))),
            entry("s00000002", "Shop", send(.workspace(title: "Cart"))),
            entry("s00000003", "Off", on: false, send(.workspace(title: "Server"))),
            entry("s00000004", "Tag", send(.tag("t1a2b3c4d"))),
        ]))
        let old = call("rename_workspace", #"{"title":"Texts","workspace":"w3"}"#)
        XCTAssertTrue(old.isError)
        XCTAssertEqual(old.text, "not renamed: schedule s00000001 types into the workspace titled \"docs\"; the user can rename it in cmds or change the schedule")
        XCTAssertTrue(call("rename_workspace", #"{"title":"cart"}"#).text.contains("s00000002"), "two workspaces would have the title")
        XCTAssertNil(request("workspace.rename"))
        // The same title for a schedule, one that is off, one that names a pane.
        for arguments in [#"{"title":"DOCS","workspace":"w3"}"#, #"{"title":"Box","workspace":"w4"}"#, #"{"title":"API 2"}"#] {
            requests = []
            XCTAssertFalse(call("rename_workspace", arguments).isError, arguments)
            XCTAssertNotNil(request("workspace.rename"), arguments)
        }
        // The automatic name: the folder's, asked for before; told when it became another one meanwhile.
        requests = []
        replies["schedule.list"] = try .from(ScheduleList(schedules: [entry("s00000005", "Auto", send(.workspace(title: "api")))]))
        try use([WorkspaceInfo(id: "w1", title: "Old", selected: true, workingDirectory: "/src/api", panes: [pane("p1")])])
        requests = []
        XCTAssertTrue(call("rename_workspace", #"{"title":""}"#).text.hasPrefix("not renamed: schedule s00000005"))
        XCTAssertNil(request("workspace.rename"))
        try use([WorkspaceInfo(id: "w1", title: "api", selected: true, workingDirectory: "/src/api", panes: [pane("p1")])])
        XCTAssertEqual(call("rename_workspace", #"{"title":""}"#).text, "w1 has its automatic name again: api.", "nothing changes")
        try use([WorkspaceInfo(id: "w1", title: "api", selected: true, workingDirectory: "/src/other", panes: [pane("p1")])])
        requests = []
        XCTAssertTrue(call("rename_workspace", #"{"title":""}"#).text.hasPrefix("not renamed: schedule s00000005"), "the title it loses")
        XCTAssertNil(request("workspace.rename"))
        try use([WorkspaceInfo(id: "w1", title: "Old", selected: true, panes: [pane("p1")])])
        requests = []
        afterRename = try .from([WorkspaceInfo(id: "w1", title: "api", selected: true, panes: [pane("p1")])])
        XCTAssertEqual(call("rename_workspace", #"{"title":""}"#).text,
                       "w1 has its automatic name again: api. Schedule s00000005 types into the workspace with this title: tell the user.")
    }

    func testRenameWorkspaceWithoutAScheduleList() throws {
        try useShop()
        failures["schedule.list"] = .failure("method not found: schedule.list")
        XCTAssertEqual(call("rename_workspace", #"{"title":"Cart"}"#).text, "w1 is now titled Cart.")
        XCTAssertNotNil(request("schedule.list"), "asked first")
        // Not an older app: whether a schedule names the title is unknown, so nothing is renamed.
        requests = []
        failures["schedule.list"] = .failure("timed out")
        XCTAssertTrue(call("rename_workspace", #"{"title":"Cart"}"#).isError)
        failures["schedule.list"] = nil
        replies["schedule.list"] = try .from(ScheduleList(schedules: [], readOnly: true))
        XCTAssertTrue(call("rename_workspace", #"{"title":"Cart"}"#).text.hasPrefix("not renamed: cmds cannot read all schedules"))
        replies["schedule.list"] = .object(["schedules": .array([.object(["schedule": .object(["id": "s1"])])]), "readOnly": false])
        XCTAssertTrue(call("rename_workspace", #"{"title":"Cart"}"#).isError)
        XCTAssertNil(request("workspace.rename"))
    }
}
