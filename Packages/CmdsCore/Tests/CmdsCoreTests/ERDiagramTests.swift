import XCTest
@testable import CmdsCore

/// Mermaid ER diagrams drawn in the preview (#854; docs/internals/maps-detail.md 4.3 and 5).
final class ERDiagramTests: XCTestCase {
    private func lines(_ text: String, from first: Int = 2) -> [MermaidMap.Line] {
        text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map {
            MermaidMap.Line(text: String($0.element), number: first + $0.offset)
        }
    }

    private func parse(_ body: String) -> Result<ERDiagram, MermaidMap.Failure> { ERDiagram.parse(lines(body)) }

    private func diagram(_ body: String, file: StaticString = #filePath, line: UInt = #line) throws -> ERDiagram {
        switch parse(body) {
        case .success(let diagram): return diagram
        case .failure(let failure):
            XCTFail("not parsed: \(failure)", file: file, line: line)
            throw XCTSkip()
        }
    }

    private func refusal(_ body: String) -> String? {
        if case .failure(let failure) = parse(body) { return failure.note }
        return nil
    }

    // MARK: Parsing

    func testEveryMarkerOnBothSidesAndEveryLine() throws {
        let markers: [(String, ERDiagram.Relationship.End)] = [
            ("|o", .zeroOrOne), ("o|", .zeroOrOne), ("||", .exactlyOne), ("}o", .zeroOrMore), ("o{", .zeroOrMore),
            ("}|", .oneOrMore), ("|{", .oneOrMore),
        ]
        for (left, a) in markers {
            for (right, b) in markers {
                let d = try diagram("A \(left)--\(right) B : has")
                XCTAssertEqual(d.relationships.first?.fromEnd, a, left)
                XCTAssertEqual(d.relationships.first?.toEnd, b, right)
            }
        }
        for (line, identifying) in [("--", true), ("..", false), (".-", false), ("-.", false)] {
            XCTAssertEqual(try diagram("A ||\(line)o{ B : x").relationships.first?.identifying, identifying, line)
        }
        let words = try diagram("""
          A one or zero to ZERO OR MANY B : x
          C only one optionally to 1+ D : "two words"
          E many(1) to 0+ F : y
          G 1 to many G : self
        """)
        XCTAssertEqual(words.relationships.map(\.fromEnd), [.zeroOrOne, .exactlyOne, .oneOrMore, .exactlyOne])
        XCTAssertEqual(words.relationships.map(\.toEnd), [.zeroOrMore, .oneOrMore, .zeroOrMore, .zeroOrMore])
        XCTAssertEqual(words.relationships.map(\.identifying), [true, false, true, true])
        XCTAssertEqual(words.relationships[1].label, "two words")
        XCTAssertEqual(words.entities.map(\.name), ["A", "B", "C", "D", "E", "F", "G"])
    }

    func testRefusalsNameTheirLine() {
        XCTAssertEqual(refusal("A exactly one to many B : x"), "Not drawn: “exactly one” (Mermaid writes only one) (line 2)")
        XCTAssertEqual(refusal("A u--o{ B : x"), "Not drawn: the u end (line 2)")
        XCTAssertEqual(refusal("  direction TB"), "Not drawn: direction TB (cmds draws top to bottom or LR) (line 2)")
        XCTAssertEqual(refusal("A {\n  decimal(10,2) price\n}"), "Not drawn: a comma or a space inside a type (line 3)")
        XCTAssertEqual(refusal("A {\n  string? name\n}"), "Not drawn: an attribute line cmds cannot read (type name [PK, FK, UK] \"comment\") (line 3)")
        XCTAssertEqual(refusal("A {\n  string name"), "Not drawn: a block left open (line 2)")
        XCTAssertEqual(refusal("A ||--o{ B"), "Not drawn: a relationship without a label (line 2)")
        XCTAssertEqual(refusal("A ||--o{ B : two words"), "Not drawn: a label with spaces outside quotes (line 2)")
        XCTAssertEqual(refusal("class ||--o{ B : x"), "Not drawn: class (styles and classes) (line 2)")
        XCTAssertEqual(refusal("TO-DO ||--o{ B : x"), "Not drawn: “TO-DO” as an entity name (a Mermaid keyword) (line 2)")
        XCTAssertEqual(refusal("A:::warm"), "Not drawn: classes (:::) (line 2)")
        XCTAssertEqual(refusal("style A fill:#f00"), "Not drawn: style (styles and classes) (line 2)")
        XCTAssertEqual(refusal("A ==> B"), "Not drawn: a line cmds cannot read as an entity or a relationship (line 2)")
        XCTAssertEqual(refusal("  "), "Not drawn: nothing to draw (line 1)")
    }

