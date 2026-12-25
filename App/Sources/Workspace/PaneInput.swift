import AppKit
import CmdsCore
import Darwin

/// Looking at a terminal pane before cmds types into it by itself (a resume command, an account switch's Ctrl-C, a
/// schedule run): the `PaneObservation` the rules in CmdsCore `PaneReadiness` decide on.
extension Pane {
    /// What runs in the foreground of a local pane's terminal, read once its shell has had
    /// `PaneReadiness.localStartDelay` to start. `group` is the process group it was read from; nil when it was not
    /// read (an SSH pane, a terminal still starting or without a process group): the foreground is then `.unknown`.
    func inputForeground(_ terminal: TerminalSurface, now: Date) -> (foreground: PaneForeground, group: pid_t?) {
        let front = inputForegroundInTime(terminal, now: now)
        return (front.foreground, front.group)
    }

    /// `inputForeground` with the agent it is, all from one look. `late`: `.unknown` only means that macOS did not tell in
    /// time (#1311): look again.
    struct InputFront {
        var foreground = PaneForeground.unknown
        var group: pid_t?
        var agent: AgentKind?
        var late = false
    }

    func inputForegroundInTime(_ terminal: TerminalSurface, now: Date) -> InputFront {
        guard ssh == nil, now.timeIntervalSince(terminalStartedAt) >= PaneReadiness.localStartDelay,
              let leader = terminal.foregroundProcessGroupID else { return InputFront() }
        // A pane started with a command: the command, not the `login` leading its group (#1018). Only for the rules
        // that read what runs in front; account switching and process attribution keep the group as it is.
        guard let group = PaneProcessProbe.frontProcessInTime(ofGroup: leader) else {
            return InputFront(group: leader, late: true)
        }
        let (kind, agent, late) = PaneProcessProbe.classifyInTime(pid: group)
        return InputFront(foreground: PaneProcessProbe.foreground(kind), group: group, agent: agent, late: late)
    }

    /// The coding agent `inputForeground` finds in front, if any, from one look at the process (#1155).
    func agentInFront(_ terminal: TerminalSurface, now: Date) -> AgentKind? {
        guard ssh == nil, now.timeIntervalSince(terminalStartedAt) >= PaneReadiness.localStartDelay,
              let leader = terminal.foregroundProcessGroupID else { return nil }
        // Usually Claude Code or Antigravity itself, started from the shell: then nothing else is looked up.
        let front = PaneProcessProbe.isOwnProgram(leader) ? leader : PaneProcessProbe.frontProcess(ofGroup: leader)
        // Another user's process (`su`, then `claude`) cannot be read: not this pane's agent, as in `classify`.
        return PaneProcessProbe.startDate(of: front) == nil ? nil : PaneProcessProbe.agentKind(of: front)
    }

    /// An input method holds text here that is not on the screen yet.
    func isConverting(_ terminal: TerminalSurface, now: Date) -> Bool {
        PaneSendGate.isConverting(holdsText: terminal.holdsComposedText, hasKeyboard: terminal.isComposing,
                                  keyAge: terminal.lastKeyDownAt.map { now.timeIntervalSince($0) })
    }

