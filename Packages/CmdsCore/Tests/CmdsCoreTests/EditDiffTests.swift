import XCTest
@testable import CmdsCore

final class EditDiffTests: XCTestCase {
    func testEditKeepsContextAndOrdersRemovedFirst() {
        let old = (1...10).map { "line \($0)" }.joined(separator: "\n")
        let new = old.replacingOccurrences(of: "line 5", with: "line five").replacingOccurrences(of: "line 6", with: "line six")
        let diff = EditDiff.from(tool: "Edit", input: ["file_path": "/x", "old_string": old, "new_string": new])!
        XCTAssertEqual(diff.lines, [.gap, .same("line 3"), .same("line 4"),
                                    .removed("line 5"), .removed("line 6"), .added("line five"), .added("line six"),
                                    .same("line 7"), .same("line 8"), .gap])
    }

    func testMultiEditWriteAndOthers() {
        let multi = EditDiff.from(tool: "MultiEdit", input: ["edits": [["old_string": "a", "new_string": "b"],
                                                                      ["old_string": "c", "new_string": "c\nd"]]])!
        XCTAssertEqual(multi.lines, [.removed("a"), .added("b"), .gap, .same("c"), .added("d")])
        // One gap between changes even when the next begins with one.
        let long = (1...8).map { "l\($0)" }.joined(separator: "\n")
        let spaced = EditDiff.from(tool: "MultiEdit", input: ["edits": [["old_string": "P", "new_string": "Q"],
                                                                       ["old_string": long, "new_string": long + "\nl9"]]])!
        XCTAssertEqual(spaced.lines.filter { $0 == .gap }.count, 1)
        XCTAssertEqual(spaced.lines.first(where: { $0 == .gap }).flatMap { spaced.lines.firstIndex(of: $0) }, 2)
        let write = EditDiff.from(tool: "Write", input: ["file_path": "/x", "content": "one\ntwo"])!
        XCTAssertTrue(write.isNewFile)
        XCTAssertEqual(write.lines, [.added("one"), .added("two")])
        XCTAssertNil(EditDiff.from(tool: "Bash", input: ["command": "ls"]))
        XCTAssertNil(EditDiff.from(tool: "Edit", input: ["file_path": "/x"]))
        XCTAssertTrue(write.coloredText.contains("\u{1b}[32m+ one"))
    }

    func testCRLFTrailingNewlineAndEscapes() {
        let write = EditDiff.from(tool: "Write", input: ["content": "1\r\n2\u{1b}[31m\r\n3\r\n"])!
        XCTAssertEqual(write.lines, [.added("1"), .added("2"), .added("3")])
        XCTAssertEqual(write.added, 3)
        let edit = EditDiff.from(tool: "Edit", input: ["old_string": "a\rb", "new_string": "a\rc"])!
        XCTAssertEqual(edit.lines, [.same("a"), .removed("b"), .added("c")])
        XCTAssertEqual(edit.removed, 1)
    }

    func testHugeSidesFallBack() {
        let old = (1...600).map(String.init).joined(separator: "\n"), new = (1...600).map { "x\($0)" }.joined(separator: "\n")
        let lines = EditDiff.lines(old: old, new: new)
        XCTAssertEqual(lines.count, 1200)
        XCTAssertEqual(lines.first, .removed("1"))
    }
}
