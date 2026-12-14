import Foundation
import SQLite3
import XCTest
@testable import CmdsCore

/// Steps written as agy writes them (the fields `AntigravityChatSteps.swift` reads).
private enum PB {
    static func varint(_ value: UInt64) -> Data {
        var value = value
        var out = Data()
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            out.append(byte)
        } while value != 0
        return out
    }

    static func field(_ number: Int, _ bytes: Data) -> Data { varint(UInt64(number << 3 | 2)) + varint(UInt64(bytes.count)) + bytes }
    static func field(_ number: Int, _ text: String) -> Data { field(number, Data(text.utf8)) }
    static func int(_ number: Int, _ value: UInt64) -> Data { varint(UInt64(number << 3)) + varint(value) }

    static func prompt(_ text: String) -> Data { int(1, 14) + field(19, field(2, text) + field(3, field(1, text))) }
    static func call(_ id: String, _ name: String, _ json: String) -> Data { field(1, id) + field(2, name) + field(3, json) }
    static func turn(reply: String?, thinking: String = "", calls: [Data] = []) -> Data {
        var inner = field(3, thinking) + field(6, "x")
        if let reply { inner += field(1, reply) + field(8, reply) }
        for call in calls { inner += field(7, call) }
        return int(1, 15) + field(20, inner)
    }
    static func result(_ call: Data, _ text: String) -> Data {
        int(1, 132) + field(5, field(4, call) + field(12, "trajectory")) + field(140, field(2, field(1, text)))
    }
}

final class AntigravityChatStepsTests: XCTestCase {
    private func step(_ index: Int, _ type: Int, _ payload: Data, status: Int = 3, error: Bool = false) -> ChatTranscript.AntigravityStep {
        .init(index: index, type: type, status: status, payload: payload, hasError: error)
    }

