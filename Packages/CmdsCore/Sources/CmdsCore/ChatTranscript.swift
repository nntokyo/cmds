import Darwin
import Foundation

/// A Claude Code session read from its transcript (`<config dir>/projects/*/<id>.jsonl`) as the items of a chat view
/// (#593; a Codex session: `append(codexLine:)`): the person's prompts, the agent's replies, its tool calls with their results, local commands and notes.
/// Subagents' lines (`isSidechain`), meta lines, `<system-reminder>` text (also inside tool results) and the
/// CLI's own records are left out; unknown line types are skipped, so a newer Claude Code that adds records still reads.
public struct ChatTranscript: Equatable, Sendable {
    public enum Item: Equatable, Sendable {
        /// What the person typed (`images`: pasted images, shown as a count).
        case prompt(text: String, images: Int)
        /// The agent's reply text (Markdown).
        case reply(text: String)
        /// A tool call: its name, a one-line summary of its input, and its result once it came.
        case tool(ToolCall)
        /// A local command (`/model`, `! git status`) and what it printed.
        case command(name: String, output: String)
        /// The conversation was compacted: the summary the agent continues from.
        case compacted(summary: String)
        /// The person stopped the agent (Esc).
        case interrupted
        /// Something Claude Code said by itself: a background task that finished, an API error.
        case notice(text: String)
        /// Images pasted into a prompt (#699), as their files' bytes (PNG, JPEG, GIF, WebP), after the prompt's text.
        case images([Data])
        /// The agent's thinking before a reply or a tool call (#700), shown folded.
        case thinking(text: String)
    }

    /// Largest image kept (bytes, decoded), and all images of a transcript together; past that a prompt says how many
    /// images it had, as before.
    public static let imageLimit = 8 << 20, imageBudget = 64 << 20
    private var imageBytes = 0

    public struct ToolCall: Equatable, Sendable {
        public var id: String
        public var name: String
        /// The input in one line (a command, a file path, a pattern), "" when there is nothing short to show.
        public var summary: String
        /// nil until the result is in the transcript.
        public var result: String?
        public var failed = false
        /// The file change an Edit, MultiEdit or Write makes (#697), nil for other tools.
        public var diff: EditDiff?

        public init(id: String, name: String, summary: String, result: String? = nil, failed: Bool = false, diff: EditDiff? = nil) {
            self.id = id
            self.name = name
            self.summary = summary
            self.result = result
            self.failed = failed
            self.diff = diff
        }
    }

    /// Longest tool result (and local command output) kept per item: a chat view shows results folded. A longer one
    /// keeps its start and its end with a line saying how much is left out between them (`OutputCut`, #1028).
    public static let resultLimit = 8_000

    public private(set) var items: [Item] = []
    /// When each item was written (#701), nil when its line has no time; as many as `items`.
    public private(set) var times: [Date?] = []
    /// The time of the line being read.
    private var lineTime: Date?
    /// Goes up with every change of `items` (cheaper to compare than the items).
    public private(set) var revision = 0
    /// Index in `items` of each tool call by its id, to put its result there.
    private var toolIndex: [String: Int] = [:]
    /// Results whose call is not in the transcript yet.
    private var earlyResults: [String: (text: String, failed: Bool)] = [:]
    /// The last local command, while its output may still follow (a compact summary may come in between).
    private var openCommand: Int?
    /// The running turn as the transcript tells it (#1028, the chat view's working badge). A turn begins with the
    /// first line after the last one ended: a prompt, a command, a notification, or the agent's own line when the
    /// transcript was read from the middle of a turn. It ends with Claude Code's `turn_duration` line, Codex's
    /// `task_complete`, an interruption, or the output of the command that began it (`/model`, `! ls`, `/compact`).
    public private(set) var inTurn = false
    /// When the running turn began; nil at rest, or when its first line was not read.
    public private(set) var turnStart: Date?
    /// The transcript marks the ends of turns (it had a `turn_duration` or `task_complete` line): `turnStart` is then
    /// the running turn's own, else it may be an earlier turn's that never got its end.
    public private(set) var marksTurnEnds = false
    /// The newest prompt the person sent at rest (not one queued while the agent worked), until its turn ends.
    public private(set) var lastPromptTime: Date?
    /// The command item that began the turn: its output ends it.
    private var turnStartCommand: Int?
    /// While a queued prompt (typed during a turn) is added.
    private var addingQueued = false
    var seen: Set<String> = []
    /// The message just read from Codex's newer form: the same one right after it in the older form is its copy (`CodexChatLines`).
    var codexEcho: Item?

