import XCTest
@testable import CmdsCore

final class ChatExportTests: XCTestCase {
    func testDocument() {
        let date = Date(timeIntervalSince1970: 1_797_296_523)
        var edit = ChatTranscript.ToolCall(id: "e1", name: "Edit", summary: "/p/A.swift", result: "ok",
                                           diff: EditDiff.from(tool: "Edit", input: ["old_string": "a", "new_string": "b"]))
        edit.failed = false
        let items: [ChatTranscript.Item] = [
            .prompt(text: "fix \u{1b}[31mit\u{1b}[0m", images: 0),
            .images([Data([1])]),
            .thinking(text: "hmm"),
            .tool(edit),
            .tool(ChatTranscript.ToolCall(id: "t1", name: "Bash", summary: "echo `x`", result: "```\nout", failed: true)),
            .reply(text: "Done."),
            .interrupted,
        ]
        let text = ChatExport.markdown(items: items, times: [date, date, nil, nil, nil, nil, nil], agent: "Claude Code",
                                       exported: date)
        XCTAssertTrue(text.hasPrefix("# Claude Code chat\n\n_Exported 2026-12-15T01:02:03Z._\n\n## You · 2026-12-15T01:02:03Z\n\nfix it\n"))
        XCTAssertTrue(text.contains("_(1 pasted image)_"))
        XCTAssertEqual(text.components(separatedBy: "## Claude Code").count, 2) // one heading for the agent's run
        XCTAssertTrue(text.contains("<details><summary><b>Edit</b> <code>/p/A.swift</code> +1 −1</summary>\n\n```diff\n-a\n+b\n```"))
        XCTAssertTrue(text.contains("<b>Bash</b> <code>echo `x`</code> (failed)</summary>\n\n````\n```\nout\n````"))
        XCTAssertTrue(text.contains("\nDone.\n"))
        XCTAssertTrue(text.hasSuffix("_Interrupted._\n"))
        XCTAssertFalse(text.contains("\u{1b}"))
        XCTAssertTrue(text.contains("<summary>Thinking</summary>\n\n```\nhmm\n```"))
    }

    func testOpenFencesAreClosed() {
        XCTAssertEqual(ChatExport.closingFences("a\n```swift\nlet x"), "a\n```swift\nlet x\n```")
        XCTAssertEqual(ChatExport.closingFences("```\nx\n```"), "```\nx\n```")
        XCTAssertEqual(ChatExport.closingFences("~~~~\nx\n~~~"), "~~~~\nx\n~~~\n~~~~")
        XCTAssertEqual(ChatExport.closingFences("inline ```code``` here"), "inline ```code``` here")
    }
}
