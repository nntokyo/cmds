import Foundation

/// Edits to an `erDiagram` block made from its drawing (#878, maps-detail.md 5.1): a table's name, alias, attributes
/// and relationships. Only the lines that change are rewritten, with their indentation; comments, order and the rest
/// of the block stay. An edit the parser would then refuse is refused.
public enum ERTextEdit {
    /// Why an edit is not made (shown to the person as is).
    public struct Refusal: Error, Equatable, ExpressibleByStringInterpolation, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public init(stringLiteral value: String) { message = value }
        public init(stringInterpolation: DefaultStringInterpolation) { message = String(stringInterpolation: stringInterpolation) }
    }

    public enum End: String, CaseIterable, Sendable {
        case exactlyOne, zeroOrOne, oneOrMore, zeroOrMore

        init(_ end: ERDiagram.Relationship.End) {
            switch end {
            case .exactlyOne: self = .exactlyOne
            case .zeroOrOne: self = .zeroOrOne
            case .oneOrMore: self = .oneOrMore
            case .zeroOrMore: self = .zeroOrMore
            }
        }

        /// The symbol on a relationship's left (`from`) side and on its right (`to`) side.
        var left: String { ["||", "|o", "}|", "}o"][Self.allCases.firstIndex(of: self)!] }
        var right: String { ["||", "o|", "|{", "o{"][Self.allCases.firstIndex(of: self)!] }
    }

    public struct Attribute: Equatable, Sendable {
        public var type: String
        public var name: String
        public var keys: [String]
        public var comment: String
        /// The attribute's line in the file; nil for a new one.
        public var line: Int?

        public init(type: String, name: String, keys: [String] = [], comment: String = "", line: Int? = nil) {
            self.type = type; self.name = name; self.keys = keys; self.comment = comment; self.line = line
        }
    }

    public struct Relationship: Equatable, Sendable {
        /// The table at the other end (itself for a self relation).
        public var other: String
        /// This table is the line's left (`from`) side.
        public var thisIsFrom: Bool
        public var thisEnd: End
        public var otherEnd: End
        public var identifying: Bool
        public var label: String
        public var line: Int?

        public init(other: String, thisIsFrom: Bool = true, thisEnd: End = .exactlyOne, otherEnd: End = .zeroOrMore,
                    identifying: Bool = true, label: String, line: Int? = nil) {
            self.other = other; self.thisIsFrom = thisIsFrom; self.thisEnd = thisEnd; self.otherEnd = otherEnd
            self.identifying = identifying; self.label = label; self.line = line
        }
    }

    public struct Table: Equatable, Sendable {
        public var name: String
        public var alias: String
        public var attributes: [Attribute]
        public var relationships: [Relationship]

        public init(name: String, alias: String = "", attributes: [Attribute] = [], relationships: [Relationship] = []) {
            self.name = name; self.alias = alias; self.attributes = attributes; self.relationships = relationships
        }
    }

    /// The block's diagram, or why it cannot be edited.
    static func diagram(_ block: [String], firstLine: Int) -> Result<ERDiagram, Refusal> {
        guard let (kind, lines, _, configLine) = MermaidMap.prepare(block, firstLine: firstLine), kind == .erDiagram else {
            return .failure("The block is no longer an ER diagram.")
        }
        if let configLine { return .failure("Not drawn: Mermaid settings (line \(configLine)).") }
        switch ERDiagram.parse(lines) {
        case .failure(let failure): return .failure(Refusal(failure.note))
        case .success(let diagram): return .success(diagram)
        }
    }

    /// The tables' names, in order.
    public static func tableNames(_ block: [String], firstLine: Int) -> [String] {
        (try? diagram(block, firstLine: firstLine).get())?.entities.map(\.name) ?? []
    }

    /// A table as it stands, to fill the editor.
    public static func table(named name: String, in block: [String], firstLine: Int) -> Result<Table, Refusal> {
        diagram(block, firstLine: firstLine).flatMap { d in
            guard let e = d.entities.firstIndex(where: { $0.name == name }) else { return .failure("“\(name)” is no longer in the diagram.") }
            let entity = d.entities[e]
            let attributes = entity.attributes.enumerated().map { k, a in
                Attribute(type: a.type, name: a.name, keys: a.keys.map(\.rawValue), comment: a.comment ?? "", line: d.source.attributes[e][k])
            }
            var relationships: [Relationship] = []
            for (r, rel) in d.relationships.enumerated() where rel.from == e || rel.to == e {
                let thisIsFrom = rel.from == e
                relationships.append(Relationship(
                    other: d.entities[thisIsFrom ? rel.to : rel.from].name, thisIsFrom: thisIsFrom,
                    thisEnd: End(thisIsFrom ? rel.fromEnd : rel.toEnd), otherEnd: End(thisIsFrom ? rel.toEnd : rel.fromEnd),
                    identifying: rel.identifying, label: rel.label, line: d.source.relationships[r]))
            }
            return .success(Table(name: entity.name, alias: entity.alias ?? "", attributes: attributes, relationships: relationships))
        }
    }

    /// The block with `edited` written in. `original`: the table as `table(named:…)` gave it; nil adds a new table.
    public static func apply(_ edited: Table, original: Table?, to block: [String], firstLine: Int) -> Result<[String], Refusal> {
        let d: ERDiagram
        switch diagram(block, firstLine: firstLine) {
        case .failure(let why): return .failure(why)
        case .success(let parsed): d = parsed
        }
        let entity = original.flatMap { o in d.entities.firstIndex { $0.name == o.name } }
        if original != nil, entity == nil { return .failure("“\(original!.name)” is no longer in the diagram.") }
        if edited.name != original?.name, d.entities.contains(where: { $0.name == edited.name }) {
            return .failure("A table named “\(edited.name)” already exists.")
        }
        let newName: String, alias: String?
        switch (formatName(edited.name), edited.alias.isEmpty ? .success("") : formatName(edited.alias)) {
        case (.failure(let why), _), (_, .failure(let why)): return .failure(why)
        case (.success(let n), .success(let a)): newName = n; alias = a.isEmpty ? nil : a
        }
        var lines = block
        func local(_ line: Int) -> Int { line - firstLine }
        var replaced: [Int: String] = [:]
        var deleted = Set<Int>()
        var insertedBefore: [Int: [String]] = [:]
        var appended: [String] = []
        let head = block.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("erDiagram") } ?? 0
        let indent = block.indices.dropFirst(head + 1).lazy
            .map { block[$0] }.first {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return !t.isEmpty && !t.hasPrefix("%%")
            }
            .map(leadingSpace) ?? leadingSpace(block[head]) + "  "

        /// `written`: the label as the line has it (a rename keeps it, `<br>` and `#quot;` included).
        func relationshipLine(_ rel: Relationship, this: String, written: String? = nil) -> Result<String, Refusal> {
            let other: String
            if rel.other == original?.name || rel.other == edited.name {
                other = this
            } else {
                guard let formatted = try? formatName(rel.other).get() else { return .failure("“\(rel.other)” cannot be a table name.") }
                other = formatted
            }
            let label: String
            if let written {
                label = written
            } else {
                guard !rel.label.contains("\""), !rel.label.contains("\n") else { return .failure("A label cannot hold a double quote or a line break.") }
                label = simpleWord(rel.label) && !ERDiagram.keywordLabel(rel.label) ? rel.label : "\"\(rel.label)\""
            }
            let (a, b) = rel.thisIsFrom ? (this, other) : (other, this)
            let (ea, eb) = rel.thisIsFrom ? (rel.thisEnd, rel.otherEnd) : (rel.otherEnd, rel.thisEnd)
            return .success("\(a) \(ea.left)\(rel.identifying ? "--" : "..")\(eb.right) \(b) : \(label)")
        }
        func attributeLine(_ a: Attribute) -> Result<String, Refusal> {
            guard !a.type.isEmpty, !a.name.isEmpty, !a.type.contains(" "), !a.name.contains(" ") else {
                return .failure("An attribute needs a type and a name, each one word.")
            }
            guard !a.comment.contains("\""), !a.comment.contains("\n") else { return .failure("A comment cannot hold a double quote or a line break.") }
            var text = "\(a.type) \(a.name)"
            let keys = a.keys.filter { ["PK", "FK", "UK"].contains($0) }
            if !keys.isEmpty { text += " " + keys.joined(separator: ", ") }
            if !a.comment.isEmpty { text += " \"\(a.comment)\"" }
            return .success(text)
        }

        // The declaration lines: the name (and the first one's alias) rewritten.
        let declarations = entity.map { d.source.declarations[$0] } ?? []
        for (k, line) in declarations.enumerated() {
            let i = local(line), text = block[i]
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            let tail = declarationTail(trimmed)
            // The alias goes on the first declaration; a later one that had its own alias would win, so it loses it.
            let keepAlias = k == 0 ? alias.map { "[\($0)]" } ?? "" : ""
            let rewritten = leadingSpace(text) + newName + keepAlias + (tail.isEmpty ? "" : " " + tail)
            if rewritten != text { replaced[i] = rewritten }
        }
        // A table named only in relationships gets a declaration line for its alias.
        if declarations.isEmpty, entity != nil, let alias {
            appended.append(indent + newName + "[\(alias)]")
        }

        // Attributes: removed, changed, then new ones in the last block (or a new block).
        let before = Dictionary(uniqueKeysWithValues: (original?.attributes ?? []).compactMap { a in a.line.map { ($0, a) } })
        let kept = Set(edited.attributes.compactMap(\.line))
        for line in before.keys where !kept.contains(line) { deleted.insert(local(line)) }
        var fresh: [String] = []
        for a in edited.attributes {
            let old = a.line.flatMap { before[$0] }
            if old == a { continue }
            let text: String
            switch attributeLine(a) {
            case .failure(let why): return .failure(why)
            case .success(let t): text = t
            }
            if let line = a.line, old != nil {
                replaced[local(line)] = leadingSpace(block[local(line)]) + text
            } else {
                fresh.append(text)
            }
        }
        if !fresh.isEmpty {
            if let e = entity, let close = d.source.closes[e].last {
                let inner = d.source.attributes[e].last.map { leadingSpace(block[local($0)]) } ?? leadingSpace(block[local(close)]) + "  "
                insertedBefore[local(close), default: []] += fresh.map { inner + $0 }
            } else {
                appended.append(indent + newName + (entity == nil ? alias.map { "[\($0)]" } ?? "" : "") + " {")
                appended += fresh.map { indent + "  " + $0 }
                appended.append(indent + "}")
            }
        } else if entity == nil {
            appended.append(indent + newName + (alias.map { "[\($0)]" } ?? ""))
        }

        // Relationships: removed, changed (or renamed), new ones at the end.
        let rels = Dictionary(uniqueKeysWithValues: (original?.relationships ?? []).compactMap { r in r.line.map { ($0, r) } })
        let keptRels = Set(edited.relationships.compactMap(\.line))
        for line in rels.keys where !keptRels.contains(line) { deleted.insert(local(line)) }
        for rel in edited.relationships {
            let old = rel.line.flatMap { rels[$0] }
            if old == rel, edited.name == original?.name { continue }
            let text: String
            // Only renamed: the label stays as written (the part after the line's first `:`).
            let written = old == rel ? rel.line.flatMap { line -> String? in
                let text = block[local(line)]
                return text.firstIndex(of: ":").map { text[text.index(after: $0)...].trimmingCharacters(in: .whitespaces) }
            } : nil
            switch relationshipLine(rel, this: newName, written: written) {
            case .failure(let why): return .failure(why)
            case .success(let t): text = t
            }
            if let line = rel.line, old != nil {
                replaced[local(line)] = leadingSpace(block[local(line)]) + text
            } else {
                appended.append(indent + text)
            }
        }

        // Written back to front, so earlier indexes stay valid.
        for i in lines.indices.reversed() {
            if deleted.contains(i) { lines.remove(at: i); continue }
            if let text = replaced[i] { lines[i] = text }
            if let added = insertedBefore[i] { lines.insert(contentsOf: added, at: i) }
        }
        // New lines go after the last line with text.
        let last = (lines.lastIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? (lines.count - 1)) + 1
        lines.insert(contentsOf: appended, at: last)

        // The result must parse, with the table as edited.
        switch diagram(lines, firstLine: firstLine) {
        case .failure(let why): return .failure(why)
        case .success(let result):
            guard let e = result.entities.firstIndex(where: { $0.name == edited.name }),
                  result.entities[e].attributes.count == edited.attributes.count,
                  result.relationships.filter({ $0.from == e || $0.to == e }).count == edited.relationships.count,
                  (result.entities[e].alias ?? "") == (edited.alias.isEmpty ? "" : MermaidMap.cleanLabel(edited.alias))
            else { return .failure("The edit would not read back as written.") }
        }
        return .success(lines)
    }

    /// A name or alias as Mermaid reads it: one word as is, else in double quotes.
    static func formatName(_ name: String) -> Result<String, Refusal> {
        guard !name.isEmpty, !name.contains("\n") else { return .failure("A name cannot be empty or hold a line break.") }
        if simpleWord(name), let first = name.first, first.isLetter || first == "_", !ERDiagram.keywordName(name) { return .success(name) }
        guard !name.contains(where: { "\"`*%\\".contains($0) }) else { return .failure("A name cannot hold \" ` * % or \\.") }
        return .success("\"\(name)\"")
    }

    static func simpleWord(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }

    static func leadingSpace(_ line: String) -> String { String(line.prefix { $0 == " " || $0 == "\t" }) }

    /// What follows the name and alias on a declaration line: "{", "{}" or "".
    static func declarationTail(_ trimmed: String) -> String {
        if trimmed.hasSuffix("{") { return "{" }
        if trimmed.replacingOccurrences(of: " ", with: "").hasSuffix("{}") { return "{}" }
        return ""
    }

}

