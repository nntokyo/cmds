import Foundation

/// A Mermaid `erDiagram` (maps-detail.md 4.3): entities with attributes and relationships with crow's-foot ends.
struct ERDiagram: Equatable {
    struct Attribute: Equatable {
        enum Key: String, Equatable { case pk = "PK", fk = "FK", uk = "UK" }
        var type: String
        var name: String
        var keys: [Key]
        var comment: String?
    }

    struct Entity: Equatable {
        var name: String
        var alias: String?
        var attributes: [Attribute] = []
        /// What the box shows: the alias, else the name.
        var shown: String { alias ?? name }
    }

    struct Relationship: Equatable {
        enum End: Equatable {
            case zeroOrOne, exactlyOne, zeroOrMore, oneOrMore

            var words: String {
                switch self {
                case .zeroOrOne: return "zero or one"
                case .exactlyOne: return "exactly one"
                case .zeroOrMore: return "zero or more"
                case .oneOrMore: return "one or more"
                }
            }

            /// The side a parent is on (`||`, `|o`).
            var isOne: Bool { self == .exactlyOne || self == .zeroOrOne }
        }

        var from: Int
        var to: Int
        var fromEnd: End
        var toEnd: End
        var identifying: Bool
        var label: String
    }

    var entities: [Entity] = []
    var relationships: [Relationship] = []
    var leftToRight = false
    var accTitle: String?
    var accDescr: String?
    /// Where each part is in the file (line numbers), for edits from the diagram (#878).
    var source = Source()

    struct Source: Equatable {
        /// Per entity: the lines that declare it (`NAME`, `NAME {`, `NAME["x"]`), and the closing `}` of each block.
        var declarations: [[Int]] = []
        var closes: [[Int]] = []
        /// Per entity, per attribute; per relationship.
        var attributes: [[Int]] = []
        var relationships: [Int] = []
    }

    // MARK: Parsing

    /// Names Mermaid's lexer (GitHub's) reads as a keyword.
    private static let keywords: Set<String> = ["one", "many", "to", "u", "class", "style", "classdef", "direction", "erdiagram"]

    /// Whether `text` starts with `word` as the lexer reads it: case-insensitive, then a word boundary in JavaScript's
    /// ASCII sense (the end, or anything but an ASCII letter, digit or `_`; so `one-x` and `one注` start with `one`).
    static func startsWithKeyword(_ text: String, _ word: String) -> Bool {
        let lower = text.lowercased()
        guard lower.hasPrefix(word) else { return false }
        guard let next = lower.dropFirst(word.count).first else { return true }
        return !(next.isASCII && (next.isLetter || next.isNumber || next == "_"))
    }

    /// A name (entity or alias) GitHub's lexer would read as a keyword.
    static func keywordName(_ name: String) -> Bool { keywords.contains { startsWithKeyword(name, $0) } }

    /// An unquoted label GitHub's lexer would read as a keyword or an end (`one-to-many`, `many`, `1+`).
    static func keywordLabel(_ label: String) -> Bool {
        keywordName(label) || wordEnds.contains { startsWithKeyword(label, $0.0) } || startsWithKeyword(label, "optionally to")
    }

    /// Symbolic ends; Mermaid reads each pair as the same token, so either form fits either side.
    private static let symbols: [(String, Relationship.End)] = [
        ("|o", .zeroOrOne), ("o|", .zeroOrOne), ("||", .exactlyOne), ("}o", .zeroOrMore), ("o{", .zeroOrMore),
        ("}|", .oneOrMore), ("|{", .oneOrMore),
    ]

    /// Word ends, longer first.
    private static let wordEnds: [(String, Relationship.End)] = [
        ("one or zero", .zeroOrOne), ("zero or one", .zeroOrOne),
        ("zero or more", .zeroOrMore), ("zero or many", .zeroOrMore), ("one or more", .oneOrMore), ("one or many", .oneOrMore),
        ("only one", .exactlyOne), ("many(0)", .zeroOrMore), ("many(1)", .oneOrMore), ("many", .zeroOrMore),
        ("one", .exactlyOne), ("0+", .zeroOrMore), ("1+", .oneOrMore), ("1", .exactlyOne),
    ]

    /// Lines: (text, identifying), longer first.
    private static let lineKinds: [(String, Bool)] = [("optionally to", false), ("to", true), ("--", true), ("..", false), (".-", false), ("-.", false)]

