import Darwin

// The environment and command a pane's shell gets (#1047, docs/internals/terminal-engine.md stage 3): a port of
// libghostty's termio/Exec.zig (TERM, TERMINFO, COLORTERM, TERM_PROGRAM, its folders in PATH, XDG_DATA_DIRS and
// MANPATH) and termio/shell_integration.zig (GHOSTTY_SHELL_FEATURES; zsh through ZDOTDIR, fish and elvish through
// XDG_DATA_DIRS). Bash and nushell integration come in the next PR; until then they start without it.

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

        public init(resourcesDirectory: String?, executableDirectory: String?, termProgramVersion: String) {
            self.resourcesDirectory = resourcesDirectory
            self.executableDirectory = executableDirectory
            self.termProgramVersion = termProgramVersion
        }
    }

    /// The environment for `command` (a shell command line such as "/bin/zsh") started from `base`, and the shell
    /// whose integration was set up.
    public static func build(base: [String: String], command: String, options: Options,
                             directoryExists: (String) -> Bool = isDirectory) -> (environment: [String: String], shell: Shell?) {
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
        if let bin = options.executableDirectory {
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
            return (env, nil)
        }
        switch shell {
        case .zsh:
            // zsh reads its startup files from ZDOTDIR: the integration's, which then loads the person's own.
            let dir = resources + "/shell-integration/zsh"
            guard directoryExists(dir) else { return (env, nil) }
            if let old = env["ZDOTDIR"] { env["GHOSTTY_ZSH_ZDOTDIR"] = old }
            env["ZDOTDIR"] = dir
        case .fish, .elvish:
            let dir = resources + "/shell-integration"
            guard directoryExists(dir) else { return (env, nil) }
            env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] = dir
            env["XDG_DATA_DIRS"] = prepend(env["XDG_DATA_DIRS"] ?? "/usr/local/share:/usr/share", dir)
        case .bash, .nushell:
            return (env, nil) // next PR
        }
        return (env, shell)
    }

    /// GHOSTTY_SHELL_FEATURES: the features on, sorted, `cursor` with `:blink` or `:steady`; nil when none.
    public static func features(_ on: Set<String>, cursorBlink: Bool) -> String? {
        let names = ["cursor", "path", "ssh-env", "ssh-terminfo", "sudo", "title"].filter(on.contains)
        guard !names.isEmpty else { return nil }
        return names.map { $0 == "cursor" ? "cursor:" + (cursorBlink ? "blink" : "steady") : $0 }
            .joined(separator: ",")
    }

    /// The shell the command starts, by its first word's file name. Apple's /bin/bash (3.2) is left alone.
    public static func detectShell(_ command: String) -> Shell? {
        guard let first = firstWord(command) else { return nil }
        let name = first.split(separator: "/").last.map(String.init) ?? first
        if name == "bash", first == "/bin/bash" { return nil }
        if name == "nu" { return .nushell }
        return Shell(rawValue: name).flatMap { $0 == .nushell ? nil : $0 }
    }

    /// The first word of a command line, with quotes and backslashes as a shell reads them.
    static func firstWord(_ command: String) -> String? {
        var word = "", quote: Character?, escaped = false, started = false
        for char in command {
            if escaped {
                word.append(char)
                escaped = false
            } else if char == "\\", quote != "'" {
                escaped = true
                started = true
            } else if let open = quote {
                if char == open { quote = nil } else { word.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char
                started = true
            } else if char == " " || char == "\t" || char == "\n" {
                if started { break }
            } else {
                word.append(char)
                started = true
            }
        }
        return started ? word : nil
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

    private static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "." }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }
}