    /// What the pane's input shows, read off its live screen (#1305), and whether a person is typing here: an input method
    /// holds text, or a key was pressed less than `ScheduleRunTiming.personTypingQuiet` ago.
    /// `live`: its live screen, when the caller has read it.
    func inputState(_ terminal: TerminalSurface, live given: String? = nil, now: Date) -> (state: PaneInputState, personTyping: Bool) {
        let typing = isConverting(terminal, now: now)
            || terminal.lastKeyDownAt.map { now.timeIntervalSince($0) < ScheduleRunTiming.personTypingQuiet } == true
        let (foreground, group) = inputForeground(terminal, now: now)
        // An SSH pane's processes are not here: what the agent there reports counts.
        let agent: AgentKind? = switch foreground {
        case .agent: group.flatMap(PaneProcessProbe.agentKind(of:)) ?? agentUsage?.agent ?? .other
        // Late (#1301): there may be an agent, so its screen is read; also when the answer came just now.
        case .unknown: agentUsage?.agent ?? (agentInFrontInTime != false ? .other : nil)
        case .shell, .other: nil
        }
        let screen = terminal.visibleText()
        let live = given ?? terminal.liveScreenText() ?? screen
        // The styles are those of the rows in view: of no use while the view is scrolled back.
        let styled = live == screen ? terminal.visibleStyledRows() : nil
        // What the shell itself reports: `cat a >` and `quote>` end like a prompt too. Without the integration: not known.
        let atPrompt = foreground == .shell
            ? terminal.shellPromptState.flatMap { $0.atPrompt ? $0.isEmptyCommandLine : nil } : nil
        let rows = styled?.map(\.text) ?? live.components(separatedBy: "\n"), runs = styled?.map(\.runs)
        // Claude Code on a server, reached with a plain `ssh` or not reporting to cmds.
        if agent == nil, ssh != nil || group.map(PaneProcessProbe.isRemoteShell) == true {
            return (PaneInputState.readRemote(rows: rows, runs: runs), typing)
        }
        let state = PaneInputState.read(agent: agent, rows: rows, runs: runs, atEmptyPrompt: atPrompt)
        // The report of an agent that ended on a server stays for a while: its old box is not an input any more.
        if ssh != nil, state.takesText || state == .typed, PaneInputState.boxIsStale(rows) { return (.unknown, typing) }
        return (state, typing)
    }

    /// An agent is in front here, whether or not it reports; nil when a late answer hides it (#1301).
    var agentInFrontInTime: Bool? {
        guard ssh == nil, let leader = terminal?.foregroundProcessGroupID else { return false }
        return PaneProcessProbe.agentInFrontInTime(ofGroup: leader)
    }

    /// A Claude Code subagent of the agent here is running.
    var hasRunningSubagent: Bool { subagents.contains { $0.info.state == .running } }

    /// The pane as the typing rules see it: `foreground`, the agent's activity and subagents, and `screen` (its
    /// visible text), tracked in `stability` (how long it has looked like this) and checked for an empty shell prompt.
    /// `agentOnTerminal` is left to the caller (it asks for the terminal's programs).
    func inputObservation(_ terminal: TerminalSurface, screen: String, foreground: PaneForeground,
                          stability: inout ScreenStability, now: Date) -> PaneObservation {
        PaneObservation(foreground: foreground, activity: agentActivity, subagentRunning: hasRunningSubagent,
                        screenUnchangedFor: stability.update(screen, at: now),
                        atEmptyPrompt: PaneReadiness.isAtEmptyPrompt(screen: screen, cursor: terminal.cursorPosition))
    }
}

/// What runs in the foreground of a local pane's terminal.
enum PaneProcessProbe {
    enum Kind { case shell, agent, other }

    /// The process group leader `pid`: a shell, a coding agent (Claude Code / Codex) or something else.
    /// Login shells beyond the POSIX family, idle at their prompt like zsh (#919: closing them never asks).
    static let otherShells: Set<String> = ["nu", "pwsh", "elvish", "xonsh", "yash", "mksh", "oksh", "ysh", "osh", "rc", "es"]
    /// Terminal multiplexers: closing the pane ends only the client; their sessions keep running (#919).
    static let multiplexers: Set<String> = ["tmux", "screen", "zellij"]

    static func classify(pid: pid_t) -> Kind? { classifyInTime(pid: pid).kind }

    /// Whether the shell is back in front of a terminal, for an account switch: what `group` is and, for a shell, whether an
    /// agent still runs on its terminal (nil: late, or not asked for). `late`: macOS did not tell one of them in time.
    static func shellIsBack(_ group: pid_t, asksForAgent: Bool = true) -> (foreground: PaneForeground, agentThere: Bool?, late: Bool) {
        let (kind, _, late) = classifyInTime(pid: group)
        guard kind == .shell, asksForAgent else { return (foreground(kind), nil, late) }
        let agent = agentOnTerminalInTime(of: group)
        return (.shell, agent, agent == nil)
    }

