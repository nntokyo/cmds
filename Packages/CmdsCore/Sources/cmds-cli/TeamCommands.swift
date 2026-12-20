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
                    States: working, background (a subagent runs), asks/question (Claude Code asks; `cmds team answer`),
                    asks/permission or asks/unknown (a prompt waits: only the user answers a permission prompt), error/<kind> (api, network, login, limit, exit N),
                    idle, stopped (the agent exited), switching→NAME (an account switch moves the session to the
                    Claude account NAME: nothing is typed into it meanwhile; wait), self (this pane).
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
        Command(name: "team send", usage: "team send (--pane P | --workspace TITLE) [--check MINUTES] [--shell] <text…|->",
                summary: "Hand an agent an instruction with a record (and a check time): `cmds queue add` for a manager.",
                details: """
                    Kept like `cmds queue add`: typed into Claude Code or Codex in that pane only when the agent is free,
                    never over text in its input box and never while any prompt is on screen (only the user answers a
                    permission prompt). Also recorded: who sent it (this pane), to which pane, its first line, when it
                    went in and how. --check MINUTES (\(TeamOrderBook.checkRange.lowerBound) to \(TeamOrderBook.checkRange.upperBound)): at that time this pane is
                    told, through its own queue, whether the instruction went in, whether the pane worked on it and how
                    it stands now (ids, the workspace's name, states and minutes; never the other pane's text).
                    List the records with `cmds team orders`.
                    --shell: a one-line shell command for a terminal pane, typed only at its own shell's empty
                    command line (as `cmds queue add --shell`), given as one quoted argument.
                    """,
                options: ["pane", "workspace", "check"], flags: ["shell"]) { ctx in
            let usage = "usage: cmds team send (--pane P | --workspace TITLE) [--check MINUTES] [--shell] <text…|->"
            guard !ctx.args.positionals.isEmpty || !(ctx.args.rest ?? []).isEmpty else { throw CLIError.usage(usage) }
            let pane = ctx.args[option: "pane"], workspace = ctx.args[option: "workspace"]
            guard (pane == nil) != (workspace == nil) else {
                throw CLIError.usage("name the pane with --pane P or --workspace TITLE (one of them)")
            }
            let check = try ctx.args.int("check")
            if let check, !TeamOrderBook.checkRange.contains(check) {
                throw CLIError.usage("--check expects minutes from \(TeamOrderBook.checkRange.lowerBound) to \(TeamOrderBook.checkRange.upperBound)")
            }
            let words = ctx.args.positionals + (ctx.args.rest ?? [])
            let shell = ctx.args.has("shell")
            // Joined words would lose the command's quoting and operators (`echo "a  b"`, `make && make test`).
            if shell, words.count > 1 {
                throw CLIError.usage("--shell takes the command as one quoted argument (or - to read it): --shell 'ls -la'")
            }
            let text = words == ["-"] ? readStandardInput() : words.joined(separator: " ")
            let result = try callNewMethod(ctx, "team.send", [
                "pane": pane.map { .string($0) }, "workspace": workspace.map { .string($0) },
                shell ? "command" : "text": .string(shell ? text.trimmingCharacters(in: .newlines) : text),
                "from": ctx.envPane.map { .string($0) }, "checkMinutes": check.map { .number(Double($0)) },
            ])
            if ctx.json { return ctx.printJSON(result) }
            let order = try perform { try result.decode(TeamOrder.self) }
            let position = result["position"]?.intValue ?? 1
            let checkText = order.checkAt.map { " (check at \(Format.clock($0)))" } ?? ""
            print("\(order.id) kept for \(order.toPane), #\(position) in its queue\(checkText)")
        },
        Command(name: "team answer", usage: "team answer --pane P --question TEXT (--choice N --label LABEL | --text TEXT)",
                summary: "Answer a Claude Code question (asks/question) in another pane: an option, or your own words.",
                details: """
                    Off until the user turns on Settings › Agents › Orchestration › Let a managing agent answer
                    agents' questions (never change that setting yourself); run from another cmds pane. Only Claude Code's question choice
                    (AskUserQuestion) with one question and one choice, while the board shows the pane as
                    asks/question; `cmds team --json` gives its text and options. Never a permission prompt
                    (asks/permission, asks/unknown): only the user answers those, and nothing overrides that.
                    Don't answer a question that asks to approve an action or says it needs the user: tell the user.
                    --question: the question's text as the board shows it (its heading when it has none); refused when
                    the pane asks something else. --choice N with --label: option N, which must still read LABEL,
                    picked with the cursor (a digit would be typed as text there); --text types one line into "Type
                    something else". The screen is read before the keys, after them and before Return. Refused while
                    someone types in the pane, cmds types into it, or the pane is this one.
                    """,
                options: ["pane", "question", "choice", "label", "text"]) { ctx in
            let usage = "usage: cmds team answer --pane P --question TEXT (--choice N --label LABEL | --text TEXT)"
            try ctx.args.expectPositionals(0...0, usage: usage)
            guard let pane = ctx.args[option: "pane"], let question = ctx.args[option: "question"] else {
                throw CLIError.usage(usage)
            }
            let choice = try ctx.args.int("choice"), text = ctx.args[option: "text"]
            guard (choice == nil) != (text == nil) else { throw CLIError.usage("give --choice N or --text TEXT (one of them)") }
            let label = ctx.args[option: "label"]
            if choice != nil, label == nil { throw CLIError.usage("--choice needs --label: the option's label as `cmds team` shows it") }
            let result = try callNewMethod(ctx, "team.answer", [
                "pane": .string(pane), "question": .string(question),
                "choice": choice.map { .number(Double($0)) }, "label": label.map { .string($0) },
                "text": text.map { .string($0) },
                "from": ctx.envPane.map { .string($0) },
            ])
            if ctx.json { return ctx.printJSON(result) }
            print("answered \(result["pane"]?.stringValue ?? pane): \(result["answer"]?.stringValue ?? "")")
        },
        Command(name: "team orders", usage: "team orders",
                summary: "List the instructions handed out with `cmds team send`: to whom, how they ended, their checks.",
                details: "Newest first, the last \(TeamOrderBook.capacity). Read only. --json for the API's answer.") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds team orders")
            let result = try callNewMethod(ctx, "team.orders", [:])
            if ctx.json { return ctx.printJSON(result) }
            let orders = try perform { try (result["orders"] ?? .array([])).decode([TeamOrder].self) }
            print(Format.teamOrders(orders), terminator: "")
        },
    ]
}

