import Foundation

/// Which permission questions stop agents most (#1363). cmds never answers one. It counts them on this Mac, and the person may add a rule
/// to Claude Code's own list for a question that comes often. Only for the exact command that was asked, and only for a few that read or
/// test; nothing here is reached from the CLI, the socket or MCP.
public struct PermissionQuestion: Codable, Equatable, Sendable {
    public var at: Date
    /// `Bash`, `Edit`, `mcp__github__get_issue`.
    public var tool: String
    /// What it is about, short: a command's program (`git push`), never its other words: they can hold a password or a name.
    public var about: String?
    /// The rule that would let it through, when one may be offered.
    public var rule: String?
    /// The settings folder of the account it came from (`~/.claude`): the one proposed for its rule.
    public var folder: String?

    /// `command`: the Bash tool's.
    public init(at: Date, tool: String, command: String? = nil) {
        self.at = at
        self.tool = String(tool.prefix(120))
        about = command.flatMap(Self.program)
        rule = Self.rule(tool: tool, command: command)
    }

    /// Characters that make a command more than one program with plain words, or that a rule reads as a pattern.
    private static let special = CharacterSet(charactersIn: ";&|<>$`\\(){}[]*?~!#\"'=%\n\r\t").union(.controlCharacters)

    /// The first words of commands that only read. git also starts what the folder's git settings name (`diff.external`, `core.fsmonitor`): the
    /// person is told so too. The rule is the exact command, as the person sees it.
    private static let harmless: [[String]] = [
        ["ls"], ["pwd"], ["git", "status"], ["git", "log"], ["git", "show"], ["git", "diff"], ["git", "ls-files"], ["git", "rev-parse"],
    ]
    /// Tests and builds: they run what the project's files say, and an agent that may edit those can make them run anything. The person is
    /// told so before a rule is added (`starts`).
    private static let projects: [[String]] = [
        ["swift", "test"], ["swift", "build"], ["cargo", "test"], ["cargo", "check"], ["cargo", "build"], ["go", "test"], ["go", "vet"], ["go", "build"],
        ["npm", "test"], ["npm", "run", "test"], ["npm", "run", "lint"], ["npm", "run", "build"], ["npm", "run", "typecheck"],
        ["pnpm", "test"], ["pnpm", "run", "test"], ["pnpm", "run", "lint"], ["pnpm", "run", "build"], ["pnpm", "run", "typecheck"],
        ["yarn", "test"], ["yarn", "lint"], ["yarn", "build"], ["pytest"], ["make", "test"], ["xcodebuild", "-list"],
    ]
    /// The options a rule may hold after a harmless command. Listed, not "all but the bad ones": git also takes shortened names of its options
    /// (`--outpu`), and some write a file or start a program.
    private static let readingOptions: Set<String> = [
        "--", "--stat", "--shortstat", "--numstat", "--name-only", "--name-status", "--cached", "--staged", "--oneline", "--graph", "--all", "--patch", "-p",
        "--short", "-s", "-sb", "--branch", "--porcelain", "--show-toplevel", "--abbrev-ref", "--others", "--exclude-standard", "--no-color",
    ]

    static func rule(tool: String, command: String?) -> String? {
        guard tool == "Bash", let command, command.count <= 200, command.unicodeScalars.allSatisfy({ $0.isASCII && !special.contains($0) }) else { return nil }
        let words = command.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard !words.contains(""), !command.hasSuffix(":"), offered(words) else { return nil }
        return "Bash(\(command))"
    }

    /// Tests and builds only as they are listed: one more word can be another target (`make test deploy`), a folder or a program to start.
    private static func offered(_ words: [String]) -> Bool {
        if projects.contains(words) { return true }
        if words.count == 4, words.starts(with: ["swift", "test", "--filter"]) { return !words[3].hasPrefix("-") }
        guard let start = harmless.first(where: { words.starts(with: $0) }) else { return false }
        return words.dropFirst(start.count).allSatisfy { word in
            !word.hasPrefix("-") || readingOptions.contains(word) || word.range(of: start == ["ls"] ? "^-[A-Za-z1]+$" : "^-[0-9]+$", options: .regularExpression) != nil
        }
    }

    /// Whether `rule` is one that `rule(tool:command:)` gives: the list is a file, which another program can write.
    static func offers(_ rule: String) -> Bool {
        guard rule.hasPrefix("Bash("), rule.hasSuffix(")") else { return false }
        return self.rule(tool: "Bash", command: String(rule.dropFirst("Bash(".count).dropLast())) == rule
    }

    /// What a command starts beside itself: something for the person to know before a rule lets it through.
    public enum Starts: Sendable {
        /// A test or a build: the project's own files.
        case projectFiles
        /// git: programs that the git settings of the folder name.
        case gitPrograms
    }

    /// Nil: only the command itself (`ls`).
    public static func starts(rule: String) -> Starts? {
        let words = rule.dropFirst("Bash(".count).dropLast().split(separator: " ").map(String.init)
        if words.first == "git" { return .gitPrograms }
        return harmless.contains { words.starts(with: $0) } ? nil : .projectFiles
    }

