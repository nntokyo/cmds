import XCTest
@testable import CmdsCore

/// Code blocks and headings of an agent reply in the chat view.
final class ChatMarkdownBlocksTests: XCTestCase {
    typealias B = ChatMarkdownBlocks.Block

    func testFencesAndHeadings() {
        let reply = "## Plan\nFirst **this**.\n\n```swift\nlet x = 1\n\n  print(x)\n```\nDone ##\n### Notes ###\n~~~\nraw ``` inside\n~~~"
        XCTAssertEqual(ChatMarkdownBlocks.split(reply), [
            B.heading(level: 2, text: "Plan"),
            .text("First **this**.\n"),
            .code(language: "swift", text: "let x = 1\n\n  print(x)"),
            .text("Done ##"),
            .heading(level: 3, text: "Notes"),
            .code(language: nil, text: "raw ``` inside"),
        ])
    }

    func testNotBlocks() {
        // Inline code, a hash tag, 4-space indents and two backticks stay text.
        let reply = "use `x` and #tag\n    ```\n``not a fence\n####### seven"
        XCTAssertEqual(ChatMarkdownBlocks.split(reply), [.text(reply)])
    }

    func testUnclosedFenceRunsToTheEnd() {
        XCTAssertEqual(ChatMarkdownBlocks.split("a\n````\ncode\n```\nmore"),
                       [.text("a"), .code(language: nil, text: "code\n```\nmore")])
    }

    func testPlainReplyIsOneBlock() {
        XCTAssertEqual(ChatMarkdownBlocks.split("Hello.\nSecond line."), [.text("Hello.\nSecond line.")])
    }

    func testCRLFReplies() {
        XCTAssertEqual(ChatMarkdownBlocks.split("```bash\r\nnpm install\r\n```\r\nok"),
                       [.code(language: "bash", text: "npm install"), .text("ok")])
        XCTAssertEqual(ChatMarkdownBlocks.split("# Title\r\nbody"), [.heading(level: 1, text: "Title"), .text("body")])
    }

    func testFenceInAListItemAndBareHash() {
        XCTAssertEqual(ChatMarkdownBlocks.split("1. Step\n   ```sh\n   ls\n     -la\n   ```"),
                       [.text("1. Step"), .code(language: "sh", text: "ls\n  -la")])
        XCTAssertEqual(ChatMarkdownBlocks.split("#\ntext"), [.text("#\ntext")])
    }

    func testTables() {
        let table = "| Job | Result | Time |\n|:----|:------:|-----:|\n| core | **pass** | 17s |\n| `a\\|b` | x\ty |\n| `oops | 2 |"
        let reply = "Results:\n" + table + "\nUse `x|y` here\n- list | item"
        XCTAssertEqual(ChatMarkdownBlocks.split(reply), [
            .text("Results:"),
            .table(header: ["Job", "Result", "Time"], alignments: [.left, .center, .right],
                   rows: [["core", "**pass**", "17s"], ["`a|b`", "x y", ""], ["`oops", "2", ""]], source: table),
            .text("Use `x|y` here\n- list | item"),
        ])
        // Without outer bars (a list item ends it); a header whose delimiter row has another column count is text.
        XCTAssertEqual(ChatMarkdownBlocks.split("a | b\n--- | ---\n1 | 2\n- c | d"),
                       [.table(header: ["a", "b"], alignments: [.left, .left], rows: [["1", "2"]],
                               source: "a | b\n--- | ---\n1 | 2"), .text("- c | d")])
        XCTAssertEqual(ChatMarkdownBlocks.split("## A | B\n---|---"), [.heading(level: 2, text: "A | B"), .text("---|---")])
        XCTAssertEqual(ChatMarkdownBlocks.split("    a | b\n    --|--"), [.text("    a | b\n    --|--")])
        XCTAssertEqual(ChatMarkdownBlocks.split("a | b\n--- | --- | ---"), [.text("a | b\n--- | --- | ---")])
        XCTAssertEqual(ChatMarkdownBlocks.split("x | y\nnot a delimiter"), [.text("x | y\nnot a delimiter")])
    }
}
