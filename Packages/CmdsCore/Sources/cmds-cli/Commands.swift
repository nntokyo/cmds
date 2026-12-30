import CmdsCore
import Foundation

extension CLI {
    static let commands: [Command] = [
        Command(name: "ping", usage: "ping", summary: "Check that the app is reachable.") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds ping")
            let result = try ctx.call("system.ping")
            if ctx.json { return ctx.printJSON(result) }
            if result["busy"]?.boolValue == true {
                // The app runs but its main thread hangs (its watchdog answered).
                let seconds = result["mainBlockedSeconds"]?.intValue ?? 0
                let report = result["hangReport"]?.stringValue.map { "; sample: \($0)" } ?? ""
                throw CLIError(message: "cmds is running but not responding (main thread blocked for \(seconds) s\(report))", code: .failure)
            }
            print("pong")
        },
        Command(name: "quit", usage: "quit", summary: "Quit the app without the running-agents confirmation (for scripted updates).") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds quit")
            try ctx.call("app.quit")
        },
        Command(name: "identify", usage: "identify", summary: "Show app version, pid and socket path.") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds identify")
            let result = try ctx.call("system.identify")
            if ctx.json { return ctx.printJSON(result) }
            print("cmds \(result["version"]?.stringValue ?? "?")  pid \(result["pid"]?.intValue ?? 0)  \(result["socketPath"]?.stringValue ?? "")")
        },
        Command(name: "tag", usage: "tag [--pane P]",
                summary: "Show a terminal pane's tag: its name across cmds restarts, accepted wherever a pane is.",
                details: """
                    A pane's id (p12) changes when cmds restarts; its tag (t1a2b3c4d) does not, and every --pane
                    takes it: `cmds send --pane t1a2b3c4d --enter …` reaches the same pane after a restart. The tag is
                    made the first time it is asked for (or a schedule targets the pane); `cmds ls` shows it after the id.
                    Local terminal panes only. Default: the pane you run it in.
                    """,
                options: ["pane"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds tag [--pane P]")
            let result = try ctx.call("pane.tag", ["pane": ctx.pane.map(JSONValue.string)])
            if ctx.json { return ctx.printJSON(result) }
            print(result["tag"]?.stringValue ?? "")
        },
        Command(name: "ls", usage: "ls", summary: "List workspaces and their panes.",
                details: "Markers: * selected workspace, > focused pane, ! needs attention; (t…) after a pane's id is "
                    + "its tag (`cmds tag`). CPU/memory: see `cmds stats`.") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds ls")
            let result = try ctx.call("workspace.list")
            if ctx.json { return ctx.printJSON(result) }
            let workspaces = try perform { try result.decode([WorkspaceInfo].self) }
            print(Format.workspaces(workspaces, currentPane: ctx.envPane), terminator: "")
        },
        Command(name: "ports", usage: "ports [--workspace W]",
                summary: "List the TCP ports processes in the workspaces listen on (dev servers), with their workspace.",
                details: """
                    One line per port: the URL, the workspace id and title (* the current workspace). The sidebar shows
                    the same ports; clicking one there opens it in a browser split (`cmds browser open URL` does too).
                    --workspace lists one workspace's only.
                    """,
                options: ["workspace"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds ports [--workspace W]")
            let result = try ctx.call("workspace.list")
            var workspaces = try perform { try result.decode([WorkspaceInfo].self) }
            let current = currentWorkspaceID(pane: ctx.envPane, started: ctx.envWorkspace) { workspaces }
            if let id = ctx.args[option: "workspace"] {
                workspaces = workspaces.filter { $0.id == id }
                guard !workspaces.isEmpty else { throw CLIError.failure(WorkspaceInfo.notFound(id, in: try perform { try result.decode([WorkspaceInfo].self) })) }
            }
            if ctx.json {
                return ctx.printJSON(.array(workspaces.listeningPorts.map { workspace, port -> JSONValue in
                    ["port": .number(Double(port)), "url": .string(ListeningPort.url(port)),
                     "workspace": .string(workspace.id), "title": .string(workspace.title)]
                }))
            }
            print(Format.ports(workspaces, currentWorkspace: current), terminator: "")
        },
        Command(name: "agents", usage: "agents [--subagents [--pane P]]",
                summary: "Show usage of the AI coding agents in cmds panes (Claude Code, Codex) and account limits.",
                details: """
                    One line per pane running an agent: context, cost ($/h), session and API time, lines changed, cache
                    (Claude Code, via `cmds hook claude-status` in its status line) or context and tokens (Codex, read
                    from its session file). Then the latest account limits per agent (5-hour / 7-day windows, spend limit).
                    --subagents lists Claude Code subagents instead (running and just finished; SubagentStart /
                    SubagentStop hooks): pane, state, elapsed time, type and description, current action, tokens.
                    """,
                options: ["pane"], flags: ["subagents"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds agents [--subagents [--pane P]]")
            if ctx.args.has("subagents") {
                let result = try ctx.call("agent.subagents", ["pane": ctx.args[option: "pane"].json])
                if ctx.json { return ctx.printJSON(result) }
                let list = try perform { try result.decode(SubagentList.self) }
                return print(Format.subagents(list, currentPane: ctx.envPane), terminator: "")
            }
            if ctx.args[option: "pane"] != nil { throw CLIError.usage("--pane goes with --subagents") }
            let result = try ctx.call("agent.list")
            if ctx.json { return ctx.printJSON(result) }
            let list = try perform { try result.decode(AgentList.self) }
            let workspaces = (try? ctx.call("workspace.list").decode([WorkspaceInfo].self)) ?? []
            let titles = workspaceTitles(workspaces)
            print(Format.agents(list, titles: titles, currentPane: ctx.envPane), terminator: "")
        },
        Command(name: "sessions", usage: "sessions [--pane P | --recent | --notes]",
                summary: "List the AI agent sessions remembered per pane (resumable after cmds restarts).",
                details: """
                    One line per terminal pane: state (offered = from before the restart, waiting = resume queued until
                    the shell prompt is ready, running, resumed), agent, session id, directory (and SSH host) and the
                    command `cmds resume` types into the pane. See docs/guide/ai-agents.md "Resuming sessions".
                    --recent lists the recent sessions of all panes instead (File › Recent Agent Sessions, newest
                    first; also after the agent exited or its pane closed), with the pane holding each, if any.
                    --notes shows, per local Claude Code session, what it would be told if cmds restarted now with
                    Resume Always (continue when cut off, scheduled jobs to create again; from its transcript); nothing is
                    typed.
                    """,
                options: ["pane"], flags: ["recent", "notes"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds sessions [--pane P | --recent | --notes]")
            if ctx.args.has("notes") {
                let result = try callNewMethod(ctx, "agent.resume_notes", ["pane": ctx.args[option: "pane"].json])
                if ctx.json { return ctx.printJSON(result) }
                for entry in result["sessions"]?.arrayValue ?? [] {
                    let head = "\(entry["pane"]?.stringValue ?? "")  \(entry["sessionID"]?.stringValue?.prefix(8) ?? "")"
                    print("\(head)  " + (entry["note"]?.stringValue ?? "(nothing: idle, no scheduled jobs)"))
                }
                return
            }
            if ctx.args.has("recent") {
                if ctx.args[option: "pane"] != nil { throw CLIError.usage("give either --pane or --recent") }
                let result = try ctx.call("agent.history")
                if ctx.json { return ctx.printJSON(result) }
                let entries = try perform { try result.decode([AgentHistoryEntry].self) }
                return print(Format.agentHistory(entries), terminator: "")
            }
            let result = try ctx.call("agent.sessions", ["pane": ctx.args[option: "pane"].json])
            if ctx.json { return ctx.printJSON(result) }
            let list = try perform { try result.decode(AgentSessionList.self) }
            print(Format.agentSessions(list, currentPane: ctx.envPane), terminator: "")
        },
        Command(name: "resume", usage: "resume [--pane P | --all]",
                summary: "Resume the agent session offered in a pane after a restart (default: the current pane).",
                details: """
                    Types `claude --resume <id>`, `codex resume <id>` or `agy --resume <id>` (after `cd` to its
                    directory) into the pane's own shell as soon as its prompt is ready — so running it in the pane itself works. --all resumes every
                    offered session. Panes without an offered session, or already running an agent, are skipped.
                    """,
                options: ["pane"], flags: ["all"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds resume [--pane P | --all]")
            let all = ctx.args.has("all")
            if all, ctx.args[option: "pane"] != nil { throw CLIError.usage("give either --pane or --all") }
            let result = try ctx.call("agent.resume", all ? ["all": .bool(true)] : ["pane": ctx.pane.json])
            if ctx.json { return ctx.printJSON(result) }
            let outcome = try perform { try result.decode(AgentResumeResult.self) }
            for pane in outcome.queued { print("\(pane): resuming") }
            for skipped in outcome.skipped { print("\(skipped.pane): skipped — \(skipped.reason)") }
            if outcome.queued.isEmpty, outcome.skipped.isEmpty { print("no offered sessions") }
            if outcome.queued.isEmpty, !outcome.skipped.isEmpty { throw CLIError.failure("nothing to resume") }
        },
    ] + accountCommands + [  // AccountCommands.swift
        exportCommand,  // TransferCommands.swift
        importCommand,
    ] + scheduleCommands + filesCommands + mapCommands + [  // ScheduleCommands.swift, FilesCommands.swift, MapCommands.swift
        mcpCommand,  // MCPServer.swift
        changesCommand,  // WorktreeCommands.swift
        Command(name: "stats", usage: "stats [--watch [seconds]]",
                summary: "Show CPU and memory use of the Mac and of each workspace's processes.",
                details: """
                    Workspace figures cover every process started in its terminals (shells, agents, dev servers…):
                    CPU as in Activity Monitor (100% = one core, so it can exceed 100%), memory = physical footprint.
                    The system line is the share of all cores, memory used / installed, swap used / swap files (swap
                    in use means the Mac is short of memory) and the memory pressure (normal, warning, critical).
                    Values are sampled every 2 s. `cmds top` lists the heaviest processes.
                    The awake line shows whether cmds blocks idle sleep and whether closing the lid sleeps the Mac
                    (cmds › Keep Awake With Lid Closed; JSON: keepAwake {idleAssertion, lidCloseDisabled, …}).
                    --watch (-w) refreshes every 2 s, or the given seconds, until interrupted; with --json it prints
                    one JSON object per line.
                    """,
                flags: ["watch"], aliases: ["w": "watch"]) { ctx in
            let usage = "cmds stats [--watch [seconds]]"
            try ctx.args.expectPositionals(0...(ctx.args.has("watch") ? 1 : 0), usage: usage)
            var interval: TimeInterval?
            if ctx.args.has("watch") {
                interval = 2
                if let raw = ctx.args.positionals.first {
                    guard let seconds = TimeInterval(raw), seconds >= 0.5, seconds <= 3600 else {
                        throw CLIError.usage("--watch expects seconds between 0.5 and 3600")
                    }
                    interval = seconds
                }
            }
            let client = try ctx.connect()
            defer { client.close() }
            let terminal = isatty(STDOUT_FILENO) != 0
            while true {
                let result = try perform { try client.call("system.stats") }
                if ctx.json {
                    ctx.printJSON(result, compact: interval != nil)
                } else {
                    let snapshot = try perform { try result.decode(StatsSnapshot.self) }
                    let list = try perform { try client.call("workspace.list").decode([WorkspaceInfo].self) }
                    let titles = workspaceTitles(list)
                    let current = currentWorkspaceID(pane: ctx.envPane, started: ctx.envWorkspace) { list }
                    let text = Format.stats(snapshot, titles: titles, currentWorkspace: current)
                    if interval != nil, terminal { print("\u{1B}[H\u{1B}[2J", terminator: "") } // clear screen
                    print(text, terminator: "")
                    if interval != nil, !terminal { print("") }
                }
                guard let interval else { return }
                Thread.sleep(forTimeInterval: interval)
            }
        },
    ] + processCommands + runCommands + queueCommands + teamCommands + videoCommands + deviceCommands + localModelCommands + [  // ProcessCommands.swift, QueueCommands.swift, TeamCommands.swift, VideoCommands.swift, LocalModelCommands.swift
        Command(name: "sync", usage: "sync",
                summary: "Show the iOS sync status: listener, Bonjour, Bluetooth, SSH remote access and connected devices.",
                details: """
                    Read-only. Bluetooth shows the app's permission (CBManager authorization: allowedAlways, denied,
                    restricted, notDetermined), the peripheral state, advertising and the L2CAP PSM. Each connection shows
                    its device name, whether it authenticated, its peer (IP, bluetooth:<peer> or ssh:<relay host>), path,
                    subscribed panes, bytes sent/received and how long it has been connected. Not available on the
                    socket an SSH pane forwards to a server. See docs/internals/testing.md "Testing sync on a device".
                    """) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds sync")
            let result = try ctx.call("sync.status")
            if ctx.json { return ctx.printJSON(result) }
            print(Format.sync(try perform { try result.decode(SyncStatusReport.self) }), terminator: "")
        },
        Command(name: "sync devices", usage: "sync devices",
                summary: "List the paired iPhones and iPads: id, name, connection, last seen and when they were paired.") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds sync devices")
            let result = try ctx.call("sync.devices")
            if ctx.json { return ctx.printJSON(result) }
            print(Format.pairedDevices(try perform { try result.decode([SyncPairedDevice].self) }), terminator: "")
        },
        Command(name: "sync revoke", usage: "sync revoke <id|name>",
                summary: "Unpair one iPhone or iPad (it is disconnected at once and must pair again); the others stay paired.",
                details: """
                    Takes the id from `cmds sync devices`, an id prefix of 4 or more characters, or the device's name, when
                    exactly one device matches. Revoke All Devices… in the pairing window unpairs every device.
                    """) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds sync revoke <id|name>")
            let devices = try perform { try ctx.call("sync.devices").decode([SyncPairedDevice].self) }
            let device: SyncPairedDevice
            do {
                device = try SyncPairedDevice.match(ctx.args.positionals[0], in: devices)
            } catch let error as SyncPairedDevice.MatchError {
                throw CLIError.failure(error.description)
            }
            let result = try ctx.call("sync.revoke", ["id": .string(device.id)])
            if ctx.json { return ctx.printJSON(result) }
            print("unpaired \(device.name) (\(device.id))")
        },
        Command(name: "new", usage:"new [--title T] [--cwd DIR | DIR] [--account NAME|auto] [--worktree BRANCH [--base REF] [--path DIR]] [-- command…] | new --ssh HOST [--remote-cwd DIR] [--title T]",
                summary: "Create a workspace (in the current directory by default) and select it.",
                details: """
                    --ssh opens an SSH workspace: the pane runs your `ssh HOST` (respecting ~/.ssh/config) and forwards a
                    restricted cmds socket to the server for cmds-remote.sh (docs/internals/ssh.md). --remote-cwd is a directory on
                    the server (absolute or ~/…).
                    --account gives the pane's shell the Claude account's CLAUDE_CONFIG_DIR (cmds accounts); auto = the
                    first account without a limit. E.g. `cmds new --account work -- claude`.
                    --worktree opens the workspace in a new git worktree of the repository of --cwd (default: the current
                    directory): cmds fetches, creates branch BRANCH from --base (default: the repository's default branch,
                    preferring the remote's, e.g. origin/main) and the worktree in --path (default:
                    <repo>-worktrees/<branch> next to the repository, `/` in the branch becoming `-`). An existing branch
                    (also on the remote), an existing path or a path inside the repository is an error. Closing the
                    workspace in the app offers to remove the worktree (`cmds close --remove-worktree`).
                    E.g. `cmds new --worktree fix-login -- claude`.
                    A bare DIR is the same as --cwd DIR (not both); it must be an existing directory. A command goes
                    after --.
                    """,
                options: ["title", "cwd", "ssh", "remote-cwd", "account", "worktree", "base", "path"]) { ctx in
            if let host = ctx.args[option: "ssh"] {
                guard ctx.args[option: "cwd"] == nil, ctx.args.rest == nil, ctx.args[option: "account"] == nil,
                      ctx.args[option: "worktree"] == nil, ctx.args.positionals.isEmpty else {
                    throw CLIError.usage("--ssh takes --remote-cwd, not --cwd, a directory, --account, --worktree or a command")
                }
                let result = try ctx.call("workspace.create", [
                    "ssh": .string(host),
                    "remoteCwd": ctx.args[option: "remote-cwd"].json,
                    "title": ctx.args[option: "title"].json,
                ])
                return ctx.printResult(result, field: "id")
            }
            let params = try newWorkspaceParams(ctx.args, currentDirectory: FileManager.default.currentDirectoryPath)
            let result = try ctx.call("workspace.create", params, timeout: params["worktree"] == nil ? 60 : worktreeCreateTimeout)
            printWarning(of: result)
            ctx.printResult(result, field: "id")
        },
        Command(name: "select", usage: "select <workspace-id|index|title>",
                summary: "Select a workspace (index is 1-based, as in ⌘1…⌘9).") { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds select <workspace-id|index|title>")
            let id = try resolveWorkspace(ctx, ctx.args.positionals[0])
            try ctx.call("workspace.select", ["id": .string(id)])
        },
        Command(name: "tile", usage: "tile [--all | --off | <workspace>…]",
                summary: "Show several workspaces side by side (tiled view), or one again.",
                details: """
                    Workspaces are ids, 1-based indexes or titles (as for `cmds select`); give at least two. --all tiles
                    every workspace the sidebar shows (its filter applies, up to 9). --off shows only the active
                    workspace again. Without arguments prints what is tiled, in display order (rows the user
                    arranged by dragging are separated by " / "). Workspaces given here get the automatic layout.
                    Same as ⌘-click in the sidebar and View › Tile All Workspaces (⌃⌘T).
                    """,
                flags: ["all", "off"]) { ctx in
            let all = ctx.args.has("all")
            let off = ctx.args.has("off")
            let positionals = ctx.args.positionals
            if [all, off, !positionals.isEmpty].filter({ $0 }).count > 1 {
                throw CLIError.usage("give either --all, --off or workspaces")
            }
            var params: [String: JSONValue?] = [:]
            if all { params["all"] = .bool(true) }
            if off { params["off"] = .bool(true) }
            if !positionals.isEmpty {
                guard positionals.count >= 2 else { throw CLIError.usage("tiling needs at least two workspaces") }
                params["workspaces"] = .array(try positionals.map { .string(try resolveWorkspace(ctx, $0)) })
            }
            let result = try ctx.call("view.tile", params)
            if ctx.json { return ctx.printJSON(result) }
            let status = try perform { try result.decode(TileStatus.self) }
            guard status.mode != .off else { return print("not tiled") }
            func names(_ ids: [String]) -> String { ids.map { $0 == status.active ? "*\($0)" : $0 }.joined(separator: " ") }
            // A user-made arrangement prints its rows, top to bottom, separated by " / ".
            var line = "tiled (\(status.mode.rawValue)): "
                + (status.rows.map { $0.map(names).joined(separator: " / ") } ?? names(status.workspaces))
            if let zoomed = status.zoomed { line += "  zoomed \(zoomed)" }
            if status.hidden > 0 { line += "  (\(status.hidden) more not shown)" }
            print(line)
        },
        Command(name: "close", usage: "close [workspace] [--remove-worktree]", summary: "Close a workspace (default: the current one).",
                details: """
                    --remove-worktree also removes the workspace's worktree with `git worktree remove`, only when cmds
                    created it (`cmds new --worktree`) and no other workspace is in it. It is refused, and the workspace
                    stays open, when the worktree has uncommitted changes, untracked files or commits that are on no
                    remote branch and not on its base. Files git ignores go with the folder; the branch stays.
                    """,
                flags: ["remove-worktree"]) { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds close [workspace] [--remove-worktree]")
            let id = try ctx.args.positionals.first.map { try resolveWorkspace(ctx, $0) } ?? ctx.currentWorkspace()
            if ctx.args.has("remove-worktree") {
                let result = try ctx.call("workspace.close", ["id": id.json, "removeWorktree": true],
                                          timeout: worktreeGitTimeout)
                if ctx.json { return ctx.printJSON(result) }
                return print("removed worktree \(result["removed"]?.stringValue ?? "")")
            }
            try ctx.call("workspace.close", ["id": id.json])
        },
        Command(name: "rename", usage: "rename [workspace] <title>",
                summary: "Rename a workspace (default: the current one). An empty title restores the automatic name.") { ctx in
            try ctx.args.expectPositionals(1...2, usage: "cmds rename [workspace] <title>")
            let positionals = ctx.args.positionals
            let id = positionals.count == 2 ? try resolveWorkspace(ctx, positionals[0]) : ctx.currentWorkspace()
            try ctx.call("workspace.rename", ["id": id.json, "title": .string(positionals.last!)])
        },
        Command(name: "split", usage: "split [right|down] [--pane P] [--browser URL | --ssh HOST [--remote-cwd DIR]] [--cwd DIR] [--account NAME|auto] [--no-focus] [-- command…]",
                summary: "Split a pane (default: the current one, to the right) and focus the new pane.",
                details: """
                    --browser opens a browser pane instead of a terminal; --ssh an SSH pane (docs/internals/ssh.md). Splitting an SSH
                    pane without --cwd or a command opens another connection to the same host. --no-focus keeps the
                    keyboard in the current pane. --account: the new terminal's shell uses that Claude account (as for
                    `cmds new`). Prints the new pane id.
                    """,
                options: ["pane", "browser", "cwd", "ssh", "remote-cwd", "account"], flags: ["no-focus"]) { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds split [right|down] [options]")
            let direction = ctx.args.positionals.first ?? "right"
            guard ["right", "down"].contains(direction) else { throw CLIError.usage("direction must be right or down") }
            let url = ctx.args[option: "browser"]
            let result = try ctx.call("pane.split", [
                "pane": ctx.pane.json,
                "direction": .string(direction),
                "kind": url == nil ? nil : "browser",
                "url": url.json,
                "cwd": ctx.args[option: "cwd"].map { .string(absolutePath($0)) },
                "command": shellCommand(ctx.args.rest ?? []).json,
                "focus": ctx.args.has("no-focus") ? false : nil,
                "ssh": ctx.args[option: "ssh"].json,
                "remoteCwd": ctx.args[option: "remote-cwd"].json,
                "account": ctx.args[option: "account"].json,
            ])
            ctx.printResult(result, field: "id")
        },
        Command(name: "tab", usage: "tab [--pane P] [--browser URL] [--cwd DIR] [--no-focus]",
                summary: "Open a new tab beside a pane (default: the current one) and focus it.",
                details: """
                    The new tab stacks with the pane in its place of the layout (a tab bar appears above them). A
                    browser pane gets a browser tab (--browser URL: that page), any other pane a terminal (--cwd DIR,
                    default the pane's directory). --no-focus keeps the keyboard where it is. Prints the new pane id.
                    """,
                options: ["pane", "browser", "cwd"], flags: ["no-focus"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds tab [options]")
            let url = ctx.args[option: "browser"]
            if ctx.args.rest != nil { throw CLIError.usage("a new tab does not run a command; use `cmds split` for that") }
            let result = try ctx.call("pane.new_tab", [
                "pane": ctx.pane.json,
                "kind": url == nil ? nil : "browser",
                "url": url.json,
                "cwd": ctx.args[option: "cwd"].map { .string(absolutePath($0)) },
                "focus": ctx.args.has("no-focus") ? false : nil,
            ])
            ctx.printResult(result, field: "id")
        },
        Command(name: "reconnect", usage: "reconnect [pane]",
                summary: "Reconnect an SSH pane whose ssh exited (as ⌘R or its Reconnect button do).") { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds reconnect [pane]")
            try ctx.call("pane.reconnect", ["pane": (ctx.args.positionals.first ?? ctx.envPane).json])
        },
        Command(name: "remote-helper", usage: "remote-helper",
                summary: "Print cmds-remote.sh, the sh client for servers reached through an SSH pane (docs/internals/ssh.md).",
                details: "E.g. `cmds remote-helper > cmds-remote.sh` to copy it yourself. In the app: Pane → Install Remote Helper….") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds remote-helper")
            print(RemoteHelperScript.source, terminator: "")
        },
        Command(name: "panes", usage: "panes [--workspace W]", summary: "List the panes of a workspace.",
                options: ["workspace"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds panes [--workspace W]")
            let result = try ctx.call("pane.list", ["workspace": ctx.workspace().json])
            if ctx.json { return ctx.printJSON(result) }
            let panes = try perform { try result.decode([PaneInfo].self) }
            for pane in panes { print(Format.pane(pane, currentPane: ctx.envPane)) }
        },
        Command(name: "focus", usage: "focus <pane> | focus --pane P", summary: "Focus a pane (selects its workspace).",
                options: ["pane"]) { ctx in
            try ctx.call("pane.focus", ["pane": .string(try focusedPane(ctx.args))])
        },
        Command(name: "close-pane", usage: "close-pane [pane]", summary: "Close a pane (default: the current one).") { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds close-pane [pane]")
            try ctx.call("pane.close", ["pane": (ctx.args.positionals.first ?? ctx.envPane).json])
        },
        Command(name: "pane move",
                usage: "pane move <pane> [--to WS] [--beside P [--tab]] [--side left|right|top|bottom] [--new-workspace] [--no-focus]",
                summary: "Move a pane beside another pane, into another workspace or into a new workspace.",
                details: """
                    --beside P puts it on --side (default right) of pane P, in P's workspace (also within its own);
                    with --tab it becomes a tab of P's tab group instead (right after P).
                    --to WS (id, 1-based index or title) puts it into that workspace beside its focused pane.
                    --new-workspace opens a new workspace with it, after its own (a pane alone in its workspace stays).
                    What runs in the pane keeps running. A workspace left without panes closes. --no-focus keeps the
                    keyboard and the shown workspace where they are. Prints the workspace the pane is in now.
                    """,
                options: ["to", "beside", "side"], flags: ["new-workspace", "no-focus", "tab"]) { ctx in
            let usage = "cmds pane move <pane> [--to WS] [--beside P [--tab]] [--side SIDE] [--new-workspace] [--no-focus]"
            try ctx.args.expectPositionals(1...1, usage: usage)
            let request = try paneMoveParams(ctx.args)
            var params = request.params
            if let selector = ctx.args[option: "to"] { params["workspace"] = .string(try resolveWorkspace(ctx, selector)) }
            let result = try ctx.call("pane.move", params)
            ctx.printResult(result, field: "workspace")
        },
        Command(name: "pane swap", usage: "pane swap <a> <b>",
                summary: "Swap the places of two panes (in one workspace or across two).") { ctx in
            try ctx.args.expectPositionals(2...2, usage: "cmds pane swap <a> <b>")
            let (a, b) = (ctx.args.positionals[0], ctx.args.positionals[1])
            guard a != b else { throw CLIError.usage("give two different panes") }
            let result = try ctx.call("pane.swap", ["a": .string(a), "b": .string(b)])
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "pane export", usage: "pane export [--pane P] [--ansi] [--force] <file>",
                summary: "Write a terminal pane's whole scrollback to a file.",
                details: """
                    The history and the screen as plain text (wrapped lines joined), or with --ansi the colours and
                    attributes as ANSI escape codes (view with `less -R`). The file is created with mode 0600, as it may
                    hold secrets; an existing file is refused unless --force. Relative paths are resolved against the
                    current directory. Long histories are read in chunks while the pane keeps running; rows that the
                    scrollback limit drops meanwhile are counted as lost. Prints the file and the number of rows.
                    """,
                options: ["pane"], flags: ["ansi", "force"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds pane export [--pane P] [--ansi] [--force] <file>")
            let path = absolutePath(ctx.args.positionals[0])
            let result = try CLI.callNewMethod(ctx, "pane.export", [
                "pane": ctx.pane.json, "path": .string(path),
                "ansi": ctx.args.has("ansi") ? true : nil, "force": ctx.args.has("force") ? true : nil,
            ], timeout: 600)
            if ctx.json { return ctx.printJSON(result) }
            print(ScrollbackExport.summary(result))
        },
        Command(name: "send", usage: "send [--pane P] [--enter] [--if-empty] [--answer] <text…|->",
                summary: "Type text into a terminal pane.",
                details: """
                    Words are joined with spaces; `-` reads the text from stdin. --enter (-e) appends a newline (Return).
                    --if-empty types only into an empty input nobody has typed in for 10 seconds, so the text never joins
                    what a person is writing; else it types nothing. A shell without cmds' shell integration counts as unknown,
                    and so does any pane for 1 second after a send.
                    `cmds queue add` waits for that instead.
                    Without --if-empty the text goes in at once, but never while an input method is converting text in the pane, nor
                    while the agent there shows a question or a dialog. --answer: the text is meant for that question or
                    dialog. Only a person's terminal may use it: sent by an agent it changes nothing.
                    Exit code 4: nothing was typed, for one of these reasons; the message starts with "not typed (WORD)", where
                    WORD is converting, person-typing, question, dialog, not-empty, unknown or late.
                    Before:  cmds send --pane p3 1            (answered a question on screen)
                    Now:     cmds send --pane p3 --answer 1
                    """,
                options: ["pane"], flags: ["enter", "if-empty", "answer"], aliases: ["e": "enter"]) { ctx in
            guard !ctx.args.positionals.isEmpty else { throw CLIError.usage("usage: cmds send [--pane P] [--enter] [--if-empty] [--answer] <text…|->") }
            if ctx.args.has("if-empty"), ctx.args.has("answer") { throw CLIError.usage("--if-empty and --answer exclude each other") }
            var text = ctx.args.positionals == ["-"] ? readStandardInput() : ctx.args.positionals.joined(separator: " ")
            if ctx.args.has("enter") { text += "\n" }
            // An app from before --if-empty would ignore it and type: ask it something only a newer one answers.
            if ctx.args.has("if-empty"), try ctx.call("pane.read_text", ["pane": ctx.pane.json, "withInput": true])["input"] == nil {
                throw CLIError.failure("the cmds that is running does not know --if-empty; nothing was typed (update it, or use cmds queue add)")
            }
            // The pane we run in, so the app refuses to answer another pane's permission prompt for the person (#858).
            let result = try ctx.call("pane.send_text", ["pane": ctx.pane.json, "text": .string(text),
                                                         "caller": ctx.envPane.map(JSONValue.string) ?? .null,
                                                         "ifEmpty": ctx.args.has("if-empty") ? true : nil,
                                                         "answer": ctx.args.has("answer") ? true : nil])
            if ctx.json { ctx.printJSON(result) }
        },
        Command(name: "wait", usage: "wait [--pane P] [--after N] [--timeout S] [--lines N]",
                summary: "Wait until a command finishes in a terminal pane; exit with its exit code.",
                details: """
                    Waits for the next command to finish in the pane (shell integration, OSC 133;D), or, with --after N, for
                    one after its N-th finished command (N: `commandSeq` printed by `cmds send --json`), so a command that
                    already ended is not missed. Prints its exit code and duration and exits with that code (0 when the
                    shell gave none); after --timeout (default 600 s, at most 3600) it says so and exits 124. When the
                    shell itself ends (`exit`), it says so and exits 1 (the code is not known).
                    --lines N: then print the pane's last N lines (with scrollback, at most 2000), as the MCP tool
                    terminal_wait does; none when the command closed the pane.
                    --json: the API's answer, with those lines as "text".
                    """,
                options: ["pane", "after", "timeout", "lines"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds wait [--pane P] [--after N] [--timeout S] [--lines N]")
            let timeout = Double(try ctx.args.int("timeout") ?? Int(FinishedCommand.defaultTimeout))
            var lines = try ctx.args.int("lines")
            if let n = lines {
                guard n >= 1 else { throw CLIError.usage("--lines must be at least 1") }
                lines = min(n, MCPServer.maxReadLines)   // checked before the wait: the app refuses huge ones only after it
            }
            var result = try ctx.call("pane.wait_command", [
                "pane": ctx.pane.json, "after": try ctx.args.int("after").map { .number(Double($0)) },
                "timeout": .number(timeout),
            ], timeout: min(timeout, FinishedCommand.maxTimeout) + 15)
            // The output that goes with the result, so no `cmds read` is needed after it (#833).
            var text: String?
            if let lines {
                // Best-effort: the command may have closed the pane (`exit`), and its exit code matters more.
                text = (try? ctx.call("pane.read_text", ["pane": ctx.pane.json, "scrollback": .number(Double(lines))]))?["text"]?.stringValue ?? ""
                if case .object(var fields) = result { fields["text"] = .string(text ?? ""); result = .object(fields) }
            }
            func printLines() {
                guard let text, !ctx.json else { return }
                print(text, terminator: text.hasSuffix("\n") || text.isEmpty ? "" : "\n")
            }
            if ctx.json { ctx.printJSON(result) }
            if result["timedOut"]?.boolValue == true {
                if !ctx.json { print("still running after \(Int(timeout)) s") }
                printLines()
                exit(124)
            }
            let finished = try perform { try result.decode(FinishedCommand.self) }
            if !ctx.json { print(finished.summary) }
            printLines()
            // The shell ended and the pane closed (#835): not a success to go on from; its code is not known.
            if finished.shellExited == true { exit(1) }
            exit(Int32(truncatingIfNeeded: finished.exitCode ?? 0))
        },
        Command(name: "read", usage: "read [--pane P] [--scrollback N | --lines N]",
                summary: "Print a terminal pane's visible text, or the last N lines including scrollback.",
                details: """
                    --lines is the same as --scrollback (the MCP tool terminal_read calls it lines).
                    --json: also "input": {"state", "personTyping"}, so nothing has to be typed to find out: empty, suggestion (the
                    agent's pale hint in an empty box), typed (text that was not sent), question, dialog (the
                    agent shows a dialog or a menu in place of its input box) or unknown.
                    """,
                options: ["pane", "scrollback", "lines"], aliases: ["n": "scrollback"]) { ctx in
            // A pane id must come with --pane: a bare one used to be ignored, so the focused pane was read (#61).
            try ctx.args.expectPositionals(0...0, usage: "cmds read [--pane P] [--scrollback N | --lines N]")
            // --lines: MCP's name for it (#827).
            let scrollback = try ctx.args.int("scrollback"), lines = try ctx.args.int("lines")
            if scrollback != nil, lines != nil { throw CLIError.usage("give --scrollback or --lines, not both") }
            let result = try ctx.call("pane.read_text", [
                "pane": ctx.pane.json,
                "scrollback": (scrollback ?? lines).map { .number(Double($0)) },
                "withHistory": (scrollback ?? lines) == nil ? nil : .bool(true),
                "withInput": ctx.json ? true : nil,
            ])
            if ctx.json { return ctx.printJSON(result) }
            let text = result["text"]?.stringValue ?? ""
            print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
            // Fewer lines than asked because nothing is above the screen (#969): say so on stderr.
            if let note = PaneReadNote.noScrollback(asked: scrollback ?? lines, history: result["history"]?.intValue, text: text) {
                FileHandle.standardError.write(Data(("note: " + note + "\n").utf8))
            }
        },
        Command(name: "notify", usage: "notify [--title T] [--pane P] [--level L] <body…>",
                summary: "Light the pane's attention ring and show the text in the sidebar.",
                details: """
                    Also posts a macOS notification while cmds is in the background. --level info (default), success,
                    warning or error: the sidebar text's colour and symbol (✓ ⚠︎ ✗); an error lights the ring red.
                    """,
                options: ["title", "pane", "level"], aliases: ["t": "title"]) { ctx in
            guard !ctx.args.positionals.isEmpty else { throw CLIError.usage("usage: cmds notify [--title T] [--level L] <body…>") }
            let body = ctx.args.positionals == ["-"] ? readStandardInput() : ctx.args.positionals.joined(separator: " ")
            var params: [String: JSONValue?] = ["pane": ctx.pane.json, "title": ctx.args[option: "title"].json,
                                               "body": .string(body.trimmingCharacters(in: .whitespacesAndNewlines))]
            if let level = try levelOption(ctx) { params["level"] = .string(level) }
            try ctx.call("notify", params)
        },
        Command(name: "project", usage: "project [show|run] [--workspace W]",
                summary: "Show or run the workspace's .cmds.json (its commands and pages).",
                details: """
                    The project file is .cmds.json in the workspace's folder or a parent, up to the repository's top level.
                    `show` (default) prints what it runs and whether it was confirmed; `run` opens a terminal per command
                    and the pages, only for a file confirmed in cmds (Workspace › Run Project Commands shows a new or
                    changed one first), so a script cannot run commands nobody saw. --json: the API's answer.
                    """,
                options: ["workspace"]) { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds project [show|run] [--workspace W]")
            let action = ctx.args.positionals.first ?? "show"
            guard ["show", "run"].contains(action) else { throw CLIError.usage("usage: cmds project [show|run] [--workspace W]") }
            let result = try callNewMethod(ctx, "project.\(action)", ["workspace": ctx.workspace().json])
            if ctx.json { return ctx.printJSON(result) }
            if action == "show" {
                print(result["path"]?.stringValue ?? "")
                for line in result["lines"]?.arrayValue ?? [] { print("  " + (line.stringValue ?? "")) }
                print(result["confirmed"]?.boolValue == true ? "confirmed" : "not confirmed: Workspace › Run Project Commands in cmds")
            } else {
                for entry in result["opened"]?.arrayValue ?? [] {
                    print("\(entry["pane"]?.stringValue ?? "")  \(entry["title"]?.stringValue ?? entry["url"]?.stringValue ?? "")")
                }
            }
        },
        Command(name: "env", usage: "env [--workspace W] | env secret [--delete] <NAME>",
                summary: "List the workspace's environment variables, or keep a secret one in the Keychain.",
                details: """
                    Terminals opened in the workspace get its variables. Set plain ones in cmds with Workspace ›
                    Environment Variables…. `env secret NAME` reads the value from standard input (typed without echo
                    in a terminal), keeps it as cmds' own Keychain item and sets NAME in the workspace to it; the value is
                    never written to a file. --delete removes the item and the variable. `env` lists the names only.
                    --json: the API's answer.
                    """,
                options: ["workspace"], flags: ["delete"]) { ctx in
            let usage = "cmds env [--workspace W] | cmds env secret [--delete] <NAME>"
            let result: JSONValue
            if ctx.args.positionals.first == "secret" {
                try ctx.args.expectPositionals(2...2, usage: usage)
                let name = ctx.args.positionals[1]
                var value = ""
                if !ctx.args.has("delete") {
                    value = isatty(STDIN_FILENO) == 1
                        ? String(cString: getpass("\(name): "))
                        : String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                    value = value.trimmingCharacters(in: .newlines)
                    guard !value.isEmpty else { throw CLIError.usage("no value given (use --delete to remove \(name))") }
                }
                result = try callNewMethod(ctx, "workspace.set_secret",
                                           ["workspace": ctx.workspace().json, "name": .string(name), "value": .string(value)])
            } else {
                try ctx.args.expectPositionals(0...0, usage: usage)
                result = try callNewMethod(ctx, "workspace.env", ["workspace": ctx.workspace().json])
            }
            if ctx.json { return ctx.printJSON(result) }
            for entry in result["variables"]?.arrayValue ?? [] {
                let name = entry["name"]?.stringValue ?? ""
                print(entry["keychain"]?.stringValue.map { "\(name)  (Keychain: \($0))" } ?? name)
            }
        },
        Command(name: "doctor", usage: "doctor [--json]",
                summary: "What is degraded in the running cmds, and what to do: version and pending update, restart settings, schedules, hangs, memory, Bluetooth sync.",
                details: """
                    One line per check: ok, note or warn, then what to do after →. Exits 1 when a check warns, so a
                    script or an agent's schedule can act on it. Read only.
                    """) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds doctor [--json]")
            let result = try ctx.call("app.doctor")
            let report = try perform { try result.decode(DoctorReport.self) }
            if ctx.json { ctx.printJSON(result) } else { print(Format.doctor(report), terminator: "") }
            if report.level == .warn { throw CLIError.failure("a check warns (see above)") }
        },
        Command(name: "launch-at-login", usage: "launch-at-login [on|off]",
                summary: "Show or set whether cmds opens at login (so agents and schedules continue after a restart).",
                details: """
                    Off unless turned on. With View › Resume Agent Sessions on Launch › Always, the agents that ran
                    continue after the Mac restarts. Only a cmds in an Applications folder can be a login item; macOS
                    may ask to allow it in System Settings › General › Login Items ("needs approval").
                    """) { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds launch-at-login [on|off]")
            var params: [String: JSONValue?] = [:]
            if let value = ctx.args.positionals.first {
                guard ["on", "off"].contains(value) else { throw CLIError.usage("expected on or off") }
                params["enabled"] = .bool(value == "on")
            }
            let result = try ctx.call("app.login_item", params)
            if ctx.json { return ctx.printJSON(result) }
            print(try perform { try result.decode(LoginItemState.self) }.summary)
        },
        Command(name: "shortcuts", usage: "shortcuts [set <ID> <KEYS> | reset [<ID>]] [--all]",
                summary: "List the menu shortcuts, or change one.",
                details: """
                    `shortcuts` lists each menu item with a key: its id, menu and key (* changed, also when removed). With
                    --all also items without a key. `set ID KEYS` changes one: KEYS like cmd+shift+d, ctrl+opt+left, cmd+, or f5
                    (⌘, ⌃ or ⌥ needed except for F1–F20); "" removes it. A key another item has is refused: free it
                    first. `reset ID` brings back one default, `reset` all of them. Changes apply at once and stay.
                    --json: the API's answer.
                    """,
                flags: ["all"]) { ctx in
            let usage = "cmds shortcuts [set <ID> <KEYS> | reset [<ID>]] [--all]"
            let positionals = ctx.args.positionals
            let result: JSONValue
            switch positionals.first {
            case nil:
                result = try callNewMethod(ctx, "shortcuts.list", [:])
            case "set":
                guard positionals.count == 3 else { throw CLIError.usage("usage: " + usage) }
                result = try callNewMethod(ctx, "shortcuts.set", ["id": .string(positionals[1]), "keys": .string(positionals[2])])
            case "reset":
                guard positionals.count <= 2 else { throw CLIError.usage("usage: " + usage) }
                result = positionals.count == 2
                    ? try callNewMethod(ctx, "shortcuts.set", ["id": .string(positionals[1])])
                    : try callNewMethod(ctx, "shortcuts.reset", [:])
            default:
                throw CLIError.usage("usage: " + usage)
            }
            if ctx.json { return ctx.printJSON(result) }
            let entries = result["shortcuts"]?.arrayValue ?? [result]
            let shown = positionals.isEmpty && !ctx.args.has("all") ? entries.filter { $0["shortcut"]?.stringValue != nil || $0["custom"]?.boolValue == true } : entries
            guard positionals.first != "reset" || positionals.count == 2 else { return print("All shortcuts are back to their defaults.") }
            for entry in shown {
                let key = entry["shortcut"]?.stringValue ?? "–"
                let mark = entry["custom"]?.boolValue == true ? "*" : " "
                let id = entry["id"]?.stringValue ?? ""
                print("\(mark) \(key.padding(toLength: 8, withPad: " ", startingAt: 0)) \(id.padding(toLength: 28, withPad: " ", startingAt: 0)) \(entry["menu"]?.stringValue ?? "")")
            }
        },
        Command(name: "status", usage: "status [--workspace W] [--level L] <text…>",
                summary: "Set the workspace's sidebar text without ringing (empty text clears it).",
                details: "--level info (default), success, warning or error: the text's colour and symbol (✓ ⚠︎ ✗).",
                options: ["workspace", "level"]) { ctx in
            guard !ctx.args.positionals.isEmpty else { throw CLIError.usage("usage: cmds status [--workspace W] [--level L] <text…>") }
            var params: [String: JSONValue?] = ["workspace": ctx.workspace().json,
                                               "text": .string(ctx.args.positionals.joined(separator: " "))]
            if let level = try levelOption(ctx) { params["level"] = .string(level) }
            try ctx.call("sidebar.set_status", params)
        },
        Command(name: "open", usage: "open [--pane P] [--down] [--no-focus] [--diff] <file|->",
                summary: "Show a file in a preview pane split to the right of a pane (default: the current one).",
                details: """
                    Images, PDF, video, Office documents and text/code use Quick Look; Markdown (.md) is rendered; unified
                    diffs (.diff/.patch, or any file with --diff) are coloured. The pane reloads when the file changes.
                    Relative paths are resolved against the current directory. `-` reads stdin into a temporary file
                    (e.g. `git diff | cmds open --diff -`). --pane naming a file's preview pane shows the file in that
                    pane instead of splitting (from an issues pane it splits). --down splits below, --no-focus keeps
                    the keyboard in the current pane.
                    Not available from SSH panes (the file is on the server). Prints the preview pane id.
                    """,
                options: ["pane"], flags: ["down", "no-focus", "diff"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds open [--pane P] [--down] [--no-focus] [--diff] <file|->")
            let argument = ctx.args.positionals[0]
            let path: String
            if argument == "-" {
                path = try writeStandardInputToTemporaryFile(extension: ctx.args.has("diff") ? "diff" : "txt")
            } else {
                path = absolutePath(argument)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                    throw CLIError.failure("no such file: \(argument)")
                }
                guard !isDirectory.boolValue else { throw CLIError.failure("\(argument) is a directory") }
            }
            let result = try ctx.call("pane.open_file", [
                "pane": ctx.pane.json,
                "path": .string(path),
                "direction": ctx.args.has("down") ? "down" : nil,
                "focus": ctx.args.has("no-focus") ? false : nil,
                "format": ctx.args.has("diff") ? "diff" : nil,
            ])
            ctx.printResult(result, field: "id")
        },
        Command(name: "issues", usage: "issues [--pane P] [--down] [--no-focus] [folder]",
                summary: "Show the issues of the GitHub repository a folder is in (default: the current one) in a pane split to the right.",
                details: """
                    The list (open, closed or all), and an issue with its comments when clicked, read with the GitHub CLI
                    (gh), which must be installed and signed in (`gh auth login`); cmds keeps no token. The repository is
                    the folder's `origin` on github.com. --pane naming an issues pane shows them in that pane instead
                    of splitting (from any other pane it splits). --down splits below, --no-focus keeps the keyboard in
                    the current pane. Not available from SSH panes (the folder is on the server). Prints the pane id.
                    """,
                options: ["pane"], flags: ["down", "no-focus"]) { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds issues [--pane P] [--down] [--no-focus] [folder]")
            let argument = ctx.args.positionals.first ?? "."
            let path = absolutePath(argument)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                throw CLIError.failure("no such folder: \(argument)")
            }
            guard GitRemote.repository(inFolder: isDirectory.boolValue ? path : (path as NSString).deletingLastPathComponent) != nil else {
                throw CLIError.failure("\(argument) is not in a GitHub repository (no origin on github.com)")
            }
            let result = try ctx.call("pane.open_file", [
                "pane": ctx.pane.json,
                "path": .string(path),
                "direction": ctx.args.has("down") ? "down" : nil,
                "focus": ctx.args.has("no-focus") ? false : nil,
                "format": "issues",
            ])
            ctx.printResult(result, field: "id")
        },
        Command(name: "browser open", usage: "browser open [--pane P] [--no-focus] [--reuse] [--profile NAME | --temporary] <url>",
                summary: "Open a page in a new browser tab of the workspace, or a browser split to the right of a pane (default: the current one).",
                details: """
                    With Settings › General › Open new pages in tabs (on by default) the page becomes a tab of the
                    workspace's browser pane; without one, or with the setting off, a split. --no-focus keeps the
                    keyboard in the current pane. --reuse (for agents): a page this terminal opened before is loaded
                    again in its tab, and beyond 10 tabs opened this way the oldest ones in the background close.
                    --profile NAME opens the page in that login profile ("" for the shared default; see
                    `cmds browser profile`); without it, the pane's profile (a terminal's for the pages it opens).
                    --temporary opens it with new data that is not kept: signed in nowhere, not listed as a profile, and
                    gone when its last pane closes or cmds restarts. For checks.
                    Prints the pane id.
                    """,
                options: ["pane", "profile"], flags: ["no-focus", "reuse", "temporary"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds browser open [--pane P] [--no-focus] [--reuse] [--profile NAME | --temporary] <url>")
            let profile = try ctx.args[option: "profile"].map { raw in
                JSONValue.string(try usageError { try BrowserProfile.change(raw) } ?? "")
            }
            let temporary = ctx.args.has("temporary")
            guard !temporary || profile == nil else { throw CLIError.usage("give either --profile or --temporary, not both") }
            let result = try ctx.call("browser.open", ["pane": ctx.pane.json, "url": .string(ctx.args.positionals[0]),
                                                       "focus": ctx.args.has("no-focus") ? false : nil,
                                                       "reuse": ctx.args.has("reuse") ? true : nil,
                                                       "profile": profile, "temporary": temporary ? true : nil])
            if temporary, !BrowserProfile.isTemporary(result["profile"]?.stringValue) {
                throw CLIError.failure("opened \(result["id"]?.stringValue ?? "the page"), but this cmds app has no temporary data "
                                       + "(update cmds): the page may use sign-ins that are kept")
            }
            noteCreatedProfile(result)
            if case .string(let wanted)? = profile, !wanted.isEmpty, result["profile"]?.stringValue != wanted {
                throw CLIError.failure("opened \(result["id"]?.stringValue ?? "the page"), but this cmds app has no login "
                                       + "profiles (update cmds): the page uses the shared data")
            }
            ctx.printResult(result, field: "id")
        },
        Command(name: "browser navigate", usage: "browser navigate [--pane P] <url>",
                summary: "Load a URL in a browser pane and wait until the page has loaded (at most 20 s).",
                details: browserPaneNote, options: ["pane"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds browser navigate [--pane P] <url>")
            let result = try ctx.call("browser.navigate",
                                      browserTarget(ctx).merging(["url": .string(ctx.args.positionals[0])]) { $1 })
            // #743: says when the page did not load (an older cmds answers with nothing).
            if ctx.json { return ctx.printJSON(result) }
            if let problem = result["problem"]?.stringValue {
                FileHandle.standardError.write(Data("cmds: not loaded: \(problem)\n".utf8))
            }
        },
        Command(name: "browser url", usage: "browser url [--pane P]",
                summary: "Print the URL and title of a browser pane.", details: browserPaneNote, options: ["pane"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds browser url [--pane P]")
            let result = try ctx.call("browser.get_url", browserTarget(ctx))
            if ctx.json { return ctx.printJSON(result) }
            print(result["url"]?.stringValue ?? "")
            if let title = nonEmpty(result["title"]?.stringValue) { print(title) }
            if let error = result["error"]?.stringValue { printError("the page did not load: \(error)") }
        },
        Command(name: "browser eval", usage: "browser eval [--pane P] [--timeout SEC] <script|->",
                summary: "Evaluate JavaScript in a browser pane and print the JSON result.",
                details: """
                    The script may use `await`; its value must be JSON-serializable.
                    Fails (exit 1) when the script has not finished after --timeout seconds (default \(Int(BrowserEval.defaultTimeout)), at most \(Int(BrowserEval.maxTimeout))); a page that stopped responding (a script that never yields) is then reloaded.
                    \(browserPaneNote)
                    """,
                options: ["pane", "timeout"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds browser eval [--pane P] [--timeout SEC] <script|->")
            let script = ctx.args.positionals[0] == "-" ? readStandardInput() : ctx.args.positionals[0]
            var params = browserTarget(ctx).merging(["script": .string(script)]) { $1 }
            if let raw = ctx.args[option: "timeout"] {
                guard let seconds = Double(raw) else { throw CLIError.usage("--timeout expects seconds") }
                params["timeout"] = .number(seconds)
            }
            let timeout = try usageError { try BrowserEval.timeout(params: .object(params.compactMapValues { $0 })) }
            let result = try ctx.call("browser.eval", params, timeout: timeout + BrowserEval.clientMargin)
            if ctx.json { return ctx.printJSON(result) }
            let value = result["value"] ?? .null
            if case .string(let string) = value { print(string) } else { ctx.printJSON(value) }
        },
        browserSnapshotCommand,
        browserDeviceCommand,
        browserResponsiveCommand,
        browserWatchCommand,
        browserProfileCommand,
        browserSignInCommand,
        browserFindCommand,
        consoleCommand, treeCommand, clickCommand, fillCommand, uploadCommand, waitForCommand, pointCommand, networkCommand, sourceCommand, seoCommand,
    ] + harnessCommands + groupCommands + [
        Command(name: "events", usage: "events",
                summary: "Stream state changes as JSON lines until interrupted.",
                details: "Events: notification, workspace.changed, pane.changed, workspaces.changed, schedule.changed, schedule.run.") { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds events")
            let client = try ctx.connect(timeout: 30)
            _ = try perform { try client.call("events.subscribe") }
            client.setTimeout(nil)
            while let event = try perform({ try client.nextEvent() }) {
                print(encodeJSON(try JSONValue.from(event), pretty: false))
            }
        },
        Command(name: "rpc", usage: "rpc <method> [json-params|-]",
                summary: "Call any API method with raw JSON params and print the JSON result.",
                details: "Example: cmds rpc pane.split '{\"direction\":\"down\"}'. Parameters are sent as given (no CMDS_* defaults).") { ctx in
            try ctx.args.expectPositionals(1...2, usage: "cmds rpc <method> [json-params|-]")
            var params: JSONValue?
            if ctx.args.positionals.count == 2 {
                let raw = ctx.args.positionals[1] == "-" ? readStandardInput() : ctx.args.positionals[1]
                guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)) else {
                    throw CLIError.usage("params are not valid JSON")
                }
                params = value
            }
            let client = try ctx.connect(timeout: 120)
            ctx.printJSON(try perform { try client.call(ctx.args.positionals[0], params: params) })
        },
        Command(name: "hook claude-status", usage: "hook claude-status",
                summary: "Claude Code status line: read its JSON on stdin and report the session usage for this pane.",
                details: "Prints nothing and always exits 0 within ~200 ms; a no-op outside cmds. See docs/guide/ai-agents.md for the status-line snippet.") { ctx in
            AgentHook.claudeStatus(ctx)
        },
        Command(name: "hook agy-status", usage: "hook agy-status",
                summary: "Antigravity (agy) status line: read its JSON on stdin and report the session usage and quota for this pane.",
                details: "Prints nothing and always exits 0 within ~200 ms; a no-op outside cmds. See docs/guide/ai-agents.md for the settings.json snippet.") { ctx in
            AgentHook.antigravityStatus(ctx)
        },
        Command(name: "hook claude", usage: "hook claude",
                summary: "Claude Code hook: read the hook JSON on stdin; notify (Notification / Stop), track the agent's state (UserPromptSubmit) and its subagents (SubagentStart / SubagentStop).",
                details: "Always exits 0 so a missing app never blocks Claude Code. See docs/guide/ai-agents.md for the settings.json snippet.") { ctx in
            let input = FileHandle.standardInput.readDataToEndOfFile()
            guard let event = ClaudeHook.event(fromHookInput: input) else { return }
            guard ctx.envPane != nil || ctx.args[option: "socket"] != nil || ctx.environment[CmdsEnv.socketPath] != nil else {
                return // not running inside cmds
            }
            let forwarded = ClaudeHook.forwardedInput(fromHookInput: input, event: event)
            // #545: with Manage GitHub issues on, each prompt in a GitHub repository carries the reminder (Claude Code
            // adds a UserPromptSubmit hook's output to the context).
            if let reminder = issueReminder(ctx, hookInput: input) { print(reminder) }
            do {
                try ctx.call("agent.claude_hook", ["pane": ctx.envPane.json, "input": forwarded], timeout: 5)
            } catch {
                // An older app without `agent.claude_hook`: plain notification.
                guard let note = event.notification else { return }
                do {
                    try ctx.call("notify", ["pane": ctx.envPane.json, "title": note.title.json, "body": .string(note.body)], timeout: 5)
                } catch let error as CLIError {
                    printError(error.message)
                }
            }
        },
        Command(name: "hook codex", usage: "hook codex",
                summary: "Codex hook: read the hook JSON on stdin; notify (PermissionRequest / Stop) and track the agent's state (UserPromptSubmit, PreToolUse, PostToolUse, Interrupt).",
                details: "Always exits 0 and prints only what Codex expects (`{}` for Stop), so a missing app never blocks Codex. See docs/guide/ai-agents.md for the hooks.json snippet.") { ctx in
            let input = FileHandle.standardInput.readDataToEndOfFile()
            if let output = CodexHook.standardOutput(forHookInput: input) { print(output) }
            guard let payload = CodexHook.payload(fromHookInput: input) else { return }
            guard ctx.envPane != nil || ctx.args[option: "socket"] != nil || ctx.environment[CmdsEnv.socketPath] != nil else {
                return // not running inside cmds
            }
            // Quietly: an older app without `agent.codex_hook`, or a session in no pane of ours.
            _ = try? ctx.call("agent.codex_hook", ["pane": ctx.envPane.json, "input": CodexHook.forwardedInput(payload)],
                              timeout: 5)
        },
    ]

    /// The issue-tracking reminder for a UserPromptSubmit hook (#545): only when the skill is on and the prompt's
    /// folder is a git repository with a GitHub remote; nil otherwise (and whenever anything cannot be told quickly).
    static func issueReminder(_ ctx: Context, hookInput: Data) -> String? {
        guard case .object(let payload)? = try? JSONDecoder().decode(JSONValue.self, from: hookInput),
              payload["hook_event_name"]?.stringValue == "UserPromptSubmit",
              let cwd = payload["cwd"]?.stringValue, cwd.hasPrefix("/") else { return nil }
        // First a .git in the folder or above it: no process and no app call for prompts outside repositories (and
        // never git's "install developer tools" dialog on a Mac without them).
        var folder = URL(fileURLWithPath: cwd).standardizedFileURL
        var inRepository = false
        for _ in 0..<40 {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { inRepository = true; break }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { break }
            folder = parent
        }
        guard inRepository else { return nil }
        guard let enabled = try? ctx.call("skills.list", [:], timeout: 1)["enabled"]?.arrayValue,
              enabled.contains(.string("issue-tracking")) else { return nil }
        let tool = IssueTool(directory: cwd, gh: nil, git: "/usr/bin/git") { executable, arguments, directory, input in
            try IssueTool.runProcess(executable, arguments, directory, input, timeout: 2)
        }
        guard (try? tool.repository()) != nil else { return nil }
        return IssueTracking.promptReminder
    }

    static let browserPaneNote = "Without --pane, uses the focused browser pane of the current workspace (or its first browser pane)."

    /// `--pane` if given, else a workspace hint so the app can pick a browser pane in our workspace.
    static func browserTarget(_ ctx: Context) -> [String: JSONValue?] {
        if let pane = ctx.args[option: "pane"] { return ["pane": .string(pane)] }
        return ["workspace": ctx.currentWorkspace().json]
    }

    /// The pane of `cmds focus P` / `cmds focus --pane P` (#1385). Never the current one: a call without a pane is a mistake.
    static func focusedPane(_ args: Arguments) throws -> String {
        let usage = "cmds focus <pane> | cmds focus --pane P"
        try args.expectPositionals(0...1, usage: usage)
        let word = args.positionals.first, option = args[option: "pane"]
        guard let pane = word ?? option else { throw CLIError.usage("usage: \(usage)") }
        if let option, option != pane { throw CLIError.usage("two different panes given (\(pane) and --pane \(option)); give one") }
        return pane
    }

    /// `pane.move` params of `cmds pane move` (#218), checked before anything is sent; `--to` is resolved later (it
    /// asks the app). Usage errors for a missing or doubled destination and an unknown side.
    static func paneMoveParams(_ args: Arguments) throws -> (params: [String: JSONValue?], to: String?) {
        let to = args[option: "to"]
        let beside = args[option: "beside"]
        let side = args[option: "side"]
        let fresh = args.has("new-workspace")
        let tab = args.has("tab")
        if tab, beside == nil || side != nil || fresh {
            throw CLIError.usage("--tab needs --beside P (whose tabs it joins), without --side or --new-workspace")
        }
        if fresh, to != nil || beside != nil || side != nil {
            throw CLIError.usage("--new-workspace cannot be combined with --to, --beside or --side")
        }
        guard fresh || to != nil || beside != nil else { throw CLIError.usage("give --to WS, --beside P or --new-workspace") }
        if let side, PaneSide(rawValue: side) == nil { throw CLIError.usage("--side must be left, right, top or bottom") }
        guard let pane = args.positionals.first, !pane.isEmpty else { throw CLIError.usage("give the pane to move") }
        if beside == pane { throw CLIError.usage("a pane cannot be moved beside itself") }
        return ([
            "pane": .string(pane),
            "beside": beside.json,
            "side": side.json,
            "newWorkspace": fresh ? true : nil,
            "tab": tab ? true : nil,
            "focus": args.has("no-focus") ? false : nil,
        ], to)
    }

    /// Accepts a workspace id (`w3`), a 1-based index or an exact title.
    static func resolveWorkspace(_ ctx: Context, _ selector: String) throws -> String {
        let list = try perform { try ctx.call("workspace.list").decode([WorkspaceInfo].self) }
        if let match = list.first(where: { $0.id == selector }) { return match.id }
        if let index = Int(selector) {
            guard list.indices.contains(index - 1) else { throw CLIError.failure("no workspace at index \(index)") }
            return list[index - 1].id
        }
        let titled = list.filter { $0.title == selector }
        guard titled.count == 1 else {
            throw CLIError.failure(titled.isEmpty ? WorkspaceInfo.notFound(selector, in: list) : "several workspaces are titled \(selector)")
        }
        return titled[0].id
    }
}

/// Saves stdin under `$TMPDIR/cmds-preview/` (owner-only) for `cmds open -`.
func writeStandardInputToTemporaryFile(extension ext: String) throws -> String {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-preview", isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    } catch {
        throw CLIError.failure("cannot create \(directory.path): \(error.localizedDescription)")
    }
    let file = directory.appendingPathComponent("stdin-\(UUID().uuidString.prefix(8)).\(ext)")
    guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
        throw CLIError.failure("cannot write \(file.path)")
    }
    return file.path
}

func absolutePath(_ path: String) -> String {
    let expanded = (path as NSString).expandingTildeInPath
    if expanded.hasPrefix("/") { return (expanded as NSString).standardizingPath }
    let base = FileManager.default.currentDirectoryPath as NSString
    return (base.appendingPathComponent(expanded) as NSString).standardizingPath
}
