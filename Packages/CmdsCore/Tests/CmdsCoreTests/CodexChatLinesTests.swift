import Foundation
import XCTest
@testable import CmdsCore

/// A Codex rollout file read as chat items (#593).
final class CodexChatLinesTests: XCTestCase {
    private func completed(_ item: String) -> String {
        #"{"timestamp":"2026-12-13T00:00:00Z","type":"event_msg","payload":{"type":"item_completed","thread_id":"t","turn_id":"u","item":\#(item)}}"#
    }

    private func transcript(_ lines: [String]) -> ChatTranscript {
        var transcript = ChatTranscript()
        for line in lines { transcript.append(codexLine: Data(line.utf8)) }
        return transcript
    }

    func testMessagesCommandsAndSkippedLines() {
        let items = transcript([
            #"{"type":"session_meta","payload":{"id":"x","cwd":"/tmp","base_instructions":"secret"}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>…</environment_context>"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":null}}"#,
            completed(#"{"type":"UserMessage","id":"m1","content":[{"type":"text","text":"  run the tests\n","text_elements":[]},{"type":"local_image","path":"/x.png"}]}"#),
            completed(#"{"type":"Reasoning","id":"r1","summary_text":[],"raw_content":[]}"#),
            completed(#"{"type":"AgentMessage","id":"a1","phase":"commentary","content":[{"type":"Text","text":"Running them."}]}"#),
            completed(#"{"type":"CommandExecution","id":"c1","command":["/bin/zsh","-lc","swift test\nmore"],"cwd":"/tmp","aggregated_output":"1 failure\n","exit_code":1,"status":"failed","source":"unified_exec_startup"}"#),
            completed(#"{"type":"CommandExecution","id":"c2","command":["git","status"],"aggregated_output":"","exit_code":0,"status":"completed"}"#),
            completed(#"{"type":"AgentMessage","id":"a2","phase":"final_answer","content":[{"type":"Text","text":"Fixed."}]}"#),
            completed(#"{"type":"SomethingNew","id":"n1"}"#),
            "not json",
        ]).items
        XCTAssertEqual(items, [
            .prompt(text: "run the tests", images: 1),
            .reply(text: "Running them."),
            .tool(.init(id: "c1", name: "Shell", summary: "swift test", result: "1 failure", failed: true)),
            .tool(.init(id: "c2", name: "Shell", summary: "git status", result: "", failed: false)),
            .reply(text: "Fixed."),
        ])
    }

    /// Written so by older versions and for a session begun in an editor; both forms of one message count once.
    func testMessagesInTheOlderForm() {
        let asked = #"{"type":"event_msg","payload":{"type":"user_message","message":"hi\n","images":[],"local_images":["/x.png"]}}"#
        let said = #"{"type":"event_msg","payload":{"type":"agent_message","message":"Hello.","phase":"final_answer"}}"#
        XCTAssertEqual(transcript([asked, said]).items, [.prompt(text: "hi", images: 1), .reply(text: "Hello.")])
        let item = completed(#"{"type":"AgentMessage","id":"a1","content":[{"type":"Text","text":"Hello."}]}"#)
        XCTAssertEqual(transcript([item, said]).items, [.reply(text: "Hello.")])
        XCTAssertEqual(transcript([asked, asked]).items.count, 2, "sent twice, after a turn that failed")
        let environment = #"{"type":"event_msg","payload":{"type":"user_message","message":"<environment_context>","kind":"environment_context"}}"#
        XCTAssertEqual(transcript([environment]).items, [])
        XCTAssertTrue(ChatTranscriptReader.mayBeCodexChat(Data(asked.utf8)))
    }

    func testToolsReviewsAbortsAndRepeats() {
        let message = completed(#"{"type":"UserMessage","id":"m1","content":[{"type":"text","text":"hi"}]}"#)
        let items = transcript([
            message,
            message,
            completed(#"{"type":"McpToolCall","id":"p1","server":"cmds","tool":"browser_open","arguments":{"url":"https://example.com"},"result":{"content":[{"type":"text","text":"opened"}],"isError":false},"status":"completed"}"#),
            completed(#"{"type":"McpToolCall","id":"p2","server":"cmds","tool":"terminal_read","arguments":{"pane":"P1"},"result":{"content":[],"isError":true},"status":"completed"}"#),
            completed(#"{"type":"Extension","id":"w1","kind":"web.search","query":"swift xctest","action":{"type":"search","query":"swift xctest"},"results":[{"title":"XCTest","url":"https://developer.apple.com/xctest"},{"url":"https://example.com"}]}"#),
            completed(#"{"type":"ImageView","id":"i1","path":"/tmp/shot.png"}"#),
            completed(#"{"type":"EnteredReviewMode","id":"e1","target":{"type":"uncommittedChanges"},"user_facing_hint":"current changes"}"#),
            completed(#"{"type":"ExitedReviewMode","id":"x1","review_output":{"findings":[{"title":"Off by one","body":"Line two\nmore","confidence_score":0.9,"priority":1,"code_location":{"absolute_file_path":"/repo/a.swift","line_range":{"start":12,"end":14}}}],"overall_correctness":"incorrect","overall_explanation":"One bug.","overall_confidence_score":0.8}}"#),
            completed(#"{"type":"ExitedReviewMode","id":"x2","review_output":null}"#),
            #"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"u1","reason":"interrupted"}}"#,
            #"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"u1","reason":"interrupted"}}"#,
        ]).items
        XCTAssertEqual(items, [
            .prompt(text: "hi", images: 0),
            .tool(.init(id: "p1", name: "cmds · browser_open", summary: "https://example.com", result: "opened", failed: false)),
            .tool(.init(id: "p2", name: "cmds · terminal_read", summary: "P1", result: "", failed: true)),
            .tool(.init(id: "w1", name: "Web search", summary: "swift xctest",
                        result: "XCTest — https://developer.apple.com/xctest\nhttps://example.com", failed: false)),
            .tool(.init(id: "i1", name: "View image", summary: "/tmp/shot.png", result: "", failed: false)),
            .notice(text: "Code review: current changes"),
            .reply(text: "One bug.\n\n- **Off by one** (`a.swift:12`)\n\n  Line two\n  more"),
            .interrupted,
        ])
    }

    func testReaderSkipsOtherLinesOfARolloutFile() throws {
        let path = NSTemporaryDirectory() + "rollout-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let lines = [
            #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"context"}]}}"#,
            completed(#"{"type":"UserMessage","id":"m1","content":[{"type":"text","text":"one"}]}"#),
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: path))
        let reader = ChatTranscriptReader(path: path, format: .codex)
        XCTAssertTrue(reader.read())
        XCTAssertEqual(reader.transcript.items, [.prompt(text: "one", images: 0)])
        // The same file read as a Claude Code transcript shows nothing.
        let claude = ChatTranscriptReader(path: path)
        XCTAssertFalse(claude.read())
        XCTAssertTrue(ChatTranscriptReader.mayBeCodexChat(Data(lines[1].utf8)))
        XCTAssertFalse(ChatTranscriptReader.mayBeCodexChat(Data(lines[0].utf8)))
    }

    /// As Codex 0.165.0 wrote it for one patch (#593): a row per file, with its diff.
    func testFileChangesShowPerFileWithTheirDiff() throws {
        let items = transcript([completed(#"""
        {"type":"FileChange","id":"call1","changes":{
        "/p/up.txt":{"type":"update","unified_diff":"@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three\n@@ -9,2 +9,3 @@\n nine\n-ten\n\\ No newline at end of file\n+TEN\n+eleven\n","move_path":null},
        "/p/mv.txt":{"type":"update","unified_diff":"@@ -1,2 +1,2 @@\n m1\n-m2\n+M2\n","move_path":"/p/moved.txt"},
        "/p/del.txt":{"type":"delete","content":"x\n"},
        "/p/new.txt":{"type":"add","content":"one\n\ntwo\n"}},
        "status":"completed","stdout":"Success.","stderr":""}
        """#.replacingOccurrences(of: "\n", with: ""))]).items
        let calls = items.compactMap { item -> ChatTranscript.ToolCall? in if case .tool(let call) = item { call } else { nil } }
        XCTAssertEqual(calls.map(\.name), ["Delete", "Edit", "Write", "Edit"])
        XCTAssertEqual(calls.map(\.summary), ["/p/del.txt", "/p/mv.txt → /p/moved.txt", "/p/new.txt", "/p/up.txt"])
        XCTAssertEqual(Set(calls.map(\.id)).count, 4, "a row is opened by its id")
        XCTAssertEqual(calls.map(\.failed), [false, false, false, false])
        XCTAssertEqual(calls[0].diff?.lines, [.removed("x")])
        XCTAssertEqual(calls[1].diff?.lines, [.same("m1"), .removed("m2"), .added("M2")])
        XCTAssertEqual(calls[2].diff?.lines, [.added("one"), .added(""), .added("two")])
        XCTAssertEqual(calls[2].diff?.isNewFile, true)
        XCTAssertEqual(calls[3].diff?.lines, [.same("one"), .removed("two"), .added("TWO"), .same("three"), .gap,
                                              .same("nine"), .removed("ten"), .added("TEN"), .added("eleven")])
    }

    func testAFileChangeThatFailedSaysWhyAndAnUnknownOneStillShows() {
        let items = transcript([
            completed(#"{"type":"FileChange","id":"f1","changes":{"/p/a":{"type":"update","unified_diff":""}},"status":"failed","stdout":"","stderr":"no match"}"#),
            completed(#"{"type":"FileChange","id":"f2","changes":{"/p/b":{"type":"later"}},"status":"completed"}"#),
        ]).items
        XCTAssertEqual(items, [
            .tool(.init(id: "f1", name: "Edit", summary: "/p/a", result: "no match", failed: true, diff: EditDiff(changes: []))),
            .tool(.init(id: "f2", name: "Edit", summary: "/p/b", result: "")),
        ])
    }

    /// Written again in a resumed session: once.
    func testACompactedConversationShowsOnce() {
        let line = completed(#"{"type":"ContextCompaction","id":"k1"}"#)
        XCTAssertEqual(transcript([line, line]).items, [.compacted(summary: "")])
    }

    func testHunkLinesThatLookLikeHeaders() {
        let diff = "--- a\n+++ b\n@@ -1,3 +1,3 @@\n @@ x\r\n--- old\r\n+++ 新\r\n"
        XCTAssertEqual(EditDiff.from(codexChange: ["type": "update", "unified_diff": diff])?.lines,
                       [.same("@@ x"), .removed("-- old"), .added("++ 新")])
    }
}
