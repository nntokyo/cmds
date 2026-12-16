import CmdsCore
import Foundation

/// `cmds team` (#839): the team board, for a manager that keeps several panes moving
/// (docs/internals/orchestration.md).
extension CLI {
    static let teamCommands: [Command] = [
        Command(name: "team", usage: "team [--all] [--group G]",
                summary: "Show every agent pane's state for a manager: working, asks, error, idle… with usage and its last line.",
                details: """
                    One line per agent pane (Claude Code, Codex, Antigravity, other agent CLIs such as Gemini CLI):
                    its state and for how long, context, cost, account limits (5h/7d), instructions waiting for it
                    (`cmds queue`) and the start of its last reply. --all adds every other terminal pane: working while
                    a program runs, error after a failed command, else idle.
                    States: working, background (a subagent runs), asks/permission or asks/unknown (a prompt waits:
                    only the user answers a permission prompt), error/<kind> (api, network, login, limit, exit N),
                    idle, stopped (the agent exited), self (this pane).
                    --group G: only the workspaces of sidebar group G. Read only. --json for the API's answer.
                    """,
                options: ["group"], flags: ["all"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds team [--all] [--group G]")
            let result = try callNewMethod(ctx, "team.status", [
                "all": ctx.args.has("all") ? .bool(true) : nil,
                "group": ctx.args[option: "group"].map { .string($0) },
                "pane": ctx.envPane.map { .string($0) },
            ])
            if ctx.json { return ctx.printJSON(result) }
            print(Format.team(try perform { try result.decode(TeamBoardInfo.self) }), terminator: "")
        },
    ]
}

extension Format {
    /// The board as a table; pane text last, so the columns before it line up.
    static func team(_ info: TeamBoardInfo, lastColumn: Bool = true) -> String {
        guard !info.members.isEmpty else { return "No agent panes (--all lists every terminal pane).\n" }
        let header = ["pane", "workspace", "kind", "state", "for", "ctx", "cost", "limits", "queue", lastColumn ? "last" : ""]
        var rows = [header]
        for m in info.members {
            let limits = m.limits.map { limits -> String in
                let five = limits.first { $0.id == UsageLimit.fiveHour }.map { "\(Int($0.usedPercent.rounded()))%" }
                let seven = limits.first { $0.id == UsageLimit.sevenDay }.map { "\(Int($0.usedPercent.rounded()))%" }
                return [five, seven].compactMap { $0 }.joined(separator: "/")
            } ?? ""
            rows.append([
                m.pane + (m.host.map { "@\($0)" } ?? ""),
                String(m.workspaceTitle.prefix(16)),
                m.kind == .agent ? (m.agent ?? "agent") : m.kind == .terminal ? "term" : m.kind.rawValue,
                m.stateLabel,
                m.isSelf ? "-" : minutes(info.at.timeIntervalSince(m.since)),
                m.contextPercent.map { "\(Int($0.rounded()))%" } ?? "-",
                m.costUSD.map { $0 < 10 ? String(format: "$%.2f", $0) : "$\(Int($0.rounded()))" } ?? "-",
                limits.isEmpty ? "-" : limits,
                "\(m.queued)",
                lastColumn ? m.last ?? "" : "",
            ])
        }
        let widths = (0..<header.count - 1).map { column in rows.map { $0[column].count }.max() ?? 0 }
        var out = rows.map { row in
            (zip(row.dropLast(), widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) } + [row.last ?? ""])
                .joined(separator: "  ").trimmingCharacters(in: .whitespaces) + "\n"
        }.joined()
        if !info.paneText { out += "(last lines are left out: Settings › Orchestration allows them for agents)\n" }
        return out
    }

    /// `3m`, `2h05m`, `<1m`.
    static func minutes(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        return String(format: "%dh%02dm", minutes / 60, minutes % 60)
    }
}
