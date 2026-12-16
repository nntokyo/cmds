import Foundation

/// Writes a `DatabaseSchema` as a Mermaid `erDiagram` block that GitHub and cmds' preview both read (#855,
/// maps-detail.md Phase 2). Every name from the schema is written as text, never as syntax, and the result is read
/// back with `ERDiagram.parse` before it is returned.
public enum ERText {
    public struct Failure: Error, Equatable, CustomStringConvertible, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
    }

    /// The block: the fence, `erDiagram`, the tables, the relationships, and a closing comment when something was not
    /// read. `items` counts entities, attributes and relationships, as the preview does.
    public struct Output: Equatable, Sendable {
        public var lines: [String]
        public var items: Int
        /// The preview draws up to this many items per file.
        public var tooLargeToPreview: Bool { items > MermaidMap.maxItemsPerDocument }
        /// Mermaid refuses a diagram longer than this many characters by default (GitHub too).
        public static let mermaidTextLimit = 50_000
        public var tooLongForMermaid: Bool { lines.reduce(0) { $0 + $1.count + 1 } > Output.mermaidTextLimit }
    }

    public static func write(_ schema: DatabaseSchema) -> Result<Output, Failure> {
        var names = Names(schema)
        var body: [String] = []
        var items = 0
        for table in schema.tables {
            items += 1
            let fkColumns = Set(table.foreignKeys.flatMap(\.columns))
            let single = Set(table.uniques.filter { $0.count == 1 }.flatMap { $0 })
            if table.columns.isEmpty {
                body.append("  " + names.declaration(table.name))
                continue
            }
            body.append("  \(names.declaration(table.name)) {")
            var usedNames: Set<String> = []
            for (n, column) in table.columns.enumerated() {
                var name = attributeWord(column.name, fallback: "column\(n + 1)")
                // Two columns can become the same word ("a b" and "a_b"); the second gets its position.
                if usedNames.contains(name) { name += "_\(n + 1)" }
                usedNames.insert(name)
                let type = attributeWord(column.type.isEmpty ? "untyped" : column.type, fallback: "untyped")
                var keys: [String] = []
                if table.primaryKey.contains(column.name) { keys.append("PK") }
                if fkColumns.contains(column.name) { keys.append("FK") }
                if single.contains(column.name), !table.primaryKey.contains(column.name) { keys.append("UK") }
                var originals: [String] = []
                if name != column.name { originals.append(column.name) }
                if !column.type.isEmpty, type != column.type { originals.append(column.type) }
                var line = "    \(type) \(name)"
                if !keys.isEmpty { line += " " + keys.joined(separator: ", ") }
                // Mermaid shows an attribute comment holding `#quot;` as empty, so a double quote there is written as `'`.
                if !originals.isEmpty { line += " \"\(text(originals.joined(separator: " · ").replacingOccurrences(of: "\"", with: "'")))\"" }
                body.append(line)
                items += 1
            }
            body.append("  }")
        }
        // Parents named by a key but not in the schema are drawn as bare tables.
        var declared = Set(schema.tables.map(\.name))
        for table in schema.tables {
            for key in table.foreignKeys where !declared.contains(key.parent) {
                declared.insert(key.parent)
                body.append("  " + names.declaration(key.parent))
                items += 1
            }
        }
        for table in schema.tables {
            for key in table.foreignKeys {
                body.append("  " + relationship(key, in: table, names: &names))
                items += 1
            }
        }
        var lines = ["```mermaid", "erDiagram"]
        if let comment = schema.comment { lines.append("  %% " + text(comment)) }
        lines += body
        if !schema.notRead.isEmpty {
            var listed = Array(schema.notRead.prefix(notReadShown))
            if schema.notRead.count > notReadShown { listed.append("and \(schema.notRead.count - notReadShown) more") }
            lines.append("  %% not read: " + text(listed.joined(separator: ", ")))
        }
        lines.append("```")
        // What was written must read back as written.
        let inner = Array(lines.dropFirst().dropLast())
        guard let prepared = MermaidMap.prepare(inner, firstLine: 2), prepared.kind == .erDiagram else {
            return .failure(Failure("the diagram did not read back (no erDiagram)"))
        }
        switch ERDiagram.parse(prepared.lines, limit: Int.max) {
        case .failure(let failure):
            return .failure(Failure("the diagram did not read back: \(failure)"))
        case .success(let diagram):
            let relationships = schema.tables.reduce(0) { $0 + $1.foreignKeys.count }
            guard diagram.entities.count == declared.count, diagram.relationships.count == relationships else {
                return .failure(Failure("the diagram did not read back with every table and key"))
            }
        }
        return .success(Output(lines: lines, items: items))
    }

    /// Names in the closing comment; the rest are counted.
    static let notReadShown = 50

    /// A foreign key as a relationship from the child (maps-detail.md Phase 2): `}o` or `|o` on the child (unique
    /// key), `||` or `o|` on the parent (required or nullable key), `--` only when the key is inside the child's
    /// primary key.
    static func relationship(_ key: DatabaseSchema.ForeignKey, in table: DatabaseSchema.Table, names: inout Names) -> String {
        let columns = Dictionary(table.columns.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let required = !key.columns.isEmpty && key.columns.allSatisfy { columns[$0]?.notNull == true }
        let keySet = Set(key.columns)
        let unique = !keySet.isEmpty && (table.uniques.contains { Set($0) == keySet } || Set(table.primaryKey) == keySet)
        let identifying = !keySet.isEmpty && keySet.isSubset(of: Set(table.primaryKey))
        let child = unique ? "|o" : "}o"
        let parent = required ? "||" : "o|"
        let label = key.columns.isEmpty ? "key" : key.columns.joined(separator: ", ")
        return "\(names.id(table.name)) \(child)\(identifying ? "--" : "..")\(parent) \(names.id(key.parent)) : \"\(text(label))\""
    }

    /// Table names as Mermaid words: a plain ASCII word that is not a keyword stays; anything else becomes `T1`, `T2`…
    /// with the real name as its alias (`T1[\"order items\"]`).
    struct Names {
        private var ids: [String: String] = [:]
        private var taken: Set<String>
        private var next = 1

        init(_ schema: DatabaseSchema) {
            let all = schema.tables.map(\.name) + schema.tables.flatMap { $0.foreignKeys.map(\.parent) }
            taken = Set(all.filter(Names.plain).map { $0.lowercased() })
        }

        static func plain(_ name: String) -> Bool {
            guard let first = name.first, first.isASCII, first.isLetter || first == "_" else { return false }
            return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") } && !ERDiagram.keywordName(name)
                && !lineWords.contains { ERDiagram.startsWithKeyword(name, $0) }
        }

        /// Words that open a line of another kind when a line starts with them.
        static let lineWords = ["subgraph", "acctitle", "accdescr", "end"]

        mutating func id(_ name: String) -> String {
            if let known = ids[name] { return known }
            let id: String
            if Names.plain(name) {
                id = name
            } else {
                var candidate = "T\(next)"
                while taken.contains(candidate.lowercased()) { next += 1; candidate = "T\(next)" }
                next += 1
                taken.insert(candidate.lowercased())
                id = candidate
            }
            ids[name] = id
            return id
        }

        /// The name as declared once: the id, with the real name as its alias when they differ.
        mutating func declaration(_ name: String) -> String {
            let id = id(name)
            if id == name { return id }
            let shown = ERText.text(name)
            return "\(id)[\"\(shown.trimmingCharacters(in: .whitespaces).isEmpty ? "(unnamed)" : shown)\"]"
        }
    }

    /// A column name or type as one attribute word: ASCII letters, digits, `_`, `-`, `(`, `)`, `[` and `]`; any other
    /// run of characters becomes one `_`, unbalanced brackets become `_`, and a word that would not start with a letter
    /// or `_` (or would read as PK, FK or UK) gets a leading `_`.
    static func attributeWord(_ text: String, fallback: String) -> String {
        var word = ""
        var replaced = false
        for character in text {
            if character.isASCII, character.isLetter || character.isNumber || "_-()[]".contains(character) {
                word.append(character)
                replaced = false
            } else if !replaced {
                word.append("_")
                replaced = true
            }
        }
        for (open, close) in [("(", ")"), ("[", "]")] where word.filter({ String($0) == open }).count != word.filter({ String($0) == close }).count {
            word = word.replacingOccurrences(of: open, with: "_").replacingOccurrences(of: close, with: "_")
        }
        if !word.contains(where: { $0.isLetter || $0.isNumber }) { return fallback }
        if let first = word.first, !(first.isLetter || first == "_") { word = "_" + word }
        if ["PK", "FK", "UK"].contains(word.uppercased()) { word = "_" + word }
        return word
    }

    /// Text inside double quotes or a `%%` comment: line breaks as spaces, control characters removed, and the
    /// characters Mermaid or cmds would read as syntax written as entity codes (maps-detail.md section 3).
    static func text(_ value: String) -> String {
        var out = ""
        let flat = value.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        for scalar in flat.unicodeScalars where !MermaidMap.removed(scalar) {
            switch scalar {
            case "\"": out += "#quot;"
            case "#": out += "#35;"
            case ":": out += "#58;"
            case ";": out += "#59;"
            case "%": out += "#37;"
            case "`": out += "#96;"
            case "*": out += "#42;"
            case "\\": out += "#92;"
            case "[": out += "#91;"
            case "]": out += "#93;"
            case "{": out += "#123;"
            case "}": out += "#125;"
            case "|": out += "#124;"
            case "<": out += "#lt;"
            case ">": out += "#gt;"
            case "&": out += "#amp;"
            // cmds refuses a `~` in a comment even when written as a code (a generic type marker), so it is shown as a
            // full-width tilde.
            case "~": out += "\u{FF5E}"
            default: out.unicodeScalars.append(scalar)
            }
        }
        // GitHub's lexer reads any line holding "direction LR" (TB, BT, RL) as a direction: the space is written as
        // a code.
        return out.replacingOccurrences(of: #"(?i)(direction)\s(\s*(?:lr|tb|bt|rl))"#, with: "$1#32;$2", options: .regularExpression)
    }
}
