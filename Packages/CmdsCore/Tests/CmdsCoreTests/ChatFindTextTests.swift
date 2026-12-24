import XCTest
@testable import CmdsCore

/// Find over the chat items behind "Show Earlier" (#1028 item 6).
final class ChatFindTextTests: XCTestCase {
    func testTextOfItems() {
        XCTAssertEqual(ChatFindText.text(of: .prompt(text: "fix \u{1b}[1mit\u{1b}[0m", images: 0)), "fix it")
        XCTAssertEqual(ChatFindText.text(of: .reply(text: "**done**, see [docs](https://example.com) and `x`")), "done, see docs and x",
                       "a reply as drawn: no marks, no link address")
        XCTAssertEqual(ChatFindText.text(of: .reply(text: "a\n```swift\nlet x\n```\nb")), "a\nlet x\nb", "the lines around code are not drawn (#1280)")
        XCTAssertEqual(ChatFindText.text(of: .reply(text: "```python\ndef __init__(self):\n    [a](b)\n```")), "def __init__(self):\n    [a](b)", "code as it is")
        XCTAssertEqual(ChatFindText.text(of: .reply(text: "# One **two**\n\n- `x`\n")), "One two\n\nx\n",
                       "blocks without their marks; an empty line is drawn as one")
        let long = (1...100).map { "out \($0)" }.joined(separator: "\n")
        let drawn = ChatFindText.text(of: .command(name: "! seq", output: long))
        XCTAssertTrue(drawn.hasSuffix("out 40\n"), "only the lines drawn before Show All")
        XCTAssertFalse(drawn.contains("out 41"))
        XCTAssertEqual(ChatFindText.text(of: .command(name: "! x", output: String(repeating: "y", count: 20_000))).count, "› ! x\n".count + 10_000)
        XCTAssertEqual(ChatFindText.text(of: .command(name: "! ls", output: "a\nb")), "› ! ls\na\nb")
        XCTAssertEqual(ChatFindText.text(of: .command(name: "/model", output: "")), "› /model")
        XCTAssertEqual(ChatFindText.text(of: .notice(text: "API error")), "API error")
        XCTAssertEqual(ChatFindText.text(of: .interrupted), "", "notes drawn from the app's own words are not counted")
        XCTAssertEqual(ChatFindText.text(of: .thinking(text: "secret plan")), "", "thinking is shown folded")
    }

    func testCount() {
        XCTAssertEqual(ChatFindText.count(in: "Abc abc ABC", needle: "abc", matchCase: false, expression: nil, limit: 10), 3)
        XCTAssertEqual(ChatFindText.count(in: "Abc abc ABC", needle: "abc", matchCase: true, expression: nil, limit: 10), 1)
        XCTAssertEqual(ChatFindText.count(in: "aaaa", needle: "aa", matchCase: true, expression: nil, limit: 10), 2, "not overlapping")
        XCTAssertEqual(ChatFindText.count(in: "abc abc abc", needle: "abc", matchCase: true, expression: nil, limit: 2), 2)
        let digits = try! NSRegularExpression(pattern: "[0-9]+")
        XCTAssertEqual(ChatFindText.count(in: "a1 b22 c", needle: "[0-9]+", matchCase: true, expression: digits, limit: 10), 2)
        let empty = try! NSRegularExpression(pattern: "x*")
        XCTAssertEqual(ChatFindText.count(in: "abc", needle: "x*", matchCase: true, expression: empty, limit: 10), 0, "empty matches")
        XCTAssertEqual(ChatFindText.count(in: "", needle: "a", matchCase: true, expression: nil, limit: 10), 0)
    }

    func testHitsOldestFirstWithinLimit() {
        let items = (0..<5).map { ChatTranscript.Item.prompt(text: "error \($0)", images: 0) }
        let hits = ChatFindText.hits(in: items[1...], needle: "error", matchCase: false, expression: nil, limit: 2, oldestFirst: true)
        XCTAssertEqual(hits.map(\.item), [1, 2], "what is cut is the farthest from the shown items (#1280)")
    }

    func testHitsNewestFirstWithinLimit() {
        let items: [ChatTranscript.Item] = [
            .prompt(text: "error one", images: 0),
            .reply(text: "no match"),
            .reply(text: "error error"),
            .tool(ChatTranscript.ToolCall(id: "t", name: "Bash", summary: "error")),
            .notice(text: "error"),
        ]
        let all = ChatFindText.hits(in: items[...], needle: "error", matchCase: false, expression: nil, limit: 100)
        XCTAssertEqual(all.map(\.item), [4, 2, 0])
        XCTAssertEqual(all.map(\.hits), [1, 2, 1])
        let capped = ChatFindText.hits(in: items[...], needle: "error", matchCase: false, expression: nil, limit: 2)
        XCTAssertEqual(capped.map(\.item), [4, 2])
        XCTAssertEqual(capped.map(\.hits), [1, 1])
        XCTAssertEqual(ChatFindText.hits(in: items[..<2], needle: "error", matchCase: false, expression: nil, limit: 100).map(\.item), [0])
    }
}
