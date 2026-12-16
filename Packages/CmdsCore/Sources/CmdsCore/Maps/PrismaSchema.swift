import Foundation

/// Reads a Prisma schema (`schema.prisma`, or the files of a `prisma/schema` folder) for `cmds er` (#855,
/// maps-detail.md Phase 2 "Prisma"): models become tables with the names they have in the database (`@@map`, `@map`),
/// scalar and enum fields become columns, `@id`/`@@id`, `@unique`/`@@unique` and `@relation(fields:, references:)`
/// become keys, and implicit many-to-many relations become the join tables Prisma makes (`_CategoryToPost`). Views are
/// listed by name. Nothing is run and no database is opened.
public enum PrismaSchema {
    public static func read(_ text: String) -> DatabaseSchema { read(files: [text]) }

    public static func read(files: [String]) -> DatabaseSchema {
        var blocks: [Block] = []
        for text in files { blocks += Block.all(in: Token.all(in: text)) }
        return build(blocks)
    }

    // MARK: Tokens

    struct Token: Equatable {
        enum Kind: Equatable { case word, string, symbol }
        var kind: Kind
        var text: String
        var line: Int

        func `is`(_ symbol: String) -> Bool { kind == .symbol && text == symbol }
    }

    // MARK: Blocks and fields

    struct Attribute {
        var name: String
        /// Positional arguments and named ones (`fields`, `references`, `name`, `map`).
        var positional: [Value] = []
        var named: [String: Value] = [:]

        func argument(_ name: String) -> Value? { named[name] ?? (name == "" ? positional.first : nil) }
        /// `@map("x")` or `@map(name: "x")`.
        var mapped: String? { (named["name"] ?? positional.first)?.text }
    }

    indirect enum Value {
        case word(String), string(String), list([Value]), other

        var text: String? {
            switch self {
            case .word(let w): return w
            case .string(let s): return s
            default: return nil
            }
        }

        /// `[a, b(sort: Desc)]` as names.
        var names: [String]? {
            guard case .list(let items) = self else { return text.map { [$0] } }
            let names = items.compactMap(\.text)
            return names.count == items.count ? names : nil
        }
    }

    struct Field {
        var name: String
        var type: String
        var optional: Bool
        var list: Bool
        var attributes: [Attribute]

        func attribute(_ name: String) -> Attribute? { attributes.first { $0.name == name } }
    }

    struct Block {
        var kind: String
        var name: String
        var fields: [Field] = []
        var attributes: [Attribute] = []

        func attribute(_ name: String) -> Attribute? { attributes.first { $0.name == name } }

        /// `model X { … }`, `view`, `enum`, `type`; `datasource` and `generator` are read past.
        static func all(in tokens: [Token]) -> [Block] {
            var blocks: [Block] = []
            var i = 0
            while i < tokens.count {
                guard tokens[i].kind == .word, i + 2 < tokens.count, tokens[i + 1].kind == .word, tokens[i + 2].is("{") else {
                    i += 1
                    continue
                }
                var block = Block(kind: tokens[i].text, name: tokens[i + 1].text)
                var k = i + 3
                // One field or block attribute per line; arguments in brackets may run over several lines.
                var depth = 1, brackets = 0, lastLine = -1
                var lines: [[Token]] = []
                while k < tokens.count {
                    let t = tokens[k]
                    if t.is("{") { depth += 1 }
                    if t.is("}") { depth -= 1; if depth == 0 { break } }
                    if brackets == 0, t.line != lastLine { lines.append([]) }
                    lines[lines.count - 1].append(t)
                    lastLine = t.line
                    if t.is("(") || t.is("[") { brackets += 1 }
                    if t.is(")") || t.is("]") { brackets = max(0, brackets - 1) }
                    k += 1
                }
                i = k + 1
                for line in lines {
                    if line.first?.is("@@") == true {
                        var c = 1
                        if let a = attribute(line, &c) { block.attributes.append(a) }
                    } else if let field = field(line) {
                        block.fields.append(field)
                    }
                }
                blocks.append(block)
            }
            return blocks
        }

