import Foundation

/// What a new session under another account is told of the one before it (#1434), when that account is at its limit and
/// Claude Code would not open the conversation under another sign-in. Made on this Mac from the conversation's record, without a
/// model: the account that could write a summary is the one that cannot answer. A person sees the text, may change it, and alone
/// sends it.
///
/// Not in it: jobs the old session had planned inside Claude Code (they end with it), the whole conversation, output of commands, contents of files, pictures, thinking, where the record is, accounts.
public struct SessionHandover: Equatable, Sendable {
    public static let maxCharacters = 6000
    static let maxPrompts = 3
    static let mark = "[REDACTED]"
    /// Enough for the last prompts; records reach 100 MB.
    static let tailBytes = 16 * 1024 * 1024

    /// What the person asked for last, oldest first.
    public var prompts: [String] = []
    public var answer: String?
    /// What is left of the agent's to-do list.
    public var todos: [String] = []
    public var folder: String?
    public var branch: String?
    /// Names only, from the folder.
    public var changedFiles: [String] = []

    public init() {}

    // MARK: From the record

    /// Reads the end of a Claude Code transcript. Slow for a large one: not on the main thread.
    public init(transcriptPath path: String) {
        self.init()
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let start = end > UInt64(Self.tailBytes) ? end - UInt64(Self.tailBytes) : 0
        try? handle.seek(toOffset: start)
        var data = (try? handle.readToEnd()) ?? Data()
        // Begun in the middle of a line.
        if start > 0 { data = data.firstIndex(of: 0x0A).map { data[data.index(after: $0)...] } ?? Data() }
        self.init(transcriptLines: data.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }, isWhole: start == 0)
    }

    init(transcriptLines lines: [String], isWhole: Bool = true) {
        self.init()
        let items = ChatTranscript(lines: lines).items
        for item in items.reversed() {
            switch item {
            case .prompt(let text, _):
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if prompts.count < Self.maxPrompts, !text.isEmpty { prompts.insert(text, at: 0) }
            case .reply(let text):
                // The limit's own message is no answer.
                if answer == nil, ClaudeLimitDetector.hitLines(screen: text).isEmpty { answer = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            default: break
            }
            if prompts.count == Self.maxPrompts, answer != nil { break }
        }
        todos = Self.todos(lines, isWhole: isWhole)
    }

    /// `TodoWrite` gives the whole list each time; `TaskCreate` and `TaskUpdate` one entry. Its number is in the answer to the call
    /// ("Task #3 created…"); without that they count from 1, which is only known of a record read from its start.
    private static func todos(_ lines: [String], isWhole: Bool) -> [String] {
        var list: [(id: String, text: String, done: Bool)] = []
        var asked: [String: Int] = [:], created = 0
        for line in lines where line.contains("TodoWrite") || line.contains("TaskCreate") || line.contains("TaskUpdate") || line.contains("Task #") {
            guard let record = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), record["isSidechain"]?.boolValue != true,
                  let content = record["message"]?["content"]?.arrayValue else { continue }
            for call in content {
                if call["type"]?.stringValue == "tool_result" {
                    let said = call["content"]?.stringValue ?? call["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
                    if let index = call["tool_use_id"]?.stringValue.flatMap({ asked[$0] }), list.indices.contains(index),
                       let mark = said.range(of: "Task #") {
                        let number = said[mark.upperBound...].prefix(while: \.isNumber)
                        if !number.isEmpty { list[index].id = String(number) }
                    }
                    continue
                }
                guard call["type"]?.stringValue == "tool_use" else { continue }
                let input = call["input"]
                switch call["name"]?.stringValue {
                case "TodoWrite":
                    asked = [:]
                    list = (input?["todos"]?.arrayValue ?? []).enumerated().compactMap { index, entry in
                        entry["content"]?.stringValue.map { ("\(index + 1)", $0, entry["status"]?.stringValue == "completed") }
                    }
                case "TaskCreate":
                    guard let text = input?["subject"]?.stringValue else { continue }
                    created += 1
                    if let id = call["id"]?.stringValue { asked[id] = list.count }
                    list.append((isWhole ? "\(created)" : "", text, false))
                case "TaskUpdate":
                    guard let id = input?["taskId"]?.stringValue, let index = list.firstIndex(where: { $0.id == id }) else { continue }
                    if let status = input?["status"]?.stringValue { list[index].done = status == "completed" || status == "deleted" }
                    if let text = input?["subject"]?.stringValue { list[index].text = text }
                default: break
                }
            }
        }
        return list.filter { !$0.done && !$0.id.isEmpty }.map(\.text)
    }

    #if os(macOS)
    /// The branch and the names of the changed files.
    public mutating func readGit(in folder: String) {
        branch = (try? Git.currentBranch(in: folder)) ?? nil
        // `-z`: each entry is "XY name"; a rename's old name follows as an entry of its own.
        guard let status = try? Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=normal"], in: folder), status.succeeded else { return }
        var entries = status.stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }[...]
        while let entry = entries.popFirst() {
            if entry.hasPrefix("R") || entry.hasPrefix("C") { entries = entries.dropFirst() }
            changedFiles.append(String(entry.dropFirst(3)))
        }
    }
    #endif

    // MARK: The text

    /// The words around it, in the language of the app.
    public struct Words: Sendable {
        public var intro, prompts, answer, todos, place, files: String

        public init(intro: String, prompts: String, answer: String, todos: String, place: String, files: String) {
            self.intro = intro
            self.prompts = prompts
            self.answer = answer
            self.todos = todos
            self.place = place
            self.files = files
        }
    }

    /// The text for the person to look at, and how many places are masked in it.
    public func text(_ words: Words) -> (text: String, masked: Int) {
        // As long as a prompt that cmds types may be: a Japanese letter takes three bytes.
        var scale = 1.0
        while scale > 0.3 {
            let out = text(words, scale: scale)
            if out.text.count <= Self.maxCharacters, out.text.utf8.count <= ScheduleLimits.maxPromptBytes { return out }
            scale -= 0.1
        }
        return text(words, scale: 0.2)
    }

    private func text(_ words: Words, scale: Double) -> (text: String, masked: Int) {
        func size(_ limit: Int) -> Int { Int(Double(limit) * scale) }
        var out = [words.intro]
        func add(_ title: String, _ lines: [String]) {
            if !lines.isEmpty { out.append("## \(title)\n" + lines.joined(separator: "\n")) }
        }
        add(words.prompts, prompts.suffix(Self.maxPrompts).enumerated().map { "\($0 + 1). " + Self.short($1, size(1000)) })
        add(words.answer, answer.map { [Self.short($0, size(1500))] } ?? [])
        add(words.todos, todos.prefix(10).map { "- " + Self.short($0, 80) })
        add(words.place, [folder, branch].compactMap { $0 }.map { Self.short($0, 200) })
        add(words.files, changedFiles.prefix(10).map { "- " + Self.short($0, 80) } + (changedFiles.count > 10 ? ["- … \(changedFiles.count - 10)"] : []))
        let text = String(out.joined(separator: "\n\n").prefix(Self.maxCharacters))
        return (text, Self.maskedPlaces(in: text))
    }

    public static func maskedPlaces(in text: String) -> Int { text.components(separatedBy: mark).count - 1 }

    /// Masked first: cut in the middle, a key would not look like one any more. The middle goes: the end says how it came out.
    private static func short(_ text: String, _ limit: Int) -> String {
        // A key at the cut is left in halves: what lies before the cut goes too.
        let clean = text.count > 100_000 ? String(masked(String(text.prefix(100_000))).dropLast(4_000)) : masked(text)
        guard clean.count > limit else { return clean }
        let start = limit / 3
        return clean.prefix(start) + " … " + clean.suffix(limit - start - 3)
    }

    /// Keys and tokens (`ClaudeHarness.redact`), e-mail addresses, and values as in a `.env` file.
    static func masked(_ text: String) -> String {
        var out = ClaudeHarness.redact(text)
        for (pattern, with) in patterns {
            out = pattern.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: with)
        }
        return out
    }

    private static let patterns: [(NSRegularExpression, String)] = [
        // The last label begins with a letter: not `left-pad@1.3.0`. Not `git@github.com:…`, which names a server.
        (#"(?i)(?<![a-z0-9._%+\-])(?!git@)[a-z0-9._%+\-]{1,64}@(?:[a-z0-9\-]{1,63}\.){1,8}[a-z][a-z0-9\-]{1,62}(?![a-z0-9\-])"#, "[REDACTED]"),
        // `pass: 12` counts tests. After a word for a secret and `:` or `=`: the rest of the line, a pass phrase has spaces. More than `redact` takes away; what is
        // lost here, the person can write again.
        (#"(?i)((?:(?<![a-z])pass(?![a-z])(?!["'」]?\s{0,3}[:=：＝]\s{0,3}\d{1,9}(?![^\s,;/。、]))|password|passwd|passphrase|pwd|secret(?!ar))[a-z0-9_\-]{0,40}["'」]?\s{0,3}[:=：＝]\s{0,3})[^\n]+"#, "$1[REDACTED]"),
        (#"((?:パスワード|パスフレーズ|暗証番号|秘密鍵|シークレット|トークン|(?:API|アクセス)\s?キー)[」』]?\s{0,3}[:=：＝]\s{0,3})[^\n]+"#, "$1[REDACTED]"),
        (#"((?:パスワード|パスフレーズ|暗証番号|秘密鍵|シークレット|トークン|(?:API|アクセス)\s?キー)[」』]?は\s{0,3})(?!\[REDACTED\])[!-~]+"#, "$1[REDACTED]"),
        (#"(?i)((?:signature|sig)=)(?!\[REDACTED\])[^&\s"']+"#, "$1[REDACTED]"),
        (#"(?i)((?:api|access|secret|private|auth) key["'」]?[ \t]{0,3}[:=：＝][ \t]{0,3})(?!\[REDACTED\])[^\s,;]+"#, "$1[REDACTED]"),
        // A line that is `NAME=value`: to its end, a value may have spaces. `NAME=value` anywhere. `name=value` alone on its line.
        (#"(?m)^([ \t]*(?:(?:[-*>]|\d{1,3}\.)[ \t]+)?(?:export[ \t]+)?[A-Z][A-Z0-9_]+[ \t]?=[ \t]?)(?!=)[^\n]+$"#, "$1[REDACTED]"),
        (#"(?<![A-Za-z0-9_])([A-Z][A-Z0-9_]+)(\s?=\s?)(?!\[REDACTED\]|=)("(?:\\.|[^"\\]){0,4000}+"|'[^']{0,4000}+'|["']?[^\s"']+)"#, "$1$2[REDACTED]"),
        (#"(?m)^([ \t]*(?:(?:[-*>]|\d{1,3}\.)[ \t]+)?(?:export[ \t]+)?[A-Za-z_][A-Za-z0-9_.]*)(\s?=\s?)(?!\[REDACTED\]|=)("[^"\n]*"|'[^'\n]*'|[^\s"']+)[ \t]*$"#, "$1$2[REDACTED]"),
    ].map { pattern, with in
        // swiftlint:disable:next force_try
        (try! NSRegularExpression(pattern: pattern), with)
    }
}