    /// `limit`: the items the document has left; parsing stops past it.
    static func parse(_ lines: [MermaidMap.Line], limit: Int = MermaidMap.maxItemsPerDocument)
        -> Result<ERDiagram, MermaidMap.Failure> {
        var diagram = ERDiagram()
        var index: [String: Int] = [:]
        var description: (line: Int, lines: [String])?
        var block: (entity: Int, line: Int)?
        var items = 0

        func entity(_ name: String, line: Int) -> Result<Int, MermaidMap.Failure> {
            if let known = index[name] { return .success(known) }
            if keywordName(name) {
                return .failure(.unsupported(line: line, "“\(MermaidMap.cut(name, 40))” as an entity name (a Mermaid keyword)"))
            }
            items += 1
            guard items <= limit else { return .failure(.tooLarge) }
            diagram.entities.append(Entity(name: name))
            diagram.source.declarations.append([])
            diagram.source.closes.append([])
            diagram.source.attributes.append([])
            index[name] = diagram.entities.count - 1
            return .success(diagram.entities.count - 1)
        }

        for line in lines {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if description != nil {
                // Appended in place (a copy per line would make a long open description quadratic).
                if let close = trimmed.firstIndex(of: "}") {
                    description!.lines.append(String(trimmed[..<close]))
                    diagram.accDescr = MermaidMap.cleanLabel(description!.lines.joined(separator: " ").trimmingCharacters(in: .whitespaces))
                    description = nil
                } else {
                    description!.lines.append(trimmed)
                }
                continue
            }
            guard !trimmed.isEmpty else { continue }
            if trimmed.contains(":::") { return .failure(.unsupported(line: line.number, "classes (:::)")) }
            if let open = block {
                if trimmed == "}" {
                    diagram.source.closes[open.entity].append(line.number)
                    block = nil
                    continue
                }
                switch attribute(trimmed, line: line.number) {
                case .failure(let failure): return .failure(failure)
                case .success(let attribute):
                    items += 1
                    guard items <= limit else { return .failure(.tooLarge) }
                    diagram.entities[open.entity].attributes.append(attribute)
                    diagram.source.attributes[open.entity].append(line.number)
                }
                continue
            }
            if block == nil, let accessibility = MermaidMap.accessibilityLine(trimmed) {
                switch accessibility {
                case .title(let text): diagram.accTitle = text
                case .description(let text): diagram.accDescr = text
                case .openDescription(let first): description = (line.number, [first])
                }
                continue
            }
            let words = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
            switch words[0].lowercased() {
            case "direction":
                let value = words.count > 1 ? words[1].trimmingCharacters(in: .whitespaces) : ""
                guard value == "LR" else {
                    return .failure(.unsupported(line: line.number, "direction \(MermaidMap.cut(value, 8)) (cmds draws top to bottom or LR)"))
                }
                diagram.leftToRight = true
                continue
            case "style", "classdef", "class":
                return .failure(.unsupported(line: line.number, "\(words[0]) (styles and classes)"))
            case "subgraph":
                return .failure(.unsupported(line: line.number, "subgraph"))
            default: break
            }
            // GitHub's lexer reads any line holding "direction LR" (or TB, BT, RL) as a direction.
            if trimmed.range(of: #"direction\s+(lr|tb|bt|rl)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return .failure(.unsupported(line: line.number, "“direction” inside a line (Mermaid reads the line as a direction)"))
            }
            // An entity, with or without an alias and a block.
            if let declared = entityLine(trimmed) {
                guard let alias = declared.alias else {
                    return .failure(.unsupported(line: line.number, "an alias that is not one word or a quoted name"))
                }
                let found = entity(declared.name, line: line.number)
                guard case .success(let at) = found else { return found.map { _ in diagram } }
                if !alias.isEmpty { diagram.entities[at].alias = alias }
                diagram.source.declarations[at].append(line.number)
                if declared.opens { block = (at, line.number) }
                continue
            }
            // A relationship.
            switch relationship(trimmed, line: line.number) {
            case .failure(let failure): return .failure(failure)
            case .success(let parsed):
                let from = entity(parsed.from, line: line.number)
                guard case .success(let a) = from else { return from.map { _ in diagram } }
                let to = entity(parsed.to, line: line.number)
                guard case .success(let b) = to else { return to.map { _ in diagram } }
                items += 1
                guard items <= limit else { return .failure(.tooLarge) }
                diagram.relationships.append(Relationship(from: a, to: b, fromEnd: parsed.fromEnd, toEnd: parsed.toEnd,
                                                          identifying: parsed.identifying, label: parsed.label))
                diagram.source.relationships.append(line.number)
            }
        }
        if let open = block { return .failure(.unsupported(line: open.line, "a block left open")) }
        if let open = description { return .failure(.unsupported(line: open.line, "an accDescr { without its }")) }
        guard !diagram.entities.isEmpty else { return .failure(.noContent(line: (lines.first?.number ?? 2) - 1)) }
        return .success(diagram)
    }