    /// `git push`, `npm run`, `rm`: the program and, for those that have them, its subcommand.
    static func program(_ command: String) -> String? {
        let words = command.split(whereSeparator: \.isWhitespace).prefix(2).map(String.init)
        func plain(_ word: String) -> Bool { word.count <= 24 && word.range(of: "^[A-Za-z][A-Za-z0-9._-]*$", options: .regularExpression) != nil }
        guard let first = words.first.map({ ($0 as NSString).lastPathComponent }), plain(first) else { return nil }
        let withSubcommand: Set = ["git", "gh", "npm", "pnpm", "yarn", "cargo", "go", "swift", "docker", "kubectl", "brew", "make", "firebase", "wrangler"]
        guard withSubcommand.contains(first), words.count > 1, plain(words[1]) else { return first }
        return "\(first) \(words[1])"
    }

    /// What the Claude Code session of `transcript` waits for (reads the end of the file).
    public static func waiting(transcript: String, at: Date) -> PermissionQuestion? {
        var question = TranscriptText.tailLines(path: transcript, tailBytes: 512 * 1024).flatMap { waiting(in: $0.map { Data($0) }, at: at) }
        question?.folder = settingsFolder(transcript: transcript)
        return question
    }

    /// `<folder>/projects/<project>/<session>.jsonl`.
    static func settingsFolder(transcript: String) -> String? {
        let project = (transcript as NSString).deletingLastPathComponent as NSString
        let projects = project.deletingLastPathComponent as NSString
        return projects.lastPathComponent == "projects" ? projects.deletingLastPathComponent : nil
    }

    /// The call a Claude Code transcript waits with: a tool call of this turn that has no result. With several, which one the question is
    /// about is not known: the first is named, and no rule is offered. `lines`: the end of the file.
    public static func waiting(in lines: [Data], at: Date) -> PermissionQuestion? {
        var answered = Set<String>()
        var open: [(name: String, command: String?)] = []
        lines: for line in lines.reversed() {
            guard let entry = try? JSONDecoder().decode(JSONValue.self, from: line), entry["isSidechain"]?.boolValue != true,
                  let content = entry["message"]?["content"] else { continue }
            let blocks = content.arrayValue ?? []
            // The person's words: calls before them were given up. Words beside a result are not theirs.
            let results = blocks.contains { $0["type"]?.stringValue == "tool_result" }
            if entry["type"]?.stringValue == "user", entry["isMeta"]?.boolValue != true, !results,
               content.stringValue != nil || blocks.contains(where: { $0["type"]?.stringValue == "text" }) { break lines }
            for block in blocks.reversed() {
                switch block["type"]?.stringValue {
                case "tool_result":
                    if let id = block["tool_use_id"]?.stringValue { answered.insert(id) }
                case "tool_use":
                    guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue, !answered.contains(id) else { continue }
                    open.append((name, name == "Bash" ? block["input"]?["command"]?.stringValue : nil))
                default: continue
                }
            }
        }
        guard let first = open.last else { return nil }
        return PermissionQuestion(at: at, tool: first.name, command: open.count == 1 ? first.command : nil)
    }
}

/// The questions of the last seven days.
public struct PermissionQuestionLog: Codable, Equatable, Sendable {
    public static let days = 7.0, most = 2_000
    public private(set) var questions: [PermissionQuestion] = []

    public init() {}

    public mutating func add(_ question: PermissionQuestion) {
        questions.append(question)
        trim(now: question.at)
    }

    public mutating func trim(now: Date) {
        questions = Array(questions.filter { now.timeIntervalSince($0.at) < Self.days * 86_400 && $0.at <= now }.suffix(Self.most))
    }

    public struct Row: Equatable, Sendable {
        public var tool: String
        public var about: String?
        public var rule: String?
        public var count: Int
        public var last: Date
        /// The settings folder of the newest one.
        public var folder: String?
    }

    /// The most frequent first. Questions with the same rule are one row; the others are one by tool and program.
    public func rows() -> [Row] {
        var rows: [String: Row] = [:]
        for question in questions {
            let rule = question.rule.flatMap { PermissionQuestion.offers($0) ? $0 : nil }
            let key = rule ?? "\(question.tool)\n\(question.about ?? "")"
            var row = rows[key] ?? Row(tool: question.tool, about: question.about, rule: rule, count: 0, last: question.at, folder: question.folder)
            row.count += 1
            if question.at >= row.last { (row.last, row.folder) = (question.at, question.folder) }
            rows[key] = row
        }
        return rows.values.sorted { ($0.count, $0.last, $1.rule ?? $1.tool) > ($1.count, $1.last, $0.rule ?? $0.tool) }
    }
}

/// The list in cmds' support folder, for its owner's eyes only. Not on the main thread.
public final class PermissionQuestionStore: @unchecked Sendable {
    public static let fileName = "permission-questions.json"
    private let url: URL
    private let queue = DispatchQueue(label: "cmds.permission-questions", qos: .utility)

    public init(url: URL) { self.url = url }

    /// Looks up what the session waits for and notes it.
    public func note(transcript: String, at: Date) {
        queue.async { [self] in
            guard let question = PermissionQuestion.waiting(transcript: transcript, at: at) else { return }
            var log = load()
            log.add(question)
            save(log)
        }
    }

    public func rows(now: Date) async -> [PermissionQuestionLog.Row] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                var log = load()
                log.trim(now: now)
                continuation.resume(returning: log.rows())
            }
        }
    }

    public func clear() { queue.async { [self] in try? FileManager.default.removeItem(at: url) } }

    private func load() -> PermissionQuestionLog {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PermissionQuestionLog.self, from: $0) } ?? PermissionQuestionLog()
    }

    private func save(_ log: PermissionQuestionLog) {
        guard let data = try? JSONEncoder().encode(log) else { return }
        try? PrivateFile.write(data, to: url)
    }
}
