import XCTest
@testable import CmdsCore

/// Edits to an ER block from its drawing (#878, maps-detail.md 5.1).
final class ERTextEditTests: XCTestCase {
    private let block = [
        "erDiagram",
        "  %% customers",
        "  CUSTOMER ||--o{ ORDER : places",
        "  CUSTOMER {",
        "    string name PK \"full name\"",
        "    string email UK",
        "  }",
        "  ORDER {",
        "    int id PK",
        "  }",
        "",
    ]

    private func table(_ name: String) throws -> ERTextEdit.Table {
        try ERTextEdit.table(named: name, in: block, firstLine: 10).get()
    }

    func testATableReadsWithItsLines() throws {
        let customer = try table("CUSTOMER")
        XCTAssertEqual(customer.attributes.map(\.name), ["name", "email"])
        XCTAssertEqual(customer.attributes.map(\.line), [14, 15])
        XCTAssertEqual(customer.attributes[0].keys, ["PK"])
        XCTAssertEqual(customer.attributes[0].comment, "full name")
        XCTAssertEqual(customer.relationships, [ERTextEdit.Relationship(other: "ORDER", thisIsFrom: true, thisEnd: .exactlyOne, otherEnd: .zeroOrMore,
                                                                         identifying: true, label: "places", line: 12)])
        let order = try table("ORDER")
        XCTAssertFalse(order.relationships[0].thisIsFrom)
        XCTAssertEqual(ERTextEdit.tableNames(block, firstLine: 10), ["CUSTOMER", "ORDER"])
    }

    func testOnlyChangedLinesAreRewritten() throws {
        let original = try table("CUSTOMER")
        var edited = original
        edited.attributes[1].comment = "work address"
        edited.attributes.append(.init(type: "date", name: "joined"))
        edited.relationships[0].otherEnd = .oneOrMore
        edited.relationships[0].label = "places often"
        let lines = try ERTextEdit.apply(edited, original: original, to: block, firstLine: 10).get()
        XCTAssertEqual(lines, [
            "erDiagram",
            "  %% customers",
            "  CUSTOMER ||--|{ ORDER : \"places often\"",
            "  CUSTOMER {",
            "    string name PK \"full name\"",
            "    string email UK \"work address\"",
            "    date joined",
            "  }",
            "  ORDER {",
            "    int id PK",
            "  }",
            "",
        ])
    }

    func testRenameRemoveAndAlias() throws {
        let original = try table("ORDER")
        var edited = original
        edited.name = "PURCHASE"
        edited.alias = "Purchase order"
        edited.attributes = []
        let lines = try ERTextEdit.apply(edited, original: original, to: block, firstLine: 10).get()
        XCTAssertEqual(lines[2], "  CUSTOMER ||--o{ PURCHASE : places")
        XCTAssertEqual(lines[7], "  PURCHASE[\"Purchase order\"] {")
        XCTAssertEqual(lines[8], "  }")
        XCTAssertEqual(lines.count, block.count - 1)
        var gone = original
        gone.relationships = []
        let without = try ERTextEdit.apply(gone, original: original, to: block, firstLine: 10).get()
        XCTAssertFalse(without.contains { $0.contains("places") })
    }

    func testANewTableAndRelationshipGoAtTheEnd() throws {
        let new = ERTextEdit.Table(name: "LINE-ITEM", attributes: [.init(type: "int", name: "qty")],
                                   relationships: [.init(other: "ORDER", thisIsFrom: false, thisEnd: .oneOrMore, otherEnd: .exactlyOne, label: "contains")])
        let lines = try ERTextEdit.apply(new, original: nil, to: block, firstLine: 10).get()
        XCTAssertEqual(Array(lines.suffix(5)), ["  LINE-ITEM {", "    int qty", "  }", "  ORDER ||--|{ LINE-ITEM : contains", ""])
    }