    /// An entity name at the start of `text`: a Mermaid word (a letter, `_` or a non-ASCII letter first; then those,
    /// digits and `-`, which Mermaid counts as part of the name), or a double-quoted name without markdown, `%` or `\`
    /// (which Mermaid's quoted-name rule leaves out).
    private static func name(_ text: Substring) -> (String, Substring)? {
        if text.first == "\"" {
            let body = text.dropFirst()
            guard let close = body.firstIndex(of: "\"") else { return nil }
            let value = String(body[..<close])
            guard !value.isEmpty, !value.contains(where: { "`*%\\".contains($0) }) else { return nil }
            return (MermaidMap.cleanLabel(value), body[body.index(after: close)...])
        }
        guard let first = text.first, first.isLetter || first == "_" else { return nil }
        let end = text.firstIndex { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") } ?? text.endIndex
        return (String(text[..<end]), text[end...])
    }

    /// An entity line; `alias` nil when the brackets hold something other than one word or a quoted name, "" when
    /// there are no brackets.
    private static func entityLine(_ text: String) -> (name: String, alias: String?, opens: Bool)? {
        guard let (name, afterName) = name(Substring(text)) else { return nil }
        var rest = afterName
        var alias: String? = ""
        if rest.first == "[" {
            guard let close = rest.firstIndex(of: "]") else { return nil }
            let value = rest[rest.index(after: rest.startIndex)..<close].trimmingCharacters(in: .whitespaces)
            if let (word, after) = Self.name(Substring(value)), after.isEmpty, !word.isEmpty,
               value.hasPrefix("\"") || !keywordName(word) {
                alias = word
            } else {
                alias = nil
            }
            rest = rest[rest.index(after: close)...]
        }
        let tail = rest.trimmingCharacters(in: .whitespaces)
        switch tail {
        case "": return (name, alias, false)
        case "{": return (name, alias, true)
        case "{}": return (name, alias, false)
        default:
            let compact = tail.replacingOccurrences(of: " ", with: "")
            return compact == "{}" ? (name, alias, false) : nil
        }
    }

    private static func relationship(_ text: String, line: Int)
        -> Result<(from: String, to: String, fromEnd: Relationship.End, toEnd: Relationship.End, identifying: Bool, label: String), MermaidMap.Failure> {
        let unreadable = MermaidMap.Failure.unsupported(line: line, "a line cmds cannot read as an entity or a relationship")
        guard let (from, afterFrom) = name(Substring(text)) else { return .failure(unreadable) }
        var rest = afterFrom.drop { $0 == " " }
        guard let fromEnd = end(&rest, line: line) else { return .failure(unreadable) }
        if case .failure(let failure) = fromEnd { return .failure(failure) }
        rest = rest.drop { $0 == " " }
        var identifying: Bool?
        for (token, kind) in lineKinds where rest.lowercased().hasPrefix(token) {
            let after = rest.dropFirst(token.count)
            if token.first!.isLetter, let next = after.first, next != " " { continue }
            identifying = kind
            rest = after
            break
        }
        guard let identifying else { return .failure(unreadable) }
        rest = rest.drop { $0 == " " }
        guard let toEnd = end(&rest, line: line) else { return .failure(unreadable) }
        if case .failure(let failure) = toEnd { return .failure(failure) }
        rest = rest.drop { $0 == " " }
        guard let (to, afterTo) = name(rest) else { return .failure(unreadable) }
        rest = afterTo.drop { $0 == " " }
        guard rest.first == ":" else { return .failure(.unsupported(line: line, "a relationship without a label")) }
        var label = rest.dropFirst().trimmingCharacters(in: .whitespaces)
        if label.count >= 2, label.hasPrefix("\""), label.hasSuffix("\""), !label.dropFirst().dropLast().contains("\"") {
            label = String(label.dropFirst().dropLast())
        } else if label.isEmpty {
            return .failure(.unsupported(line: line, "a relationship without a label"))
        } else if keywordLabel(label) {
            return .failure(.unsupported(line: line, "a label starting with a Mermaid keyword outside quotes"))
        } else if label.contains(where: { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "*" || !$0.isASCII) }) {
            return .failure(.unsupported(line: line, "a label with spaces or signs outside quotes"))
        }
        guard case .success(let a) = fromEnd, case .success(let b) = toEnd else { return .failure(unreadable) }
        return .success((from, to, a, b, identifying, MermaidMap.cleanLabel(label)))
    }

    /// An end marker at the start of `rest` (consumed); nil when there is none.
    private static func end(_ rest: inout Substring, line: Int) -> Result<Relationship.End, MermaidMap.Failure>? {
        let lower = rest.lowercased()
        if lower.hasPrefix("u") || lower.hasPrefix("exactly one") {
            let what = lower.hasPrefix("u") ? "the u end" : "“exactly one” (Mermaid writes only one)"
            // `u` only as a marker: followed by a line or a space.
            if lower.hasPrefix("exactly one") || lower.dropFirst().first.map({ "-. ".contains($0) }) == true {
                return .failure(.unsupported(line: line, what))
            }
        }
        for (symbol, value) in symbols where rest.hasPrefix(symbol) {
            rest = rest.dropFirst(symbol.count)
            return .success(value)
        }
        for (word, value) in wordEnds where lower.hasPrefix(word) {
            let after = rest.dropFirst(word.count)
            // A whole word: what follows is a space or a line.
            if let next = after.first, !(next == " " || next == "-" || next == ".") { continue }
            rest = after
            return .success(value)
        }
        return nil
    }

