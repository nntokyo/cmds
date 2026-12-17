import Foundation

/// Reads a Rails `db/schema.rb` for `cmds er` (#855, maps-detail.md Phase 2 "Rails"): `create_table` blocks with their
/// columns (`t.string "email", null: false`), the `id` column Rails adds (or `id: false`, `id: :uuid`,
/// `primary_key:`), unique indexes (`t.index …, unique: true`, `add_index`), and `add_foreign_key`. The file is read as
/// text, never run as Ruby: only these literal forms are understood. Views (`create_view`) are listed by name.
public enum RailsSchema {
    public static func read(_ text: String) -> DatabaseSchema {
        var reader = Reader()
        for statement in Token.statements(in: text) { reader.apply(statement) }
        return reader.schema()
    }

    // MARK: Tokens

    struct Token: Equatable {
        enum Kind: Equatable { case word, string, symbol, key, number, punct }
        var kind: Kind
        var text: String

        func `is`(_ p: String) -> Bool { kind == .punct && text == p }
    }

    indirect enum Value: Equatable {
        case string(String), symbol(String), number(String), bool(Bool), null, list([Value]), hash([String: Value]), other

        /// A name as Rails takes one: a string or a symbol.
        var name: String? {
            switch self {
            case .string(let s), .symbol(let s): return s
            default: return nil
            }
        }

        var names: [String]? {
            if case .list(let items) = self {
                let names = items.compactMap(\.name)
                return names.count == items.count ? names : nil
            }
            return name.map { [$0] }
        }
    }

    /// A call: `create_table "users", id: :uuid` or `t.string "email", null: false` (`receiver` "t").
    struct Call {
        var receiver: String?
        var method: String
        var positional: [Value] = []
        var named: [String: Value] = [:]
        var opensBlock = false
    }

    // MARK: Reading

    struct Reader {
        var tables: [DatabaseSchema.Table] = []
        /// Tables by name (the last made), columns by name per table, unique keys per table: lookups stay linear.
        var tableAt: [String: Int] = [:]
        var columnAt: [[String: Int]] = []
        var uniqueSets: [Set<[String]>] = []
        var current: Int?
        var keys: [(from: String, to: String, columns: [String]?, primaryKey: [String]?)] = []
        var views: [String] = []
        var unread: [String] = []

        mutating func apply(_ tokens: [Token]) {
            guard let call = Reader.call(tokens) else {
                if tokens.count == 1, tokens[0].kind == .word, tokens[0].text == "end" { current = nil }
                return
            }
            if let t = current, call.receiver != nil {
                column(call, in: t)
                return
            }
            switch call.method {
            case "create_table":
                guard let name = call.positional.first?.name else { return }
                var table = DatabaseSchema.Table(name: name)
                let id = call.named["id"]
                if id != .bool(false) {
                    if let names = call.named["primary_key"].flatMap({ $0.names }), names.count > 1 {
                        table.primaryKey = names
                    } else {
                        let key = call.named["primary_key"]?.name ?? "id"
                        // `id: :uuid`, or `id: { type: :string, limit: 36 }` when the key has more options.
                        var type = id?.name ?? "bigint"
                        if case .hash(let options)? = id { type = options["type"]?.name ?? "bigint" }
                        table.columns.append(.init(name: key, type: type == "primary_key" ? "bigint" : type, notNull: true))
                        table.primaryKey = [key]
                    }
                }
                tables.append(table)
                columnAt.append(Dictionary(table.columns.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { a, _ in a }))
                uniqueSets.append([])
                tableAt[name] = tables.count - 1
                current = call.opensBlock ? tables.count - 1 : nil
            case "add_index":
                guard let name = call.positional.first?.name, let t = tableAt[name], call.positional.count > 1 else { return }
                unique(call.positional[1], call, in: t)
            case "add_foreign_key":
                guard call.positional.count >= 2, let from = call.positional[0].name, let to = call.positional[1].name else { return }
                // `column:` and `primary_key:` may be lists (composite keys, Rails 7.1).
                let columns = call.named["column"].map { $0.names }
                let primaryKey = call.named["primary_key"].map { $0.names }
                if columns == .some(nil) || primaryKey == .some(nil) {
                    unread.append("foreign key \(from) → \(to)")
                    return
                }
                keys.append((from, call.named["to_table"]?.name ?? to, columns ?? nil, primaryKey ?? nil))
            case "create_view":
                if let name = call.positional.first?.name { views.append(name) }
            default:
                break
            }
        }