    func testWhatWouldNotParseIsRefused() throws {
        let original = try table("CUSTOMER")
        var clash = original
        clash.name = "ORDER"
        XCTAssertEqual(ERTextEdit.apply(clash, original: original, to: block, firstLine: 10), .failure("A table named “ORDER” already exists."))
        var quote = original
        quote.attributes[0].comment = "say \"hi\""
        if case .success = ERTextEdit.apply(quote, original: original, to: block, firstLine: 10) { XCTFail("quote accepted") }
        var keyword = original
        keyword.relationships[0].label = "one-to-many"
        let lines = try ERTextEdit.apply(keyword, original: original, to: block, firstLine: 10).get()
        XCTAssertEqual(lines[2], "  CUSTOMER ||--o{ ORDER : \"one-to-many\"", "a keyword label is quoted")
        var spaced = original
        spaced.attributes[0].type = "var char"
        if case .success = ERTextEdit.apply(spaced, original: original, to: block, firstLine: 10) { XCTFail("two-word type accepted") }
        XCTAssertEqual(ERTextEdit.formatName("many"), .success("\"many\""))
        XCTAssertEqual(ERTextEdit.formatName("a*b"), .failure("A name cannot hold \" ` * % or \\."))
        if case .success = ERTextEdit.apply(original, original: original, to: ["erDiagram", "  A u--o{ B : x"], firstLine: 10) {
            XCTFail("a block that no longer parses")
        }
    }

    func testTheFileKeepsItsBytesOutsideTheBlock() throws {
        let text = "\u{FEFF}# T\r\n\n```mermaid\nerDiagram\n  A ||--o{ B : x\n```\r\nend\n"
        let file = try XCTUnwrap(ERFileText(Data(text.utf8)))
        XCTAssertTrue(file.bom)
        let block = try XCTUnwrap(file.mermaidBlock(4..<6))
        XCTAssertEqual(block, ["erDiagram", "  A ||--o{ B : x"])
        let out = String(decoding: file.replacing(4..<6, with: ["erDiagram", "  A ||--|{ B : x", "  C"]), as: UTF8.self)
        XCTAssertEqual(out, "\u{FEFF}# T\r\n\n```mermaid\nerDiagram\n  A ||--|{ B : x\n  C\n```\r\nend\n", "endings, BOM and the rest kept")
        XCTAssertNil(file.mermaidBlock(4..<5), "the line after must close the fence")
        XCTAssertNil(file.mermaidBlock(5..<6), "the line before must open it")
        XCTAssertNil(ERFileText(Data("a\rb\n".utf8)), "a lone carriage return")
        XCTAssertNil(ERFileText(Data([0xFF, 0xFE, 0x00])), "not UTF-8")
        let other = try XCTUnwrap(ERFileText(Data("```text-mermaid\nerDiagram\n```\n".utf8)))
        XCTAssertNil(other.mermaidBlock(2..<3), "the language must be exactly mermaid")
        let unclosed = try XCTUnwrap(ERFileText(Data("```mermaid\nerDiagram\n  A".utf8)))
        XCTAssertEqual(unclosed.mermaidBlock(2..<4), ["erDiagram", "  A"], "a fence the file ends in")
        XCTAssertEqual(ERTextEdit.fingerprint(["erDiagram", "  A"]), ERTextEdit.fingerprint(["erDiagram", "A  "]))
        XCTAssertNotEqual(ERTextEdit.fingerprint(["erDiagram", "A"]), ERTextEdit.fingerprint(["erDiagram", "B"]))
    }

    func testRenamesAliasesAndUntouchedRows() throws {
        let block = ["erDiagram", "%% top", "  A ||--o{ A : parent", "  A {", "    int id", "  }", "  A[\"Old\"]",
                     "  A ||--o{ B : \"one<br>two\""]
        let original = try ERTextEdit.table(named: "A", in: block, firstLine: 2).get()
        var renamed = original
        renamed.name = "Node X"
        let lines = try ERTextEdit.apply(renamed, original: original, to: block, firstLine: 2).get()
        XCTAssertEqual(lines[2], "  \"Node X\" ||--o{ \"Node X\" : parent", "a self relation renamed to a quoted name")
        var aliased = original
        aliased.alias = "New"
        let withAlias = try ERTextEdit.apply(aliased, original: original, to: block, firstLine: 2).get()
        XCTAssertEqual(withAlias[3], "  A[New] {")
        XCTAssertEqual(withAlias[6], "  A", "a later alias would win, so it goes")
        var added = original
        added.attributes.append(.init(type: "int", name: "rank"))
        let untouched = try ERTextEdit.apply(added, original: original, to: block, firstLine: 2).get()
        XCTAssertTrue(untouched.contains(block[7]), "a label with <br> elsewhere does not block the edit, and stays as written")
        var related = original
        related.relationships.append(.init(other: "C", label: "has"))
        let indented = try ERTextEdit.apply(related, original: original, to: block, firstLine: 2).get()
        XCTAssertEqual(indented.last, "  A ||--o{ C : has", "indented like the diagram, not like a comment")
    }
}
