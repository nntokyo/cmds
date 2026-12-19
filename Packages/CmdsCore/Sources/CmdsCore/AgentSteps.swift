import Foundation

/// One step an agent took (a tool call), for watching its progress at a glance (#1096): the tool and a short target.
/// Never the full command, file contents or a URL's path and query: only a file's name, the program a shell command
/// runs, a web host, a subagent's type.
public struct AgentStep: Codable, Equatable, Sendable {
    public var tool: String
    public var target: String?
    public var at: Date?

    public init(tool: String, target: String? = nil, at: Date? = nil) {
        self.tool = tool
        self.target = target
        self.at = at
    }

    private enum CodingKeys: String, CodingKey { case tool, target, at }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tool = c.lenientString(.tool) ?? ""
        target = c.lenientString(.target)
        at = c.lenientDate(.at)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tool, forKey: .tool)
        try c.encodeIfPresent(target, forKey: .target)
        try c.encodeIfPresent(at?.timeIntervalSince1970, forKey: .at)
    }

    /// "Edit main.swift", "Bash swift", "WebFetch example.com".
    public var summary: String { target.map { "\(tool) \($0)" } ?? tool }

    /// The steps kept per pane.
    public static let maxKept = 12
    /// Longest tool name or target kept.
    static let maxLength = 60

    /// The step of a Claude Code `tool_use` block (`name`, `input`); nil for a block without a name.
    public static func fromClaudeToolUse(name: String?, input: JSONValue?, at: Date? = nil) -> AgentStep? {
        guard let name = name.map({ TranscriptText.firstLine($0, maxLength: maxLength) }), !name.isEmpty else { return nil }
        return AgentStep(tool: name, target: target(tool: name, input: input), at: at)
    }

    /// The short target of a tool call (nil when there is none to show safely).
    static func target(tool: String, input: JSONValue?) -> String? {
        guard let input else { return nil }
        let text: String?
        if let path = input["file_path"]?.stringValue ?? input["notebook_path"]?.stringValue {
            text = (path as NSString).lastPathComponent
        } else if tool == "Bash", let command = input["command"]?.stringValue {
            text = program(of: command)
        } else if let url = input["url"]?.stringValue {
            text = host(of: url)
        } else if let type = input["subagent_type"]?.stringValue {
            text = type
        } else {
            text = nil
        }
        guard let text = text.map({ TranscriptText.firstLine($0, maxLength: maxLength) }), !text.isEmpty else { return nil }
        return text
    }

    /// Programs a shell command may be shown by: common developer tools only. Anything else (a script, a word the
    /// parser took for a program, a secret in an unusual command line) shows as the bare tool name.
    static let knownPrograms: Set<String> = [
        "adb", "agy", "awk", "brew", "bun", "bundle", "cargo", "cat", "cd", "chmod", "claude", "cmds", "codex", "cp",
        "curl", "dart", "deno", "diff", "docker", "du", "echo", "eslint", "file", "find", "flutter", "gh", "git", "go",
        "gradle", "gradlew", "grep", "head", "java", "jq", "kill", "kubectl", "ls", "make", "mkdir", "mv", "node", "npm",
        "npx", "open", "perl", "pip", "pip3", "pnpm", "pod", "prettier", "ps", "pytest", "python", "python3", "rg", "rm",
        "rsync", "ruby", "scp", "sed", "sips", "sleep", "sort", "ssh", "swift", "swiftlint", "tail", "tar", "tee",
        "test", "touch", "tsc", "uniq", "unzip", "uv", "wc", "which", "xcodebuild", "xcodegen", "xcrun", "yarn", "zip",
    ]

    /// The program a shell command starts, when it is one of `knownPrograms`: the first word of its first command
    /// (after `cd …` and `NAME=value` prefixes), without its folder. Never an argument (it may hold a secret).
    static func program(of command: String) -> String? {
        // Commands, split at separators; only words of plain characters are looked at.
        let separators = CharacterSet(charactersIn: ";&|\n\r()")
        let commands = command.components(separatedBy: separators)
        for part in commands {
            let words = part.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            var index = 0
            // `NAME=value` assignments and wrappers (`sudo env A=1 make`), in any order.
            while index < words.count, (words[index].contains("=") && !words[index].hasPrefix("-"))
                || ["sudo", "env", "time", "nice", "exec", "command"].contains(words[index]) { index += 1 }
            guard index < words.count else { continue }
            let name = (words[index] as NSString).lastPathComponent
            if name == "cd", commands.count > 1 { continue }  // `cd DIR && cmd`: the command after it
            return knownPrograms.contains(name) ? name : nil
        }
        return nil
    }

    /// A URL's host when it is a plain host name (letters, digits, dots, hyphens); nil with user info or anything
    /// else in the authority.
    static func host(of url: String) -> String? {
        guard let components = URLComponents(string: url), components.user == nil, components.password == nil,
              let host = components.host, !host.isEmpty else { return nil }
        let authority = url.components(separatedBy: "://").dropFirst().first?.split(separator: "/").first ?? ""
        guard !authority.contains("@"),
              host.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" }),
              host.contains(".") || host == "localhost" else { return nil }
        return host
    }

    /// One line of a transcript, only the fields steps need.
    private struct Line: Decodable {
        struct Message: Decodable { var content: [Part]? }
        struct Part: Decodable {
            var type: String?
            var name: String?
            var input: Input?
        }
        struct Input: Decodable {
            var file_path: String?
            var notebook_path: String?
            var command: String?
            var url: String?
            var subagent_type: String?

            var json: JSONValue {
                var object: [String: JSONValue] = [:]
                for (key, value) in [("file_path", file_path), ("notebook_path", notebook_path), ("command", command),
                                     ("url", url), ("subagent_type", subagent_type)] {
                    if let value { object[key] = .string(value) }
                }
                return .object(object)
            }
        }
        var type: String?
        var timestamp: String?
        var message: Message?
    }

    /// The last `limit` tool calls in Claude Code JSONL transcript lines (oldest first).
    public static func fromClaudeTranscript(_ lines: [Data.SubSequence], limit: Int = maxKept) -> [AgentStep] {
        var steps: [AgentStep] = []
        let marker = Data(#""tool_use""#.utf8), assistant = Data(#""assistant""#.utf8)
        let decoder = JSONDecoder()
        for line in lines.reversed() {
            guard steps.count < limit else { break }
            // Only assistant lines with a tool call are decoded: the status line runs often.
            guard line.range(of: marker) != nil, line.range(of: assistant) != nil,
                  let entry = try? decoder.decode(Line.self, from: Data(line)), entry.type == "assistant",
                  let content = entry.message?.content else { continue }
            let at = entry.timestamp.flatMap(Self.date)
            for part in content.reversed() where part.type == "tool_use" {
                guard steps.count < limit else { break }
                if let step = fromClaudeToolUse(name: part.name, input: part.input?.json, at: at) { steps.append(step) }
            }
        }
        return steps.reversed()
    }

    /// The last steps of the transcript at `path`: its last 64 KB (the status line runs often), or 512 KB when a
    /// large tool result fills those. nil when it has none.
    public static func fromClaudeTranscript(path: String, limit: Int = maxKept) -> [AgentStep]? {
        for size in [64 * 1024, 512 * 1024] {
            guard let lines = TranscriptText.tailLines(path: path, tailBytes: size) else { return nil }
            let steps = fromClaudeTranscript(lines, limit: limit)
            if !steps.isEmpty { return steps }
        }
        return nil
    }

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainFormatter = ISO8601DateFormatter()

    private static func date(_ text: String) -> Date? {
        fractionalFormatter.date(from: text) ?? plainFormatter.date(from: text)
    }
}
