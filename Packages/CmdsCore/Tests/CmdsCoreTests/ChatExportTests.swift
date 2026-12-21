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

    /// A long result is exported as its start and end with a plain line saying how much is left out (#1028), also
    /// when the chat had already cut it.
    func testLongResultKeepsItsEnd() {
        let output = (1...3000).map { "line \($0)" }.joined(separator: "\n")
        let kept = OutputCut.keepingEnds(output, ChatTranscript.resultLimit)
        let text = ChatExport.markdown(items: [.tool(ChatTranscript.ToolCall(id: "t", name: "Bash", summary: "seq", result: kept)),
                                               .command(name: "! seq", output: kept)], agent: "Claude Code")
        XCTAssertEqual(text.components(separatedBy: "line 3000\n").count, 3, "both end with the output's last line")
        XCTAssertTrue(text.contains("line 1\n"))
        XCTAssertFalse(text.contains(String(OutputCut.sentinel)), "no invisible sentinels in the file")
        let markers = text.components(separatedBy: "\n").filter { $0.hasPrefix("… ") && $0.hasSuffix(" characters not shown …") }
        XCTAssertEqual(markers.count, 2, "one marker each, the earlier one folded in")
        let total = OutputCut.omitted(in: OutputCut.keepingEnds(kept, ChatExport.resultLimit))
        XCTAssertGreaterThan(total, OutputCut.omitted(in: kept))
        XCTAssertTrue(markers.allSatisfy { $0 == "… \(total) characters not shown …" })
    }

    func testOpenFencesAreClosed() {
        XCTAssertEqual(ChatExport.closingFences("a\n```swift\nlet x"), "a\n```swift\nlet x\n```")
        XCTAssertEqual(ChatExport.closingFences("```\nx\n```"), "```\nx\n```")
        XCTAssertEqual(ChatExport.closingFences("~~~~\nx\n~~~"), "~~~~\nx\n~~~\n~~~~")
        XCTAssertEqual(ChatExport.closingFences("inline ```code``` here"), "inline ```code``` here")
    }

    /// A copy of some messages (#1028): no title or export line, starting at the first heading.
    func testWithoutHeader() {
        let items: [ChatTranscript.Item] = [.prompt(text: "hi", images: 0), .reply(text: "hello")]
        let copy = ChatExport.markdown(items: items, agent: "Claude", header: false)
        XCTAssertEqual(copy, "## You\n\nhi\n\n## Claude\n\nhello\n")
        let reply = ChatExport.markdown(items: [.reply(text: "only")], agent: "Claude", header: false)
        XCTAssertEqual(reply, "## Claude\n\nonly\n", "a copy starting at a reply gets the agent's heading")
        let notice = ChatExport.markdown(items: [.notice(text: "API error"), .prompt(text: "again", images: 0)], agent: "Claude", header: false)
        XCTAssertEqual(notice, "_API error_\n\n## You\n\nagain\n", "a copy starting at a note starts with it, no blank line")
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let timed = ChatExport.markdown(items: [.prompt(text: "hi", images: 0)], times: [time], agent: "Claude", header: false)
        XCTAssertTrue(timed.hasPrefix("## You · " + ChatExport.stamp(time)), "the first message keeps its time")
    }
}