    /// `classify`, and which agent it is; `late`: nil only because macOS did not tell in time.
    static func classifyInTime(pid: pid_t) -> (kind: Kind?, agent: AgentKind?, late: Bool) {
        guard let info = bsdInfo(pid) else { return (nil, nil, false) }
        switch look(at: pid) {
        case .agent(let agent): return (.agent, agent, false)
        case .late: return (nil, nil, true) // a shell running an agent's script would read as a plain shell
        case .noAgent: break
        }
        let name = withUnsafeBytes(of: info.pbi_comm) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        let shells = AgentProcessClassifier.shells.subtracting(["env", "timeout", "nice", "nohup"]).union(otherShells)
        let base = name.hasPrefix("-") ? String(name.dropFirst()) : name // login shells: `-zsh`
        return (shells.contains(base) ? .shell : .other, nil, false)
    }

    /// The process's short name as Activity Monitor shows it ("vim", "node"); nil when it cannot be read. Never its
    /// arguments (they may hold secrets; the assistant says this name aloud).
    static func name(of pid: pid_t) -> String? {
        guard let info = bsdInfo(pid) else { return nil }
        func string<T>(_ value: T) -> String {
            withUnsafeBytes(of: value) { raw in String(cString: raw.bindMemory(to: CChar.self).baseAddress!) }
        }
        let name = string(info.pbi_name).isEmpty ? string(info.pbi_comm) : string(info.pbi_name)
        let base = name.hasPrefix("-") ? String(name.dropFirst()) : name
        return base.isEmpty ? nil : base
    }

    /// `classify` for the typing rules: `.unknown` when the process cannot be read.
    static func foreground(of pid: pid_t) -> PaneForeground { foreground(classify(pid: pid)) }

    static func foreground(_ kind: Kind?) -> PaneForeground {
        switch kind {
        case .shell?: return .shell
        case .agent?: return .agent
        case .other?: return .other
        case nil: return .unknown
        }
    }

    /// A client whose program runs on another machine: cmds sees neither the shell nor the agent there.
    static func isRemoteShell(_ pid: pid_t) -> Bool { name(of: pid).map { ["ssh", "mosh-client"].contains($0) } ?? false }

    /// Whether `pid` runs in a local `pane`: it, or one of its parents, has the pane's terminal as its controlling
    /// terminal. A report sent by the pane's own agent (Claude Code starts its status-line command without a terminal,
    /// as a child of itself) or a command it started counts; another pane or a process outside cmds does not (#865).
    /// Checked on every report and never remembered (#1173): each report comes from a new `cmds` process, and a cache
    /// keyed on what a request says (pane, session, pid) is what #865 rules out.
    /// False too when a late record hides the answer (#1301): the report is not taken as the pane's own.
    @MainActor
    static func runs(_ pid: pid_t, inTerminalOf pane: Pane) -> Bool { runsInTime(pid, inTerminalOf: pane) ?? false }

    /// `runs`, nil when a late record hides the answer: for a guard that must not take that for "no" (#1301).
    @MainActor
    static func runsInTime(_ pid: pid_t, inTerminalOf pane: Pane) -> Bool? {
        guard pane.ssh == nil, let group = pane.terminal?.foregroundProcessGroupID else { return false }
        let paneTTY: dev_t
        switch place(of: group) {
        case .at(let tty, _): paneTTY = tty
        case .gone: return false
        case .late: return nil
        }
        guard paneTTY != ProcessRecord.noTerminal else { return false }
        var current = pid
        for _ in 0..<16 {
            guard current > 1 else { return false }
            switch place(of: current) {
            case .at(paneTTY, _): return true
            case .at(_, let parent): current = parent
            case .gone: return false
            case .late: return nil
            }
        }
        return false
    }

    /// Process records (`kinfo`), which also tell about other users' programs such as `login`: the main thread waits
    /// for one at most half a second (#1301).
    private static let records = ProcessRecords { question in
        #if DEBUG
        if let file = slowRecordsFile, let seconds = (try? String(contentsOfFile: file, encoding: .utf8)).flatMap({ TimeInterval($0) }) {
            Thread.sleep(forTimeInterval: seconds)
        }
        #endif
        return ProcessRecords.ask(question)
    }

    /// A process's controlling terminal (-1: none) and parent: from `proc_pidinfo`, several times cheaper than its
    /// record (#1173); from the record for a process it cannot read (another user's, such as `login`; one that has
    /// exited). `late`: that record did not come in time.
    private enum Place { case at(tty: dev_t, parent: pid_t), gone, late }

