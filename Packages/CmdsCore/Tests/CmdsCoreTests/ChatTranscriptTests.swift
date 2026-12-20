import Foundation
import XCTest
@testable import CmdsCore

/// A Claude Code transcript read as chat items (#593).
final class ChatTranscriptTests: XCTestCase {
    private func user(_ content: String, uuid: String = UUID().uuidString, extra: String = "") -> String {
        #"{"type":"user","uuid":"\#(uuid)"\#(extra),"message":{"role":"user","content":\#(content)}}"#
    }
    private func assistant(_ blocks: String, uuid: String = UUID().uuidString) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","message":{"role":"assistant","content":[\#(blocks)]}}"#
    }

    func testPromptReplyAndToolCall() {
        let transcript = ChatTranscript(lines: [
            #"{"type":"session-owner","pid":1}"#,
            user(#""fix the tests""#),
            assistant(#"{"type":"thinking","thinking":"hmm"}"#),
            assistant(#"{"type":"text","text":"Running them.\n"}"#),
            assistant(#"{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"swift test\nmore","description":"Run"}}"#),
            user(#"[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"1 failure"}],"is_error":true}]"#),
            assistant(#"{"type":"text","text":"Fixed."}"#),
        ])
        XCTAssertEqual(transcript.items, [
            .prompt(text: "fix the tests", images: 0),
            .thinking(text: "hmm"),
            .reply(text: "Running them."),
            .tool(.init(id: "t1", name: "Bash", summary: "swift test", result: "1 failure", failed: true)),
            .reply(text: "Fixed."),
        ])
    }

    /// The running turn (#1028, the working badge): begun by the first prompt, notification or command after the last
    /// turn ended (`turn_duration`, an interruption, the command's own output); a message queued meanwhile is part of it.
    func testTurnStart() {
        func time(_ second: Int) -> String { String(format: "2026-12-19T10:%02d:%02d.000Z", second / 60, second % 60) }
        func at(_ second: Int) -> Date { ChatTranscript.time(time(second))! }
        func stamped(_ line: String, _ second: Int) -> String {
            line.replacingOccurrences(of: #"{"type":"#, with: #"{"timestamp":"\#(time(second))","type":"#)
        }
        func queued(_ prompt: String, kind: String, uuid: String = UUID().uuidString) -> String {
            #"{"type":"attachment","uuid":"\#(uuid)","attachment":{"type":"queued_command","prompt":"\#(prompt)","commandMode":"prompt","origin":{"kind":"\#(kind)"}}}"#
        }
        let ended = #"{"type":"system","subtype":"turn_duration","durationMs":1000,"uuid":"\#(UUID().uuidString)"}"#
        var transcript = ChatTranscript()
        func add(_ line: String, _ second: Int) { transcript.append(line: Data(stamped(line, second).utf8)) }

        add(user(#""start""#), 0)
        add(assistant(#"{"type":"text","text":"Working."}"#), 5)
        XCTAssertEqual(transcript.turnStart, at(0))
        XCTAssertFalse(transcript.marksTurnEnds)
        // Typed during the turn: a prompt in the chat, not the turn's start nor the newest prompt sent at rest.
        add(queued("also check the docs", kind: "human"), 300)
        XCTAssertEqual(transcript.turnStart, at(0))
        XCTAssertEqual(transcript.lastPromptTime, at(0))
        XCTAssertEqual(transcript.items.count, 3)
        // A mid-turn user line (a follow-up) does not move it either.
        add(user(#""and the tests""#), 320)
        XCTAssertEqual(transcript.turnStart, at(0))
        add(ended, 400)
        XCTAssertFalse(transcript.inTurn)
        XCTAssertNil(transcript.turnStart)
        XCTAssertNil(transcript.lastPromptTime)
        XCTAssertTrue(transcript.marksTurnEnds)
        // A background task's notification begins the next turn (no chat item); written again, it counts once.
        let note = queued("<task-notification>done</task-notification>", kind: "task-notification", uuid: "n1")
        add(note, 900)
        XCTAssertEqual(transcript.turnStart, at(900))
        add(ended, 960)
        add(note, 970)
        XCTAssertNil(transcript.turnStart)
        // A command that prints its result ran at rest.
        add(user(#""<command-name>/model</command-name>""#), 1000)
        XCTAssertEqual(transcript.turnStart, at(1000))
        add(user(#""<local-command-stdout>Set model to Opus</local-command-stdout>""#), 1001)
        XCTAssertFalse(transcript.inTurn)
        // `/compact` is done once its summary is in.
        add(user(#""<command-name>/compact</command-name>""#), 1100)
        XCTAssertEqual(transcript.turnStart, at(1100))
        add(user(#""Summary of the conversation""#, extra: #","isCompactSummary":true"#), 1150)
        XCTAssertFalse(transcript.inTurn)
        // An interruption ends the turn even without `turn_duration`; so does Esc during a tool call.
        add(user(#""next""#), 1200)
        XCTAssertEqual(transcript.turnStart, at(1200))
        add(user(#""[Request interrupted by user]""#), 1250)
        XCTAssertNil(transcript.turnStart)
        add(user(#""again""#), 1300)
        add(assistant(#"{"type":"tool_use","id":"t9","name":"Bash","input":{"command":"sleep 100"}}"#), 1301)
        XCTAssertEqual(transcript.turnStart, at(1300))
        add(user(#"[{"type":"tool_result","tool_use_id":"t9","content":"[Request interrupted by user for tool use]","is_error":true}]"#), 1310)
        XCTAssertFalse(transcript.inTurn)
    }

    /// Read from the middle of a turn (the agent's line first): in a turn with no known start; a message queued then
    /// does not become its start.
    func testTurnReadFromItsMiddle() {
        var transcript = ChatTranscript()
        let reply = #"{"timestamp":"2026-12-19T10:03:20.000Z","type":"assistant","uuid":"a1","message":{"role":"assistant","content":[{"type":"text","text":"Still going."}]}}"#
        let queued = #"{"timestamp":"2026-12-19T10:05:00.000Z","type":"attachment","uuid":"q1","attachment":{"type":"queued_command","prompt":"and this","commandMode":"prompt","origin":{"kind":"human"}}}"#
        transcript.append(line: Data(reply.utf8))
        XCTAssertTrue(transcript.inTurn)
        XCTAssertNil(transcript.turnStart)
        transcript.append(line: Data(queued.utf8))
        XCTAssertNil(transcript.turnStart)
        XCTAssertNil(transcript.lastPromptTime)
    }

    /// Codex: `task_started` begins a turn at its time, `task_complete` ends it.
    func testCodexTurn() {
        var transcript = ChatTranscript()
        transcript.append(codexLine: Data(#"{"timestamp":"2026-12-19T09:32:03.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}"#.utf8))
        XCTAssertEqual(transcript.turnStart, ChatTranscript.time("2026-12-19T09:32:03.000Z"))
        transcript.append(codexLine: Data(#"{"timestamp":"2026-12-19T09:32:15.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1"}}"#.utf8))
        XCTAssertFalse(transcript.inTurn)
        XCTAssertTrue(transcript.marksTurnEnds)
    }

    /// A message typed while Claude Code works is written as a queued command, not a user line: shown as a prompt;
    /// task notifications and messages from other sessions are not (#1028).
    func testQueuedPrompts() {
        func queued(_ prompt: String, kind: String = "human", mode: String = "prompt") -> String {
            #"{"type":"attachment","uuid":"\#(UUID().uuidString)","attachment":{"type":"queued_command","prompt":"\#(prompt)","commandMode":"\#(mode)","origin":{"kind":"\#(kind)"}}}"#
        }
        let lines = [
            user(#""start""#),
            assistant(#"{"type":"text","text":"Working."}"#),
            queued("also check the docs"),
            queued("<task-notification>done</task-notification>", kind: "task-notification", mode: "task-notification"),
            queued("from another session", kind: "peer"),
            assistant(#"{"type":"text","text":"Checked."}"#),
        ]
        XCTAssertEqual(ChatTranscript(lines: lines).items, [
            .prompt(text: "start", images: 0),
            .reply(text: "Working."),
            .prompt(text: "also check the docs", images: 0),
            .reply(text: "Checked."),
        ])
        // Claude Code never writes it again as a user line: the same text typed later is another message.
        XCTAssertEqual(ChatTranscript(lines: [queued("again"), user(#""again""#)]).items,
                       [.prompt(text: "again", images: 0), .prompt(text: "again", images: 0)])
        // Pasted text without its wrapper; a pasted image as blocks.
        XCTAssertEqual(ChatTranscript(lines: [queued(#"see <pasted_content id=\"1\">log line</pasted_content id=\"1\">"#)]).items,
                       [.prompt(text: "see log line", images: 0)])
        let withImage = #"{"type":"attachment","uuid":"q1","attachment":{"type":"queued_command","commandMode":"prompt","origin":{"kind":"human"},"prompt":[{"type":"text","text":"this screen"},{"type":"image","source":{"type":"base64","media_type":"image/bmp","data":"AA=="}}]}}"#
        XCTAssertEqual(ChatTranscript(lines: [withImage]).items, [.prompt(text: "this screen", images: 1)])
        XCTAssertTrue(lines.allSatisfy { ChatTranscriptReader.mayBeChat(Data($0.utf8)) })
    }

    func testCommandsNotesAndSkippedLines() {
        let transcript = ChatTranscript(lines: [
            user(#""<command-name>/model</command-name>\n<command-args>opus</command-args>""#),
            user(#""<local-command-stdout>Set model to Opus</local-command-stdout>""#),
            user(#""Caveat: local commands""#, extra: #","isMeta":true"#),
            user(#""sub task""#, extra: #","isSidechain":true"#),
            user(#""Summary of the earlier part""#, extra: #","isCompactSummary":true"#),
            user(#"[{"type":"text","text":"look <system-reminder>secret</system-reminder>"},{"type":"image","source":{}}]"#),
            user(#"[{"type":"text","text":"[Request interrupted by user]"}]"#),
            user(#""<bash-input>git status</bash-input>""#),
            user(#""<bash-stdout>clean</bash-stdout><bash-stderr></bash-stderr>""#),
            user(#""<task-notification><task-id>b1</task-id><summary>Build finished</summary></task-notification>""#),
            "not json",
        ])
        XCTAssertEqual(transcript.items, [
            .command(name: "/model opus", output: "Set model to Opus"),
            .compacted(summary: "Summary of the earlier part"),
            .prompt(text: "look", images: 1),
            .interrupted,
            .command(name: "! git status", output: "clean"),
            .notice(text: "Build finished"),
        ])
    }

    func testRepeatedLinesAndToolSummaries() {
        let line = user(#""hi""#, uuid: "u1")
        XCTAssertEqual(ChatTranscript(lines: [line, line]).items.count, 1, "a line written twice counts once")
        XCTAssertEqual(ChatTranscript.summary(name: "Read", input: ["file_path": "/a/b.swift", "limit": 3]), "/a/b.swift")
        XCTAssertEqual(ChatTranscript.summary(name: "X", input: ["zeta": "z", "alpha": "a"]), "a")
        XCTAssertEqual(ChatTranscript.summary(name: "X", input: nil), "")
        let long = "first" + String(repeating: "x", count: ChatTranscript.resultLimit + 10) + "last"
        let cut = ChatTranscript(lines: [
            assistant(#"{"type":"tool_use","id":"t","name":"Read","input":{}}"#),
            user(#"[{"type":"tool_result","tool_use_id":"t","content":"\#(long)"}]"#),
        ])
        guard case .tool(let call) = cut.items.first else { return XCTFail() }
        // Start and end kept, with how much is left out between them (#1028).
        XCTAssertLessThanOrEqual(call.result?.count ?? 0, ChatTranscript.resultLimit)
        let result = call.result ?? ""
        let parts = result.components(separatedBy: "\n")
        XCTAssertEqual(parts.count, 3)
        XCTAssertTrue(long.hasPrefix(parts[0]) && parts[0].hasPrefix("first"))
        XCTAssertTrue(long.hasSuffix(parts[2]) && parts[2].hasSuffix("last"))
        XCTAssertEqual(OutputCut.omitted(in: result), long.count - parts[0].count - parts[2].count)
        XCTAssertFalse(call.failed)
    }

    /// Review findings: reminders hidden everywhere and before anything is told apart, markers only count at the
    /// start, every output stream kept, output after a compact summary, results before their call.
    func testRemindersMarkersAndOutputs() {
        let transcript = ChatTranscript(lines: [
            assistant(#"{"type":"tool_use","id":"r","name":"Read","input":{"file_path":"/a"}}"#),
            user(#"[{"type":"tool_result","tool_use_id":"r","content":"1 code\n<system-reminder>hidden</system-reminder>"}]"#),
            user(#"[{"type":"text","text":"please review"},{"type":"text","text":"<system-reminder>x <command-name>secret</command-name></system-reminder>"}]"#),
            user(#""why does it log [Request interrupted by user]?""#),
            user(#""what is <local-command-stdout>x</local-command-stdout>?""#),
            user(#""<bash-input>false</bash-input>""#),
            user(#""<bash-stdout></bash-stdout><bash-stderr>boom</bash-stderr>""#),
            user(#""<command-name>/compact</command-name>""#),
            user(#""Summary""#, extra: #","isCompactSummary":true"#),
            user(#""<local-command-stdout>Compacted</local-command-stdout>""#),
            user(#""<task-notification><task-id>b1</task-id><status>done</status></task-notification>""#),
            user(#"[{"type":"tool_result","tool_use_id":"late","content":"early"}]"#),
            assistant(#"{"type":"tool_use","id":"late","name":"Bash","input":{"command":"ls"}}"#),
            #"{"type":"assistant","uuid":"e","isApiErrorMessage":true,"message":{"role":"assistant","content":[{"type":"text","text":"API Error: 529"}]}}"#,
        ])
        XCTAssertEqual(transcript.items, [
            .tool(.init(id: "r", name: "Read", summary: "/a", result: "1 code")),
            .prompt(text: "please review", images: 0),
            .prompt(text: "why does it log [Request interrupted by user]?", images: 0),
            .prompt(text: "what is <local-command-stdout>x</local-command-stdout>?", images: 0),
            .command(name: "! false", output: "boom"),
            .command(name: "/compact", output: "Compacted"),
            .compacted(summary: "Summary"),
            .notice(text: "b1 done"),
            .tool(.init(id: "late", name: "Bash", summary: "ls", result: "early")),
            .notice(text: "API Error: 529"),
        ])
    }

    func testReaderStartsAgainForAReplacedFile() throws {
        let path = NSTemporaryDirectory() + "chat-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data((user(#""old""#) + "\n").utf8).write(to: URL(fileURLWithPath: path))
        let reader = ChatTranscriptReader(path: path)
        reader.read()
        // A longer file in its place (written to a new file and moved over it, as editors and atomic writes do).
        try Data((user(#""new1""#) + "\n" + user(#""new2""#) + "\n").utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        XCTAssertTrue(reader.read())
        XCTAssertEqual(reader.transcript.items, [.prompt(text: "new1", images: 0), .prompt(text: "new2", images: 0)])
        XCTAssertFalse(ChatTranscriptReader(path: path + ".missing").read())
        // JSON written with spaces (not Claude Code's own style) still reads.
        try Data(#"{"type": "user", "message": {"role": "user", "content": "spaced"}}"#.utf8 + Data("\n".utf8)).write(to: URL(fileURLWithPath: path), options: .atomic)
        XCTAssertTrue(reader.read())
        XCTAssertEqual(reader.transcript.items, [.prompt(text: "spaced", images: 0)])
    }

    func testReaderFollowsAGrowingFile() throws {
        let path = NSTemporaryDirectory() + "chat-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data((user(#""one""#) + "\n" + #"{"type":"user","mess"#).utf8).write(to: URL(fileURLWithPath: path))
        let reader = ChatTranscriptReader(path: path)
        XCTAssertTrue(reader.read())
        XCTAssertEqual(reader.transcript.items, [.prompt(text: "one", images: 0)], "the unfinished line waits")
        XCTAssertFalse(reader.read())
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"age":{"role":"user","content":"two"}}"# + "\n").utf8))
        try handle.close()
        XCTAssertTrue(reader.read())
        XCTAssertEqual(reader.transcript.items.last, .prompt(text: "two", images: 0))
        // Replaced by a shorter file: read again from the start.
        try Data((user(#""new""#) + "\n").utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertTrue(reader.read())
        XCTAssertEqual(reader.transcript.items, [.prompt(text: "new", images: 0)])
    }

    func testImagesThinkingAndTimes() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]).base64EncodedString()
        let lines = [
            #"{"type":"user","uuid":"u1","timestamp":"2026-12-15T01:02:03.456Z","message":{"role":"user","content":[{"type":"text","text":"look"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(png)"}},{"type":"image","source":{"type":"base64","media_type":"image/tiff","data":"AAAA"}}]}}"#,
            #"{"type":"assistant","uuid":"a1","timestamp":"2026-12-15T01:02:05Z","message":{"role":"assistant","content":[{"type":"thinking","thinking":"  Let me look.  ","signature":"x"},{"type":"thinking","thinking":"","signature":"y"},{"type":"text","text":"Done."}]}}"#,
        ]
        let transcript = ChatTranscript(lines: lines)
        XCTAssertEqual(transcript.items, [.prompt(text: "look", images: 1), .images([Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])]),
                                          .thinking(text: "Let me look."), .reply(text: "Done.")])
        XCTAssertEqual(transcript.times.count, 4)
        XCTAssertEqual(transcript.times[0].map { $0.timeIntervalSince1970 }, 1_797_296_523.456)
        XCTAssertEqual(transcript.times[3].map { $0.timeIntervalSince1970 }, 1_797_296_525)
    }
}
