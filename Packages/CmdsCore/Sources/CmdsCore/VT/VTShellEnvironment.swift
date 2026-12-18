import Darwin

// The environment and command a pane's shell gets (#1047, docs/internals/terminal-engine.md stage 3): a port of
// libghostty's termio/Exec.zig (TERM, TERMINFO, COLORTERM, TERM_PROGRAM, its folders in PATH, XDG_DATA_DIRS and
// MANPATH) and termio/shell_integration.zig (GHOSTTY_SHELL_FEATURES; zsh through ZDOTDIR, fish and elvish through
// XDG_DATA_DIRS, bash through its POSIX mode's ENV, nushell through `--execute 'use ghostty *'`).

public enum VTShellEnvironment {
    /// A shell libghostty integrates with.
    public enum Shell: String, Sendable { case bash, elvish, fish, nushell, zsh }

    /// What libghostty's config decides.
    public struct Options: Sendable {
        /// The bundled Ghostty resources (`…/Contents/Resources/ghostty`); nil: no terminfo, no integration.
        public var resourcesDirectory: String?
        /// The folder of the app's executable (GHOSTTY_BIN_DIR, appended to PATH); nil: left out.
        public var executableDirectory: String?
        public var term = "xterm-ghostty"
        public var termProgram = "ghostty"
        public var termProgramVersion: String
        /// Shell integration features on (`cursor`, `path`, `sudo`, `title`, `ssh-env`, `ssh-terminfo`).
        public var features: Set<String> = ["cursor", "path", "title"]
        public var cursorBlink = true
        /// false: `shell-integration = none`.
        public var shellIntegration = true
        /// The home folder, for bash's HISTFILE; nil: `HOME` of the base environment (libghostty reads its own
        /// process's), and without that HISTFILE is left alone.
        public var home: String?

        public init(resourcesDirectory: String?, executableDirectory: String?, termProgramVersion: String) {
            self.resourcesDirectory = resourcesDirectory
            self.executableDirectory = executableDirectory
            self.termProgramVersion = termProgramVersion
        }
    }

