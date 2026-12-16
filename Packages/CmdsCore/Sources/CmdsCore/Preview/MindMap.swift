import Foundation

/// A Mermaid `mindmap` (maps-detail.md 4.1): one node per line, the parent being the nearest earlier node with less
/// indentation (counted in characters, as Mermaid counts it).
struct MindMap: Equatable {
    enum Shape: Equatable { case plain, rounded, square, circle, cloud, bang, hexagon }

    struct Node: Equatable {
        var label: String
        var shape: Shape
        var issue: Int?
        var url: URL?
        var parent: Int?
        var children: [Int] = []
        var depth: Int
    }

    /// Nodes in file order; the root is the first.
    var nodes: [Node]

    /// Shapes by their brackets, tried in this order (the longer brackets first).
    private static let shapes: [(open: String, close: String, shape: Shape)] = [
        ("((", "))", .circle), ("))", "((", .bang), ("{{", "}}", .hexagon),
        (")", "(", .cloud), ("(", ")", .rounded), ("[", "]", .square),
    ]

    static func parse(_ lines: [MermaidMap.Line]) -> Result<MindMap, MermaidMap.Failure> {
        var nodes: [Node] = []
        var stack: [(indent: Int, index: Int)] = []
        var indentKinds = Set<Character>()
        var rootIndent = 0
        for line in lines {
            let text = line.text
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("::icon(") || trimmed.hasPrefix(":::") { continue }
            let leading = text.prefix { $0 == " " || $0 == "\t" }
            indentKinds.formUnion(leading)
            if indentKinds.count > 1 {
                return .failure(.unsupported(line: line.number, "mixed tabs and spaces in the indentation"))
            }
            let indent = leading.count
            let node: (label: String, shape: Shape)
            switch Self.node(trimmed) {
            case .success(let parsed): node = parsed
            case .failure(let problem): return .failure(.unsupported(line: line.number, problem.reason))
            }
            let label = MermaidMap.cleanLabel(node.label)
            var entry = Node(label: label, shape: node.shape, issue: MermaidMap.issue(in: label), url: Self.url(in: label),
                             parent: nil, depth: 0)
            if nodes.isEmpty {
                rootIndent = indent
            } else {
                guard indent > rootIndent else { return .failure(.unsupported(line: line.number, "a second root")) }
                while let top = stack.last, top.indent >= indent { stack.removeLast() }
                guard let parent = stack.last?.index else { return .failure(.unsupported(line: line.number, "a second root")) }
                entry.parent = parent
                entry.depth = nodes[parent].depth + 1
                nodes[parent].children.append(nodes.count)
            }
            stack.append((indent, nodes.count))
            nodes.append(entry)
            guard nodes.count <= MermaidMap.maxItemsPerDocument else { return .failure(.tooLarge) }
        }
        guard !nodes.isEmpty else { return .failure(.noContent(line: lines.first?.number ?? 1)) }
        return .success(MindMap(nodes: nodes))
    }

    /// A node's label and shape: `id(text)` and the other brackets, or bare text.
    struct NodeProblem: Error { var reason: String }

    static func node(_ text: String) -> Result<(label: String, shape: Shape), NodeProblem> {
        if text.contains("\"`"), text.components(separatedBy: "`\"").count < 2 {
            return .failure(NodeProblem(reason: "a markdown string that spans lines"))
        }
        let opening = CharacterSet(charactersIn: "([{)")
        guard let start = text.unicodeScalars.firstIndex(where: { opening.contains($0) }) else {
            return .success((unquote(text), .plain))
        }
        let rest = String(text.unicodeScalars[start...])
        for (open, close, shape) in shapes where rest.hasPrefix(open) {
            guard rest.hasSuffix(close), rest.count >= open.count + close.count else { break }
            let inner = String(rest.dropFirst(open.count).dropLast(close.count))
            return .success((unquote(inner), shape))
        }
        return .failure(NodeProblem(reason: "a node shape cmds does not draw"))
    }