    public init() {}

    public init(lines: some Sequence<some StringProtocol>) {
        for line in lines { append(line: Data(line.utf8)) }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.items == rhs.items }

    /// Adds one JSONL line; lines that are not chat items (or not JSON) are ignored.
    public mutating func append(line: some DataProtocol) {
        let data = line as? Data ?? Data(line)
        guard let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = entry["type"] as? String,
              entry["isSidechain"] as? Bool != true, entry["isMeta"] as? Bool != true else { return }
        if type == "system" {
            // Claude Code's note that a turn ended.
            if entry["subtype"] as? String == "turn_duration" { endTurn(marked: true) }
            return
        }
        let queued = type == "attachment" ? Self.queuedPrompt(entry) : nil
        let notification = type == "attachment" && queued == nil
            && (entry["attachment"] as? [String: Any])?["type"] as? String == "queued_command"
        guard queued != nil || notification || type == "user" || type == "assistant" else { return }
        lineTime = (entry["timestamp"] as? String).flatMap(Self.time)
        // The same line can be written again: its uuid counts once.
        if let uuid = entry["uuid"] as? String {
            guard seen.insert(uuid).inserted else { return }
        }
        if notification {
            // Given to the agent (a background task finished, a message from another session): at rest it begins a
            // turn; it is not a chat item.
            sawTurnLine(begins: true)
            return
        }
        if let queued {
            // Typed while Claude Code worked: written only as a queued command, never also as a user line (#1028).
            addingQueued = true
            appendUser(queued)
            addingQueued = false
            return
        }
        guard let message = entry["message"] as? [String: Any] else { return }
        if type == "assistant" {
            if entry["isApiErrorMessage"] as? Bool == true {
                let text = Self.texts(message["content"]).joined(separator: "\n")
                if !text.isEmpty { add(.notice(text: text)) }
                return
            }
            appendAssistant(message["content"])
        } else if entry["isCompactSummary"] as? Bool == true {
            add(.compacted(summary: Self.visible(Self.texts(message["content"]).joined(separator: "\n"))))
        } else {
            appendUser(message["content"])
        }
    }

    mutating func add(_ item: Item) {
        switch item {
        case .command: openCommand = items.count
        case .compacted, .notice: break
        default: openCommand = nil
        }
        switch item {
        case .prompt:
            sawTurnLine(begins: true)
            if !addingQueued, lineTime != nil { lastPromptTime = lineTime }
        case .notice, .images:
            sawTurnLine(begins: true)
        case .command:
            if !inTurn { turnStartCommand = items.count }
            sawTurnLine(begins: true)
        case .compacted:
            // A `/compact` that began the turn is done once its summary is in (a compaction during a turn is not).
            if turnStartCommand != nil { endTurn() }
        case .interrupted:
            endTurn()
        case .reply, .tool, .thinking:
            sawTurnLine(begins: false)
        }
        items.append(item)
        times.append(lineTime)
        revision += 1
    }

    /// A line of a turn, at `lineTime`. At rest it begins one: from its time when it is a turn's first line (a prompt,
    /// a command, a notification), with no known start when it is the agent's (read from the middle of a turn).
    /// Inside a turn it changes nothing (a message queued meanwhile is part of the turn).
    mutating func sawTurnLine(begins: Bool, at time: Date? = nil) {
        guard !inTurn else { return }
        inTurn = true
        turnStart = begins ? time ?? lineTime : nil
    }

    /// `marked`: the transcript's own note that the turn ended (`turn_duration`, `task_complete`).
    mutating func endTurn(marked: Bool = false) {
        inTurn = false
        turnStart = nil
        turnStartCommand = nil
        lastPromptTime = nil
        if marked { marksTurnEnds = true }
    }

    /// A transcript's ISO 8601 time, with or without fractions of a second.
    static func time(_ text: String) -> Date? {
        fractional.date(from: text) ?? whole.date(from: text)
    }