        /// `name Type? @id @map("x")`; enum values (one word) give no field.
        static func field(_ line: [Token]) -> Field? {
            guard line.count >= 2, line[0].kind == .word, line[1].kind == .word else { return nil }
            var type = line[1].text
            var c = 2
            // `Unsupported("circle")`
            if c < line.count, line[c].is("(") {
                var depth = 0
                var inner = ""
                while c < line.count {
                    if line[c].is("(") { depth += 1 }
                    if line[c].is(")") { depth -= 1 }
                    inner += line[c].kind == .string ? "\"\(line[c].text)\"" : line[c].text
                    c += 1
                    if depth == 0 { break }
                }
                type += inner
            }
            var field = Field(name: line[0].text, type: type, optional: false, list: false, attributes: [])
            if c < line.count, line[c].is("?") { field.optional = true; c += 1 }
            if c + 1 < line.count, line[c].is("["), line[c + 1].is("]") { field.list = true; c += 2 }
            while c < line.count {
                if line[c].is("@") {
                    c += 1
                    if let a = attribute(line, &c) { field.attributes.append(a) }
                } else {
                    c += 1
                }
            }
            return field
        }

        /// The attribute whose name starts at `c`, with its arguments; `c` moves past it.
        static func attribute(_ line: [Token], _ c: inout Int) -> Attribute? {
            guard c < line.count, line[c].kind == .word else { return nil }
            var a = Attribute(name: line[c].text)
            c += 1
            guard c < line.count, line[c].is("(") else { return a }
            c += 1
            var parts: [[Token]] = [[]]
            var depth = 0
            while c < line.count {
                let t = line[c]
                c += 1
                if t.is("(") || t.is("[") { depth += 1 }
                if t.is(")") || t.is("]") {
                    if depth == 0 { break }
                    depth -= 1
                }
                if depth == 0, t.is(",") { parts.append([]); continue }
                parts[parts.count - 1].append(t)
            }
            for part in parts where !part.isEmpty {
                if part.count >= 2, part[0].kind == .word, part[1].is(":") {
                    a.named[part[0].text] = value(Array(part[2...]))
                } else {
                    a.positional.append(value(part))
                }
            }
            return a
        }

        static func value(_ tokens: [Token]) -> Value {
            guard let first = tokens.first else { return .other }
            if first.is("[") {
                var items: [Value] = []
                var depth = 0
                for t in tokens.dropFirst() {
                    if t.is("(") || t.is("[") { depth += 1; continue }
                    if t.is(")") || t.is("]") { depth -= 1; continue }
                    // A name, not the arguments after it (`id(sort: Desc)`).
                    if depth == 0, t.kind != .symbol { items.append(t.kind == .string ? .string(t.text) : .word(t.text)) }
                }
                return .list(items)
            }
            if first.kind == .string { return .string(first.text) }
            if first.kind == .word { return .word(first.text) }
            return .other
        }
    }

    // MARK: Building the schema

