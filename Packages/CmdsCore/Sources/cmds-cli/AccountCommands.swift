import CmdsCore
import Foundation

// `cmds accounts …`: Claude Code accounts, their limits, and continuing a pane's session under another account
// (docs/guide/ai-agents.md "Several Claude accounts", docs/reference/cli.md).
extension CLI {
    static let accountCommands: [Command] = [
        Command(name: "accounts", usage: "accounts",
                summary: "List your Claude Code accounts: config directory, limit and reset time, shared sessions, panes.",
                details: """
                    An account is a name and a Claude Code config directory (CLAUDE_CONFIG_DIR) you signed in to yourself
                    (claude, then /login). cmds stores only names and paths. When a pane's account hits its limit, cmds
                    offers to continue the session with the next account in this order that has not (cmds accounts auto
                    on: by itself). Subcommands: add, remove, move, share, login, setup, chrome, clear, switch, auto. Use only your own
                    accounts; you are responsible for following Anthropic's terms for each. See docs/guide/ai-agents.md
                    "Several Claude accounts".
                    """) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds accounts")
            let result = try ctx.call("account.list")
            if ctx.json { return ctx.printJSON(result) }
            print(Format.accounts(try perform { try result.decode(ClaudeAccountList.self) }), terminator: "")
        },
        Command(name: "accounts add", usage: "accounts add <name> <config-dir>",
                summary: "Add a Claude account: a name and its config directory (absolute or ~/…; ~/.claude is plain claude's).",
                details: """
                    Names: letters, digits, - _ . @ (not "auto"). The directory may not exist yet:
                    `cmds accounts login NAME` signs it in. Only which Claude account it is signed in to is read from it.
                    """) { ctx in
            try ctx.args.expectPositionals(2...2, usage: "cmds accounts add <name> <config-dir>")
            var dir = ctx.args.positionals[1]
            // A relative path is taken from the current directory; ~/… stays as typed.
            if !dir.hasPrefix("/"), !dir.hasPrefix("~") { dir = absolutePath(dir) }
            let result = try ctx.call("account.add", ["name": .string(ctx.args.positionals[0]), "configDir": .string(dir)])
            if ctx.json { return ctx.printJSON(result) }
            print(Format.accounts(try perform { try result.decode(ClaudeAccountList.self) }), terminator: "")
        },
        Command(name: "accounts remove", usage: "accounts remove <name>",
                summary: "Remove a Claude account from cmds (its config directory is left as it is).") { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds accounts remove <name>")
            try ctx.call("account.remove", ["name": .string(ctx.args.positionals[0])])
        },
        Command(name: "accounts move", usage: "accounts move <name> <position>",
                summary: "Move a Claude account to a position (1-based) in the switching order.") { ctx in
            try ctx.args.expectPositionals(2...2, usage: "cmds accounts move <name> <position>")
            guard let position = Int(ctx.args.positionals[1]), position >= 1 else { throw CLIError.usage("position must be 1 or more") }
            try ctx.call("account.move", ["name": .string(ctx.args.positionals[0]), "index": .number(Double(position - 1))])
        },
        Command(name: "accounts share", usage: "accounts share [--yes]",
                summary: "Share session transcripts between the accounts, so a session can continue under another account.",
                details: """
                    Claude Code keeps sessions in <config-dir>/projects. The first account (that exists) keeps its projects
                    folder; every other account's projects becomes a symbolic link to it. A projects folder of its own is
                    renamed to projects.before-cmds-<date> first (kept, never deleted), then the sessions in it the shared
                    folder lacks are copied there (nothing overwritten). Without --yes only shows what would be done.
                    """,
                flags: ["yes"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds accounts share [--yes]")
            let apply = ctx.args.has("yes")
            let result = try ctx.call("account.share", ["apply": .bool(apply)])
            if ctx.json { return ctx.printJSON(result) }
            guard case .array(let steps) = result else { return }
            print(Format.shareSteps(steps, applied: apply), terminator: "")
            if !apply { print("(nothing changed; run with --yes to do this)") }
        },
        Command(name: "accounts check-config", usage: "accounts check-config [--home NAME] [--all] [--json]",
                summary: "Compare each account's CLAUDE.md, agents, skills, commands, settings and plugins with the home account's (read only).",
                details: """
                    Claude Code reads its instructions from the config folder of the account it runs under, so a switch to an
                    account whose CLAUDE.md or agents differ changes what the agent is told. States: shared (a link to the
                    home's), same, ownLines (imports the home's CLAUDE.md and adds lines), differs, missing,
                    extra (only this account has it), tooLarge. settings.json is compared by top-level key (statusLine and
                    hooks are left out); only key names are shown. --all lists items that are alike too. The home is --home,
                    else the account at ~/.claude, else the first (as for share-config). Nothing is changed.
                    """,
                options: ["home"], flags: ["all"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds accounts check-config [--home NAME] [--all]")
            let result = try callNewMethod(ctx, "account.config_check", ["all": .bool(ctx.args.has("all")),
                                                                        "home": ctx.args[option: "home"].json], timeout: 60)
            if ctx.json { return ctx.printJSON(result) }
            let findings = try perform { try (result["findings"] ?? .array([])).decode([ConfigCheck.Finding].self) }
            let home = result["home"]?.stringValue ?? ""
            guard !findings.isEmpty else { return print(home.isEmpty ? "No account folders." : "Every account's configuration is like \(home)'s.") }
            print("Compared with \(home):")
            for finding in findings {
                let keys = finding.keys.map { " (" + $0.joined(separator: ", ") + ")" } ?? ""
                print("  \(finding.account)  \(finding.item)  \(finding.state.rawValue)\(keys)")
            }
        },
        Command(name: "accounts share-config", usage: "accounts share-config [--home NAME] [--add-import] [--yes] [--json]",
                summary: "Share CLAUDE.md, agents, skills, commands and output styles from one home account with the others.",
                details: """
                    The home is --home, else the account at ~/.claude, else the first. For every other account: agents/,
                    skills/, commands/ and output-styles/ become links to the home's. A folder of its own is renamed to
                    NAME.before-cmds-<date> first (kept, never deleted), then what it has that the home lacks is copied into
                    the home; a file the home has with other content is not copied but listed as a conflict. An account
                    without a CLAUDE.md gets one that imports the home's (@<home>/CLAUDE.md); one with its own is left as
                    it is, or with --add-import gets the import line at its top after a copy is saved as
                    CLAUDE.md.before-cmds-<date>. settings.json, plugins, sign-ins and sessions are not touched. Without
                    --yes only shows what would be done.
                    """,
                options: ["home"], flags: ["yes", "add-import"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds accounts share-config [--home NAME] [--add-import] [--yes]")
            let apply = ctx.args.has("yes")
            let result = try callNewMethod(ctx, "account.share_config", [
                "home": ctx.args[option: "home"].json, "apply": .bool(apply),
                "addImport": .bool(ctx.args.has("add-import")),
            ], timeout: 120)
            if ctx.json { return ctx.printJSON(result) }
            let plan = try perform { try result.decode(ConfigSharing.Plan.self) }
            print(Format.configSharing(plan, applied: apply), terminator: "")
            if let failure = result["failure"]?.stringValue {
                throw CLIError.failure("stopped: \(failure) (the steps above were done)")
            }
            if !apply, plan.steps.contains(where: { ![.none, .keep, .skip].contains($0.action) }) {
                print("(nothing changed; run with --yes to do this)")
            }
        },
        Command(name: "accounts copy-settings", usage: "accounts copy-settings --from NAME --to NAME [KEY…] [--yes] [--json]",
                summary: "Copy settings.json keys you name from one Claude account to another (names only are shown).",
                details: """
                    Without keys, lists the top-level settings.json keys whose values differ between the two accounts (names
                    only, never values; statusLine is left out, since Set Up for cmds writes each account's own). Keys that
                    change what runs, what is allowed or which sign-in is used (permissions, hooks, mcpServers, env, helpers
                    such as apiKeyHelper, plugins…) are marked. With keys and --yes, a copy of the target's settings.json is
                    saved as settings.json.before-cmds-<date>, then those keys are set to the source's values. The file is
                    written anew (keys sorted, JSON's own spacing); the other keys keep their values. Without --yes only
                    says what would be copied.
                    """,
                options: ["from", "to"], flags: ["yes"]) { ctx in
            guard let from = ctx.args[option: "from"], let to = ctx.args[option: "to"] else {
                throw CLIError.usage("cmds accounts copy-settings --from NAME --to NAME [KEY…] [--yes]")
            }
            let keys = ctx.args.positionals
            let apply = ctx.args.has("yes")
            if apply, keys.isEmpty { throw CLIError.usage("name the keys to copy (there is no \"all\")") }
            if apply {
                let result = try callNewMethod(ctx, "account.copy_settings", [
                    "from": .string(from), "to": .string(to), "keys": .array(keys.map(JSONValue.string)), "apply": .bool(true),
                ], timeout: 60)
                if ctx.json { return ctx.printJSON(result) }
                let backup = result["backup"]?.stringValue.map { " (the old file is kept as \($0))" } ?? ""
                return print("Copied \(keys.joined(separator: ", ")) from \(from) to \(to)\(backup).")
            }
            let result = try callNewMethod(ctx, "account.copy_settings", ["from": .string(from), "to": .string(to)], timeout: 60)
            if ctx.json { return ctx.printJSON(result) }
            let diffs = try perform { try (result["differences"] ?? .array([])).decode([SettingsKeyCopy.KeyDifference].self) }
            guard !diffs.isEmpty else { return print("\(from) and \(to) have the same settings.json keys and values (statusLine aside).") }
            if !keys.isEmpty {
                let refused = keys.filter { $0 == "statusLine" }
                if !refused.isEmpty { print("Not copied: statusLine (Set Up for cmds writes each account's own)") }
                let unknown = keys.filter { key in !refused.contains(key) && !diffs.contains { $0.key == key && $0.inSource } }
                if !unknown.isEmpty { print("Nothing to copy (the same already, or not in \(from)): \(unknown.joined(separator: ", "))") }
                let copies = keys.filter { !unknown.contains($0) && !refused.contains($0) }.map { key in
                    key + (SettingsKeyCopy.sensitiveKeys.contains(key) ? " [changes what runs or is allowed]" : "")
                }
                print("Would copy from \(from) to \(to): \(copies.isEmpty ? "nothing" : copies.joined(separator: ", "))")
                return print("(nothing changed; run with --yes to do this)")
            }
            print("settings.json keys that differ (\(from) → \(to)):")
            for diff in diffs {
                let place = diff.inSource ? (diff.inTarget ? "differs" : "only in \(from)") : "only in \(to) (nothing to copy)"
                print("  \(diff.key)  \(place)\(diff.sensitive ? "  [changes what runs or is allowed]" : "")")
            }
        },
        Command(name: "accounts login", usage: "accounts login <name>",
                summary: "Open a workspace under a Claude account and run `claude auth login` there (sign in, or sign in as another account).",
                details: """
                    The same as Sign In in the sidebar's account menu and in Settings › Claude Accounts. The config
                    directory is created by Claude Code when it does not exist yet. Prints the workspace.
                    """) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds accounts login <name>")
            let result = try ctx.call("account.login", ["name": .string(ctx.args.positionals[0])])
            ctx.printResult(result, field: "workspace")
        },
        Command(name: "accounts setup", usage: "accounts setup <name>",
                summary: "Add cmds's status line and hooks to a Claude account's settings.json (what the account button and switching need).",
                details: """
                    Adds only what is missing to <config-dir>/settings.json: the status line (cmds hook claude-status;
                    the first account's status line when that one reports) when there is none, and the hooks
                    (cmds hook claude) for Notification, Stop, UserPromptSubmit, SubagentStart and SubagentStop.
                    Other settings stay; a status line of your own is left alone; the previous file is copied to
                    settings.json.cmds-backup-<time>. The same as Set Up for cmds in the sidebar's account menu. Sessions
                    started afterwards use it.
                    """) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds accounts setup <name>")
            let result = try ctx.call("account.setup", ["name": .string(ctx.args.positionals[0])])
            if ctx.json { return ctx.printJSON(result) }
            let added = (result["hooksAdded"]?.arrayValue ?? []).compactMap(\.stringValue)
            var parts: [String] = []
            if result["statusLineAdded"]?.boolValue == true { parts.append("status line added") }
            if !added.isEmpty { parts.append("hooks added: " + added.joined(separator: ", ")) }
            if result["statusLine"]?.stringValue == "own" {
                parts.append("the status line is your own: add `cmds hook claude-status` to it (docs/guide/ai-agents.md)")
            }
            print(parts.isEmpty ? "nothing to add" : parts.joined(separator: "; "))
            if let backup = result["backup"]?.stringValue { print("previous settings: \(backup)") }
        },
        Command(name: "accounts chrome", usage: "accounts chrome",
                summary: "Put back Claude in Chrome's host script when its config folder was made again (the extension cannot connect).",
                details: """
                    The browser's manifest (NativeMessagingHosts/com.anthropic.claude_code_browser_extension.json) names
                    <config-dir>/chrome/chrome-native-host of the account that last turned Claude in Chrome on. When that
                    folder is removed or made again, the extension cannot connect under any account. This writes the
                    missing script (a copy of another account's, else `exec claude --chrome-native-host`); nothing is
                    overwritten and the manifest is not changed. `cmds accounts` says when it is missing.
                    """) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds accounts chrome")
            let result = try ctx.call("account.repair_chrome")
            if ctx.json { return ctx.printJSON(result) }
            let written = (result["written"]?.arrayValue ?? []).compactMap(\.stringValue)
            print(written.isEmpty ? "nothing to repair" : written.map { "wrote \($0)" }.joined(separator: "\n"))
        },
        Command(name: "accounts clear", usage: "accounts clear <name>",
                summary: "Forget a Claude account's recorded limit (e.g. it reset early or was detected wrongly).") { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds accounts clear <name>")
            try ctx.call("account.clear_limit", ["name": .string(ctx.args.positionals[0])])
        },
        Command(name: "accounts switch", usage: "accounts switch [--pane P] [--to NAME] | --cancel [--pane P | --all]",
                summary: "Continue a pane's Claude Code session with another account (default: the next one without a limit).",
                details: """
                    Waits until Claude Code is idle at its prompt (never mid-turn), quits it with Ctrl-C and types
                    `env CLAUDE_CONFIG_DIR='<dir>' claude --resume <id>` into the pane's shell. Needs the session id
                    (`cmds hook claude-status` in the status line) and shared sessions (cmds accounts share).
                    Local panes only. Prints the account.
                    Refused when the session was started under another Claude login than the account's: Claude Code
                    would stop at "This session belongs to another account" and wait. Switch from the pane's account
                    menu and answer it there.
                    --cancel drops the switch that waits in the pane (--all: in every pane, but those already quitting
                    Claude Code or resuming), as the banner's Cancel does; prints the panes.
                    """,
                options: ["pane", "to"], flags: ["cancel", "all"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds accounts switch [--pane P] [--to NAME] | --cancel [--pane P | --all]")
            if ctx.args.has("cancel") {
                if ctx.args[option: "to"] != nil { throw CLIError.usage("cmds accounts switch --cancel [--pane P | --all]") }
                let all = ctx.args.has("all")
                if all, ctx.args[option: "pane"] != nil { throw CLIError.usage("give either --pane or --all, not both") }
                let result = try callNewMethod(ctx, "account.switch_cancel",
                                               ["pane": all ? nil : ctx.pane.json, "all": .bool(all)])
                if ctx.json { return ctx.printJSON(result) }
                let panes = result["cancelled"]?.arrayValue?.compactMap(\.stringValue) ?? []
                print(panes.isEmpty ? "no switch was waiting" : "cancelled: " + panes.joined(separator: " "))
                return
            }
            if ctx.args.has("all") { throw CLIError.usage("--all goes with --cancel") }
            let result = try ctx.call("account.switch", ["pane": ctx.pane.json, "account": ctx.args[option: "to"].json])
            ctx.printResult(result, field: "account")
        },
        Command(name: "accounts auto", usage: "accounts auto [on|off]",
                summary: "Show or set whether a pane switches to the next account by itself when its account hits its limit.") { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds accounts auto [on|off]")
            var params: [String: JSONValue?] = [:]
            if let value = ctx.args.positionals.first {
                guard ["on", "off"].contains(value) else { throw CLIError.usage("expected on or off") }
                params["autoSwitch"] = .bool(value == "on")
            }
            let result = try ctx.call("account.set", params)
            if ctx.json { return ctx.printJSON(result) }
            let list = try perform { try result.decode(ClaudeAccountList.self) }
            print(list.autoSwitch ? "on" : "off")
        },
    ]
}
