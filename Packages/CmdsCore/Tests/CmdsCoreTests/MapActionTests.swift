import XCTest
@testable import CmdsCore

/// #852 phase 4: map labels that name a pane by tag become `cmds-map-action:N` links into the page's own list.
final class MapActionTests: XCTestCase {
    func testTagAndInstruction() {
        let action = MapAction.make(label: "Fix the login form @t1a2b3c4d please", line: 7)
        XCTAssertEqual(action, MapAction(label: "Fix the login form @t1a2b3c4d please", text: "Fix the login form please",
                                         tag: "t1a2b3c4d", line: 7))
        XCTAssertEqual(MapAction.make(label: "@t0000abcd review #12", line: 1)?.text, "review #12")
    }

    func testNotATag() {
        for label in ["Upper @T1A2B3C4D", "mail x@t1a2b3c4d", "nine @t1a2b3c4de", "seven @t1a2b3c", "hex @t1a2b3c4g",
                      "no tag", "@@t1a2b3c4d twice"] {
            XCTAssertNil(MapAction.make(label: label, line: 1), label)
        }
        // A tag and nothing to send.
        XCTAssertNil(MapAction.make(label: "  @t1a2b3c4d  ", line: 1))
    }

    func testIndexOfLink() {
        XCTAssertEqual(MapAction.index(of: URL(string: "cmds-map-action:3")!), 3)
        XCTAssertEqual(MapAction.index(of: URL(string: "CMDS-MAP-ACTION:0")!), 0)
        for raw in ["cmds-map-action:-1", "cmds-map-action:3a", "cmds-map-action://3", "cmds-map-action:", "https://x/3",
                    "cmds-map-action:1234567"] {
            XCTAssertNil(URL(string: raw).flatMap(MapAction.index(of:)), raw)
        }
    }

    func testPageListsActionsInDrawingOrderAndLinksThem() {
        let markdown = """
        # Plan

        ```mermaid
        mindmap
          root((Release))
            Write notes @t1a2b3c4d
            Plain node
            Check site @t0000abcd
        ```

        ```mermaid
        gantt
          dateFormat YYYY-MM-DD
          Ship it @t1a2b3c4d :a1, 2026-12-15, 2026-12-16
        ```
        """
        let (html, actions) = MarkdownHTML.pageWithActions(markdown, title: "Plan")
        XCTAssertEqual(actions.map(\.text), ["Write notes", "Check site", "Ship it"])
        XCTAssertEqual(actions.map(\.tag), ["t1a2b3c4d", "t0000abcd", "t1a2b3c4d"])
        XCTAssertEqual(actions.map(\.line), [6, 8, 14])
        for index in 0..<3 { XCTAssertTrue(html.contains("href=\"cmds-map-action:\(index)\""), "link \(index)") }
        XCTAssertFalse(html.contains("cmds-map-action:3"))
    }

    func testMarkdownLinkWithTheSchemeIsNotALink() {
        let (html, actions) = MarkdownHTML.pageWithActions("[send](cmds-map-action:0) and <cmds-map-action:0>", title: "x")
        XCTAssertTrue(actions.isEmpty)
        XCTAssertFalse(html.contains("href=\"cmds-map-action"))
    }

    func testCodeBlocksAndNestedFencesDrawNoActions() {
        let markdown = """
        ```
        mindmap
          root
            Not a map @t1a2b3c4d
        ```

        - item

          ```mermaid
          mindmap
            root
              Nested @t1a2b3c4d
          ```
        """
        let (html, actions) = MarkdownHTML.pageWithActions(markdown, title: "x")
        XCTAssertTrue(actions.isEmpty)
        XCTAssertFalse(html.contains("cmds-map-action"))
    }
}
