import Foundation

/// An agent run on a local model (#1121 step 4): File › New Agent on Local Model… types
/// `ollama launch <agent> --model <model>` into a new workspace's shell. Ollama starts the agent's own CLI pointed at
/// the model server (`ollama launch --help`); cmds marks the pane as local while it runs: the model and "local" instead
/// of account limits, and no cost.
public struct LocalModelLaunch: Equatable, Sendable {
    /// The agents `ollama launch` can start that cmds offers (their CLI must be installed).
    public enum Agent: String, CaseIterable, Sendable {
        case claude, codex, opencode, qwen

        /// The integration's name for `ollama launch`, and the CLI it starts.
        public var integration: String { rawValue }
        public var executable: String { rawValue }

        public var displayName: String {
            switch self {
            case .claude: "Claude Code"
            case .codex: "Codex"
            case .opencode: "OpenCode"
            case .qwen: "Qwen Code"
            }
        }
    }

    public enum LaunchError: Error, Equatable {
        /// A model name with characters no Ollama model name has (the command is typed into a shell).
        case unsafeModel(String)
        /// A server address that cannot be handed over as `OLLAMA_HOST` as it is.
        case unsafeServer(String)
        /// Ollama's cloud service (ollama.com): not a local model server.
        case cloudServer
        /// A program path to type instead of `ollama` (tests) that is not a plain absolute path.
        case unsafeExecutable(String)
    }

    public var agent: Agent
    public var model: String
    public var endpoint: OllamaEndpoint

    public init(agent: Agent, model: String, endpoint: OllamaEndpoint) {
        self.agent = agent
        self.model = model
        self.endpoint = endpoint
    }

    /// The line typed into the shell: `env 'OLLAMA_HOST=http://127.0.0.1:11434' ollama launch claude --model qwen3:8b`.
    /// `OLLAMA_HOST` is always given, so the agent talks to the server whose models were listed (not one a shell's
    /// startup file names); it is single-quoted, since zsh would take an IPv6 address's brackets as a pattern. `env`
    /// works in every shell (fish too). Never `--yes`: what Ollama asks (download a model, change the agent's
    /// settings) is answered in the terminal. The model and the address are checked: anything with characters a shell
    /// treats specially is refused.
    /// `executable`: `ollama` as the shell finds it; tests give a stand-in's absolute path (letters, digits and `._-/`
    /// only; anything else is refused, never replaced by the real `ollama`).
    public func command(executable: String? = nil) throws -> String {
        guard Self.isSafeModelName(model) else { throw LaunchError.unsafeModel(model) }
        guard !endpoint.isOllamaCloud else { throw LaunchError.cloudServer }
        let address = endpoint.url.absoluteString
        guard Self.isSafeAddress(address) else { throw LaunchError.unsafeServer(address) }
        var program = "ollama"
        if let executable {
            guard executable.hasPrefix("/"), executable.count > 1,
                  executable.unicodeScalars.allSatisfy({ Self.isPlain($0) || "._-/".unicodeScalars.contains($0) }) else {
                throw LaunchError.unsafeExecutable(executable)
            }
            program = executable
        }
        return ["env", "'OLLAMA_HOST=\(address)'", program, "launch", agent.integration, "--model", model].joined(separator: " ")
    }

    /// The agent and model of a typed launch line (`command(executable:)`: exactly `env 'OLLAMA_HOST=…' <ollama or an
    /// absolute path> launch <agent> --model <model>`), as "Claude Code · qwen3:8b"; nil for any other title. A pane keeps
    /// the typed line as its title until its agent sets one, so the console Timeline names the lanes of agents on a local
    /// model by this, also after they ended or cmds started again (#1136).
    public static func name(ofTypedLine line: String) -> String? {
        let words = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard words.count == 7, words[0] == "env", words[1].hasPrefix("'OLLAMA_HOST="), words[1].hasSuffix("'"),
              words[2] == "ollama" || words[2].hasPrefix("/"), words[3] == "launch",
              let agent = Agent(rawValue: words[4]), words[5] == "--model", isSafeModelName(words[6]) else { return nil }
        return "\(agent.displayName) · \(words[6])"
    }

    /// An Ollama model name (`name:tag`, `namespace/name`, `host/namespace/name:tag`): letters, digits and `._-:/+`,
    /// starting with a letter or digit, at most 200 characters. Nothing a shell treats specially.
    public static func isSafeModelName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, name.count <= 200, isPlain(first) else { return false }
        return name.unicodeScalars.allSatisfy { isPlain($0) || "._-:/+".unicodeScalars.contains($0) }
    }

    /// An http(s) address as `OllamaEndpoint` writes it: letters, digits and `.-_:/[]` (no quote, so it can be
    /// single-quoted).
    static func isSafeAddress(_ address: String) -> Bool {
        guard address.hasPrefix("http://") || address.hasPrefix("https://"), address.count <= 300 else { return false }
        return address.unicodeScalars.allSatisfy { isPlain($0) || ".-_:/[]".unicodeScalars.contains($0) }
    }

    private static func isPlain(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))
    }

    // MARK: Finding the CLIs

    /// Where CLIs are looked for (`CLISearchPath`).
    public static func searchFolders(home: String, path: String?) -> [String] {
        CLISearchPath.folders(home: home, user: NSUserName(), path: path)
    }

    /// The first `name` in `folders` that `isExecutable` says runs; nil when none does.
    public static func find(_ name: String, in folders: [String], isExecutable: (String) -> Bool) -> String? {
        folders.lazy.map { ($0 as NSString).appendingPathComponent(name) }.first(where: isExecutable)
    }

    /// The agents whose CLI is installed, in the order offered.
    public static func installedAgents(in folders: [String], isExecutable: (String) -> Bool) -> [Agent] {
        Agent.allCases.filter { find($0.executable, in: folders, isExecutable: isExecutable) != nil }
    }

    /// The models an agent can run on: installed and not Ollama's cloud models (their prompts leave the computer).
    public static func localModels(_ installed: [OllamaModel]) -> [String] {
        installed.filter { !$0.isCloud && isSafeModelName($0.name) }.map(\.name).sorted()
    }

    // MARK: The pane's reports

    /// An agent's report from a local pane: no cost (the model runs on your computer), no account limits (it is not
    /// signed in to a plan), and the model when the agent did not name it.
    public static func scrubbed(_ usage: AgentUsage, model: String) -> AgentUsage {
        var usage = usage
        usage.costUSD = nil
        usage.limits = []
        usage.plan = nil
        if usage.model?.isEmpty ?? true { usage.model = model }
        return usage
    }

    /// A shell command finished in the pane that started after the launch's workspace was made (`since`): the launch
    /// (typed into its fresh shell) or something after it, so the agent it started has ended. A second of slack for
    /// rounding of the duration.
    public static func launchEnded(since: Date, commandFinishedAt: Date, duration: TimeInterval) -> Bool {
        commandFinishedAt.addingTimeInterval(-max(0, duration)) >= since.addingTimeInterval(-1)
    }
}