/// A Markdown file's bytes as lines that keep their own endings and the file's byte-order mark, so an edit from a
/// diagram changes only the block's lines (#878). Line numbers are those the renderer uses (`MarkdownHTML`).
public struct ERFileText: Equatable, Sendable {
    public static let maxBytes = 8 << 20

    public let bom: Bool
    public let lines: [String]
    public let endings: [String]

    /// nil: not UTF-8, larger than `maxBytes`, or with a lone carriage return (the renderer counts it as a line break,
    /// so line numbers would not match).
    public init?(_ data: Data) {
        guard data.count <= Self.maxBytes else { return nil }
        let mark = Data([0xEF, 0xBB, 0xBF])
        bom = data.starts(with: mark)
        guard let text = String(data: bom ? data.dropFirst(3) : data, encoding: .utf8) else { return nil }
        var lines: [String] = [], endings: [String] = []
        // By scalars: as Characters, "\r\n" is one and would not split at "\n".
        for piece in text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            if piece.last == "\r" {
                lines.append(String(String.UnicodeScalarView(piece.dropLast())))
                endings.append("\r\n")
            } else {
                lines.append(String(String.UnicodeScalarView(piece)))
                endings.append("\n")
            }
        }
        endings[endings.count - 1] = ""
        guard !lines.contains(where: { $0.contains("\r") }) else { return nil }
        self.lines = lines
        self.endings = endings
    }

    /// The content lines `range` (1-based) when they are still a whole Mermaid code block: the line before opens a
    /// fence whose language is exactly `mermaid`, and the line after closes it (or the file ends).
    public func mermaidBlock(_ range: Range<Int>) -> [String]? {
        guard range.lowerBound >= 2, range.upperBound - 1 <= lines.count else { return nil }
        let open = lines[range.lowerBound - 2].trimmingCharacters(in: .whitespaces)
        guard let fenceChar = open.first, fenceChar == "`" || fenceChar == "~" else { return nil }
        let fence = open.prefix { $0 == fenceChar }
        guard fence.count >= 3,
              open.dropFirst(fence.count).trimmingCharacters(in: .whitespaces).split(separator: " ").first?.lowercased() == "mermaid"
        else { return nil }
        if range.upperBound - 1 < lines.count {
            let close = lines[range.upperBound - 1].trimmingCharacters(in: .whitespaces)
            guard close.count >= fence.count, close.allSatisfy({ $0 == fenceChar }) else { return nil }
        }
        return Array(lines[(range.lowerBound - 1)..<(range.upperBound - 1)])
    }

    /// The file with `range` replaced by `new`; every other line keeps its bytes and ending. New lines take the ending
    /// of the block's first line.
    public func replacing(_ range: Range<Int>, with new: [String]) -> Data {
        let ending = endings[range.lowerBound - 1].isEmpty ? "\n" : endings[range.lowerBound - 1]
        var out = bom ? "\u{FEFF}" : ""
        for i in 0..<(range.lowerBound - 1) { out += lines[i] + endings[i] }
        for line in new { out += line + ending }
        for i in (range.upperBound - 1)..<lines.count { out += lines[i] + endings[i] }
        return Data(out.utf8)
    }
}

extension ERTextEdit {
    /// A block's fingerprint (FNV-1a over its lines without surrounding spaces): written into the figure when drawn,
    /// compared before an edit, so the sheet only opens on the block the person saw.
    public static func fingerprint(_ lines: [String]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for line in lines {
            for byte in line.trimmingCharacters(in: .whitespaces).utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            hash = (hash ^ 0x0A) &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