    // ISO8601DateFormatter is thread-safe.
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let whole = ISO8601DateFormatter()

    mutating func replace(at index: Int, with item: Item) {
        items[index] = item
        revision += 1
    }

    private mutating func appendAssistant(_ content: Any?) {
        if let text = content as? String {
            appendReply(text)
            return
        }
        for block in content as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text":
                appendReply(block["text"] as? String ?? "")
            case "tool_use":
                guard let id = block["id"] as? String else { continue }
                let name = block["name"] as? String ?? "tool"
                let input = block["input"] as? [String: Any]
                addToolCall(ToolCall(id: id, name: name, summary: Self.summary(name: name, input: input),
                                     diff: EditDiff.from(tool: name, input: input)))
            case "thinking":
                // Empty when Claude Code keeps only its signature (redacted or summarised away).
                let text = (block["thinking"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { add(.thinking(text: TranscriptText.truncate(text, Self.resultLimit))) }
            default:
                continue  // redacted thinking, server tools' blocks
            }
        }
    }

    /// Adds a tool call (once per id), with its result when that came first.
    mutating func addToolCall(_ call: ToolCall) {
        guard toolIndex[call.id] == nil else { return }
        var call = call
        if let early = earlyResults.removeValue(forKey: call.id) {
            call.result = early.text
            call.failed = early.failed
        }
        toolIndex[call.id] = items.count
        add(.tool(call))
    }

    func hasToolCall(_ id: String) -> Bool { toolIndex[id] != nil }

    /// Puts a result on its call, or keeps it for a call still to come.
    mutating func setToolResult(id: String, text: String, failed: Bool) {
        // Esc during a tool call ends the turn there (no `turn_duration` follows).
        if text.hasPrefix("[Request interrupted by user") { endTurn() }
        guard let index = toolIndex[id], case .tool(var call) = items[index] else {
            earlyResults[id] = (text, failed)
            return
        }
        call.result = text
        call.failed = failed
        replace(at: index, with: .tool(call))
    }

    mutating func appendReply(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        add(.reply(text: trimmed))
    }

    /// The prompt of a message the person typed while Claude Code worked (an `attachment` of type `queued_command`
    /// from a human, in prompt mode), as a user line's content: text, or blocks with pasted images. Nil for other
    /// attachments (task notifications, messages from other sessions).
    static func queuedPrompt(_ entry: [String: Any]) -> Any? {
        guard let attachment = entry["attachment"] as? [String: Any],
              attachment["type"] as? String == "queued_command",
              (attachment["origin"] as? [String: Any])?["kind"] as? String == "human",
              (attachment["commandMode"] as? String ?? "prompt") == "prompt" else { return nil }
        if let text = attachment["prompt"] as? String { return unwrappingPastes(text) }
        guard let blocks = attachment["prompt"] as? [[String: Any]] else { return nil }
        return blocks.map { block in
            guard block["type"] as? String == "text", let text = block["text"] as? String else { return block }
            var block = block
            block["text"] = unwrappingPastes(text)
            return block
        }
    }