    private static func place(of pid: pid_t) -> Place {
        if let info = bsdInfo(pid) { return .at(tty: dev_t(bitPattern: info.e_tdev), parent: pid_t(bitPattern: info.pbi_ppid)) }
        switch records.program(pid) {
        case .found(let record): return .at(tty: record.tty, parent: record.parent)
        case .none: return .gone
        case .late: return .late
        }
    }

    /// `place`, nil when it is not known (gone or late): for a caller that then does nothing.
    private static func ttyAndParent(_ pid: pid_t) -> (tty: dev_t, parent: pid_t)? {
        if case .at(let tty, let parent) = place(of: pid) { return (tty, parent) }
        return nil
    }

    /// The programs on the same terminal as `pid`: [] without a terminal, nil when macOS is late (#1301). One question
    /// for all of them, not one for each program on the Mac.
    private static func programs(onTerminalOf pid: pid_t) -> [ProcessRecord]? {
        switch place(of: pid) {
        case .at(let tty, _): return records.onTerminal(tty)
        case .gone: return []
        case .late: return nil
        }
    }

    /// The process group leader `group` is the pane's own shell (#841): the one the terminal started, whose parent is
    /// `login` started by cmds (or cmds itself when the terminal runs the shell directly). A shell started from it
    /// (a script, `bash`, `sudo -s`, `su`) has another parent. False too when macOS is late (#1301): then nothing is
    /// typed or closed for now.
    static func isOwnShell(_ group: pid_t) -> Bool { isOwnShellInTime(group) ?? false }

    /// `isOwnShell`, nil when a late record hides the answer.
    static func isOwnShellInTime(_ group: pid_t) -> Bool? {
        let parent: pid_t
        switch place(of: group) {
        case .at(_, let its): parent = its
        case .gone: return false
        case .late: return nil
        }
        if parent == getpid() { return true }
        // `login` runs as root: its name comes from its record (proc_pidinfo cannot read another user's process).
        guard parent > 1 else { return false }
        switch records.program(parent) {
        case .found(let login): return login.parent == getpid() && login.name == "login"
        case .none: return false
        case .late: return nil
        }
    }

    /// Any Claude Code / Codex process on the same terminal as `pid` (also backgrounded ones). True too when a program
    /// there is late (#1291): it may be one, so nothing is typed now.
    static func agentOnTerminal(of pid: pid_t) -> Bool { agentOnTerminalInTime(of: pid) ?? true }

    /// `agentOnTerminal`, nil when only a late program may be one: look again.
    static func agentOnTerminalInTime(of pid: pid_t) -> Bool? {
        PerfProbe.measure("probe.agentOnTerminal") { agentOnTerminalNow(of: pid) }
    }

    private static func agentOnTerminalNow(of pid: pid_t) -> Bool? {
        guard let programs = programs(onTerminalOf: pid) else { return nil }
        var late = false
        for program in programs {
            switch look(at: program.pid) {
            case .agent: return true
            case .late: late = true
            case .noAgent: break
            }
        }
        return late ? nil : false
    }

    /// A Claude Code process: when it started and the `CLAUDE_CONFIG_DIR` it was started with (nil: not set).
    struct ClaudeProcess: Equatable {
        var pid: pid_t
        var startedAt: Date
        var configDir: String?
    }

    /// The Claude Code process on the same terminal as `pid`: `pid` itself when it is one (a plain `claude` leads its
    /// process group), else the oldest one on that terminal unless `foregroundOnly`.
    static func claudeProcess(onTerminalOf pid: pid_t, foregroundOnly: Bool = false) -> ClaudeProcess? {
        guard let (found, startedAt) = claudeStart(onTerminalOf: pid, foregroundOnly: foregroundOnly) else { return nil }
        let variable = ClaudeAccounts.configDirVariable
        guard let environment = environment(found, names: [variable]) else { return nil } // late: its account is not known
        let configDir = environment[variable].flatMap { $0.isEmpty ? nil : $0 }
        return ClaudeProcess(pid: found, startedAt: startedAt, configDir: configDir)
    }

    /// `claudeProcess(onTerminalOf:)`'s pid without reading its environment.
    static func claudePID(onTerminalOf pid: pid_t) -> pid_t? {
        claudeStart(onTerminalOf: pid, foregroundOnly: false)?.pid
    }

