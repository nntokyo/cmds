import Foundation

// MARK: - Drawing

enum ERDrawing {
    static let headHeight = 28.0
    static let rowHeight = 22.0
    static let padding = 10.0
    static let columnGap = 12.0
    static let commentLimit = 40

    /// `ordinal`: the block's place among the file's ER diagrams (0, 1, …), which the preview's own script uses to
    /// keep a box moved by hand (`context.arrangements`). Data attributes (`data-e`, `data-r`, …) tie the drawing's
    /// parts to entities and relationships for that script (#878); they hold indexes and the escaped entity name only.
    static func figure(_ diagram: ERDiagram, title: String?, context: MermaidMap.Context, measure: TextMeasure,
                       ordinal: Int = 0, lines: (first: Int, count: Int, hash: String)? = nil) -> String {
        let n = MermaidMap.n
        let esc = MermaidMap.escape
        // Box sizes and attribute columns.
        var columns: [[Double]] = []
        let sizes: [(w: Double, h: Double)] = diagram.entities.map { entity in
            let rows = entity.attributes.map(cells)
            var widths = [Double](repeating: 0, count: 4)
            for row in rows { for (i, cell) in row.enumerated() { widths[i] = max(widths[i], measure.width(cell)) } }
            columns.append(widths)
            let used = widths.filter { $0 > 0 }
            let rowWidth = used.reduce(0, +) + Double(max(0, used.count - 1)) * columnGap + padding * 2
            let headWidth = measure.width(MermaidMap.cut(entity.shown), bold: true) + padding * 2
            return (max(80, rowWidth, headWidth), headHeight + rowHeight * Double(entity.attributes.count))
        }
        var labelWidths: [Int: Double] = [:]
        for (r, rel) in diagram.relationships.enumerated() { labelWidths[r] = labelWidth(rel, measure: measure) }
        var layout = ERLayout(diagram, sizes: sizes, labelWidths: labelWidths)
        var fixed: [Int: ERPoint] = [:]
        if let arranged = context.arrangements[ordinal] {
            for (i, entity) in diagram.entities.enumerated() { if let p = arranged[entity.name], p.isValid { fixed[i] = p } }
        }
        layout.arrange(fixed, diagram: diagram)
        var svg = ""
        // Lines first, then their end marks, boxes and labels over them.
        for line in layout.lines {
            let rel = diagram.relationships[line.relationship]
            let d = line.points.enumerated().map { "\($0.offset == 0 ? "M" : "L")\(n($0.element.x)) \(n($0.element.y))" }.joined()
            let tie = "data-r=\"\(line.relationship)\" data-a=\"\(rel.from)\" data-b=\"\(rel.to)\""
            svg += "<path class=\"rel\(rel.identifying ? "" : " dashed")\" \(tie) d=\"\(d)\"/>"
            if line.points.count >= 2 {
                svg += mark(rel.fromEnd, at: line.points[0], toward: line.points[1], tie: tie)
                svg += mark(rel.toEnd, at: line.points[line.points.count - 1], toward: line.points[line.points.count - 2], tie: tie)
            }
        }
        for (i, entity) in diagram.entities.enumerated() {
            let box = layout.boxes[i]
            var group = "<g class=\"entity\" data-e=\"\(i)\" data-name=\"\(esc(entity.name))\">"
            let shown = MermaidMap.cut(entity.shown)
            if shown != entity.shown || entity.alias != nil {
                group += "<title>\(esc(entity.alias != nil ? "\(entity.shown) (\(entity.name))" : entity.shown))</title>"
            }
            group += "<rect x=\"\(n(box.x))\" y=\"\(n(box.y))\" width=\"\(n(box.w))\" height=\"\(n(box.h))\"/>"
            group += "<rect class=\"head\" x=\"\(n(box.x))\" y=\"\(n(box.y))\" width=\"\(n(box.w))\" height=\"\(n(headHeight))\"/>"
            group += "<text class=\"name\" x=\"\(n(box.x + box.w / 2))\" y=\"\(n(box.y + 18.5))\" text-anchor=\"middle\">\(esc(shown))</text>"
            let widths = columns[i]
            for (r, attribute) in entity.attributes.enumerated() {
                let y = box.y + headHeight + rowHeight * Double(r)
                if r > 0 { group += "<path class=\"row\" d=\"M\(n(box.x)) \(n(y))H\(n(box.x + box.w))\"/>" }
                var x = box.x + padding
                for (c, cell) in cells(attribute).enumerated() where widths[c] > 0 {
                    if !cell.isEmpty {
                        let kind = ["type", "attr", "keys", "comment"][c]
                        group += "<text class=\"\(kind)\" x=\"\(n(x))\" y=\"\(n(y + 15.5))\">\(esc(cell))</text>"
                    }
                    x += widths[c] + columnGap
                }
            }
            svg += group + "</g>"
        }
        for line in layout.lines {
            let rel = diagram.relationships[line.relationship]
            let label = shownLabel(rel)
            guard !label.isEmpty else { continue }
            let w = labelWidth(rel, measure: measure)
            svg += "<g class=\"rel-label\" data-r=\"\(line.relationship)\" data-a=\"\(rel.from)\" data-b=\"\(rel.to)\"><rect x=\"\(n(line.label.x - w / 2))\" y=\"\(n(line.label.y - 9))\" width=\"\(n(w))\" height=\"18\" rx=\"3\"/>"
                + "<text x=\"\(n(line.label.x))\" y=\"\(n(line.label.y + 4))\" text-anchor=\"middle\">\(esc(label))</text></g>"
        }
        let name = diagram.accTitle ?? title ?? "ER diagram: \(diagram.entities.count) entit\(diagram.entities.count == 1 ? "y" : "ies")"
        let desc = diagram.accDescr.map { "<desc>\(esc($0))</desc>" } ?? ""
        let at = lines.map { " data-first=\"\($0.first)\" data-count=\"\($0.count)\" data-hash=\"\($0.hash)\"" } ?? ""
        return "<figure class=\"cmds-map er\" data-er=\"\(ordinal)\"\(at)\(fixed.isEmpty ? "" : " data-arranged=\"\"")>"
            + "<svg xmlns=\"http://www.w3.org/2000/svg\" role=\"img\" viewBox=\"0 0 \(n(layout.width)) \(n(layout.height))\" width=\"\(n(layout.width))\" height=\"\(n(layout.height))\">"
            + "<title>\(esc(name))</title>\(desc)\(svg)</svg>"
            + "<div class=\"cmds-map-text\">\(twin(diagram))</div></figure>\n"
    }

    static func shownLabel(_ rel: ERDiagram.Relationship) -> String {
        MermaidMap.cut(rel.label.replacingOccurrences(of: "\n", with: " "), 60)
    }

    /// The label's box width (12 px text).
    static func labelWidth(_ rel: ERDiagram.Relationship, measure: TextMeasure) -> Double {
        measure.width(shownLabel(rel)) * 12 / 13 + 8
    }

    /// An attribute's drawn cells: type, name, keys, comment (cut).
    static func cells(_ attribute: ERDiagram.Attribute) -> [String] {
        [MermaidMap.cut(attribute.type, 40), MermaidMap.cut(attribute.name, 60), attribute.keys.map(\.rawValue).joined(separator: ", "),
         attribute.comment.map { MermaidMap.cut($0.replacingOccurrences(of: "\n", with: " "), commentLimit) } ?? ""]
    }

    /// The crow's-foot mark of an end at `point` (on the box), the line leaving towards `toward`.
    static func mark(_ end: ERDiagram.Relationship.End, at point: (x: Double, y: Double), toward: (x: Double, y: Double),
                     tie: String = "") -> String {
        let n = MermaidMap.n
        let dx = toward.x - point.x, dy = toward.y - point.y
        let length = max(0.001, (dx * dx + dy * dy).squareRoot())
        let (ux, uy) = (dx / length, dy / length)  // along the line, away from the box
        let (px, py) = (-uy, ux)                    // across it
        func at(_ s: Double, _ t: Double) -> (Double, Double) { (point.x + ux * s + px * t, point.y + uy * s + py * t) }
        func bar(_ s: Double) -> String {
            let a = at(s, -6), b = at(s, 6)
            return "M\(n(a.0)) \(n(a.1))L\(n(b.0)) \(n(b.1))"
        }
        func circle(_ s: Double) -> String {
            let c = at(s, 0)
            return "<circle cx=\"\(n(c.0))\" cy=\"\(n(c.1))\" r=\"4\"/>"
        }
        var d = ""
        var extra = ""
        switch end {
        case .exactlyOne:
            d = bar(8) + bar(13)
        case .zeroOrOne:
            d = bar(8)
            extra = circle(17)
        case .oneOrMore, .zeroOrMore:
            let tip = at(12, 0), left = at(0, -7), right = at(0, 7), middle = at(0, 0)
            d = "M\(n(left.0)) \(n(left.1))L\(n(tip.0)) \(n(tip.1))L\(n(right.0)) \(n(right.1))M\(n(middle.0)) \(n(middle.1))L\(n(tip.0)) \(n(tip.1))"
            if end == .oneOrMore { d += bar(16) } else { extra = circle(20) }
        }
        return "<g class=\"mark\"\(tie.isEmpty ? "" : " " + tie)><path d=\"\(d)\"/>\(extra)</g>"
    }

    /// The hidden text twin: a table per entity and a list of relationships, every label whole.
    static func twin(_ diagram: ERDiagram) -> String {
        let esc = { (text: String) in MermaidMap.escape(text).replacingOccurrences(of: "\n", with: " ") }
        var html = ""
        for (i, entity) in diagram.entities.enumerated() {
            html += "<table data-e=\"\(i)\"><caption>\(esc(entity.shown))\(entity.alias != nil ? " (\(esc(entity.name)))" : "")</caption>"
            if !entity.attributes.isEmpty {
                html += "<tr><th>Type</th><th>Name</th><th>Keys</th><th>Comment</th></tr>"
                for a in entity.attributes {
                    html += "<tr><td>\(esc(a.type))</td><td>\(esc(a.name))</td><td>\(a.keys.map(\.rawValue).joined(separator: ", "))</td><td>\(esc(a.comment ?? ""))</td></tr>"
                }
            }
            html += "</table>"
        }
        if !diagram.relationships.isEmpty {
            html += "<ul>"
            for (r, rel) in diagram.relationships.enumerated() {
                let a = diagram.entities[rel.from].shown, b = diagram.entities[rel.to].shown
                html += "<li data-r=\"\(r)\" data-a=\"\(rel.from)\" data-b=\"\(rel.to)\">\(esc(a)) (\(rel.fromEnd.words)) to \(esc(b)) (\(rel.toEnd.words)): \(esc(rel.label))\(rel.identifying ? "" : ", non-identifying")</li>"
            }
            html += "</ul>"
        }
        return html
    }
}
