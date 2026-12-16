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