    /// Quotes and markdown-string backticks taken off; `**`/`*` marks removed (drawn as plain text).
    static func unquote(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("\"`"), t.hasSuffix("`\""), t.count >= 4 {
            t = String(t.dropFirst(2).dropLast(2))
        } else if t.hasPrefix("\""), t.hasSuffix("\""), t.count >= 2 {
            t = String(t.dropFirst().dropLast())
        }
        return t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: #"(?<!\w)\*(\S[^*]*)\*(?!\w)"#,
                                                                               with: "$1", options: .regularExpression)
    }

    /// The first http(s) URL in a label, without any user or password.
    static func url(in label: String) -> URL? {
        guard let match = label.range(of: #"https?://[^\s<>"]+"#, options: .regularExpression),
              var components = URLComponents(string: String(label[match])),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              components.host?.isEmpty == false else { return nil }
        components.user = nil
        components.password = nil
        return components.url
    }
}

/// The mind map drawn as a tree from the root to the right (maps-detail.md section 5).
enum MindMapDrawing {
    static let wrapWidth = 220.0
    static let lineHeight = 17.0
    static let paddingX = 10.0
    static let paddingY = 6.0
    static let columnGap = 48.0
    static let rowGap = 12.0

    static func figure(_ map: MindMap, title: String?, context: MermaidMap.Context, measure: TextMeasure) -> String {
        let nodes = map.nodes
        // Lines and box sizes.
        var lines: [[String]] = []
        var sizes: [(w: Double, h: Double)] = []
        for (index, node) in nodes.enumerated() {
            let bold = index == 0
            let wrapped = measure.wrap(MermaidMap.cut(displayText(node)), maxWidth: wrapWidth, maxLines: 4, bold: bold)
            lines.append(wrapped)
            var w = (wrapped.map { measure.width($0, bold: bold) }.max() ?? 0) + paddingX * 2
            var h = Double(wrapped.count) * lineHeight + paddingY * 2
            if node.shape == .circle {
                let d = max(w, h)
                w = d
                h = d
            }
            sizes.append((max(w, 24), h))
        }
        // Columns.
        let maxDepth = nodes.map(\.depth).max() ?? 0
        var columnWidth = [Double](repeating: 0, count: maxDepth + 1)
        for (index, node) in nodes.enumerated() { columnWidth[node.depth] = max(columnWidth[node.depth], sizes[index].w) }
        var columnX = [Double](repeating: 0, count: maxDepth + 1)
        for depth in 1...max(1, maxDepth) where depth <= maxDepth {
            columnX[depth] = columnX[depth - 1] + columnWidth[depth - 1] + columnGap
        }
        // Rows: leaves stacked, parents in the middle of their children (iteratively, children before parents).
        var centerY = [Double](repeating: 0, count: nodes.count)
        var nextTop = 0.0
        var order: [Int] = []
        var pending: [(Int, Bool)] = [(0, false)]
        while let (index, expanded) = pending.popLast() {
            if expanded || nodes[index].children.isEmpty {
                order.append(index)
                continue
            }
            pending.append((index, true))
            for child in nodes[index].children.reversed() { pending.append((child, false)) }
        }
        for index in order {
            let node = nodes[index]
            if node.children.isEmpty {
                centerY[index] = nextTop + sizes[index].h / 2
                nextTop += sizes[index].h + rowGap
            } else {
                let first = centerY[node.children.first!], last = centerY[node.children.last!]
                centerY[index] = (first + last) / 2
            }
        }
        // Parents taller than their children's span push nothing: keep every box on the canvas.
        let top = zip(centerY, sizes).map { $0 - $1.h / 2 }.min() ?? 0
        let offsetY = 8 - top
        let width = (columnX.last ?? 0) + (columnWidth.last ?? 0) + 16
        let height = (zip(centerY, sizes).map { $0 + $1.h / 2 }.max() ?? 0) + offsetY + 8
        let n = MermaidMap.n
        var svg = ""
        // Edges first, so boxes sit over them.
        for (index, node) in nodes.enumerated() {
            guard let parent = node.parent else { continue }
            let x1 = 8 + columnX[nodes[parent].depth] + sizes[parent].w, y1 = centerY[parent] + offsetY
            let x2 = 8 + columnX[node.depth], y2 = centerY[index] + offsetY
            let mid = (x1 + x2) / 2
            svg += "<path class=\"edge l\(node.depth % 6)\" d=\"M\(n(x1)) \(n(y1)) C\(n(mid)) \(n(y1)) \(n(mid)) \(n(y2)) \(n(x2)) \(n(y2))\"/>"
        }
        for (index, node) in nodes.enumerated() {
            let (w, h) = sizes[index]
            let x = 8 + columnX[node.depth], y = centerY[index] + offsetY - h / 2
            var shape: String
            switch node.shape {
            case .circle:
                shape = "<circle cx=\"\(n(x + w / 2))\" cy=\"\(n(y + h / 2))\" r=\"\(n(w / 2))\"/>"
            case .hexagon:
                let s = min(12, w / 4)
                shape = "<path d=\"M\(n(x + s)) \(n(y))H\(n(x + w - s))L\(n(x + w)) \(n(y + h / 2))L\(n(x + w - s)) \(n(y + h))H\(n(x + s))L\(n(x)) \(n(y + h / 2))Z\"/>"
            case .square:
                shape = "<rect x=\"\(n(x))\" y=\"\(n(y))\" width=\"\(n(w))\" height=\"\(n(h))\"/>"
            case .plain:
                shape = "<path class=\"under\" d=\"M\(n(x)) \(n(y + h))H\(n(x + w))\"/>"
            case .rounded, .cloud, .bang:
                let r = node.shape == .rounded ? 6.0 : h / 2
                shape = "<rect x=\"\(n(x))\" y=\"\(n(y))\" width=\"\(n(w))\" height=\"\(n(h))\" rx=\"\(n(r))\"/>"
            }
            let textTop = y + h / 2 - Double(lines[index].count) * lineHeight / 2 + lineHeight * 0.75
            var text = "<text x=\"\(n(x + w / 2))\" y=\"\(n(textTop))\" text-anchor=\"middle\">"
            for (row, line) in lines[index].enumerated() {
                text += "<tspan x=\"\(n(x + w / 2))\" dy=\"\(row == 0 ? "0" : n(lineHeight))\">\(MermaidMap.escape(line))</tspan>"
            }
            text += "</text>"
            let full = node.label.count > MermaidMap.labelLimit || lines[index].last?.hasSuffix("…") == true
            let tip = full ? "<title>\(MermaidMap.escape(node.label))</title>" : (node.url.map { "<title>\(MermaidMap.escape($0.absoluteString))</title>" } ?? "")
            let group = "<g class=\"node l\(node.depth % 6)\(index == 0 ? " root" : "") \(String(describing: node.shape))\">\(tip)\(shape)\(text)</g>"
            if let href = node.url?.absoluteString ?? MermaidMap.issueURL(node.issue, context: context) {
                svg += "<a href=\"\(MermaidMap.escape(href))\">\(group)</a>"
            } else {
                svg += group
            }
        }
        let name = title ?? nodes.first.map { "Mind map: " + MermaidMap.cut($0.label, 60) } ?? "Mind map"
        return "<figure class=\"cmds-map mindmap\">"
            + "<svg xmlns=\"http://www.w3.org/2000/svg\" role=\"img\" viewBox=\"0 0 \(n(width)) \(n(height))\" width=\"\(n(width))\" height=\"\(n(height))\">"
            + "<title>\(MermaidMap.escape(name))</title>\(svg)</svg>"
            + "<div class=\"cmds-map-text\">\(twin(map, index: 0, context: context))</div></figure>\n"
    }