    func testStepsAsChatItems() {
        let ls = PB.call("call_1", "run_command", #"{"CommandLine":"ls -la","toolSummary":"List files"}"#)
        let mcp = PB.call("call_2", "call_mcp_tool", #"{"ToolName":"skill","ServerName":"cmds","Arguments":"{\"name\":\"issue-tracking\"}"}"#)
        var transcript = ChatTranscript()
        for s in [step(0, 14, PB.prompt("ファイルを見て")),
                  step(1, 15, PB.turn(reply: nil, thinking: "Looking around.", calls: [ls, mcp])),
                  step(2, 132, PB.result(ls, "Command exited with code 0.\n\nCommand output:\na.txt")),
                  step(3, 132, PB.result(mcp, "denied"), status: 7, error: true),
                  step(4, 101, PB.field(114, PB.field(1, "[Message] system"))),
                  step(5, 15, PB.turn(reply: "**a.txt** があります。")),
                  step(6, 17, PB.field(24, PB.field(3, PB.field(2, "API error (attempt 1): request failed")))),
                  step(7, 23, PB.field(30, PB.field(5, "<summary>\nEarlier work\n</summary>")))] {
            transcript.append(antigravityStep: s)
        }
        XCTAssertEqual(transcript.items, [
            .prompt(text: "ファイルを見て", images: 0),
            .tool(.init(id: "call_1", name: "run_command", summary: "ls -la",
                        result: "Command exited with code 0.\n\nCommand output:\na.txt")),
            .tool(.init(id: "call_2", name: "cmds · skill", summary: "issue-tracking", result: "denied", failed: true)),
            .reply(text: "**a.txt** があります。"),
            .notice(text: "API error (attempt 1): request failed"),
            .compacted(summary: "Earlier work"),
        ])
    }

    func testResultBeforeItsCallAndMalformedPayloads() {
        let call = PB.call("call_9", "read_file", #"{"Path":"/tmp/x"}"#)
        var transcript = ChatTranscript()
        transcript.append(antigravityStep: step(0, 132, PB.result(call, "1: hi")))
        transcript.append(antigravityStep: step(1, 15, PB.turn(reply: nil, calls: [call])))
        XCTAssertEqual(transcript.items, [.tool(.init(id: "call_9", name: "read_file", summary: "/tmp/x", result: "1: hi"))])
        // Cut or garbage payloads add nothing and do not crash.
        for junk in [Data([0x0A, 0xFF]), Data([0xFF, 0xFF, 0xFF]), PB.prompt("x").prefix(5), Data()] {
            transcript.append(antigravityStep: step(2, 14, junk))
            transcript.append(antigravityStep: step(3, 15, junk))
            transcript.append(antigravityStep: step(4, 132, junk))
        }
        XCTAssertEqual(transcript.items.count, 1)
    }

    func testConversationPathOnlyForIDs() {
        XCTAssertEqual(AntigravityConversationReader.path(conversationID: "1BF65F3D-C1A7-4404-A943-6EF99095669C", home: "/h"),
                       "/h/.gemini/antigravity-cli/conversations/1bf65f3d-c1a7-4404-a943-6ef99095669c.db")
        XCTAssertNil(AntigravityConversationReader.path(conversationID: "../../etc/passwd", home: "/h"))
    }

    /// A database as agy keeps it: steps that run are rewritten in place, so they are read again until final.
    func testReaderFollowsStepsThatChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("c.db").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func exec(_ sql: String) { XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, sql) }
        exec("PRAGMA journal_mode=WAL")
        exec("CREATE TABLE steps (idx integer PRIMARY KEY, step_type integer NOT NULL DEFAULT 0, status integer NOT NULL DEFAULT 0, step_payload blob, error_details blob)")
        func put(_ index: Int, _ type: Int, _ status: Int, _ payload: Data) {
            var statement: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO steps (idx, step_type, status, step_payload) VALUES (?, ?, ?, ?)", -1, &statement, nil)
            sqlite3_bind_int64(statement, 1, Int64(index))
            sqlite3_bind_int64(statement, 2, Int64(type))
            sqlite3_bind_int64(statement, 3, Int64(status))
            _ = payload.withUnsafeBytes { sqlite3_bind_blob(statement, 4, $0.baseAddress, Int32(payload.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_finalize(statement)
        }
        let reader = AntigravityConversationReader(path: path)
        put(0, 14, 3, PB.prompt("hi"))
        let call = PB.call("c1", "run_command", #"{"CommandLine":"sleep 1"}"#)
        put(1, 15, 3, PB.turn(reply: nil, calls: [call]))
        put(2, 132, 1, PB.result(call, ""))  // running
        XCTAssertTrue(reader.read())
        XCTAssertEqual(reader.transcript.items.count, 2)
        guard case .tool(let running) = reader.transcript.items[1] else { return XCTFail() }
        XCTAssertNil(running.result, "a running tool has no result yet")
        // The step finishes in place and a reply follows.
        put(2, 132, 3, PB.result(call, "done"))
        put(3, 15, 3, PB.turn(reply: "Finished."))
        Thread.sleep(forTimeInterval: 0.01)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: path + "-wal")
        XCTAssertTrue(reader.read())
        XCTAssertEqual(reader.transcript.items, [
            .prompt(text: "hi", images: 0),
            .tool(.init(id: "c1", name: "run_command", summary: "sleep 1", result: "done")),
            .reply(text: "Finished."),
        ])
        XCTAssertFalse(reader.read(), "unchanged files are not read again")
    }

    /// Optional: a copy of a real conversation (AGY_CHAT_DB=path) reads without trouble.
    func testRealConversationCopy() throws {
        guard let path = ProcessInfo.processInfo.environment["AGY_CHAT_DB"] else { throw XCTSkip("AGY_CHAT_DB not set") }
        let reader = AntigravityConversationReader(path: path)
        XCTAssertTrue(reader.read())
        let items = reader.transcript.items
        var counts: [String: Int] = [:]
        for item in items {
            let key: String = switch item {
            case .prompt: "prompt"
            case .reply: "reply"
            case .tool(let call): call.result == nil ? "tool-open" : (call.failed ? "tool-failed" : "tool")
            case .command: "command"
            case .compacted: "compacted"
            case .interrupted: "interrupted"
            case .notice: "notice"
            case .images: "images"
            case .thinking: "thinking"
            }
            counts[key, default: 0] += 1
        }
        print("AGY_CHAT_DB items:", items.count, counts.sorted { $0.key < $1.key })
    }
}
