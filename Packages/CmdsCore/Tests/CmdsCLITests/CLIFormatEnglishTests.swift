import XCTest
@testable import cmds_cli
@testable import CmdsCore

/// The apps translate agent usage text (`AgentFormat.Strings`); the CLI and the socket API never do.
final class CLIFormatEnglishTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_250_000)

    private var usage: AgentUsage {
        var usage = AgentUsage(agent: .claude, model: "Opus", effort: "high", contextUsedPercent: 53.2)
        usage.contextTokens = 527_000
        usage.contextWindow = 1_000_000
        usage.costUSD = 117.99
        usage.sessionDurationMs = 12_300_000
        usage.apiDurationMs = 13_200_000
        usage.updatedAt = now.addingTimeInterval(-200)
        return usage
    }

    private var limits: [AgentLimits] {
        [AgentLimits(agent: .claude, limits: [UsageLimit(id: "spend", usedPercent: 24, usedUSD: 12, limitUSD: 50),
                                              UsageLimit(id: "five_hour", usedPercent: 40)],
                     updatedAt: now.addingTimeInterval(-700))]
    }

    func testAgentsAndLimitsStayEnglish() {
        // CmdsCore has no catalogs and the CLI passes no `strings:`, so this holds in any language.
        let list = AgentList(panes: [AgentPaneUsage(workspace: "w1", pane: "p1", usage: usage)], limits: limits)
        XCTAssertEqual(Format.agents(list, titles: ["w1": "cmds"], currentPane: "p1", now: now),
                       "> p1  cmds  Claude Opus (high)  ctx 53% 527k/1M │ $117.99 ($34.53/h) │ ⏱ 3h25m api 3h40m(107%)  (3 min ago)\n"
                       + "Claude  5h 40% · spend $12/$50  (as of 11 min ago)\n")
    }

    func testSharedFormattersDefaultToEnglish() {
        XCTAssertEqual(AgentFormat.detailLines(usage, now: now), [
            "Claude Opus (high)",
            "Context 53% · 527k of 1M tokens",
            "Cost $117.99 · $34.53/h",
            "Session 3h25m · API 3h40m (107% of wall time)",
            "Updated 3 min ago",
        ])
        XCTAssertEqual(AgentFormat.limitLines(limits[0].limits, now: now),
                       ["5-hour limit 40% used", "Spend limit $12.00 of $50.00 (24%)"])
        XCTAssertEqual(AgentFormat.limitsSummary(limits[0].limits), "5h 40% · spend $12/$50")
    }

    func testAppStringsOnlyApplyWhenPassed() {
        let japanese = AgentFormat.Strings(locale: Locale(identifier: "ja")) { text in
            switch text {
            case .fiveHourLimit: return "5時間の上限"
            case .limitUsed(let title, let percent): return "\(title)：\(percent)使用"
            case .spendLabel: return "利用額"
            case .durationHoursMinutes(let h, let m): return "\(h)時間\(m)分"
            case .inDuration(let d): return "（あと\(d)）"
            default: return text.english
            }
        }
        let windows = [UsageLimit(id: "five_hour", usedPercent: 40)]
        XCTAssertEqual(AgentFormat.limitLines(windows, now: now, strings: japanese), ["5時間の上限：40%使用"])
        XCTAssertEqual(AgentFormat.limitsSummary(limits[0].limits, strings: japanese), "5h 40% · 利用額 $12/$50")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(AgentFormat.resetTime(now.addingTimeInterval(7800), now: now, calendar: calendar, strings: japanese),
                       "07:10（あと2時間10分）")
        XCTAssertEqual(AgentFormat.resetTime(now.addingTimeInterval(3 * 86400), now: now, calendar: calendar, strings: japanese),
                       "日 05:00")
        // The default is untouched.
        XCTAssertEqual(AgentFormat.limitLines(windows, now: now), ["5-hour limit 40% used"])
    }

    func testAccounts() {
        let limit = ClaudeAccountLimit(kind: .usageLimit, resetsAt: now.addingTimeInterval(7800), detectedAt: now)
        let list = ClaudeAccountList(accounts: [
            ClaudeAccountStatus(name: "work", configDir: "~/.claude-work", exists: true, limit: limit, sessions: .shared, panes: ["p3"]),
            ClaudeAccountStatus(name: "me", configDir: "~/.claude", exists: true, limit: nil, sessions: .separate, panes: []),
        ], autoSwitch: false)
        let lines = Format.accounts(list, now: now).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].hasPrefix("1  work  ~/.claude-work  limit, resets "), lines[0])
        XCTAssertTrue(lines[0].hasSuffix("  sessions shared  panes p3"), lines[0])
        XCTAssertEqual(lines[1], "2  me    ~/.claude       available  sessions not shared")
        XCTAssertEqual(lines[2], "switch at the limit: ask")
        XCTAssertEqual(Format.accounts(ClaudeAccountList(accounts: [], autoSwitch: true), now: now),
                       "no Claude accounts (add one: cmds accounts add NAME CONFIG_DIR)\n")
    }

    func testRecentAgentSessions() {
        let id = "0199a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b"
        let running = AgentSession(agent: .claude, sessionID: id, cwd: "/Users/me/app", title: "Fix login", model: "Opus",
                                   lastSeen: now.addingTimeInterval(-7200), account: "work")
        let closed = AgentSession(agent: .codex, sessionID: id, cwd: "/srv/app", host: "home", lastSeen: now.addingTimeInterval(-300))
        let entries = [
            AgentHistoryEntry(session: closed, command: AgentResume.command(for: closed)),
            AgentHistoryEntry(session: running, pane: "p3", state: .running, command: AgentResume.command(for: running)),
        ]
        XCTAssertEqual(Format.agentHistory(entries, now: now), """
            1  -           Codex session (5 min ago)
               id \(id)  on home  in /srv/app
               $ cd '/srv/app' && codex resume \(id)
            2  running p3  Claude Code session “Fix login” (Opus, 2 h ago)
               id \(id)  in /Users/me/app  account work

            """)
        XCTAssertEqual(Format.agentHistory([], now: now), "no recent agent sessions\n")
    }

    func testShareSteps() {
        let steps: [JSONValue] = [
            .object(["account": "main", "projects": "/m/projects", "action": "none"]),
            .object(["account": "work", "projects": "/w/projects", "action": "moveAside", "backup": "projects.before-cmds-1"]),
            .object(["account": "fresh", "projects": "/f/projects", "action": "link"]),
            .object(["account": "gone", "projects": "/g/projects", "action": "skip", "reason": "no folder"]),
        ]
        XCTAssertEqual(Format.shareSteps(steps, applied: false), """
            main: /m/projects is shared already
            work: rename /w/projects to projects.before-cmds-1 (kept), then link and copy its sessions the shared folder lacks
            fresh: link /f/projects to the shared folder
            gone: left alone — no folder

            """)
        XCTAssertEqual(Format.shareSteps(Array(steps[1...2]), applied: true), """
            work: renamed /w/projects to projects.before-cmds-1 (kept), then linked and copied its sessions the shared folder lacks
            fresh: linked /f/projects to the shared folder

            """)
    }

    /// #865: a member at or above the context threshold is marked with "!".
    func testTeamMarksHighContext() {
        let at = Date(timeIntervalSince1970: 1_793_250_000)
        let info = TeamBoardInfo(members: [
            TeamMember(pane: "p1", workspace: "w", workspaceTitle: "api", kind: .claude, state: .idle, since: at,
                       contextPercent: 83.4, contextHigh: true),
            TeamMember(pane: "p2", workspace: "w", workspaceTitle: "web", kind: .codex, state: .idle, since: at,
                       contextPercent: 41, contextHigh: false),
        ], at: at)
        let text = Format.team(info)
        XCTAssertTrue(text.contains("83%!"), text)
        XCTAssertTrue(text.contains("41% "), text)
        XCTAssertFalse(text.contains("41%!"), text)
    }

    /// #861: a devices column appears only when a pane uses a simulator or emulator.
    func testTeamShowsDevicesOnlyWhenUsed() {
        let at = Date(timeIntervalSince1970: 1_793_250_000)
        var members = [
            TeamMember(pane: "p1", workspace: "w", workspaceTitle: "app", kind: .claude, state: .working, since: at),
            TeamMember(pane: "p2", workspace: "w", workspaceTitle: "web", kind: .codex, state: .idle, since: at),
        ]
        XCTAssertFalse(Format.team(TeamBoardInfo(members: members, at: at)).contains("devices"))
        members[0].devices = ["Pixel 9", "iPhone 17"]
        let lines = Format.team(TeamBoardInfo(members: members, at: at)).split(separator: "\n")
        XCTAssertTrue(lines[0].contains("queue  devices"), String(lines[0]))
        XCTAssertTrue(lines[1].contains("Pixel 9, iPhone 17"), String(lines[1]))
        let column = lines[0].distance(from: lines[0].startIndex, to: lines[0].range(of: "devices")!.lowerBound)
        XCTAssertEqual(String(lines[2].dropFirst(column - 1).prefix(2)), " -", String(lines[2]))
        XCTAssertTrue(lines[1].dropFirst(column).hasPrefix("Pixel 9"), String(lines[1]))
    }
}
