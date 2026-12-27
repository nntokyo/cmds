import CmdsCore
import Foundation

// `cmds group …` and `cmds move`: named workspace groups in the sidebar and the order of workspaces (#525).
extension CLI {
    static let groupCommands: [Command] = [
        Command(name: "group ls", usage: "group ls",
                summary: "List the sidebar's workspace groups with their workspaces (▸ collapsed).") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds group ls")
            let result = try ctx.call("workspace.groups")
            if ctx.json { return ctx.printJSON(result) }
            let groups = try perform { try result.decode([WorkspaceGroupInfo].self) }
            guard !groups.isEmpty else { return print("no groups") }
            let titles = Dictionary(uniqueKeysWithValues: (try? ctx.call("workspace.list").decode([WorkspaceInfo].self))?
                .map { ($0.id, $0.title) } ?? [])
            for group in groups {
                print("\(group.collapsed ? "▸" : "▾") \(group.name)  (\(group.workspaces.count))")
                for id in group.workspaces { print("    \(id)  \(titles[id] ?? "")") }
            }
        },
        Command(name: "group set", usage: "group set <group> [workspace…]",
                summary: "Put workspaces (default: the current one) in a group, made when new; they move next to its other workspaces.") { ctx in
            try ctx.args.expectPositionals(1...50, usage: "cmds group set <group> [workspace…]")
            let positionals = ctx.args.positionals
            var params = try targets(ctx, Array(positionals.dropFirst()))
            params["group"] = .string(positionals[0])
            let result = try ctx.call("workspace.set_group", params)
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "group unset", usage: "group unset [workspace…]",
                summary: "Take workspaces (default: the current one) out of their group.") { ctx in
            try ctx.args.expectPositionals(0...50, usage: "cmds group unset [workspace…]")
            var params = try targets(ctx, ctx.args.positionals)
            params["group"] = .some(.null)
            let result = try ctx.call("workspace.set_group", params)
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "group rename", usage: "group rename <group> <new name>", summary: "Rename a group.") { ctx in
            try ctx.args.expectPositionals(2...2, usage: "cmds group rename <group> <new name>")
            let result = try ctx.call("workspace.group_rename", ["group": .string(ctx.args.positionals[0]),
                                                                "name": .string(ctx.args.positionals[1])])
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "group rm", usage: "group rm <group>",
                summary: "Ungroup: the group's workspaces stay where they are, without a group.") { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds group rm <group>")
            let result = try ctx.call("workspace.ungroup", ["group": .string(ctx.args.positionals[0])])
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "group show", usage: "group show <group>",
                summary: "Show a group's workspaces side by side (tiled view), as clicking its header in the sidebar does.") { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds group show <group>")
            let result = try ctx.call("workspace.group_show", ["group": .string(ctx.args.positionals[0])])
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "group collapse", usage: "group collapse <group>", summary: "Collapse a group in the sidebar.") { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds group collapse <group>")
            let result = try ctx.call("workspace.group_collapse", ["group": .string(ctx.args.positionals[0]), "collapsed": true])
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "group expand", usage: "group expand <group>", summary: "Expand a collapsed group in the sidebar.") { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds group expand <group>")
            let result = try ctx.call("workspace.group_collapse", ["group": .string(ctx.args.positionals[0]), "collapsed": false])
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "move", usage: "move [workspace] up|down|<position> | move --group G up|down",
                summary: "Reorder workspaces: one step up or down in the sidebar, or to a position (1 = top, as `cmds ls` numbers).",
                details: """
                    up/down acts like Workspace › Move Workspace Up/Down (⌃⌥⌘↑/↓): inside a group it swaps with the
                    next workspace and past the group's edge it leaves the group; a workspace without a group steps over
                    a whole group. A position between two workspaces of a group joins that group; beside its own group
                    a workspace stays in it, elsewhere it leaves it. --group moves a whole group one step.
                    """,
                options: ["group"]) { ctx in
            try ctx.args.expectPositionals(1...2, usage: "cmds move [workspace] up|down|<position>")
            let positionals = ctx.args.positionals
            guard var params = movePlace(positionals.last!) else { throw CLIError.usage("cmds move [workspace] up|down|<position>") }
            if let group = ctx.args[option: "group"] {
                guard params["by"] != nil, positionals.count == 1 else { throw CLIError.usage("cmds move --group G up|down") }
                params["group"] = .string(group)
            } else {
                params["workspace"] = try (positionals.count == 2 ? resolveWorkspace(ctx, positionals[0]) : ctx.currentWorkspace()).json
            }
            let result = try ctx.call("workspace.move", params)
            if ctx.json { ctx.printJSON(result) }
        },
    ]

    /// `up`, `down` or a position (1 = top) as `workspace.move` takes it; nil for anything else (also MCP move_workspace).
    static func movePlace(_ how: String) -> [String: JSONValue?]? {
        switch how.lowercased() {
        case "up": return ["by": -1]
        case "down": return ["by": 1]
        default:
            guard let position = Int(how), position >= 1 else { return nil }
            return ["index": .number(Double(position - 1))]
        }
    }

    /// The workspaces named (by id, index or title), else the current one (the app's selected one outside cmds).
    private static func targets(_ ctx: Context, _ selectors: [String]) throws -> [String: JSONValue?] {
        guard !selectors.isEmpty else { return ["workspace": ctx.currentWorkspace().json] }
        return ["workspaces": .array(try selectors.map { .string(try resolveWorkspace(ctx, $0)) })]
    }
}
