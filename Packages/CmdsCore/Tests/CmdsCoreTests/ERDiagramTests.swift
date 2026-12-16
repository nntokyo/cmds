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
        XCTAssertEqual(refusal("A ||--o{ B : two words"), "Not drawn: a label with spaces or signs outside quotes (line 2)")
        XCTAssertEqual(refusal("class ||--o{ B : x"), "Not drawn: class (styles and classes) (line 2)")
        XCTAssertEqual(refusal("TO-DO ||--o{ B : x"), "Not drawn: “TO-DO” as an entity name (a Mermaid keyword) (line 2)")
        XCTAssertEqual(refusal("A:::warm"), "Not drawn: classes (:::) (line 2)")
        XCTAssertEqual(refusal("style A fill:#f00"), "Not drawn: style (styles and classes) (line 2)")
        XCTAssertEqual(refusal("A ==> B"), "Not drawn: a line cmds cannot read as an entity or a relationship (line 2)")
        XCTAssertEqual(refusal("  "), "Not drawn: nothing to draw (line 1)")
    }

    /// What GitHub's Mermaid 11 lexer rejects or reads otherwise is refused, never drawn differently (review of #854).
    func testWhatGitHubReadsOtherwiseIsRefused() {
        let label = "Not drawn: a label starting with a Mermaid keyword outside quotes (line 2)"
        XCTAssertEqual(refusal("A ||--o{ B : one-to-many"), label)
        XCTAssertEqual(refusal("A ||--o{ B : many"), label)
        XCTAssertEqual(refusal("A ||--o{ B : 1+"), label)
        XCTAssertEqual(refusal("A ||--o{ B : has.many"), "Not drawn: a label with spaces or signs outside quotes (line 2)")
        XCTAssertEqual(refusal("A ||--o{ B : x!"), "Not drawn: a label with spaces or signs outside quotes (line 2)")
        XCTAssertNotNil(refusal("A ||--o{ B : \"a\" \"b\""))
        XCTAssertNil(refusal("A ||--o{ B : owns"), "a plain word")
        XCTAssertNil(refusal("A ||--o{ B : 注文する"), "non-ASCII")
        XCTAssertNil(refusal("A ||--o{ B : oneness"), "a keyword inside a longer word")
        let alias = "Not drawn: an alias that is not one word or a quoted name (line 2)"
        XCTAssertEqual(refusal("CUSTOMER[Customer account]"), alias)
        XCTAssertEqual(refusal("A[]"), alias)
        XCTAssertEqual(refusal("A[one]"), alias)
        XCTAssertNil(refusal("A[\"Customer account\"]"))
        XCTAssertEqual(refusal("ERDIAGRAM ||--o{ B : x"), "Not drawn: “ERDIAGRAM” as an entity name (a Mermaid keyword) (line 2)")
        XCTAssertEqual(refusal("u注文 ||--o{ B : x"), "Not drawn: “u注文” as an entity name (a Mermaid keyword) (line 2)")
        XCTAssertNil(refusal("uses ||--o{ B : x"))
        XCTAssertNotNil(refusal("\"50% off\" ||--o{ B : x"))
        XCTAssertEqual(refusal("A {\n  string pk\n}"), "Not drawn: PK, FK or UK as a type or a name (line 3)")
        XCTAssertEqual(refusal("A {\n  List~T~ items \"a ~ b\"\n}"), "Not drawn: a ~ outside a generic type (line 3)")
        XCTAssertEqual(refusal("A ||--o{ B : \"sort direction LR\""),
                       "Not drawn: “direction” inside a line (Mermaid reads the line as a direction) (line 2)")
        XCTAssertEqual(refusal("A ||--o{ B : x\naccDescr {\nC ||--o{ D : y"), "Not drawn: an accDescr { without its } (line 3)")
        XCTAssertEqual(refusal("A-------------------------------------------------------- {"), "Not drawn: a block left open (line 2)")
        let html = MarkdownHTML.render("```mermaid\n---\nconfig:\n  layout: elk\n---\nerDiagram\n  A ||--o{ B : x\n```\n", context: MermaidMap.Context())
        XCTAssertTrue(html.contains("Not drawn: Mermaid settings (config or %%{init}%%) (line 3)"), html)
    }

    func testLongNamesAndOpenDescriptionsStayFast() {
        let started = Date()
        _ = parse("A" + String(repeating: "-", count: 200_000))
        _ = parse("A\naccDescr {\n" + String(repeating: "x\n", count: 200_000))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "linear, not quadratic (a debug build)")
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
        XCTAssertTrue(html.contains("<figure class=\"cmds-map er\" data-er=\"0\" data-first=\"2\" data-count=\"5\" data-hash=\""), html)
        XCTAssertTrue(html.contains("<title>Shop</title>"))
    }

    // MARK: Layout

    private func layout(_ body: String) throws -> (ERDiagram, ERLayout) {
        let d = try diagram(body)
        let sizes = d.entities.map { (w: 60 + Double($0.name.count * 7), h: 28 + 22 * Double($0.attributes.count)) }
        var widths: [Int: Double] = [:]
        for r in d.relationships.indices { widths[r] = 40 + Double(r % 4) * 30 }
        return (d, ERLayout(d, sizes: sizes, labelWidths: widths))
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
        for lr in [false, true] {
            let (_, loops) = try layout((lr ? "direction LR\n" : "") + "E ||--o{ E : manages\nE |o--|| E : mentors\nE }|..|{ E : knows")
            Self.assertClean(loops, lr ? "LR" : "TB")
            XCTAssertEqual(Set(loops.lines.map { "\($0.points[0].x),\($0.points[0].y)" }).count, 3, "each loop its own place")
        }
    }

    func testLinesStartAndEndOnTheirOwnBoxes() throws {
        for lr in [false, true] {
            let (d, l) = try layout((lr ? "direction LR\n" : "") + "A ||--o{ B : x\nB ||--o{ C : y\nC ||--o{ A : z\nD }o--|| C : w\nB ||--o{ B : s")
            for line in l.lines {
                let rel = d.relationships[line.relationship]
                XCTAssertTrue(Self.onEdge(line.points.first!, l.boxes[rel.from]), "from end on the from box")
                XCTAssertTrue(Self.onEdge(line.points.last!, l.boxes[rel.to]), "to end on the to box")
            }
        }
    }

    static func onEdge(_ p: (x: Double, y: Double), _ b: ERLayout.Box) -> Bool {
        let inX = p.x >= b.x - 0.01 && p.x <= b.x + b.w + 0.01, inY = p.y >= b.y - 0.01 && p.y <= b.y + b.h + 0.01
        let onX = abs(p.x - b.x) < 0.01 || abs(p.x - b.x - b.w) < 0.01, onY = abs(p.y - b.y) < 0.01 || abs(p.y - b.y - b.h) < 0.01
        return inX && inY && (onX || onY)
    }

    func testRandomGraphsHaveNoOverlapsAndNoLineThroughABox() throws {
        var generator = SeededGenerator(seed: 854)
        for round in 0..<40 {
            let count = Int.random(in: 2...60, using: &generator)
            var body = round % 3 == 0 ? "direction LR\n" : ""
            for i in 0..<count { body += "E\(i) {\n" + String(repeating: "  int f\n", count: Int.random(in: 0...4, using: &generator)) + "}\n" }
            for _ in 0..<Int.random(in: 0...(count * 2), using: &generator) {
                let a = Int.random(in: 0..<count, using: &generator)
                let b = Int.random(in: 0..<10, using: &generator) == 0 ? a : Int.random(in: 0..<count, using: &generator)
                let ends = ["||", "|o", "}o", "}|"].randomElement(using: &generator)!
                body += "E\(a) \(ends)--o{ E\(b) : r\n"
            }
            let (_, l) = try layout(body)
            Self.assertClean(l, "round \(round)")
            let (_, again) = try layout(body)
            XCTAssertEqual(l.boxes.map(\.x), again.boxes.map(\.x), "the same input, the same drawing")
        }
    }

    /// No two boxes overlap, no line segment enters a box (end points touch the box's edge only), and no label covers
    /// a box.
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
            let (lx0, lx1) = (path.label.x - path.labelWidth / 2, path.label.x + path.labelWidth / 2)
            let (ly0, ly1) = (path.label.y - 9, path.label.y + 9)
            for box in l.boxes {
                let covers = lx1 > box.x + 0.5 && lx0 < box.x + box.w - 0.5 && ly1 > box.y + 0.5 && ly0 < box.y + box.h - 0.5
                XCTAssertFalse(covers, "a label covers a box \(message)", file: file, line: line)
            }
        }
    }

    // MARK: SVG

    func testTheSVGIsSafeWellFormedAndHasItsTextTwin() {
        // Mermaid strings cannot hold a double quote; `#quot;` decodes to one.
        let hostile = "#65534;#quot;'><script>alert</script>\u{202E}\u{07}<img onerror=x>"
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
        XCTAssertTrue(html.contains("<figure class=\"cmds-map er\" data-er=\"0\" data-first=\"2\" data-count=\"7\" data-hash=\""), html)
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertNil(html.range(of: #"<[^>]*\son\w+\s*="#, options: .regularExpression))
        XCTAssertFalse(html.contains(" id=\""))
        XCTAssertFalse(html.contains("\u{202E}"))
        guard let svg = html.range(of: #"<svg[\s\S]*?</svg>"#, options: .regularExpression) else { return XCTFail(html) }
        let parser = XMLParser(data: Data(html[svg].utf8))
        XCTAssertTrue(parser.parse(), String(describing: parser.parserError))
        XCTAssertTrue(html.contains("<li data-r=\"1\" data-a=\"1\" data-b=\"2\">B (one or more) to C (exactly one): javascript, non-identifying</li>"), html)
        XCTAssertTrue(html.contains("<g class=\"entity\" data-e=\"0\" data-name=\"A\">"), "the entity's id, not its shown name")
        XCTAssertTrue(html.contains("<th>Type</th>"))
        XCTAssertTrue(html.contains("class=\"rel dashed\""))
    }

    func testMovedBoxesStayWhereTheyWerePutAndLinesFollow() throws {
        let (d, auto) = try layout("A ||--o{ B : has\nB ||--|{ C : holds\nA ||--o{ C : sees\nC ||--o{ C : parent")
        var moved = auto
        moved.arrange([0: ERPoint(x: 600, y: 400), 2: ERPoint(x: -50, y: .infinity)], diagram: d)
        XCTAssertEqual(moved.boxes[0].x, 600)
        XCTAssertEqual(moved.boxes[0].y, 400)
        XCTAssertEqual(moved.boxes[2].x, auto.boxes[2].x, "an invalid point is ignored")
        XCTAssertGreaterThanOrEqual(moved.width, 600 + moved.boxes[0].w)
        XCTAssertGreaterThanOrEqual(moved.height, 400 + moved.boxes[0].h)
        for line in moved.lines {
            let rel = d.relationships[line.relationship]
            XCTAssertTrue(Self.onEdge(line.points[0], moved.boxes[rel.from]), "line \(line.relationship) starts on its box")
            XCTAssertTrue(Self.onEdge(line.points[line.points.count - 1], moved.boxes[rel.to]), "line \(line.relationship) ends on its box")
            for p in line.points { XCTAssertTrue(p.x.isFinite && p.y.isFinite) }
        }
        // Clamped into the drawing.
        var edge = auto
        edge.arrange([1: ERPoint(x: 0, y: 0)], diagram: d)
        XCTAssertEqual(edge.boxes[1].x, ERLayout.margin)
    }

    func testTheFileKeepsMovedBoxesPerDiagramByName() {
        let markdown = "```mermaid\nerDiagram\n  A ||--o{ B : x\n```\n\n```mermaid\nerDiagram\n  A ||--o{ C : y\n```\n"
        let plain = MarkdownHTML.render(markdown, context: MermaidMap.Context())
        XCTAssertTrue(plain.contains("data-er=\"0\" data-first=\"2\" data-count=\"2\" data-hash=") && plain.contains("data-er=\"1\" data-first=\"7\" data-count=\"2\" data-hash="), plain)
        XCTAssertFalse(plain.contains("data-arranged"))
        let arranged = MarkdownHTML.render(markdown, context: MermaidMap.Context(arrangements: [1: ["A": ERPoint(x: 300, y: 250), "Gone": ERPoint(x: 1, y: 1)]]))
        XCTAssertTrue(arranged.range(of: #"data-er="1" data-first="7" data-count="2" data-hash="[0-9a-f]+" data-arranged="""#, options: .regularExpression) != nil, arranged)
        XCTAssertFalse(arranged.contains("data-er=\"0\" data-arranged"), "only the second diagram")
        XCTAssertTrue(arranged.contains("<rect x=\"300\" y=\"250\""), arranged)
        let names = MarkdownHTML.render(markdown, context: MermaidMap.Context(arrangements: [0: ["Gone": ERPoint(x: 1, y: 1)]]))
        XCTAssertFalse(names.contains("data-arranged"), "a name no longer in the diagram moves nothing")
    }

    func testThePreviewScriptGetsItsLabelsAsData() {
        let script = ERInteraction.script(labels: ["fit": "Fit \"</script>", "hint": "h"])
        XCTAssertFalse(script.contains("__LABELS__"))
        XCTAssertTrue(script.contains(#""fit":"Fit \"<\/script>""#) || script.contains(#""fit":"Fit \"</script>""#), "JSON-encoded")
        XCTAssertFalse(script.contains("innerHTML"), "controls are built with DOM calls")
        XCTAssertTrue(script.contains("messageHandlers.cmdsER"))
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