        mutating func add(_ column: DatabaseSchema.Column, in t: Int) {
            if let i = columnAt[t][column.name] {
                tables[t].columns[i] = column
            } else {
                tables[t].columns.append(column)
                columnAt[t][column.name] = tables[t].columns.count - 1
            }
        }

        mutating func column(_ call: Call, in t: Int) {
            func notNull(_ fallback: Bool = false) -> Bool {
                if let null = call.named["null"] { return null == .bool(false) }
                return fallback
            }
            func add(_ name: String, _ type: String, notNull: Bool) {
                let type = call.named["array"] == .bool(true) ? type + "[]" : type
                self.add(.init(name: name, type: type, notNull: notNull), in: t)
            }
            switch call.method {
            case "index", "unique_constraint":
                if let columns = call.positional.first { unique(columns, call, in: t, always: call.method == "unique_constraint") }
            case "timestamps":
                add("created_at", "datetime", notNull: notNull(true))
                add("updated_at", "datetime", notNull: notNull(true))
            case "references", "belongs_to":
                for name in call.positional.compactMap(\.name) {
                    add(name + "_id", call.named["type"]?.name ?? "bigint", notNull: notNull())
                    if call.named["polymorphic"] == .bool(true) { add(name + "_type", "string", notNull: notNull()) }
                    if let fk = call.named["foreign_key"], fk != .bool(false), fk != .null {
                        var parent = RailsSchema.plural(name)
                        if case .hash(let options) = fk, let to = options["to_table"]?.name { parent = to }
                        keys.append((tables[t].name, parent, [name + "_id"], nil))
                    }
                }
            case "column":
                if let name = call.positional.first?.name, call.positional.count > 1, let type = call.positional[1].name {
                    add(name, type, notNull: notNull())
                }
            case "virtual":
                for name in call.positional.compactMap(\.name) { add(name, call.named["type"]?.name ?? "virtual", notNull: notNull()) }
            case "check_constraint", "exclusion_constraint":
                break
            default:
                for name in call.positional.compactMap(\.name) { add(name, call.method, notNull: notNull()) }
            }
        }

        /// A unique index on `columns` (partial ones, `where:`, are not keys of the whole table).
        mutating func unique(_ columns: Value, _ call: Call, in t: Int, always: Bool = false) {
            guard always || call.named["unique"] == .bool(true), call.named["where"] == nil,
                  let names = columns.names, !names.isEmpty else { return }
            // A string that is not a column is an expression (`"lower((email)::text)"`).
            guard names.allSatisfy({ columnAt[t][$0] != nil }) else { return }
            if names != tables[t].primaryKey, uniqueSets[t].insert(names).inserted { tables[t].uniques.append(names) }
        }

        func schema() -> DatabaseSchema {
            var out = DatabaseSchema(tables: tables)
            var guessed: [String] = []
            var drawn: Set<[String]> = []
            for key in keys {
                guard let t = tableAt[key.from] else { continue }
                var columns = key.columns
                if columns == nil {
                    // Rails names the column after the parent, made singular; the column that exists wins.
                    let candidates = RailsSchema.singulars(key.to).map { $0 + "_id" }
                    columns = candidates.first { columnAt[t][$0] != nil }.map { [$0] }
                    if columns == nil {
                        columns = [candidates[0]]
                        guessed.append("foreign key \(key.from) → \(key.to) (column \(candidates[0]) not found)")
                    }
                }
                guard let columns else { continue }
                // `t.references …, foreign_key: true` and `add_foreign_key` may name the same key.
                guard drawn.insert([key.from, key.to] + columns).inserted else { continue }
                out.tables[t].foreignKeys.append(.init(columns: columns, parent: key.to, parentColumns: key.primaryKey))
            }
            out.notRead = views.map { "view \($0)" } + unread + guessed
            return out
        }

        /// The call a statement makes, or nil (`end`, `ActiveRecord::Schema…define`, anything else).
        static func call(_ tokens: [Token]) -> Call? {
            var tokens = tokens
            var opensBlock = false
            if let doAt = tokens.lastIndex(where: { $0.kind == .word && $0.text == "do" }) {
                tokens = Array(tokens[..<doAt])
                opensBlock = true
            }
            var c = 0
            var receiver: String?
            if tokens.count >= 3, tokens[0].kind == .word, tokens[1].is("."), tokens[2].kind == .word {
                receiver = tokens[0].text
                c = 2
            }
            guard c < tokens.count, tokens[c].kind == .word else { return nil }
            var call = Call(receiver: receiver, method: tokens[c].text, opensBlock: opensBlock)
            c += 1
            if c < tokens.count, tokens[c].is("(") {
                // `create_table("users", force: :cascade)`
                tokens.removeLast(tokens.last?.is(")") == true ? 1 : 0)
                c += 1
            }
            for part in split(Array(tokens[min(c, tokens.count)...])) where !part.isEmpty {
                if part[0].kind == .key {
                    call.named[part[0].text] = value(Array(part.dropFirst()))
                } else if part.count >= 3, part[0].kind == .symbol || part[0].kind == .string, part[1].is("="), part[2].is(">") {
                    // `:null => false`, as older and hand-written files have it.
                    call.named[part[0].text] = value(Array(part.dropFirst(3)))
                } else {
                    call.positional.append(value(part))
                }
            }
            return call
        }

