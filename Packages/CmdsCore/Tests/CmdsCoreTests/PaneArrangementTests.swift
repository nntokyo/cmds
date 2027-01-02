import Foundation
import XCTest
@testable import CmdsCore

/// Every kind of pane has an answer for every way of arranging panes, and the docs say the same (#1480).
final class PaneArrangementTests: XCTestCase {
    func testTheDocumentedTableIsTheOneInTheCode() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("docs/internals/pane-arrangement.md"), encoding: .utf8)
        let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("| ") }.map { line in
            line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let header = try XCTUnwrap(rows.first { $0.first == "Operation" })
        XCTAssertEqual(Array(header.dropFirst()), PaneKind.allCases.map(\.rawValue))
        let documented = rows.filter { $0.count == header.count && $0.first != "Operation" }
        XCTAssertEqual(documented.map { $0[0] }, PaneArrangement.allCases.map(\.rawValue))
        for (row, operation) in zip(documented, PaneArrangement.allCases) {
            let answers = PaneKind.allCases.map { operation.answer(for: $0) == .works ? "yes" : "no" }
            XCTAssertEqual(Array(row.dropFirst()), answers, operation.rawValue)
        }
    }

    func testAMailPaneIsNotDuplicated() {
        XCTAssertEqual(PaneArrangement.duplicateTab.answer(for: .mail), .notApplicable)
        XCTAssertEqual(PaneArrangement.duplicateTab.answer(for: .browser), .works)
    }
}
