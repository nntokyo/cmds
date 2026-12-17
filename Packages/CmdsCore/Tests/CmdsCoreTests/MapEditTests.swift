@testable import CmdsCore
import XCTest

/// `cmds map add` / `cmds map done` (#852 phase 3).
final class MapEditTests: XCTestCase {
    private let mind = """
        # Plan

        ```mermaid
        mindmap
          root((cmds))
            Ideas
              Live map
                Refresh
            Work
        ```

        ```text
        Ideas
        ```
        """

    private func added(_ text: String, under: String, _ label: String) throws -> String {
        switch MapEdit.addNode(in: text, under: under, label: label) {
        case .success(let result): return result
        case .failure(let failure): XCTFail(failure.message); return text
        }
    }

    func testAddsAfterTheLastDescendant() throws {
        let result = try added(mind, under: "Ideas", "Team map")
        XCTAssertTrue(result.contains("        Refresh\n      Team map\n    Work"), result)
        // The root is found by its decoded label; text is written as text, never as syntax.
        let root = try added(mind, under: "cmds", "a: (b) [c]")
        XCTAssertTrue(root.contains("    Work\n    a#58; #40;b#41; #91;c#93;\n```"), root)
    }

    func testMissingAndAmbiguousLabelsWriteNothing() {
        XCTAssertEqual(MapEdit.addNode(in: mind, under: "Nope", label: "x"), .failure(.init("no node labelled “Nope”")))
        let twice = mind.replacingOccurrences(of: "    Work", with: "    Ideas")
        guard case .failure(let failure) = MapEdit.addNode(in: twice, under: "Ideas", label: "x") else { return XCTFail() }
        XCTAssertTrue(failure.message.contains("lines 6, 9"), failure.message)
        XCTAssertEqual(MapEdit.addNode(in: "```text\nIdeas\n```\n", under: "Ideas", label: "x"),
                       .failure(.init("no ```mermaid mindmap in the file")))
    }

    func testTabsAndCRLFAreKept() throws {
        let tabs = "```mermaid\nmindmap\n\troot\n\t\tA\n```\n"
        XCTAssertEqual(try added(tabs, under: "A", "B"), "```mermaid\nmindmap\n\troot\n\t\tA\n\t\t\tB\n```\n")
        let crlf = "```mermaid\r\nmindmap\r\n  root\r\n    A\r\n```\r\n"
        XCTAssertEqual(try added(crlf, under: "root", "B"), "```mermaid\r\nmindmap\r\n  root\r\n    A\r\n    B\r\n```\r\n")
    }

    private let chart = """
        ```mermaid
        gantt
          dateFormat YYYY-MM-DD
          Login page :a1, 2026-12-01, 3d
          Signup :active, a2, after a1, 2d
          Ship : 2026-12-10, 1d
        ```
        """

    func testMarksDoneByIDKeepingDates() {
        guard case .success(let result?) = MapEdit.markDone(in: chart, id: "a2") else { return XCTFail() }
        XCTAssertTrue(result.contains("  Signup :done, active, a2, after a1, 2d"), result)
        XCTAssertEqual(MapEdit.markDone(in: result, id: "a2"), .success(nil))
        guard case .success(let first?) = MapEdit.markDone(in: chart, id: "a1") else { return XCTFail() }
        XCTAssertTrue(first.contains("  Login page :done, a1, 2026-12-01, 3d"), first)
    }

    func testTaskIDsMustBeUnique() {
        guard case .failure(let none) = MapEdit.markDone(in: chart, id: "Signup") else { return XCTFail() }
        XCTAssertTrue(none.message.hasPrefix("no task with the id “Signup”"), none.message)
        let twice = chart + "\n\n" + chart
        guard case .failure(let several) = MapEdit.markDone(in: twice, id: "a1") else { return XCTFail() }
        XCTAssertTrue(several.message.contains("lines 4, 12"), several.message)
        XCTAssertEqual(MapEdit.markDone(in: "# none\n", id: "a1"), .failure(.init("no ```mermaid gantt chart in the file")))
    }
}