    /// Pasted text in a queued prompt comes wrapped in `<pasted_content id="1">…</pasted_content id="1">`, which a
    /// user line does not have: the text alone.
    static func unwrappingPastes(_ text: String) -> String {
        text.replacingOccurrences(of: #"</?pasted_content id="\d+">"#, with: "", options: .regularExpression)
    }

    private mutating func appendUser(_ content: Any?) {
        if let text = content as? String {
            appendPrompt([text], images: 0)
            return
        }
        guard let blocks = content as? [[String: Any]] else { return }
        var texts: [String] = []
        var images = 0
        var pictures: [Data] = []
        for block in blocks {
            switch block["type"] as? String {
            case "tool_result":
                guard let id = block["tool_use_id"] as? String else { continue }
                let text = OutputCut.keepingEnds(Self.visible(Self.texts(block["content"]).joined(separator: "\n")),
                                                 Self.resultLimit)
                setToolResult(id: id, text: text, failed: block["is_error"] as? Bool == true)
            case "text":
                texts.append(block["text"] as? String ?? "")
            case "image":
                if let data = picture(block) { pictures.append(data) } else { images += 1 }
            default:
                continue
            }
        }
        if !texts.isEmpty || images > 0 { appendPrompt(texts, images: images) }
        if !pictures.isEmpty { add(.images(pictures)) }
    }

    /// An image block's bytes (`source` base64 of an image type), within the limits; nil to count it instead.
    private mutating func picture(_ block: [String: Any]) -> Data? {
        guard let source = block["source"] as? [String: Any], source["type"] as? String == "base64",
              let media = source["media_type"] as? String,
              ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(media),
              let base64 = source["data"] as? String, base64.utf8.count / 4 * 3 <= Self.imageLimit,
              let data = Data(base64Encoded: base64), imageBytes + data.count <= Self.imageBudget else { return nil }
        imageBytes += data.count
        return data
    }

    /// A user line's text blocks: reminders go first (they may quote anything), then the rest is told apart by how
    /// it starts, so a prompt that only mentions a marker stays a prompt.
    private mutating func appendPrompt(_ blocks: [String], images: Int) {
        let text = blocks.map(Self.visible).filter { !$0.isEmpty }.joined(separator: "\n")
        if text.hasPrefix("[Request interrupted by user") {
            add(.interrupted)
            return
        }
        if text.hasPrefix("<command-"), let name = Self.tag("command-name", in: text) {
            let args = Self.tag("command-args", in: text) ?? ""
            add(.command(name: args.isEmpty ? name : "\(name) \(args)", output: ""))
            return
        }
        if text.hasPrefix("<bash-input>"), let command = Self.tag("bash-input", in: text) {
            add(.command(name: "! " + command, output: ""))
            return
        }
        if text.hasPrefix("<task-notification>"), let notification = Self.tag("task-notification", in: text) {
            let summary = Self.tag("summary", in: notification) ?? Self.removingTags(notification)
            add(.notice(text: TranscriptText.firstLine(summary, maxLength: 200)))
            return
        }
        let outputTags = ["local-command-stdout", "local-command-stderr", "bash-stdout", "bash-stderr"]
        if outputTags.contains(where: { text.hasPrefix("<\($0)>") }) {
            let output = outputTags.compactMap { Self.tag($0, in: text) }.filter { !$0.isEmpty }.joined(separator: "\n")
            if let index = openCommand, case .command(let name, let previous) = items[index], !output.isEmpty {
                // Bounded as tool results are (`! cat` of a big file); output that comes in parts is cut once joined.
                let joined = previous.isEmpty ? output : previous + "\n" + output
                replace(at: index, with: .command(name: name, output: OutputCut.keepingEnds(joined, Self.resultLimit)))
            }
            // A command that printed its result ran at rest (`/model`, `! ls`, `/compact` once done): no turn.
            if let index = openCommand, index == turnStartCommand { endTurn() }
            return
        }
        guard !text.isEmpty || images > 0 else { return }
        add(.prompt(text: text, images: images))
    }

    // MARK: Helpers

    /// The text of a content value: a string, or the `text` of its blocks (images become "[image]").
    static func texts(_ content: Any?) -> [String] {
        if let text = content as? String { return [text] }
        return (content as? [[String: Any]] ?? []).compactMap { block in
            switch block["type"] as? String {
            case "text": block["text"] as? String
            case "image": "[image]"
            default: nil
            }
        }
    }

    /// `text` without its `<system-reminder>` parts, trimmed.
    static func visible(_ text: String) -> String {
        removingTag("system-reminder", from: text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A tool's input in one line: the field that says what it does, else the first short string.
    static func summary(name: String, input: [String: Any]?) -> String {
        guard let input else { return "" }
        let keys = ["command", "file_path", "notebook_path", "path", "pattern", "url", "query", "description", "prompt"]
        let value = keys.lazy.compactMap { input[$0] as? String }.first
            ?? input.keys.sorted().lazy.compactMap { input[$0] as? String }.first ?? ""
        return TranscriptText.firstLine(value, maxLength: 200)
    }

    /// The text between `<name>` and `</name>`, trimmed; nil when the tag is not there.
    static func tag(_ name: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(name)>"),
              let end = text.range(of: "</\(name)>", range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func removingTag(_ name: String, from text: String) -> String {
        var text = text
        while let start = text.range(of: "<\(name)>"),
              let end = text.range(of: "</\(name)>", range: start.upperBound..<text.endIndex) {
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        // An opening tag without its end (cut off): everything after it is hidden too.
        if let start = text.range(of: "<\(name)>") { text.removeSubrange(start.lowerBound...) }
        return text
    }

    /// `text` without any `<tag>` or `</tag>` markup, its spaces collapsed.
    static func removingTags(_ text: String) -> String {
        text.replacingOccurrences(of: "</?[A-Za-z][A-Za-z0-9_-]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Reads a transcript file as it grows: each `read()` adds the lines written since the last one (a line still being
/// written waits for its newline), in chunks so a large file does not sit in memory twice. A file replaced by another
/// (a new inode, or a shorter file) is read again from the start; a read that fails keeps what was read.
/// Not thread-safe (hence `@unchecked Sendable`): use one reader from one queue, off the main thread for large files.
public final class ChatTranscriptReader: @unchecked Sendable {
    public let path: String
    public private(set) var transcript = ChatTranscript()
    /// Bytes read per step.
    static let chunkSize = 4 << 20
    private var offset: UInt64 = 0
    private var pending = Data()
    private var identity: (device: UInt64, inode: UInt64)?

    /// Whose file it is: a Claude Code transcript, a Codex rollout file (`ChatTranscript.append(codexLine:)`) or an
    /// Antigravity conversation database (`AntigravityConversationReader`).
    public enum Format: Sendable {
        case claude
        case codex
        case antigravity
    }

    public let format: Format
    private let antigravity: AntigravityConversationReader?

    public init(path: String, format: Format = .claude) {
        self.path = path
        self.format = format
        antigravity = format == .antigravity ? AntigravityConversationReader(path: path) : nil
    }

    /// The `type` of the records a chat shows, compact as Claude Code writes them and with a space after the colon.
    private static let chatTypes = ["user", "assistant", "queued_command"].flatMap { type in
        [Data(#""type":"\#(type)""#.utf8), Data(#""type": "\#(type)""#.utf8)]
    }

    /// Whether a line can be a chat item: other records (request copies of many megabytes, attachments) are skipped
    /// without being parsed. A line that only mentions the type is parsed and then skipped as before.
    static func mayBeChat(_ line: Data) -> Bool {
        chatTypes.contains { line.range(of: $0) != nil }
    }

    /// The Codex events a chat shows (`append(codexLine:)`): everything else, such as request copies, is skipped
    /// unparsed.
    private static let codexEvents = [Data(#""item_completed""#.utf8), Data(#""turn_aborted""#.utf8),
                                      Data(#""task_started""#.utf8), Data(#""task_complete""#.utf8),
                                      Data(#""user_message""#.utf8), Data(#""agent_message""#.utf8)]

    static func mayBeCodexChat(_ line: Data) -> Bool {
        codexEvents.contains { line.range(of: $0) != nil }
    }

    /// Reads what was added; true when the items changed.
    @discardableResult
    public func read() -> Bool {
        if let antigravity {
            let changed = antigravity.read()
            if changed { transcript = antigravity.transcript }
            return changed
        }
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return false }
        let current = (device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino))
        let size = UInt64(info.st_size)
        if let identity, identity != current || size < offset {
            transcript = ChatTranscript()
            offset = 0
            pending = Data()
        }
        identity = current
        guard size > offset, (try? handle.seek(toOffset: offset)) != nil else { return false }
        let before = transcript.revision
        while offset < size {
            guard let chunk = try? handle.read(upToCount: Self.chunkSize), !chunk.isEmpty else { break }
            offset += UInt64(chunk.count)
            // Only the new bytes are searched for the last newline.
            guard let lastInChunk = chunk.lastIndex(of: 0x0A) else {
                pending.append(chunk)
                continue
            }
            var lines = pending
            lines.append(chunk[chunk.startIndex..<lastInChunk])
            pending = Data(chunk[chunk.index(after: lastInChunk)...])
            autoreleasepool {
                for line in lines.split(separator: 0x0A, omittingEmptySubsequences: true) {
                    switch format {
                    case .claude where Self.mayBeChat(line): transcript.append(line: line)
                    case .codex where Self.mayBeCodexChat(line): transcript.append(codexLine: line)
                    default: continue
                    }
                }
            }
        }
        return transcript.revision != before
    }
}