    /// What the box shows: the label, with a URL shown as itself (punycode host) in the middle-cut form.
    static func displayText(_ node: MindMap.Node) -> String {
        guard let url = node.url, let host = url.host else { return node.label }
        let shown = MermaidMap.cut(url.absoluteString.replacingOccurrences(of: url.host ?? "", with: host), 48)
        return node.label.replacingOccurrences(of: #"https?://[^\s<>"]+"#, with: shown, options: .regularExpression)
    }

    /// The hidden text twin: a nested list holding every label in full.
    static func twin(_ map: MindMap, index: Int, context: MermaidMap.Context) -> String {
        var html = "<ul>"
        var stack: [(Int, Bool)] = [(index, false)]
        while let (current, closing) = stack.popLast() {
            if closing {
                html += "</ul></li>"
                continue
            }
            let node = map.nodes[current]
            let label = MermaidMap.escape(node.label).replacingOccurrences(of: "\n", with: " ")
            if let href = node.url?.absoluteString ?? MermaidMap.issueURL(node.issue, context: context) {
                html += "<li><a href=\"\(MermaidMap.escape(href))\">\(label)</a>"
            } else {
                html += "<li>\(label)"
            }
            if node.children.isEmpty {
                html += "</li>"
            } else {
                html += "<ul>"
                stack.append((current, true))
                for child in node.children.reversed() { stack.append((child, false)) }
            }
        }
        return html + "</ul>"
    }
}