    /// Claude Code runs on the same terminal as `pid`; nil when a late answer may hide it.
    static func claudeOnTerminalInTime(of pid: pid_t) -> Bool? {
        var late: pid_t?
        if claudeStart(onTerminalOf: pid, foregroundOnly: false, late: &late) != nil { return true }
        return late == nil ? false : nil
    }

    /// The background commands (`backgroundCommands`) of the Claude Code on the same terminal as `pid`, for ending it. A
    /// program that is late may be that Claude Code: then it counts as a command, by its name.
    static func backgroundCommands(onTerminalOf pid: pid_t) -> [String] {
        var late: pid_t?
        if let claude = claudeStart(onTerminalOf: pid, foregroundOnly: false, late: &late) { return backgroundCommands(agentPID: claude.pid) }
        return late.map { [name(of: $0) ?? "?"] } ?? []
    }

    private static func claudeStart(onTerminalOf pid: pid_t, foregroundOnly: Bool) -> (pid: pid_t, startedAt: Date)? {
        var late: pid_t?
        return claudeStart(onTerminalOf: pid, foregroundOnly: foregroundOnly, late: &late)
    }

    /// `late`: a program there whose arguments are late, or `pid` when the list of programs is.
    private static func claudeStart(onTerminalOf pid: pid_t, foregroundOnly: Bool, late: inout pid_t?) -> (pid: pid_t, startedAt: Date)? {
        // Another user's (`su`, then `claude`) has no start date here: not this pane's agent.
        if agentKind(of: pid) == .claude { return startDate(of: pid).map { (pid, $0) } }
        guard !foregroundOnly else { return nil }
        guard let programs = programs(onTerminalOf: pid) else {
            late = pid
            return nil
        }
        var found: (pid: pid_t, startedAt: Date)?
        for program in programs {
            let look = look(at: program.pid)
            if look == .late { late = program.pid }
            guard look == .agent(.claude) else { continue }
            if found == nil || program.startedAt < found!.startedAt { found = (program.pid, program.startedAt) }
        }
        return found
    }

    /// Another agent CLI `pid` runs ("Gemini CLI"), for the team board (#839); nil for anything else. Not part of
    /// `classify`: the typing rules do not know these agents' screens yet.
    static func otherAgentName(of pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let executable = proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : ""
        return AgentProcessClassifier.otherAgentName(executablePath: executable, arguments: arguments(pid))
    }

    /// `pid` is an agent's own program (`AgentProcessClassifier.agent(ownProgram:)`).
    static func isOwnProgram(_ pid: pid_t) -> Bool { AgentProcessClassifier.agent(ownProgram: executablePath(pid)) != nil }