    private static func attribute(_ text: String, line: Int) -> Result<Attribute, MermaidMap.Failure> {
        func isWordStart(_ c: Character) -> Bool { c.isLetter || c == "_" || c == "*" }
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || "-_[]()*~".contains(c) }
        var rest = Substring(text)
        func word() -> String? {
            rest = rest.drop { $0 == " " }
            guard let first = rest.first, isWordStart(first) else { return nil }
            let end = rest.firstIndex { !isWord($0) } ?? rest.endIndex
            let value = String(rest[..<end])
            rest = rest[end...]
            return value
        }
        let bad = MermaidMap.Failure.unsupported(line: line, "an attribute line cmds cannot read (type name [PK, FK, UK] \"comment\")")
        guard let type = word() else { return .failure(bad) }
        if rest.first == "," || (type.contains("(") && !type.contains(")")) {
            return .failure(.unsupported(line: line, "a comma or a space inside a type"))
        }
        guard rest.first == " ", let name = word() else { return .failure(bad) }
        if rest.first == "," { return .failure(bad) }
        rest = rest.drop { $0 == " " }
        var keys: [Attribute.Key] = []
        while let first = rest.first, first != "\"" {
            let end = rest.firstIndex { $0 == "," || $0 == " " || $0 == "\"" } ?? rest.endIndex
            guard let key = Attribute.Key(rawValue: rest[..<end].uppercased()) else { return .failure(bad) }
            if !keys.contains(key) { keys.append(key) }
            rest = rest[end...].drop { $0 == " " }
            if rest.first == "," { rest = rest.dropFirst().drop { $0 == " " } } else { break }
        }
        rest = rest.drop { $0 == " " }
        var comment: String?
        if rest.first == "\"" {
            let body = rest.dropFirst()
            guard let close = body.firstIndex(of: "\"") else { return .failure(bad) }
            comment = MermaidMap.cleanLabel(String(body[..<close]))
            rest = body[body.index(after: close)...].drop { $0 == " " }
        }
        guard rest.isEmpty else { return .failure(bad) }
        // Mermaid reads `PK`, `FK` and `UK` as keys wherever they stand, and one `~…~` run as a generic type.
        if ["PK", "FK", "UK"].contains(type.uppercased()) || ["PK", "FK", "UK"].contains(name.uppercased()) {
            return .failure(.unsupported(line: line, "PK, FK or UK as a type or a name"))
        }
        if name.contains("~") || comment?.contains("~") == true || type.filter({ $0 == "~" }).count % 2 == 1 {
            return .failure(.unsupported(line: line, "a ~ outside a generic type"))
        }
        return .success(Attribute(type: type, name: name, keys: keys, comment: comment))
    }
}

// MARK: - Layout

/// Layered layout (maps-detail.md section 5): longest-path layers from parent to child, a dummy point per layer a long
/// edge crosses, barycentre passes, orthogonal lines in the gaps between layers with their labels there.
struct ERLayout {
    struct Box { var x: Double; var y: Double; var w: Double; var h: Double }
    /// A relationship's line: points from the `from` entity's box to the `to` entity's box (a self relation: a loop).
    /// `label`: the centre of its label, `labelWidth` its width (18 px tall).
    struct Line {
        var relationship: Int
        var points: [(x: Double, y: Double)]
        var label: (x: Double, y: Double)
        var labelWidth: Double
    }

    var boxes: [Box]
    var lines: [Line]
    var width: Double
    var height: Double

    static let layerGap = 80.0
    static let slotGap = 40.0
    static let dummyWidth = 16.0
    static let trackStep = 20.0
    /// Room between line ends on one side of a box, so crow's feet do not overlap.
    static let portSpacing = 20.0
    /// How far a self relation's loop reaches out of its box.
    static let loopReach = 44.0
    /// Self loops on one box are stacked this far apart; each loop's two ends are `loopSpan` apart.
    static let loopStep = 36.0
    static let loopSpan = 20.0
    static let labelHeight = 18.0
    static let margin = 12.0