        static func split(_ tokens: [Token]) -> [[Token]] {
            var parts: [[Token]] = [[]]
            var depth = 0
            for t in tokens {
                if t.is("(") || t.is("[") || t.is("{") { depth += 1 }
                if t.is(")") || t.is("]") || t.is("}") { depth -= 1 }
                if depth == 0, t.is(",") { parts.append([]); continue }
                parts[parts.count - 1].append(t)
            }
            return parts
        }

        static func value(_ tokens: [Token]) -> Value {
            guard let first = tokens.first else { return .other }
            switch first.kind {
            case .string: return tokens.count == 1 ? .string(first.text) : .other
            case .symbol: return .symbol(first.text)
            case .number: return .number(first.text)
            case .word:
                if first.text == "true" { return .bool(true) }
                if first.text == "false" { return .bool(false) }
                if first.text == "nil" { return .null }
                return .other
            case .punct:
                // One level only: names are never nested, and deep nesting would cost time and stack.
                if first.is("["), tokens.last?.is("]") == true {
                    return .list(split(Array(tokens[1..<(tokens.count - 1)])).filter { !$0.isEmpty }.map { part in
                        part.first?.kind == .punct ? .other : value(part)
                    })
                }
                if first.is("{"), tokens.last?.is("}") == true {
                    var options: [String: Value] = [:]
                    for part in split(Array(tokens[1..<(tokens.count - 1)])) where part.count >= 2 {
                        // `type: :string`, or `:type => :string`.
                        if part[0].kind == .key, part[1].kind != .punct { options[part[0].text] = value(Array(part.dropFirst())) }
                        if part.count >= 4, part[0].kind == .symbol || part[0].kind == .string, part[1].is("="), part[2].is(">"),
                           part[3].kind != .punct {
                            options[part[0].text] = value(Array(part.dropFirst(3)))
                        }
                    }
                    return .hash(options)
                }
                return .other
            case .key:
                return .other
            }
        }
    }

    // MARK: Words

    static let irregular: [String: String] = [
        "people": "person", "men": "man", "women": "woman", "children": "child", "mice": "mouse", "geese": "goose",
        "teeth": "tooth", "feet": "foot", "oxen": "ox", "data": "datum", "media": "medium", "criteria": "criterion",
    ]

    /// Ways Rails could make `table` singular, likeliest first (an app's own inflections are not known).
    static func singulars(_ table: String) -> [String] {
        let word = table.split(separator: ".").last.map(String.init) ?? table
        var out: [String] = []
        if let i = irregular[word] { out.append(i) }
        if word.hasSuffix("ies") { out.append(String(word.dropLast(3)) + "y") }
        if word.hasSuffix("ses") || word.hasSuffix("xes") || word.hasSuffix("ches") || word.hasSuffix("shes") {
            out.append(String(word.dropLast(2)))
        }
        if word.hasSuffix("s") { out.append(String(word.dropLast())) }
        out.append(word)
        var seen: Set<String> = []
        return out.filter { seen.insert($0).inserted }
    }

    static func plural(_ word: String) -> String {
        if let i = irregular.first(where: { $0.value == word }) { return i.key }
        if word.hasSuffix("y"), let before = word.dropLast().last, !"aeiou".contains(before) { return word.dropLast() + "ies" }
        if word.hasSuffix("s") || word.hasSuffix("x") || word.hasSuffix("ch") || word.hasSuffix("sh") { return word + "es" }
        return word + "s"
    }
}