    static func build(_ blocks: [Block]) -> DatabaseSchema {
        let models = blocks.filter { $0.kind == "model" }
        let byName = Dictionary(models.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let viewNames = Set(blocks.filter { $0.kind == "view" }.map(\.name))
        func tableName(_ m: Block) -> String { m.attribute("map")?.mapped ?? m.name }
        func columnName(_ f: Field) -> String { f.attribute("map")?.mapped ?? f.name }
        // Column names by field name, per model, built once.
        var columnOf: [String: [String: String]] = [:]
        for m in models where columnOf[m.name] == nil {
            columnOf[m.name] = Dictionary(m.fields.map { ($0.name, columnName($0)) }, uniquingKeysWith: { a, _ in a })
        }
        func columns(_ m: Block, _ fields: [String]) -> [String] {
            let map = columnOf[m.name] ?? [:]
            return fields.map { map[$0] ?? $0 }
        }
        func isRelation(_ f: Field) -> Bool { byName[f.type] != nil || viewNames.contains(f.type) }

        var schema = DatabaseSchema()
        for m in models {
            var table = DatabaseSchema.Table(name: tableName(m))
            for f in m.fields where !isRelation(f) {
                table.columns.append(.init(name: columnName(f), type: f.list ? f.type + "[]" : f.type, notNull: !f.optional))
                if f.attribute("id") != nil { table.primaryKey = [columnName(f)] }
                if f.attribute("unique") != nil { table.uniques.append([columnName(f)]) }
            }
            if let id = m.attribute("id"), let fields = (id.argument("fields") ?? id.positional.first)?.names {
                table.primaryKey = columns(m, fields)
            }
            for u in m.attributes where u.name == "unique" {
                if let fields = (u.argument("fields") ?? u.positional.first)?.names { table.uniques.append(columns(m, fields)) }
            }
            for f in m.fields where isRelation(f) {
                guard let relation = f.attribute("relation"), let fields = relation.argument("fields")?.names,
                      let parent = byName[f.type] else { continue }
                let references = relation.argument("references")?.names
                table.foreignKeys.append(.init(columns: columns(m, fields), parent: tableName(parent),
                                               parentColumns: references.map { columns(parent, $0) }))
            }
            schema.tables.append(table)
        }
        schema.tables += joinTables(models, byName: byName, tableName: tableName, columnName: columnName)
        schema.notRead = blocks.filter { $0.kind == "view" }.map { "view \($0.attribute("map")?.mapped ?? $0.name)" }
        return schema
    }

    /// Implicit many-to-many relations: two list fields pointing at each other with no `fields:`. Prisma's table is
    /// `_<relation name>` or `_<A>To<B>` (model names in order), with columns `A` and `B` keyed to each model's id.
    static func joinTables(_ models: [Block], byName: [String: Block], tableName: (Block) -> String,
                           columnName: (Field) -> String) -> [DatabaseSchema.Table] {
        struct Side { var model: String; var relation: String }
        var groups: [String: [Side]] = [:]
        var order: [String] = []
        for m in models {
            for f in m.fields where f.list && byName[f.type] != nil {
                let relation = f.attribute("relation")
                if relation?.argument("fields") != nil { continue }
                let name = (relation?.argument("name") ?? relation?.positional.first)?.text ?? ""
                let pair = [m.name, f.type].sorted()
                let key = name + "\u{0}" + pair.joined(separator: "\u{0}")
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(Side(model: m.name, relation: name))
            }
        }
        var tables: [DatabaseSchema.Table] = []
        for key in order {
            guard let sides = groups[key], sides.count == 2 else { continue }
            let pair = key.split(separator: "\u{0}", omittingEmptySubsequences: false).suffix(2).map(String.init)
            guard let a = byName[pair[0]], let b = byName[pair[1]] else { continue }
            func id(_ m: Block) -> Field? { m.fields.first { $0.attribute("id") != nil } }
            guard let idA = id(a), let idB = id(b) else { continue }
            let relation = sides[0].relation
            var table = DatabaseSchema.Table(name: relation.isEmpty ? "_\(a.name)To\(b.name)" : "_\(relation)")
            table.columns = [.init(name: "A", type: idA.type, notNull: true), .init(name: "B", type: idB.type, notNull: true)]
            table.uniques = [["A", "B"]]
            table.foreignKeys = [.init(columns: ["A"], parent: tableName(a), parentColumns: [columnName(idA)]),
                                 .init(columns: ["B"], parent: tableName(b), parentColumns: [columnName(idB)])]
            tables.append(table)
        }
        return tables
    }
}

extension PrismaSchema.Token {
    /// Words (`db.VarChar` and `env` included), strings, and one-character symbols (`@@` as one); `//` comments
    /// left out.
    static func all(in text: String) -> [PrismaSchema.Token] {
        let s = Array(text.unicodeScalars)
        var tokens: [PrismaSchema.Token] = []
        var i = 0, line = 1
        func isWord(_ c: Unicode.Scalar) -> Bool { c == "_" || c == "." || c.properties.isAlphabetic || ("0"..."9").contains(c) }
        while i < s.count {
            let c = s[i]
            if c == "\n" { line += 1; i += 1; continue }
            if c.properties.isWhitespace { i += 1; continue }
            if c == "/", i + 1 < s.count, s[i + 1] == "/" {
                while i < s.count, s[i] != "\n" { i += 1 }
                continue
            }
            if c == "\"" {
                var k = i + 1
                var out = String.UnicodeScalarView()
                while k < s.count, s[k] != "\"", s[k] != "\n" {
                    if s[k] == "\\", k + 1 < s.count { out.append(s[k + 1]); k += 2; continue }
                    out.append(s[k])
                    k += 1
                }
                tokens.append(.init(kind: .string, text: String(out), line: line))
                i = min(k + 1, s.count)
                continue
            }
            if isWord(c) {
                var k = i
                while k < s.count, isWord(s[k]) { k += 1 }
                tokens.append(.init(kind: .word, text: String(String.UnicodeScalarView(s[i..<k])), line: line))
                i = k
                continue
            }
            if c == "@", i + 1 < s.count, s[i + 1] == "@" {
                tokens.append(.init(kind: .symbol, text: "@@", line: line))
                i += 2
                continue
            }
            tokens.append(.init(kind: .symbol, text: String(c), line: line))
            i += 1
        }
        return tokens
    }
}