    /// The environment for `command` (a shell command line such as "/bin/zsh") started from `base`, the command to
    /// run (bash and nushell get options for their integration), and the shell whose integration was set up.
    public static func build(base: [String: String], command: String, options: Options,
                             directoryExists: (String) -> Bool = isDirectory,
                             fileExists: (String) -> Bool = { access($0, F_OK) == 0 })
        -> (environment: [String: String], command: String, shell: Shell?) {
        var env = base
        if let resources = options.resourcesDirectory {
            env["GHOSTTY_RESOURCES_DIR"] = resources
            env["TERM"] = options.term
            env["COLORTERM"] = "truecolor"
            // The terminfo database sits next to the resources folder.
            env["TERMINFO"] = parent(resources) + "/terminfo"
        } else {
            env["TERM"] = "xterm-256color"
            env["COLORTERM"] = "truecolor"
        }
        if let bin = options.executableDirectory, !bin.isEmpty {
            env["GHOSTTY_BIN_DIR"] = bin
            // Last in PATH, once.
            if let path = env["PATH"] {
                if !path.split(separator: ":", omittingEmptySubsequences: true).contains(Substring(bin)) {
                    env["PATH"] = append(path, bin)
                }
            } else {
                env["PATH"] = bin
            }
        }
        if let resources = options.resourcesDirectory {
            env["XDG_DATA_DIRS"] = append(env["XDG_DATA_DIRS"] ?? "/usr/local/share:/usr/share", resources + "/..")
            // Always with the colon: an empty MANPATH then still means "the system's too".
            env["MANPATH"] = (env["MANPATH"] ?? "") + ":" + resources + "/../man"
        }
        env["TERM_PROGRAM"] = options.termProgram
        env["TERM_PROGRAM_VERSION"] = options.termProgramVersion
        env["VTE_VERSION"] = nil
        if let features = features(options.features, cursorBlink: options.cursorBlink) {
            env["GHOSTTY_SHELL_FEATURES"] = features
        }
        guard options.shellIntegration, let resources = options.resourcesDirectory, let shell = detectShell(command) else {
            return (env, command, nil)
        }
        func xdg() -> Bool {
            let dir = resources + "/shell-integration"
            guard directoryExists(dir) else { return false }
            env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] = dir
            env["XDG_DATA_DIRS"] = prepend(env["XDG_DATA_DIRS"] ?? "/usr/local/share:/usr/share", dir)
            return true
        }
        switch shell {
        case .zsh:
            // zsh reads its startup files from ZDOTDIR: the integration's, which then loads the person's own.
            let dir = resources + "/shell-integration/zsh"
            guard directoryExists(dir) else { return (env, command, nil) }
            if let old = env["ZDOTDIR"] { env["GHOSTTY_ZSH_ZDOTDIR"] = old }
            env["ZDOTDIR"] = dir
        case .fish, .elvish:
            guard xdg() else { return (env, command, nil) }
        case .bash:
            guard let rewritten = bash(command, resources: resources, home: options.home ?? base["HOME"], env: &env,
                                       fileExists: fileExists) else { return (env, command, nil) }
            return (env, rewritten, shell)
        case .nushell:
            // The XDG folders stay set even when the command cannot be integrated (as libghostty).
            guard xdg(), let rewritten = nushell(command) else { return (env, command, nil) }
            return (env, rewritten, shell)
        }
        return (env, command, shell)
    }

    /// Bash in POSIX mode reads `ENV` (the integration script), which then does what the options asked:
    /// GHOSTTY_BASH_INJECT carries --norc / --noprofile, GHOSTTY_BASH_RCFILE the rc file. nil: not integrated
    /// (already --posix, or -c).
    static func bash(_ command: String, resources: String, home: String?, env: inout [String: String],
                     fileExists: (String) -> Bool) -> String? {
        var args = arguments(command)[...]
        guard let exe = args.popFirst() else { return nil }
        var out = [exe, "--posix"], inject = "1", rcfile: String?
        while let arg = args.popFirst() {
            if arg == "--posix" { return nil }
            if arg == "--norc" || arg == "--noprofile" {
                inject += " " + arg
            } else if arg == "--rcfile" || arg == "--init-file" {
                rcfile = args.popFirst()
            } else if arg.count > 1, arg.hasPrefix("-"), !arg.hasPrefix("--") {
                if arg.contains("c") { return nil } // a command, not an interactive shell
                out.append(arg)
            } else if arg == "-" || arg == "--" {
                out.append(arg)
                out += args
                break
            } else {
                out.append(arg)
            }
        }
        let script = resources + "/shell-integration/bash/ghostty.bash"
        guard fileExists(script) else { return nil }
        if let old = env["ENV"] { env["GHOSTTY_BASH_ENV"] = old }
        env["ENV"] = script
        env["GHOSTTY_BASH_INJECT"] = inject
        if let rcfile { env["GHOSTTY_BASH_RCFILE"] = rcfile }
        if env["HISTFILE"] == nil, let home {
            // POSIX mode would not set it; the script unexports it again.
            env["HISTFILE"] = home + "/.bash_history"
            env["GHOSTTY_BASH_UNEXPORT_HISTFILE"] = "1"
        }
        return join(out)
    }

    /// Nushell loads the integration module first. nil: not integrated (--command, --lsp, -c).
    static func nushell(_ command: String) -> String? {
        var args = arguments(command)[...]
        guard let exe = args.popFirst() else { return nil }
        var out = [exe, "--execute 'use ghostty *'"]
        while let arg = args.popFirst() {
            if arg == "--command" || arg == "--lsp" { return nil }
            if arg.count > 1, arg.hasPrefix("-"), !arg.hasPrefix("--") {
                if arg.contains("c") { return nil }
                out.append(arg)
            } else if arg == "-" || arg == "--" {
                out.append(arg)
                out += args
                break
            } else {
                out.append(arg)
            }
        }
        return join(out)
    }

    /// Arguments joined with spaces, empty ones left out (libghostty's ShellCommandBuilder: no quoting).
    private static func join(_ args: [String]) -> String { args.filter { !$0.isEmpty }.joined(separator: " ") }

    /// GHOSTTY_SHELL_FEATURES: the features on, sorted, `cursor` with `:blink` or `:steady`; nil when none.
    public static func features(_ on: Set<String>, cursorBlink: Bool) -> String? {
        let names = ["cursor", "path", "ssh-env", "ssh-terminfo", "sudo", "title"].filter(on.contains)
        guard !names.isEmpty else { return nil }
        return names.map { $0 == "cursor" ? "cursor:" + (cursorBlink ? "blink" : "steady") : $0 }
            .joined(separator: ",")
    }

    /// The shell the command starts, by its first word's file name. Apple's /bin/bash (3.2) is left alone.
    public static func detectShell(_ command: String) -> Shell? {
        guard let first = arguments(command).first else { return nil }
        let name = first.split(separator: "/").last.map(String.init) ?? first
        if name == "bash", first == "/bin/bash" { return nil }
        if name == "nu" { return .nushell }
        return Shell(rawValue: name).flatMap { $0 == .nushell ? nil : $0 }
    }

    /// A command line's arguments as libghostty splits them (Zig's `Args.IteratorGeneral` with its defaults):
    /// blanks separate, double quotes group, a backslash counts only before a double quote (two make one), single
    /// quotes are ordinary characters.
    static func arguments(_ command: String) -> [String] {
        var result: [String] = [], current: [UInt8] = [], backslashes = 0, inQuote = false, inToken = false
        func flushBackslashes(_ count: Int) { current += Array(repeating: UInt8(ascii: "\\"), count: count) }
        for byte in command.utf8 {
            switch byte {
            case UInt8(ascii: "\""):
                flushBackslashes(backslashes / 2)
                if backslashes % 2 == 0 { inQuote.toggle() } else { current.append(byte) }
                backslashes = 0
                inToken = true
            case UInt8(ascii: "\\"):
                backslashes += 1
                inToken = true
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), UInt8(ascii: "\n"):
                flushBackslashes(backslashes)
                backslashes = 0
                if inQuote {
                    current.append(byte)
                } else if inToken {
                    result.append(String(decoding: current, as: UTF8.self))
                    current = []
                    inToken = false
                }
            default:
                flushBackslashes(backslashes)
                backslashes = 0
                current.append(byte)
                inToken = true
            }
        }
        flushBackslashes(backslashes)
        if inToken { result.append(String(decoding: current, as: UTF8.self)) }
        return result
    }

    public static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private static func append(_ current: String, _ value: String) -> String {
        current.isEmpty ? value : current + ":" + value
    }

    private static func prepend(_ current: String, _ value: String) -> String {
        current.isEmpty ? value : value + ":" + current
    }

    /// The folder holding `path`, as Zig's `dirname` gives it (trailing slashes do not count).
    static func parent(_ path: String) -> String {
        var path = Substring(path)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard let slash = path.lastIndex(of: "/") else { return "." }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }
}