extension Format {
    /// The board as a table; pane text last, so the columns before it line up.
    static func team(_ info: TeamBoardInfo, lastColumn: Bool = true) -> String {
        guard !info.members.isEmpty else { return "No agent panes (--all lists every terminal pane).\n" }
        // Simulators and emulators in use (#861): a column only when a pane uses one.
        let devices = info.members.contains { $0.devices != nil }
        let header = ["pane", "workspace", "kind", "state", "for", "ctx", "cost", "limits", "queue"] + (devices ? ["devices"] : [])
            + [lastColumn ? "last" : ""]
        var rows = [header]
        for m in info.members {
            let limits = m.limits.map { limits -> String in
                let five = limits.first { $0.id == UsageLimit.fiveHour }.map { "\(Int($0.usedPercent.rounded()))%" }
                let seven = limits.first { $0.id == UsageLimit.sevenDay }.map { "\(Int($0.usedPercent.rounded()))%" }
                return [five, seven].compactMap { $0 }.joined(separator: "/")
            } ?? ""
            var row: [String] = [
                m.pane + (m.host.map { "@\($0)" } ?? ""),
                String(m.workspaceTitle.prefix(16)),
                m.kind == .agent ? (m.agent ?? "agent") : m.kind == .terminal ? "term" : m.kind.rawValue,
                m.stateLabel,
                m.isSelf ? "-" : minutes(info.at.timeIntervalSince(m.since)),
                m.contextPercent.map { "\(Int($0.rounded()))%" + (m.contextHigh == true ? "!" : "") } ?? "-",
                m.costUSD.map { $0 < 10 ? String(format: "$%.2f", $0) : "$\(Int($0.rounded()))" } ?? "-",
                // A local model's agent (#1121): no account, so "local" and its model instead of limits.
                m.localModel.map { "local \(String($0.prefix(20)))" } ?? (limits.isEmpty ? "-" : limits),
                "\(m.queued)",
            ]
            if devices { row.append(m.devices.map { String($0.joined(separator: ", ").prefix(40)) } ?? "-") }
            // A question: its text and options, what `cmds team answer` needs.
            let question = m.question.map { q in
                "? " + (q.text ?? q.heading) + "  " + q.options.map { "\($0.number). \($0.label)" }.joined(separator: "  ")
            }
            row.append(lastColumn ? question ?? m.last ?? "" : "")
            rows.append(row)
        }
        let widths = (0..<header.count - 1).map { column in rows.map { $0[column].count }.max() ?? 0 }
        var out = rows.map { row in
            (zip(row.dropLast(), widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) } + [row.last ?? ""])
                .joined(separator: "  ").trimmingCharacters(in: .whitespaces) + "\n"
        }.joined()
        if !info.paneText { out += "(last lines are left out: Settings › Orchestration allows them for agents)\n" }
        return out
    }

    static func teamOrders(_ orders: [TeamOrder]) -> String {
        guard !orders.isEmpty else { return "No instructions sent with `cmds team send`.\n" }
        return orders.map { o in
            let check: String
            if let at = o.checkedAt { check = "checked \(clock(at))" } else if let at = o.checkAt { check = "check \(clock(at))" } else { check = "no check" }
            let typed = (o.typedAt.map { " at \(clock($0))" } ?? "") + (o.stoppedAtLimit == true ? " (stopped at limit)" : "")
            return "\(o.id)  \(clock(o.queuedAt))  \(o.from ?? "-") → \(o.toPane) (\(o.toWorkspace))  \(o.outcome.rawValue)\(typed)  \(check)  \(o.summary)\n"
        }.joined()
    }

    /// `14:03` today, `12-15 14:03` before.
    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// `3m`, `2h05m`, `<1m`.
    static func minutes(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        return String(format: "%dh%02dm", minutes / 60, minutes % 60)
    }
}
