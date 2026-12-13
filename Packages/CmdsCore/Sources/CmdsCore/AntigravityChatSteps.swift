import Foundation
import SQLite3

/// An Antigravity (agy) conversation as chat items (#593). agy keeps each conversation in a SQLite file,
/// `~/.gemini/antigravity-cli/conversations/<conversation id>.db`, one row per step in `steps` with the step as a
/// protobuf message (`step_payload`). The fields read here were found by reading such files (agy publishes no schema):
///
/// - type 14, the person's input: field 19 › 2 is the text;
/// - type 15, the model's turn: field 20 › 1 is the reply text (20 › 3, thinking, is left out), each 20 › 7 a tool call
///   (1 its id, 2 its name, 3 its arguments as JSON);
/// - type 132, a tool's result: field 5 › 4 is the call (as above), 140 › 2 › 1 the result text; the row's `status` 7
///   (or its `error_details`) means it failed;
/// - type 17, an error the CLI hit (24 › 3 › 2); type 23, a compacted conversation (30 › 5, the summary).
///
/// Other steps (system messages to the model, newer kinds) are skipped, so a newer agy still reads.
extension ChatTranscript {
    /// One row of `steps`.
    public struct AntigravityStep: Sendable {
        public var index: Int
        public var type: Int
        public var status: Int
        public var payload: Data
        public var hasError: Bool

        public init(index: Int, type: Int, status: Int, payload: Data, hasError: Bool = false) {
            self.index = index
            self.type = type
            self.status = status
            self.payload = payload
            self.hasError = hasError
        }

        /// A step that will not change any more (done, failed, cancelled); earlier statuses are still running.
        public var isFinal: Bool { status >= 3 }
    }

    public mutating func append(antigravityStep step: AntigravityStep) {
        let message = ProtobufWire(step.payload)
        switch step.type {
        case 14:
            let text = message.message(19)?.string(2)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return }
            add(.prompt(text: text, images: 0))
        case 15:
            guard let turn = message.message(20) else { return }
            appendReply(turn.string(1) ?? turn.string(8) ?? "")
            for call in turn.messages(7) {
                guard let id = call.string(1) else { continue }
                addToolCall(Self.antigravityCall(call, id: id))
            }
        case 132:
            guard let call = message.message(5)?.message(4), let id = call.string(1) else { return }
            let text = message.message(140)?.message(2)?.string(1) ?? ""
            let failed = step.status == 7 || step.hasError
            if !hasToolCall(id) { addToolCall(Self.antigravityCall(call, id: id)) }
            // A tool still running has no result yet (the chat shows it as running).
            guard step.isFinal else { return }
            setToolResult(id: id, text: Self.result(text), failed: failed)
        case 17:
            let text = message.message(24)?.message(3)?.string(2) ?? ""
            guard !text.isEmpty else { return }
            add(.notice(text: TranscriptText.firstLine(text, maxLength: 300)))
        case 23:
            let summary = message.message(30)?.string(5) ?? ""
            add(.compacted(summary: Self.tag("summary", in: summary) ?? summary))
        default:
            return
        }
    }

    /// A tool call as the chat shows it: an MCP tool as "server · tool", its input in one line.
    static func antigravityCall(_ call: ProtobufWire, id: String) -> ToolCall {
        let name = call.string(2) ?? "tool"
        let input = (call.string(3)?.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        if name == "call_mcp_tool", let tool = input?["ToolName"] as? String {
            let server = input?["ServerName"] as? String ?? ""
            let arguments = (input?["Arguments"] as? String)?.data(using: .utf8)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            return ToolCall(id: id, name: server.isEmpty ? tool : "\(server) · \(tool)",
                            summary: summary(name: tool, input: arguments))
        }
        let keys = ["CommandLine", "Path", "AbsolutePath", "TargetFile", "Query", "query", "Url", "URL", "Prompt", "TaskId",
                    "toolSummary"]
        let value = keys.lazy.compactMap { input?[$0] as? String }.first ?? summary(name: name, input: input)
        return ToolCall(id: id, name: name, summary: TranscriptText.firstLine(value, maxLength: 200))
    }
}

/// Reads an agy conversation file as it changes: each `read()` takes the steps from the first one that was still
/// running at the last read (steps change in place while they run). The file is opened read-only and closed again.
/// Not thread-safe (hence `@unchecked Sendable`): one reader from one queue.
public final class AntigravityConversationReader: @unchecked Sendable {
    public let path: String
    /// The items of the steps read so far.
    public private(set) var transcript = ChatTranscript()
    /// The items of the steps before `openIndex`, all final.
    private var settled = ChatTranscript()
    /// The first step that was not final at the last read (or the next one to come).
    private var openIndex = 0
    private var lastStamp: (Date, Date?)?
    /// The file read (device, inode): another file at the path (agy wrote it anew) is read from the start.
    private var identity: (UInt64, UInt64)?

    public init(path: String) {
        self.path = path
    }

    /// The conversation file of `conversationID` (a UUID; nil for anything else, so no other path can be named).
    public static func path(conversationID: String, home: String = NSHomeDirectory()) -> String? {
        guard UUID(uuidString: conversationID) != nil else { return nil }
        return (home as NSString).appendingPathComponent(".gemini/antigravity-cli/conversations/\(conversationID.lowercased()).db")
    }

