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
}