extension RailsSchema.Token {
    /// Statements of Ruby source as tokens: a line ends one unless brackets are open or it ends with `,` or `\`.
    /// `#` comments are left out, and heredocs (`<<~SQL … SQL`) become one string.
    static func statements(in source: String) -> [[RailsSchema.Token]] {
        let s = Array(source.unicodeScalars)
        var statements: [[RailsSchema.Token]] = []
        var current: [RailsSchema.Token] = []
        var depth = 0
        var heredocs: [String] = []
        var i = 0
        func isWordStart(_ c: Unicode.Scalar) -> Bool { c == "_" || c.properties.isAlphabetic }
        func isWord(_ c: Unicode.Scalar) -> Bool { isWordStart(c) || ("0"..."9").contains(c) }
        func text(_ from: Int, _ to: Int) -> String { String(String.UnicodeScalarView(s[from..<min(to, s.count)])) }
        func endLine() {
            // Heredoc bodies start on the next line and run to a line holding only the tag.
            for tag in heredocs {
                while i < s.count {
                    var end = i
                    while end < s.count, s[end] != "\n" { end += 1 }
                    let line = text(i, end).trimmingCharacters(in: .whitespacesAndNewlines)
                    i = min(end + 1, s.count)
                    if line == tag { break }
                }
            }
            heredocs = []
            let continues = depth > 0 || current.last.map { $0.is(",") || $0.is("\\") || $0.is(".") } == true
            if !continues, !current.isEmpty {
                statements.append(current)
                current = []
            }
            if current.last?.is("\\") == true { current.removeLast() }
        }
        while i < s.count {
            let c = s[i]
            if c == "\n" { i += 1; endLine(); continue }
            if c.properties.isWhitespace { i += 1; continue }
            if c == "#" {
                while i < s.count, s[i] != "\n" { i += 1 }
                continue
            }
            if c == "\"" || c == "'" {
                var k = i + 1
                var out = String.UnicodeScalarView()
                while k < s.count, s[k] != c {
                    if s[k] == "\\", k + 1 < s.count { out.append(s[k + 1]); k += 2; continue }
                    out.append(s[k])
                    k += 1
                }
                i = min(k + 1, s.count)
                // `"name": value`, a string key.
                if i < s.count, s[i] == ":", i + 1 >= s.count || s[i + 1] != ":" {
                    current.append(.init(kind: .key, text: String(out)))
                    i += 1
                } else {
                    current.append(.init(kind: .string, text: String(out)))
                }
                continue
            }
            if c == "<", i + 2 < s.count, s[i + 1] == "<", s[i + 2] == "~" || s[i + 2] == "-" || isWordStart(s[i + 2]) {
                var k = i + 2
                if s[k] == "~" || s[k] == "-" { k += 1 }
                let quoted = k < s.count && (s[k] == "'" || s[k] == "\"")
                if quoted { k += 1 }
                let start = k
                while k < s.count, isWord(s[k]) { k += 1 }
                if k > start {
                    heredocs.append(text(start, k))
                    current.append(.init(kind: .string, text: ""))
                    i = quoted ? k + 1 : k
                    continue
                }
            }
            if c == ":", i + 1 < s.count, s[i + 1] == "\"", current.last.map({ !$0.is(":") }) ?? true {
                // `:"weird name"`
                var k = i + 2
                var out = String.UnicodeScalarView()
                while k < s.count, s[k] != "\"", s[k] != "\n" {
                    if s[k] == "\\", k + 1 < s.count { out.append(s[k + 1]); k += 2; continue }
                    out.append(s[k])
                    k += 1
                }
                current.append(.init(kind: .symbol, text: String(out)))
                i = min(k + 1, s.count)
                continue
            }
            if c == ":", i + 1 < s.count, isWordStart(s[i + 1]), current.last.map({ !$0.is(":") }) ?? true {
                var k = i + 1
                while k < s.count, isWord(s[k]) || s[k] == "?" || s[k] == "!" { k += 1 }
                current.append(.init(kind: .symbol, text: text(i + 1, k)))
                i = k
                continue
            }
            if isWordStart(c) {
                var k = i
                while k < s.count, isWord(s[k]) { k += 1 }
                if k < s.count, s[k] == "?" || s[k] == "!" { k += 1 }
                if k < s.count, s[k] == ":", k + 1 >= s.count || s[k + 1] != ":" {
                    current.append(.init(kind: .key, text: text(i, k)))
                    i = k + 1
                } else {
                    current.append(.init(kind: .word, text: text(i, k)))
                    i = k
                }
                continue
            }
            if ("0"..."9").contains(c) || (c == "-" && i + 1 < s.count && ("0"..."9").contains(s[i + 1])) {
                var k = i + 1
                while k < s.count, ("0"..."9").contains(s[k]) || s[k] == "." || s[k] == "_" { k += 1 }
                current.append(.init(kind: .number, text: text(i, k)))
                i = k
                continue
            }
            if "([{".unicodeScalars.contains(c) { depth += 1 }
            if ")]}".unicodeScalars.contains(c) { depth = max(0, depth - 1) }
            current.append(.init(kind: .punct, text: String(c)))
            i += 1
        }
        endLine()
        return statements
    }
}