    /// Reads what changed; true when the items changed.
    @discardableResult
    public func read() -> Bool {
        // The database and its write-ahead log: unchanged files are not opened again.
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: path),
              let main = attributes[.modificationDate] as? Date else { return false }
        let file = ((attributes[.systemNumber] as? NSNumber)?.uint64Value ?? 0,
                    (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
        if let identity, identity != file {
            settled = ChatTranscript()
            openIndex = 0
            lastStamp = nil
        }
        identity = file
        let wal = (try? fm.attributesOfItem(atPath: path + "-wal"))?[.modificationDate] as? Date
        if let lastStamp, lastStamp.0 == main, lastStamp.1 == wal { return false }
        guard let steps = Self.steps(path: path, from: openIndex) else { return false }
        // A log that appeared while the file was read as unchanging: read again next time.
        let walAfter = (try? fm.attributesOfItem(atPath: path + "-wal"))?[.modificationDate] as? Date
        lastStamp = (wal == nil) != (walAfter == nil) ? nil : (main, wal)
        let before = transcript
        var settled = settled
        var open: Int?
        var tail = ChatTranscript()
        // A step left running when agy quit stays so for good: one followed by a later prompt counts as settled, so the
        // steps after it are not read again on every change.
        let lastPrompt = steps.last { $0.type == 14 }?.index ?? -1
        for step in steps {
            if open == nil, step.isFinal || step.index < lastPrompt {
                settled.append(antigravityStep: step)
                openIndex = step.index + 1
            } else {
                if open == nil { open = step.index; tail = settled }
                tail.append(antigravityStep: step)
            }
        }
        self.settled = settled
        transcript = open == nil ? settled : tail
        return transcript != before
    }

    /// The steps from `index` on, in order; nil when the file cannot be read.
    static func steps(path: String, from index: Int) -> [ChatTranscript.AntigravityStep]? {
        var db: OpaquePointer?
        // agy keeps the file in write-ahead-log mode. While agy has it open (its `-wal` file is there), a read-only
        // connection shares the log; when agy is not running, the read-only connection could not make the log's index,
        // so the file is opened as unchanging (`immutable`), which it is then.
        let walExists = FileManager.default.fileExists(atPath: path + "-wal")
        var components = URLComponents()
        components.scheme = "file"
        components.path = path
        components.queryItems = [URLQueryItem(name: "mode", value: "ro")] + (walExists ? [] : [URLQueryItem(name: "immutable", value: "1")])
        guard let uri = components.string,
              sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        let sql = "SELECT idx, step_type, status, step_payload, length(error_details) FROM steps WHERE idx >= ? ORDER BY idx"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(index))
        var steps: [ChatTranscript.AntigravityStep] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            // Busy or damaged: nothing this time (a part would be taken as all of it).
            guard result == SQLITE_ROW else { return nil }
            let bytes = sqlite3_column_blob(statement, 3)
            let count = Int(sqlite3_column_bytes(statement, 3))
            let payload = bytes.map { Data(bytes: $0, count: count) } ?? Data()
            steps.append(.init(index: Int(sqlite3_column_int64(statement, 0)), type: Int(sqlite3_column_int64(statement, 1)),
                               status: Int(sqlite3_column_int64(statement, 2)), payload: payload,
                               hasError: sqlite3_column_int64(statement, 4) > 0))
        }
        return steps
    }
}

/// The fields of a protobuf message, read without its schema: varints and length-delimited fields (strings, bytes,
/// nested messages); fixed-width fields are skipped. A malformed message reads as the fields before the damage.
struct ProtobufWire {
    enum Value {
        case varint(UInt64)
        case bytes(Data)
    }

    private(set) var fields: [(number: Int, value: Value)] = []

    init(_ data: Data) {
        let bytes = [UInt8](data)
        var i = 0
        func varint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while i < bytes.count, shift < 64 {
                let byte = bytes[i]
                i += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return result }
                shift += 7
            }
            return nil
        }
        while i < bytes.count {
            guard let key = varint() else { return }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = varint() else { return }
                fields.append((number, .varint(value)))
            case 1:
                guard i + 8 <= bytes.count else { return }
                i += 8
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - i) else { return }
                let end = i + Int(length)
                fields.append((number, .bytes(Data(bytes[i..<end]))))
                i = end
            case 5:
                guard i + 4 <= bytes.count else { return }
                i += 4
            default:
                return
            }
        }
    }

    func data(_ number: Int) -> Data? {
        for field in fields where field.number == number { if case .bytes(let data) = field.value { return data } }
        return nil
    }

    func string(_ number: Int) -> String? { data(number).flatMap { String(data: $0, encoding: .utf8) } }

    func message(_ number: Int) -> ProtobufWire? { data(number).map(ProtobufWire.init) }

    func messages(_ number: Int) -> [ProtobufWire] {
        fields.compactMap { field in
            guard field.number == number, case .bytes(let data) = field.value else { return nil }
            return ProtobufWire(data)
        }
    }
}
