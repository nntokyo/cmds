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
                       [.listItem(.init(level: 0, marker: "1.", checked: nil, text: "Step")), .code(language: "sh", text: "ls\n  -la", inset: 1)])
        XCTAssertEqual(ChatMarkdownBlocks.split("#\ntext"), [.text("#\ntext")])
    }

    func testTables() {
        let table = "| Job | Result | Time |\n|:----|:------:|-----:|\n| core | **pass** | 17s |\n| `a\\|b` | x\ty |\n| `oops | 2 |"
        let reply = "Results:\n" + table + "\nUse `x|y` here\n- list | item"
        XCTAssertEqual(ChatMarkdownBlocks.split(reply), [
            .text("Results:"),
            .table(header: ["Job", "Result", "Time"], alignments: [.left, .center, .right],
                   rows: [["core", "**pass**", "17s"], ["`a|b`", "x y", ""], ["`oops", "2", ""]], source: table),
            .text("Use `x|y` here"),
            .listItem(.init(level: 0, marker: nil, checked: nil, text: "list | item")),
        ])
        // Without outer bars (a list item ends it); a header whose delimiter row has another column count is text.
        XCTAssertEqual(ChatMarkdownBlocks.split("a | b\n--- | ---\n1 | 2\n- c | d"),
                       [.table(header: ["a", "b"], alignments: [.left, .left], rows: [["1", "2"]],
                               source: "a | b\n--- | ---\n1 | 2"),
                        .listItem(.init(level: 0, marker: nil, checked: nil, text: "c | d"))])
        XCTAssertEqual(ChatMarkdownBlocks.split("## A | B\n---|---"), [.heading(level: 2, text: "A | B"), .text("---|---")])
        XCTAssertEqual(ChatMarkdownBlocks.split("    a | b\n    --|--"), [.text("    a | b\n    --|--")])
        XCTAssertEqual(ChatMarkdownBlocks.split("a | b\n--- | --- | ---"), [.text("a | b\n--- | --- | ---")])
        XCTAssertEqual(ChatMarkdownBlocks.split("x | y\nnot a delimiter"), [.text("x | y\nnot a delimiter")])
    }

    func testLists() {
        typealias I = ChatMarkdownBlocks.ListItem
        let reply = "Steps:\n1. Build **it**\n   - with `-scheme`\n     * deeper\n2) Test\n- [ ] todo\n- [x] done\n\n- - -\n-not an item\nAfter"
        XCTAssertEqual(ChatMarkdownBlocks.split(reply), [
            .text("Steps:"),
            .listItem(I(level: 0, marker: "1.", checked: nil, text: "Build **it**")),
            .listItem(I(level: 1, marker: nil, checked: nil, text: "with `-scheme`")),
            .listItem(I(level: 2, marker: nil, checked: nil, text: "deeper")),
            .listItem(I(level: 0, marker: "2)", checked: nil, text: "Test")),
            .listItem(I(level: 0, marker: nil, checked: false, text: "todo")),
            .listItem(I(level: 0, marker: nil, checked: true, text: "done")),
            .text("\n- - -\n-not an item\nAfter"),
        ])
        // Indented 4+ past the margin with no open item: not an item.
        XCTAssertEqual(ChatMarkdownBlocks.split("text\n    - code"), [.text("text\n    - code")])
    }

    func testListContinuationsAndNesting() {
        typealias I = ChatMarkdownBlocks.ListItem
        XCTAssertEqual(ChatMarkdownBlocks.split("1. **Foo**\n   Explanation wraps\n2. Bar\n\n   Details"), [
            .listItem(I(level: 0, marker: "1.", checked: nil, text: "**Foo**\nExplanation wraps")),
            .listItem(I(level: 0, marker: "2.", checked: nil, text: "Bar")),
            .text(""),
            .listItem(I(level: 0, marker: nil, checked: nil, text: "Details", continuation: true)),
        ])
        // A fence in a nested item; its lines are code, not bullets.
        XCTAssertEqual(ChatMarkdownBlocks.split("- a\n    - b\n      ```\n      - x\n      ```"), [
            .listItem(I(level: 0, marker: nil, checked: nil, text: "a")),
            .listItem(I(level: 1, marker: nil, checked: nil, text: "b")),
            .code(language: nil, text: "- x", inset: 2),
        ])
        XCTAssertEqual(ChatMarkdownBlocks.split("100. Foo\n     - bar\n- a\n  - b\n - c"), [
            .listItem(I(level: 0, marker: "100.", checked: nil, text: "Foo")),
            .listItem(I(level: 1, marker: nil, checked: nil, text: "bar")),
            .listItem(I(level: 0, marker: nil, checked: nil, text: "a")),
            .listItem(I(level: 1, marker: nil, checked: nil, text: "b")),
            .listItem(I(level: 0, marker: nil, checked: nil, text: "c")),
        ])
        XCTAssertEqual(ChatMarkdownBlocks.split("Released in\n2026. It was good"), [.text("Released in\n2026. It was good")])
        XCTAssertEqual(ChatMarkdownBlocks.split("- [x]\n- [ ] [x] foo"), [
            .listItem(I(level: 0, marker: nil, checked: true, text: "")),
            .listItem(I(level: 0, marker: nil, checked: false, text: "[x] foo")),
        ])
    }

    func testQuotes() {
        XCTAssertEqual(ChatMarkdownBlocks.split("You wrote:\n> Fix the **build**\n>\n>> nested\n> > also\nOK, 2 > 1"), [
            .text("You wrote:"),
            .quote(level: 1, text: "Fix the **build**"),
            .quote(level: 1, text: ""),
            .quote(level: 2, text: "nested"),
            .quote(level: 2, text: "also"),
            .text("OK, 2 > 1"),
        ])
        XCTAssertEqual(ChatMarkdownBlocks.split("    > code"), [.text("    > code")])
        XCTAssertEqual(ChatMarkdownBlocks.split(">>> import os\n>= 3.0\n>>>>>>> branch"), [.text(">>> import os\n>= 3.0\n>>>>>>> branch")])
        // A fence inside a quote is code (indent kept); a quote inside a list item keeps the list going.
        XCTAssertEqual(ChatMarkdownBlocks.split("> ```python\n> def f():\n>     return 1\n> ```\n> after"), [
            .code(language: "python", text: "def f():\n    return 1", inset: 1), .quote(level: 1, text: "after"),
        ])
        XCTAssertEqual(ChatMarkdownBlocks.split("- parent\n  > note\n  - child"), [
            .listItem(.init(level: 0, marker: nil, checked: nil, text: "parent\n> note")),
            .listItem(.init(level: 1, marker: nil, checked: nil, text: "child")),
        ])
    }
}