    /// `sizes`: each entity's box (w, h) at least; `labelWidths`: each relationship's label width.
    init(_ diagram: ERDiagram, sizes: [(w: Double, h: Double)], labelWidths: [Int: Double] = [:]) {
        let n = diagram.entities.count
        let lr = diagram.leftToRight
        // Boxes long enough along a side for every line end there to keep its crow's foot apart, and for their self
        // loops; room after a box for its loops and their labels.
        var degree = [Int](repeating: 0, count: n)
        var loops = [[Int]](repeating: [], count: n)
        var widestLabel = 0.0
        for (r, rel) in diagram.relationships.enumerated() {
            if rel.from == rel.to {
                loops[rel.from].append(r)
            } else {
                degree[rel.from] += 1
                degree[rel.to] += 1
                widestLabel = max(widestLabel, labelWidths[r] ?? 0)
            }
        }
        var sizes = sizes
        var loopRoom = [Double](repeating: 0, count: n)
        for v in 0..<n {
            let least = Self.portSpacing * Double(degree[v] + 1)
            if lr { sizes[v].h = max(sizes[v].h, least) } else { sizes[v].w = max(sizes[v].w, least) }
            guard !loops[v].isEmpty else { continue }
            let stacked = Double(loops[v].count) * Self.loopStep + 8
            let labels = loops[v].map { labelWidths[$0] ?? 0 }.max() ?? 0
            if lr {
                // Loops below the box side by side; their labels below them, one row each, from the box's left edge.
                sizes[v].w = max(sizes[v].w, stacked, labels)
                loopRoom[v] = Self.loopReach + 6 + Double(loops[v].count) * (Self.labelHeight + 2)
            } else {
                // Loops right of the box one above the other; each label right of its loop.
                sizes[v].h = max(sizes[v].h, stacked)
                loopRoom[v] = Self.loopReach + 4 + labels + 6
            }
        }
        // Along: the axis within a layer (a self loop's room after the box); across: the layer axis.
        let along = (0..<n).map { (lr ? sizes[$0].h : sizes[$0].w) + loopRoom[$0] }
        let across = sizes.map { lr ? $0.w : $0.h }

        // Directed edges parent → child (self relations left out).
        var edges: [(parent: Int, child: Int, relationship: Int)] = []
        for (r, rel) in diagram.relationships.enumerated() where rel.from != rel.to {
            let fromParent = rel.fromEnd.isOne || !rel.toEnd.isOne
            edges.append(fromParent ? (rel.from, rel.to, r) : (rel.to, rel.from, r))
        }
        // Cycles: an edge that closes one (a back edge of a depth-first walk in entity order) is reversed for layout.
        var outgoing = [[Int]](repeating: [], count: n)
        for (e, edge) in edges.enumerated() { outgoing[edge.parent].append(e) }
        var state = [UInt8](repeating: 0, count: n)  // 0 new, 1 on the path, 2 done
        for root in 0..<n where state[root] == 0 {
            var stack: [(node: Int, next: Int)] = [(root, 0)]
            state[root] = 1
            while let top = stack.last {
                if top.next < outgoing[top.node].count {
                    stack[stack.count - 1].next += 1
                    let e = outgoing[top.node][top.next]
                    let child = edges[e].child
                    if state[child] == 1 {
                        edges[e] = (edges[e].child, edges[e].parent, edges[e].relationship)
                    } else if state[child] == 0 {
                        state[child] = 1
                        stack.append((child, 0))
                    }
                } else {
                    state[top.node] = 2
                    stack.removeLast()
                }
            }
        }
        // Longest-path layers (Kahn's order over the acyclic edges).
        var indegree = [Int](repeating: 0, count: n)
        var children = [[Int]](repeating: [], count: n)
        for edge in edges {
            indegree[edge.child] += 1
            children[edge.parent].append(edge.child)
        }
        var layer = [Int](repeating: 0, count: n)
        var queue = (0..<n).filter { indegree[$0] == 0 }
        var head = 0
        while head < queue.count {
            let v = queue[head]
            head += 1
            for c in children[v] {
                layer[c] = max(layer[c], layer[v] + 1)
                indegree[c] -= 1
                if indegree[c] == 0 { queue.append(c) }
            }
        }
        let connected = Set(edges.flatMap { [$0.parent, $0.child] })
        let lastLayer = connected.isEmpty ? 0 : (connected.map { layer[$0] }.max() ?? 0) + 1
        for v in 0..<n where !connected.contains(v) { layer[v] = lastLayer }
        let layerCount = (layer.max() ?? 0) + 1

        // Nodes: entities, then one dummy per layer crossed. Chains: each edge's nodes from parent to child.
        var nodeLayer = layer
        var nodeAlong = along
        var chains: [[Int]] = []
        for edge in edges {
            var chain = [edge.parent]
            for l in (layer[edge.parent] + 1)..<max(layer[edge.parent] + 1, layer[edge.child]) {
                nodeLayer.append(l)
                nodeAlong.append(Self.dummyWidth)
                chain.append(nodeLayer.count - 1)
            }
            chain.append(edge.child)
            chains.append(chain)
        }
        let nodeCount = nodeLayer.count
        var up = [[Int]](repeating: [], count: nodeCount)
        var down = [[Int]](repeating: [], count: nodeCount)
        for chain in chains {
            for (a, b) in zip(chain, chain.dropFirst()) {
                down[a].append(b)
                up[b].append(a)
            }
        }
        // Order within layers: first seen, then barycentre down and up.
        var layers = [[Int]](repeating: [], count: layerCount)
        for v in 0..<nodeCount { layers[nodeLayer[v]].append(v) }
        var position = [Double](repeating: 0, count: nodeCount)
        func renumber() { for row in layers { for (i, v) in row.enumerated() { position[v] = Double(i) } } }
        renumber()
        func sweep(_ order: [Int], _ neighbours: [[Int]]) {
            for l in order {
                let keyed = layers[l].enumerated().map { (i, v) -> (Double, Int, Int) in
                    let ns = neighbours[v]
                    let key = ns.isEmpty ? position[v] : ns.reduce(0) { $0 + position[$1] } / Double(ns.count)
                    return (key, i, v)
                }
                layers[l] = keyed.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.2)
                for (i, v) in layers[l].enumerated() { position[v] = Double(i) }
            }
        }
        // By parents, by children, and by parents again last, so each layer ends ordered like the layer above it (a
        // long line from a parent stays on its parent's side rather than crossing its neighbours' lines).
        if layerCount > 1 {
            sweep(Array(1..<layerCount), up)
            sweep(Array((0..<(layerCount - 1)).reversed()), down)
            sweep(Array(1..<layerCount), up)
        }