    func testEntitiesAliasesBlocksAndAttributes() throws {
        let d = try diagram("""
          CUSTOMER["Customer"] {
            string name PK "the full name"
            int id pk, fk
            List~T~ items
            string *starred UK
          }
          EMPTY {}
          ORDER[Order]
          CUSTOMER {
            date since
          }
          LINE-ITEM
          CUSTOMER ||--o{ ORDER : places
        """)
        XCTAssertEqual(d.entities.map(\.name), ["CUSTOMER", "EMPTY", "ORDER", "LINE-ITEM"])
        XCTAssertEqual(d.entities.map(\.shown), ["Customer", "EMPTY", "Order", "LINE-ITEM"])
        let attributes = d.entities[0].attributes
        XCTAssertEqual(attributes.map(\.name), ["name", "id", "items", "*starred", "since"], "a second block appends")
        XCTAssertEqual(attributes[0].keys, [.pk])
        XCTAssertEqual(attributes[0].comment, "the full name")
        XCTAssertEqual(attributes[1].keys, [.pk, .fk])
        XCTAssertEqual(attributes[2].type, "List~T~")
        XCTAssertEqual(attributes[3].keys, [.uk])
    }

    func testAccessibilityDirectionAndFrontMatterTitle() throws {
        let d = try diagram("""
          accTitle: Orders
          accDescr {
            customers and
            their orders
          }
          direction LR
          A ||--|{ B : has
        """)
        XCTAssertEqual(d.accTitle, "Orders")
        XCTAssertEqual(d.accDescr, "customers and their orders")
        XCTAssertTrue(d.leftToRight)
        let html = MarkdownHTML.render("```mermaid\n---\ntitle: Shop\n---\nerDiagram\n  A ||--o{ B : has\n```\n", context: MermaidMap.Context())
        XCTAssertTrue(html.contains("<figure class=\"cmds-map er\">"), html)
        XCTAssertTrue(html.contains("<title>Shop</title>"))
    }

    // MARK: Layout

    private func layout(_ body: String) throws -> (ERDiagram, ERLayout) {
        let d = try diagram(body)
        let sizes = d.entities.map { (w: 60 + Double($0.name.count * 7), h: 28 + 22 * Double($0.attributes.count)) }
        return (d, ERLayout(d, sizes: sizes))
    }

    func testParentsComeBeforeTheirChildren() throws {
        let (d, top) = try layout("A ||--o{ B : x\nB ||--|{ C : y\nD }o--|| C : z\nLONE")
        let y = Dictionary(uniqueKeysWithValues: d.entities.enumerated().map { ($1.name, top.boxes[$0].y) })
        XCTAssertLessThan(y["A"]!, y["B"]!)
        XCTAssertLessThan(y["B"]!, y["C"]!)
        XCTAssertLessThan(y["C"]!, y["D"]!, "the side marked || is the parent")
        XCTAssertGreaterThan(y["LONE"]!, y["D"]!, "unrelated entities in a last layer")
        let (e, left) = try layout("direction LR\nA ||--o{ B : x")
        XCTAssertLessThan(left.boxes[0].x, left.boxes[1].x, "left to right")
        XCTAssertEqual(left.boxes[0].y + left.boxes[0].h / 2, left.boxes[1].y + left.boxes[1].h / 2, accuracy: 0.01)
        XCTAssertEqual(e.entities.count, 2)
    }

    func testCyclesAndSelfRelationsAreDrawn() throws {
        let (d, l) = try layout("A ||--o{ B : x\nB ||--o{ C : y\nC ||--o{ A : z\nA ||--o{ A : self")
        XCTAssertEqual(l.lines.count, d.relationships.count)
        Self.assertClean(l)
    }

