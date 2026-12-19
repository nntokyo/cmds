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
            text = URL(string: url)?.host
        } else if let type = input["subagent_type"]?.stringValue {
            text = type
        } else {
            text = nil
        }
        guard let text = text.map({ TranscriptText.firstLine($0, maxLength: maxLength) }), !text.isEmpty else { return nil }
        return text
    }

    /// The program a shell command starts: the first word after `cd …;`/`&&` prefixes and `NAME=value` assignments,
    /// without its folder. Never an argument (it may hold a secret).
    static func program(of command: String) -> String? {
        var rest = Substring(command)
        while true {
            rest = rest.drop { $0 == " " || $0 == "\t" || $0 == "\n" }
            let word = rest.prefix { $0 != " " && $0 != "\t" && $0 != "\n" }
            guard !word.isEmpty else { return nil }
            if word == "cd" {
                // `cd DIR && cmd` / `cd DIR; cmd`: the command after it.
                guard let separator = rest.range(of: "&&") ?? rest.range(of: ";") else { return "cd" }
                rest = rest[separator.upperBound...]
            } else if word.contains("="), let first = word.first, first.isLetter || first == "_" {
                rest = rest.dropFirst(word.count)  // an environment assignment
            } else if ["sudo", "env", "time", "nice", "exec"].contains(String(word)) {
                rest = rest.dropFirst(word.count)
            } else {
                let name = (String(word).trimmingCharacters(in: CharacterSet(charactersIn: "'\"();&|")) as NSString)
                    .lastPathComponent
                return name.isEmpty ? nil : name
            }
        }
    }

    /// The last `limit` tool calls in Claude Code JSONL transcript lines (oldest first).
    public static func fromClaudeTranscript(_ lines: [Data.SubSequence], limit: Int = maxKept) -> [AgentStep] {
        var steps: [AgentStep] = []
        let marker = Data(#""tool_use""#.utf8)
        for line in lines.reversed() {
            // Only lines with a tool call are decoded: the status line runs often.
            guard steps.count < limit, line.range(of: marker) != nil, let entry = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
                  entry["type"]?.stringValue == "assistant",
                  let content = entry["message"]?["content"]?.arrayValue else { continue }
            let at = entry["timestamp"]?.stringValue.flatMap(Self.date)
            for part in content.reversed() where part["type"]?.stringValue == "tool_use" && steps.count < limit {
                if let step = fromClaudeToolUse(name: part["name"]?.stringValue, input: part["input"], at: at) {
                    steps.append(step)
                }
            }
        }
        return steps.reversed()
    }

    /// The last steps of the transcript at `path` (its last 64 KB: the status line runs often).
    public static func fromClaudeTranscript(path: String, limit: Int = maxKept) -> [AgentStep]? {
        TranscriptText.tailLines(path: path, tailBytes: 64 * 1024).map { fromClaudeTranscript($0, limit: limit) }
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
