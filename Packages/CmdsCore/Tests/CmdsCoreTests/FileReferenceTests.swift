import XCTest
@testable import CmdsCore

final class FileReferenceTests: XCTestCase {
    func testAPlaceInAFileAsCompilersPrintIt() {
        let files: Set<String> = ["/p/src/a.ts", "/p/with space.swift", "/p/日本語.md", "/p/odd:12", "/p/$(touch x);`y`.sh"]
        func place(_ text: String) -> FileReference? { FileReference.existing(text) { files.contains($0) } }
        XCTAssertEqual(place("/p/src/a.ts"), .init(path: "/p/src/a.ts"))
        XCTAssertEqual(place("/p/src/a.ts:42"), .init(path: "/p/src/a.ts", line: 42))
        XCTAssertEqual(place("/p/src/a.ts:42:7"), .init(path: "/p/src/a.ts", line: 42, column: 7))
        XCTAssertEqual(place("/p/src/a.ts:42:7:"), .init(path: "/p/src/a.ts", line: 42, column: 7))
        XCTAssertEqual(place("/p/src/a.ts:42:"), .init(path: "/p/src/a.ts", line: 42))
        XCTAssertEqual(place("/p/with space.swift:3"), .init(path: "/p/with space.swift", line: 3))
        XCTAssertEqual(place("/p/日本語.md:3:1"), .init(path: "/p/日本語.md", line: 3, column: 1))
        XCTAssertEqual(place("/p/odd:12"), .init(path: "/p/odd:12"), "a file of that name comes first")
        XCTAssertEqual(place("/p/odd:12:5"), .init(path: "/p/odd:12", line: 5))
        XCTAssertEqual(place("/p/src/a.ts:0"), .init(path: "/p/src/a.ts"))
        XCTAssertEqual(place("/p/$(touch x);`y`.sh:9"), .init(path: "/p/$(touch x);`y`.sh", line: 9))
        for missing in ["/p/gone.ts:4", "/p/src/a.ts:", "/p/src/a.ts:x", "/p/src/a.ts:99999999999999999999", ""] { XCTAssertNil(place(missing), missing) }
    }

    func testEditorsGetTheLineAsAnArgument() throws {
        let file = FileReference(path: "/p/a b;$(x).ts", line: 42, column: 7)
        func arguments(_ id: String, _ file: FileReference) throws -> [String] { try XCTUnwrap(TextEditorApp.all.first { $0.id == id }).arguments(for: file) }
        XCTAssertEqual(try arguments("com.microsoft.VSCode", file), ["--goto", "/p/a b;$(x).ts:42:7"])
        XCTAssertEqual(try arguments("dev.zed.Zed", .init(path: "/p/a.ts", line: 42)), ["/p/a.ts:42"])
        XCTAssertEqual(try arguments("com.apple.dt.Xcode", file), ["--line", "42", "/p/a b;$(x).ts"])
        XCTAssertEqual(try arguments("com.barebones.bbedit", file), ["+42", "/p/a b;$(x).ts"])
        for editor in TextEditorApp.all { XCTAssertEqual(editor.arguments(for: .init(path: "/p/a.ts")), ["/p/a.ts"]) }
        XCTAssertEqual(TextEditorApp.all[0].toolPath(app: "/A/Code.app"), "/A/Code.app/Contents/Resources/app/bin/code")
        XCTAssertEqual(TextEditorApp.all.first { $0.id == "com.apple.dt.Xcode" }?.toolPath(app: "/A/Xcode.app"), "/usr/bin/xed")
    }

    func testTheLineIsMarkedInTheSource() {
        let html = SourceHTML.render("one\ntwo\nthree", line: 2)
        XCTAssertTrue(html.contains("<tr id=\"cmds-line\" class=\"mark\"><td class=\"ln\">2</td>"), html)
        XCTAssertEqual(html.components(separatedBy: "cmds-line").count, 2)
        // Past the end: the end, and no line is marked as if it were the one.
        let past = SourceHTML.render("one\ntwo", line: 9)
        XCTAssertTrue(past.contains("<tr id=\"cmds-line\"><td class=\"ln\">2</td>"), past)
        XCTAssertFalse(SourceHTML.render("one\ntwo").contains("cmds-line"))
        // Not markup: `<T>` is no tag.
        XCTAssertFalse(SourceHTML.render("let a: Array<T>", line: 1, markup: false).contains("<span"))
    }
}