    func testRandomGraphsHaveNoOverlapsAndNoLineThroughABox() throws {
        var generator = SeededGenerator(seed: 854)
        for round in 0..<40 {
            let count = Int.random(in: 2...60, using: &generator)
            var body = round % 3 == 0 ? "direction LR\n" : ""
            for i in 0..<count { body += "E\(i) {\n" + String(repeating: "  int f\n", count: Int.random(in: 0...4, using: &generator)) + "}\n" }
            for _ in 0..<Int.random(in: 0...(count * 2), using: &generator) {
                let a = Int.random(in: 0..<count, using: &generator), b = Int.random(in: 0..<count, using: &generator)
                let ends = ["||", "|o", "}o", "}|"].randomElement(using: &generator)!
                body += "E\(a) \(ends)--o{ E\(b) : r\n"
            }
            let (_, l) = try layout(body)
            Self.assertClean(l, "round \(round)")
            let (_, again) = try layout(body)
            XCTAssertEqual(l.boxes.map(\.x), again.boxes.map(\.x), "the same input, the same drawing")
        }
    }

    /// No two boxes overlap, and no line segment enters a box (end points touch the box's edge only).
    static func assertClean(_ l: ERLayout, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        for (i, a) in l.boxes.enumerated() {
            for b in l.boxes[(i + 1)...] {
                let apart = a.x + a.w <= b.x || b.x + b.w <= a.x || a.y + a.h <= b.y || b.y + b.h <= a.y
                XCTAssertTrue(apart, "boxes overlap \(message)", file: file, line: line)
            }
        }
        for path in l.lines {
            for (p, q) in zip(path.points, path.points.dropFirst()) {
                for box in l.boxes {
                    let (x0, x1) = (min(p.x, q.x), max(p.x, q.x)), (y0, y1) = (min(p.y, q.y), max(p.y, q.y))
                    let inside = x1 > box.x + 0.5 && x0 < box.x + box.w - 0.5 && y1 > box.y + 0.5 && y0 < box.y + box.h - 0.5
                    XCTAssertFalse(inside, "a line passes through a box \(message)", file: file, line: line)
                }
            }
        }
    }

    // MARK: SVG

    func testTheSVGIsSafeWellFormedAndHasItsTextTwin() {
        // Mermaid strings cannot hold a double quote; `#quot;` decodes to one.
        let hostile = "#quot;'><script>alert</script>\u{202E}\u{07}<img onerror=x>"
        let markdown = """
        ```mermaid
        erDiagram
          accTitle: \(hostile)
          A["\(hostile)"] {
            string name PK "\(hostile)"
          }
          A ||--o{ B : "\(hostile)"
          B }|..|| C : javascript
        ```
        """
        let html = MarkdownHTML.render(markdown, context: MermaidMap.Context())
        XCTAssertTrue(html.contains("<figure class=\"cmds-map er\">"), html)
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertNil(html.range(of: #"<[^>]*\son\w+\s*="#, options: .regularExpression))
        XCTAssertFalse(html.contains(" id=\""))
        XCTAssertFalse(html.contains("\u{202E}"))
        guard let svg = html.range(of: #"<svg[\s\S]*?</svg>"#, options: .regularExpression) else { return XCTFail(html) }
        let parser = XMLParser(data: Data(html[svg].utf8))
        XCTAssertTrue(parser.parse(), String(describing: parser.parserError))
        XCTAssertTrue(html.contains("<li>B (one or more) to C (exactly one): javascript, non-identifying</li>"), html)
        XCTAssertTrue(html.contains("<th>Type</th>"))
        XCTAssertTrue(html.contains("class=\"rel dashed\""))
    }

    func testAnUnsupportedBlockStaysCodeWithANote() {
        let html = MarkdownHTML.render("```mermaid\nerDiagram\n  A u--o{ B : x\n```\n", context: MermaidMap.Context())
        XCTAssertTrue(html.contains("<p class=\"cmds-map-note\">Not drawn: the u end (line 3)</p>"), html)
    }
}

/// A small deterministic generator (SplitMix64) for repeatable random graphs.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