        // Along coordinates: slots left to right, each layer centred on the widest.
        let rowLength = layers.map { row in row.reduce(0) { $0 + nodeAlong[$1] } + Double(max(0, row.count - 1)) * Self.slotGap }
        let widest = rowLength.max() ?? 0
        var start = [Double](repeating: 0, count: nodeCount)
        for (l, row) in layers.enumerated() {
            var a = (widest - rowLength[l]) / 2
            for v in row {
                start[v] = a
                a += nodeAlong[v] + Self.slotGap
            }
        }

        // Ports: ends on one side of a box spread along it, ordered by where the line goes.
        // Segments: per gap (after layer l), each chain step gets its own track.
        struct Step { var chain: Int; var upper: Int; var lower: Int }
        var steps = [[Step]](repeating: [], count: max(0, layerCount - 1))
        for (c, chain) in chains.enumerated() {
            for (a, b) in zip(chain, chain.dropFirst()) { steps[nodeLayer[a]].append(Step(chain: c, upper: a, lower: b)) }
        }
        // The middle of what a node shows (an entity's box, without its loop's room).
        func centre(_ v: Int) -> Double { v < n ? start[v] + (nodeAlong[v] - loopRoom[v]) / 2 : start[v] + nodeAlong[v] / 2 }
        func side(_ v: Int) -> Double { v < n ? nodeAlong[v] - loopRoom[v] : nodeAlong[v] }
        var lowerPort: [Int: [Int: Double]] = [:]  // node → (chain → along) on its far side (towards later layers)
        var upperPort: [Int: [Int: Double]] = [:]
        for v in 0..<n {
            let below = chains.indices.filter { chains[$0].first == v }.sorted { centre(chains[$0][1]) < centre(chains[$1][1]) }
            for (k, c) in below.enumerated() { lowerPort[v, default: [:]][c] = start[v] + side(v) * Double(k + 1) / Double(below.count + 1) }
            let above = chains.indices.filter { chains[$0].last == v }
                .sorted { centre(chains[$0][chains[$0].count - 2]) < centre(chains[$1][chains[$1].count - 2]) }
            for (k, c) in above.enumerated() { upperPort[v, default: [:]][c] = start[v] + side(v) * Double(k + 1) / Double(above.count + 1) }
        }
        func portAlong(_ v: Int, chain: Int, lower: Bool) -> Double {
            v >= n ? centre(v) : ((lower ? lowerPort : upperPort)[v]?[chain] ?? centre(v))
        }

        // Across coordinates: layers as thick as their thickest box; gaps as wide as their tracks need.
        var thickness = [Double](repeating: Self.dummyWidth, count: layerCount)
        for v in 0..<n { thickness[layer[v]] = max(thickness[layer[v]], across[v]) }
        // Tracks keep `edge` from either layer: 30 px for the crow's feet, and with `direction LR` (labels across a
        // track) half the widest label too, so no label reaches a box.
        let trackMargin = lr ? max(30, widestLabel / 2 + 6) : 30
        let gap = steps.map { max(Self.layerGap, 2 * trackMargin + Double(max(0, $0.count - 1)) * Self.trackStep) }
        var layerStart = [Double](repeating: 0, count: layerCount)
        for l in 1..<max(1, layerCount) { layerStart[l] = layerStart[l - 1] + thickness[l - 1] + gap[l - 1] }

        let m = Self.margin
        func point(_ a: Double, _ b: Double) -> (x: Double, y: Double) { lr ? (b + m, a + m) : (a + m, b + m) }