    private static func executablePath(_ pid: pid_t) -> String {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(MAXPATHLEN) * 4) { path in
            proc_pidpath(pid, path.baseAddress, UInt32(path.count)) > 0 ? String(cString: path.baseAddress!) : ""
        }
    }

    /// The coding agent `pid` is: Claude Code, a Codex session (not one of its helper commands), Antigravity, or nil.
    static func agentKind(of pid: pid_t) -> AgentKind? {
        if case .agent(let kind) = look(at: pid) { return kind }
        return nil
    }

    /// What one look at a process says; `late`: macOS did not tell its arguments in time (#1291).
    private enum Look: Equatable { case agent(AgentKind), noAgent, late }

    private static func look(at pid: pid_t) -> Look {
        let executable = executablePath(pid)
        if let agent = AgentProcessClassifier.agent(ownProgram: executable) { return .agent(agent) }
        guard let arguments = argumentsInTime(pid, max: 6) else { return .late }
        switch AgentProcessClassifier.agent(executablePath: executable, arguments: arguments) {
        case .claude?: return .agent(.claude)
        case .codex?: return AgentProcessClassifier.codexRole(arguments: arguments) == .session ? .agent(.codex) : .noAgent
        case .antigravity?: return .agent(.antigravity)
        default: return .noAgent
        }
    }

    /// `pid` is the Antigravity CLI in its interactive UI (not `agy -p` or a subcommand, which never report), #595.
    static func isInteractiveAntigravity(_ pid: pid_t) -> Bool {
        agentKind(of: pid) == .antigravity && antigravityIsInteractiveInTime(pid) == true
    }

    /// `isInteractiveAntigravity` for a `pid` known to be the Antigravity CLI; nil when its arguments are late.
    static func antigravityIsInteractiveInTime(_ pid: pid_t) -> Bool? {
        guard let arguments = argumentsInTime(pid, max: 6) else { return nil }
        return AgentProcessClassifier.antigravityInteractive(arguments: arguments)
    }

    /// The process in front of a pane's terminal (for `inputForeground`), from its foreground process group `group`: the group's leader,
    /// except in a pane started with a command (`cmds new -- agy`, #1018). There the shell that `login` starts runs
    /// `exec -l agy` without job control, so `login` (started by cmds) leads the group and the command is its child in
    /// that group: that child is returned. A plain pane's shell leads its own group and is returned as it is.
    /// `group` too when macOS is late (#1301): `login`, whose program cannot be read, so the foreground is `.unknown`.
    static func frontProcess(ofGroup group: pid_t) -> pid_t { frontProcessInTime(ofGroup: group) ?? group }

    /// `frontProcess`, nil when macOS is late.
    static func frontProcessInTime(ofGroup group: pid_t) -> pid_t? {
        frontCommand(ofGroup: group).map { agentUnderOllama($0) ?? $0 }
    }

    /// The process in front of `group` is a coding agent; nil: late.
    static func agentInFrontInTime(ofGroup group: pid_t) -> Bool? {
        guard let command = frontCommand(ofGroup: group) else { return nil }
        let front = agentUnderOllama(command) ?? command
        guard startDate(of: front) != nil else { return false } // gone, or another user's
        switch look(at: front) {
        case .agent: return true
        case .noAgent: return false
        case .late: return nil
        }
    }

    /// `ollama launch` runs the agent as a child in its own process group (#1121; no exec): the agent is what runs in
    /// front, not `ollama` waiting for it.
    static func agentUnderOllama(_ pid: pid_t) -> pid_t? {
        guard name(of: pid) == "ollama", let info = bsdInfo(pid) else { return nil }
        var children = [pid_t](repeating: 0, count: 32)
        let count = children.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        return children.prefix(Int(max(0, count))).first { child in
            guard child > 0, let its = bsdInfo(child), its.pbi_pgid == info.pbi_pgid, its.pbi_status != SZOMB else { return false }
            return look(at: child) != .noAgent // late (#1301): it may be the agent, so the foreground is not known
        }
    }

    /// nil: late.
    private static func frontCommand(ofGroup group: pid_t) -> pid_t? {
        // `login` runs as root: a leader `proc_pidinfo` tells about is the shell or a program itself.
        guard bsdInfo(group) == nil else { return group }
        switch records.program(group) {
        case .found(let leader) where leader.parent == getpid() && leader.name == "login": break
        case .late: return nil
        default: return group
        }
        var children = [pid_t](repeating: 0, count: 32)
        let count = children.withUnsafeMutableBytes { proc_listchildpids(group, $0.baseAddress, Int32($0.count)) }
        var command: pid_t?
        for child in children.prefix(Int(max(0, count))) where child > 0 {
            if let info = bsdInfo(child) {
                guard info.pbi_pgid == UInt32(bitPattern: group), info.pbi_status != SZOMB else { continue }
            } else {
                switch records.program(child) { // another user's (`cmds new -- su`), or gone
                case .found(let record) where record.group == group && !record.isZombie: break
                case .late: return nil
                default: continue
                }
            }
            command = min(command ?? child, child)
        }
        return command ?? group
    }

    private static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    /// When the process started (the foreground group's leader: the agent its shell started).
    static func startDate(of pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.startMicroseconds) / 1_000_000)
    }

    /// The variables `names` of the process's environment (its own processes only, as for `arguments`); nil: late.
    private static func environment(_ pid: pid_t, names: [String]) -> [String: String]? {
        startData(pid, room: 256 * 1024).map { data in
            data.withUnsafeBytes { ProcessArguments.parse($0, maxArguments: 0, environmentNames: names)?.environment ?? [:] }
        }
    }

    /// The questions to macOS about a program's start (`startData`) the main thread waits for.
    private static let boundedStartData = BoundedRead<pid_t, [UInt8]>(label: "tokyo.n-n.cmds.process-arguments", limit: 0.5)

    /// `KERN_PROCARGS2`, the arguments and environment a program was started with; empty when it cannot be read. macOS
    /// reads them from the program's memory, which may be swapped out: the main thread waits at most half a second, and
    /// gets nil when the answer is late (#1291); a program that just answered at once is asked without that limit
    /// (`BoundedRead`). Elsewhere it takes as long as it takes.
    private static func startData(_ pid: pid_t, room: Int) -> [UInt8]? {
        guard Thread.isMainThread else { return readStartData(pid, room: room) }
        return boundedStartData(pid) { readStartData(pid, room: room) }
    }

    private static func readStartData(_ pid: pid_t, room: Int) -> [UInt8] {
        #if DEBUG
        if let slow = slowPrograms, (executablePath(pid) as NSString).lastPathComponent == slow.name { Thread.sleep(forTimeInterval: slow.seconds) }
        #endif
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = room
        return [UInt8](unsafeUninitializedCapacity: room) { buffer, count in
            count = sysctl(&mib, 3, buffer.baseAddress, &size, nil, 0) == 0 ? size : 0
        }
    }

    #if DEBUG
    /// `CMDS_DEBUG_SLOW_ARGUMENTS=bash:20`: macOS seems to take 20 s to tell the arguments of every `bash` (#1291).
    private static let slowPrograms: (name: String, seconds: TimeInterval)? = {
        let parts = (ProcessInfo.processInfo.environment["CMDS_DEBUG_SLOW_ARGUMENTS"] ?? "").split(separator: ":")
        guard parts.count == 2, let seconds = TimeInterval(parts[1]) else { return nil }
        return (String(parts[0]), seconds)
    }()

    /// `CMDS_DEBUG_SLOW_RECORDS=FILE`: while FILE holds a number, macOS seems to take that many seconds for every
    /// process record (#1301).
    private static let slowRecordsFile = ProcessInfo.processInfo.environment["CMDS_DEBUG_SLOW_RECORDS"]
    #endif

    /// Commands Claude Code's Bash tool left running (`ClaudeBackgroundCommands`): the agent's children of that shape,
    /// whatever their age (a `run_in_background` dev server started a second ago counts), summarized for the note. A
    /// child whose arguments cannot be read is skipped; one whose arguments are late may be such a command, and counts
    /// under its name (#1291).
    static func backgroundCommands(agentPID: pid_t) -> [String] {
        var children = [pid_t](repeating: 0, count: 256)
        let count = children.withUnsafeMutableBufferPointer {
            proc_listchildpids(agentPID, $0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard count > 0 else { return [] }
        return children.prefix(Int(count)).compactMap { child in
            guard child > 0 else { return nil }
            guard let args = argumentsInTime(child, max: 6) else { return name(of: child) ?? "?" }
            return ClaudeBackgroundCommands.isBashTool(args) ? ClaudeBackgroundCommands.summary(args) : nil
        }
    }

    /// The options the `agent` in the pane started with that a resume repeats (`AgentLaunchFlags`, #919): read from
    /// the foreground process when it is that agent, else (Claude Code under a wrapper) from the Claude Code process on
    /// the same terminal. [] when it has none to keep, nil when no such process is found. Not for the main thread: it
    /// may look at every program on the terminal, and takes as long as macOS does (#1291).
    static func launchFlags(onTerminalOf group: pid_t, agent: AgentKind) -> [String]? {
        var pid: pid_t? = agentKind(of: group) == agent ? group : nil
        if pid == nil, agent == .claude { pid = claudePID(onTerminalOf: group) }
        guard let pid else { return nil }
        return AgentLaunchFlags.kept(agent: agent, arguments: arguments(pid, max: 64))
    }

    /// The first `max` arguments of the user's own process; [] when they cannot be read, or not in time.
    static func arguments(_ pid: pid_t, max: Int = 6) -> [String] { argumentsInTime(pid, max: max) ?? [] }

    /// `arguments`, nil when the answer is late: for a decision that must not take it for another program (#1291).
    static func argumentsInTime(_ pid: pid_t, max: Int) -> [String]? {
        startData(pid, room: 64 * 1024).map { data in
            data.withUnsafeBytes { ProcessArguments.parse($0, maxArguments: max)?.arguments ?? [] }
        }
    }
}