        boxes = (0..<n).map { v in
            let p = point(start[v], layerStart[layer[v]])
            return Box(x: p.x, y: p.y, w: sizes[v].w, h: sizes[v].h)
        }
        var builtLines: [Int: Line] = [:]
        // Tracks within each gap, sorted by along position so neighbouring lines cross less.
        var track: [String: Double] = [:]
        for (l, list) in steps.enumerated() {
            let sorted = list.sorted { centre($0.upper) + centre($0.lower) < centre($1.upper) + centre($1.lower) }
            let top = layerStart[l] + thickness[l]
            let span = gap[l] - 2 * trackMargin
            for (k, step) in sorted.enumerated() {
                let offset = sorted.count == 1 ? gap[l] / 2 : trackMargin + span * Double(k) / Double(sorted.count - 1)
                track["\(step.chain)-\(step.upper)"] = top + offset
            }
        }
        for (c, chain) in chains.enumerated() {
            let edge = edges[c]
            var pts: [(Double, Double)] = []  // (along, across)
            var tracks: [(from: Double, to: Double, at: Double)] = []
            for (i, (a, b)) in zip(chain, chain.dropFirst()).enumerated() {
                let fromAlong = i == 0 ? portAlong(a, chain: c, lower: true) : centre(a)
                let toAlong = b == chain.last! ? portAlong(b, chain: c, lower: false) : centre(b)
                let fromAcross = a < n ? layerStart[nodeLayer[a]] + across[a] : layerStart[nodeLayer[a]]
                let y = track["\(c)-\(a)"] ?? fromAcross
                if i == 0 { pts.append((fromAlong, fromAcross)) } else { pts.append((fromAlong, layerStart[nodeLayer[a]] + thickness[nodeLayer[a]])) }
                pts.append((fromAlong, y))
                pts.append((toAlong, y))
                tracks.append((fromAlong, toAlong, y))
                if b == chain.last! { pts.append((toAlong, layerStart[nodeLayer[b]])) }
            }
            // Points run from the relationship's `from` entity.
            let rel = diagram.relationships[edge.relationship]
            if rel.from != edge.parent { pts.reverse() }
            let mapped = pts.map { point($0.0, $0.1) }
            // The label on the line's longest piece in a gap, where no box is.
            let piece = tracks.max { abs($0.to - $0.from) < abs($1.to - $1.from) } ?? (0, 0, 0)
            builtLines[edge.relationship] = Line(relationship: edge.relationship, points: mapped,
                                                 label: point((piece.from + piece.to) / 2, piece.at),
                                                 labelWidth: labelWidths[edge.relationship] ?? 0)
        }
        // Self loops: each its own place on the box's far side, its label beside it (TB) or in its own row below (LR).
        for v in 0..<n where !loops[v].isEmpty {
            let box = boxes[v]
            let reach = Self.loopReach
            let stacked = Double(loops[v].count) * Self.loopStep - 8
            for (k, r) in loops[v].enumerated() {
                let w = labelWidths[r] ?? 0
                let points: [(x: Double, y: Double)]
                let label: (x: Double, y: Double)
                if lr {
                    let x1 = box.x + (box.w - stacked) / 2 + Double(k) * Self.loopStep, x2 = x1 + Self.loopSpan, y = box.y + box.h
                    points = [(x1, y), (x1, y + reach), (x2, y + reach), (x2, y)]
                    label = (box.x + w / 2, y + reach + 6 + Double(k) * (Self.labelHeight + 2) + Self.labelHeight / 2)
                } else {
                    let y1 = box.y + (box.h - stacked) / 2 + Double(k) * Self.loopStep, y2 = y1 + Self.loopSpan, x = box.x + box.w
                    points = [(x, y1), (x + reach, y1), (x + reach, y2), (x, y2)]
                    label = (x + reach + 4 + w / 2, (y1 + y2) / 2)
                }
                builtLines[r] = Line(relationship: r, points: points, label: label, labelWidth: w)
            }
        }
        lines = diagram.relationships.indices.compactMap { builtLines[$0] }
        let alongEnd = widest + 2 * m
        let acrossEnd = (layerStart.last ?? 0) + (thickness.last ?? 0) + 2 * m
        width = lr ? acrossEnd : alongEnd
        height = lr ? alongEnd : acrossEnd
    }
}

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

// MARK: - Arranged by hand (#878)

/// Where the person dragged an entity's box (its top-left corner, in the drawing's coordinates). Kept by the app per
/// file and diagram, by entity name; the Mermaid text is not changed.
public struct ERPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    /// Coordinates a stored point may have (a corrupt or hostile file must not make a drawing huge).
    public static let range = 0.0...20_000.0
    public var isValid: Bool { x.isFinite && y.isFinite && Self.range.contains(x) && Self.range.contains(y) }
}

extension ERLayout {
    /// The layout with the boxes in `fixed` (entity index → top-left) moved there and every line drawn again between
    /// the boxes as they now stand: out of the facing sides, with one bend halfway (a self loop moves with its box).
    mutating func arrange(_ fixed: [Int: ERPoint], diagram: ERDiagram) {
        guard !fixed.isEmpty else { return }
        let m = Self.margin
        var moved = boxes
        for (v, p) in fixed where moved.indices.contains(v) && p.isValid {
            moved[v].x = max(m, p.x)
            moved[v].y = max(m, p.y)
        }
        // Self loops and their labels follow their box.
        lines = lines.map { line in
            let rel = diagram.relationships[line.relationship]
            guard rel.from == rel.to else { return line }
            let dx = moved[rel.from].x - boxes[rel.from].x, dy = moved[rel.from].y - boxes[rel.from].y
            var copy = line
            copy.points = line.points.map { ($0.x + dx, $0.y + dy) }
            copy.label = (line.label.x + dx, line.label.y + dy)
            return copy
        }
        boxes = moved

        enum Side { case top, bottom, left, right }
        // Which sides a line leaves and enters by: vertical when the boxes are apart vertically more than across.
        func sides(_ a: Box, _ b: Box) -> (Side, Side) {
            let gapDown = b.y - (a.y + a.h), gapUp = a.y - (b.y + b.h)
            let gapRight = b.x - (a.x + a.w), gapLeft = a.x - (b.x + b.w)
            let vertical = max(gapDown, gapUp), horizontal = max(gapRight, gapLeft)
            if vertical >= 24 && vertical >= horizontal || horizontal < 24 && vertical > horizontal {
                return gapDown >= gapUp ? (.bottom, .top) : (.top, .bottom)
            }
            return gapRight >= gapLeft ? (.right, .left) : (.left, .right)
        }
        func centre(_ b: Box) -> (x: Double, y: Double) { (b.x + b.w / 2, b.y + b.h / 2) }
        // Ends per box side, ordered by where the other box is, spread along the side.
        struct End { var line: Int; var start: Bool; var toward: Double }
        var ends: [String: [End]] = [:]
        var chosen: [Int: (Side, Side)] = [:]
        for (i, line) in lines.enumerated() {
            let rel = diagram.relationships[line.relationship]
            guard rel.from != rel.to else { continue }
            let a = boxes[rel.from], b = boxes[rel.to]
            let s = sides(a, b)
            chosen[i] = s
            let horizontalSide = { (side: Side) in side == .top || side == .bottom }
            ends["\(rel.from)-\(s.0)", default: []].append(End(line: i, start: true, toward: horizontalSide(s.0) ? centre(b).x : centre(b).y))
            ends["\(rel.to)-\(s.1)", default: []].append(End(line: i, start: false, toward: horizontalSide(s.1) ? centre(a).x : centre(a).y))
        }
        var port: [String: (x: Double, y: Double)] = [:]  // "line-start|end" → point
        for (key, list) in ends {
            let parts = key.split(separator: "-")
            guard let v = Int(parts[0]) else { continue }
            let box = boxes[v]
            let sorted = list.sorted { $0.toward < $1.toward }
            for (k, end) in sorted.enumerated() {
                let t = Double(k + 1) / Double(sorted.count + 1)
                let p: (x: Double, y: Double)
                switch parts[1] {
                case "top": p = (box.x + box.w * t, box.y)
                case "bottom": p = (box.x + box.w * t, box.y + box.h)
                case "left": p = (box.x, box.y + box.h * t)
                default: p = (box.x + box.w, box.y + box.h * t)
                }
                port["\(end.line)-\(end.start)"] = p
            }
        }
        for (i, s) in chosen {
            guard let p = port["\(i)-true"], let q = port["\(i)-false"] else { continue }
            let vertical = s.0 == .top || s.0 == .bottom
            let points: [(x: Double, y: Double)]
            let label: (x: Double, y: Double)
            if vertical {
                let mid = (p.y + q.y) / 2
                points = [p, (p.x, mid), (q.x, mid), q]
                label = ((p.x + q.x) / 2, mid)
            } else {
                let mid = (p.x + q.x) / 2
                points = [p, (mid, p.y), (mid, q.y), q]
                label = (mid, (p.y + q.y) / 2)
            }
            lines[i].points = points
            lines[i].label = label
        }
        // The drawing grows to hold everything (boxes never go above or left of the margin).
        var right = 0.0, bottom = 0.0
        for b in boxes { right = max(right, b.x + b.w); bottom = max(bottom, b.y + b.h) }
        for line in lines {
            for p in line.points { right = max(right, p.x); bottom = max(bottom, p.y) }
            right = max(right, line.label.x + line.labelWidth / 2)
            bottom = max(bottom, line.label.y + Self.labelHeight / 2)
        }
        // Labels stay inside the drawing.
        for i in lines.indices {
            lines[i].label.x = max(lines[i].label.x, lines[i].labelWidth / 2 + 2)
            lines[i].label.y = max(lines[i].label.y, Self.labelHeight / 2 + 2)
        }
        width = right + m
        height = bottom + m
    }
}
