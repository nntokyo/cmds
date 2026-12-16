import Foundation

/// Reads `CREATE TABLE`, `ALTER TABLE`, `CREATE UNIQUE INDEX`, `DROP TABLE` and `DROP INDEX` statements from SQL text
/// (dumps such as `pg_dump --schema-only`, `mysqldump --no-data`, `sqlite3 .schema`, and migrations), applied in order,
/// for `cmds er` (#855, maps-detail.md Phase 2 "SQLDDL"). Other statements are counted, never run.
public enum SQLDDL {
    public static let maxBytes = 20 << 20

    public static func read(_ text: String) -> DatabaseSchema {
        var reader = Reader()
        reader.read(text)
        return reader.schema()
    }

    /// A migrations folder: `*.sql` files and `*/migration.sql` (Prisma), in natural name order, `*.down.sql` left out.
    /// nil with a reason when the folder cannot be read or is too large.
    public static func migrations(folder: String) -> Result<DatabaseSchema, ERText.Failure> {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return .failure(.init("cannot read the folder \(folder)")) }
        var files: [String] = []
        for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) where !name.hasPrefix(".") {
            let path = (folder as NSString).appendingPathComponent(name)
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue {
                let inner = (path as NSString).appendingPathComponent("migration.sql")
                if fm.fileExists(atPath: inner) { files.append(inner) }
            } else if name.lowercased().hasSuffix(".sql"), !name.lowercased().hasSuffix(".down.sql") {
                files.append(path)
            }
        }
        guard !files.isEmpty else { return .failure(.init("no .sql migrations in \(folder)")) }
        var reader = Reader()
        var total = 0
        for file in files {
            guard let data = fm.contents(atPath: file) else { return .failure(.init("cannot read \(file)")) }
            total += data.count
            guard total <= maxBytes else { return .failure(.init("the migrations are larger than 20 MB")) }
            reader.read(String(decoding: data, as: UTF8.self), file: (file as NSString).lastPathComponent)
        }
        var schema = reader.schema()
        schema.comment = "built from \(files.count) migration \(files.count == 1 ? "file" : "files"); a full schema dump is the exact source"
        return .success(schema)
    }

    typealias Token = SQLTokens.Token

    struct Reader {
        struct Building {
            var table: DatabaseSchema.Table
            var keyNames: [String?] = []
            var uniqueNames: [String?] = []
            var primaryName: String?
        }

        /// Tables in creation order; looked up by name without regard to ASCII case.
        var tables: [Building] = []
        var views: [String] = []
        var unread: [String] = []
        var other = 0

        /// Table positions by folded name (kept by `added` and `reindex`).
        private var positions: [String: [Int]] = [:]

        func index(_ name: String) -> Int? {
            guard let found = positions[DatabaseSchema.asciiFolded(name)] else { return nil }
            return found.first { tables[$0].table.name == name } ?? found.first
        }

        mutating func added() {
            positions[DatabaseSchema.asciiFolded(tables[tables.count - 1].table.name), default: []].append(tables.count - 1)
        }

        mutating func reindex() {
            positions = [:]
            for (i, b) in tables.enumerated() { positions[DatabaseSchema.asciiFolded(b.table.name), default: []].append(i) }
        }

        mutating func read(_ text: String, file: String? = nil) {
            for statement in SQLTokens.statements(text) {
                let place = file.map { "\($0) line \(statement.line)" } ?? "line \(statement.line)"
                if statement.tooDeep {
                    unread.append("a statement nested too deep (\(place))")
                    continue
                }
                var c = Cursor(statement.tokens)
                if !apply(&c, place: place) { other += 1 }
            }
        }

        func schema() -> DatabaseSchema {
            var schema = DatabaseSchema(tables: tables.map { building in
                var table = building.table
                // A primary key's columns are never NULL in SQL.
                for i in table.columns.indices where table.primaryKey.contains(table.columns[i].name) { table.columns[i].notNull = true }
                return table
            })
            schema.notRead = unread + views.map { "view \($0)" }
            if other > 0 { schema.notRead.append("\(other) other \(other == 1 ? "statement" : "statements")") }
            // Parents by their real names.
            let lookup = DatabaseSchema.NameLookup(schema.tables.map(\.name))
            for t in schema.tables.indices {
                for k in schema.tables[t].foreignKeys.indices {
                    if let real = lookup.real(schema.tables[t].foreignKeys[k].parent) { schema.tables[t].foreignKeys[k].parent = real }
                }
            }
            return schema
        }

        /// false: a statement this reader does not use.
        mutating func apply(_ c: inout Cursor, place: String) -> Bool {
            if c.word("CREATE") {
                _ = c.word("OR") && c.word("REPLACE")
                while c.anyWord(["GLOBAL", "LOCAL", "TEMP", "TEMPORARY", "UNLOGGED", "VIRTUAL"]) != nil {}
                if c.word("TABLE") { return createTable(&c, place: place) }
                if c.word("MATERIALIZED") { _ = c.word("VIEW"); return view(&c) }
                if c.word("VIEW") { return view(&c) }
                if c.word("UNIQUE") {
                    _ = c.anyWord(["CLUSTERED", "NONCLUSTERED"])
                    if c.word("INDEX") { return uniqueIndex(&c) }
                }
                return false
            }
            if c.word("ALTER") {
                guard c.word("TABLE") else { return false }
                _ = c.word("IF") && c.word("EXISTS")
                _ = c.word("ONLY")
                guard let name = c.qualifiedName(), let t = index(name) else { return false }
                _ = c.symbol("*")
                var used = false
                for action in c.rest().split(depthZeroOn: ",") {
                    var a = Cursor(action)
                    if alter(t, &a) { used = true } else { other += 1 }
                }
                return used
            }
            if c.word("DROP") {
                if c.word("TABLE") {
                    _ = c.word("IF") && c.word("EXISTS")
                    for part in c.rest().split(depthZeroOn: ",") {
                        var p = Cursor(part)
                        if let name = p.qualifiedName() { dropTable(name) }
                    }
                    return true
                }
                if c.word("INDEX") {
                    _ = c.word("CONCURRENTLY")
                    _ = c.word("IF") && c.word("EXISTS")
                    for part in c.rest().split(depthZeroOn: ",") {
                        var p = Cursor(part)
                        if let name = p.qualifiedName() { dropConstraint(named: lastPart(name), in: nil) }
                    }
                    return true
                }
                return false
            }
            if c.word("RENAME"), c.word("TABLE") {
                // MySQL: RENAME TABLE a TO b, c TO d.
                for part in c.rest().split(depthZeroOn: ",") {
                    var p = Cursor(part)
                    if let from = p.qualifiedName(), p.word("TO"), let to = p.qualifiedName(), let t = index(from) { renameTable(t, to: to) }
                }
                return true
            }
            return false
        }

        mutating func view(_ c: inout Cursor) -> Bool {
            _ = c.word("IF") && c.word("NOT") && c.word("EXISTS")
            guard let name = c.qualifiedName() else { return false }
            views.append(name)
            return true
        }

        mutating func createTable(_ c: inout Cursor, place: String) -> Bool {
            _ = c.word("IF") && c.word("NOT") && c.word("EXISTS")
            guard let name = c.qualifiedName() else { return false }
            guard c.symbol("(") else {
                unread.append("table \(name) (made from a query or another table, \(place))")
                return true
            }
            let inside = c.untilClose()
            if index(name) != nil { dropTable(name) }
            var building = Building(table: DatabaseSchema.Table(name: name))
            for element in inside.split(depthZeroOn: ",") where !element.isEmpty {
                var e = Cursor(element)
                if !Reader.constraint(&e, into: &building) {
                    var e2 = Cursor(element)
                    if let column = Reader.columnDefinition(&e2, into: &building) {
                        building.table.columns.append(column)
                    }
                }
            }
            tables.append(building)
            added()
            return true
        }

        /// A table constraint (or MySQL index line); false when the element is a column.
        static func constraint(_ c: inout Cursor, into b: inout Building) -> Bool {
            var name: String?
            if c.word("CONSTRAINT") { name = c.name() }
            if c.word("PRIMARY") {
                _ = c.word("KEY")
                guard let columns = c.columnList() else { return true }
                b.table.primaryKey = columns
                b.primaryName = name
                return true
            }
            if c.word("UNIQUE") {
                _ = c.anyWord(["KEY", "INDEX"])
                if c.word("NULLS") { _ = c.word("NOT"); _ = c.word("DISTINCT") }
                if !c.peekSymbol("("), c.peekName { let own = c.name(); name = name ?? own }
                if let columns = c.columnList() { Reader.addUnique(columns, name: name, to: &b) }
                return true
            }
            if c.word("FOREIGN") {
                _ = c.word("KEY")
                if !c.peekSymbol("("), c.peekName { let own = c.name(); name = name ?? own }
                guard let columns = c.columnList(), c.word("REFERENCES"), let parent = c.qualifiedName() else { return true }
                let parentColumns = c.peekSymbol("(") ? c.columnList() : nil
                b.table.foreignKeys.append(.init(columns: columns, parent: parent, parentColumns: parentColumns))
                b.keyNames.append(name)
                return true
            }
            if name != nil || c.anyWord(["CHECK", "EXCLUDE", "LIKE", "PERIOD", "FULLTEXT", "SPATIAL"]) != nil { return true }
            // MySQL `KEY name (columns)` / `INDEX name (columns)`; not a column named key (`key varchar(10)`).
            var probe = c
            if probe.anyWord(["KEY", "INDEX"]) != nil {
                if probe.peekName { _ = probe.name() }
                if probe.peekSymbol("("), probe.columnList() != nil { return true }
            }
            return false
        }

        static func addUnique(_ columns: [String], name: String?, to b: inout Building) {
            if Set(columns) == Set(b.table.primaryKey) { return }
            if let i = b.table.uniques.firstIndex(where: { Set($0) == Set(columns) }) {
                if b.uniqueNames[i] == nil { b.uniqueNames[i] = name }
                return
            }
            b.table.uniques.append(columns)
            b.uniqueNames.append(name)
        }

        static let columnStops: Set<String> = [
            "NOT", "NULL", "PRIMARY", "UNIQUE", "REFERENCES", "DEFAULT", "CHECK", "CONSTRAINT", "GENERATED", "COLLATE",
            "AUTO_INCREMENT", "AUTOINCREMENT", "COMMENT", "IDENTITY", "ON", "AS", "CHARSET", "STORED", "VIRTUAL", "KEY",
            "INVISIBLE", "VISIBLE", "SRID", "FIRST", "AFTER", "ENCODE", "COMPRESSION", "STORAGE",
        ]

        /// `name type [constraints]`, with inline `PRIMARY KEY`, `UNIQUE`, `NOT NULL` and `REFERENCES`.
        static func columnDefinition(_ c: inout Cursor, into b: inout Building) -> DatabaseSchema.Column? {
            guard let name = c.name() else { return nil }
            var typeTokens: [Token] = []
            var depth = 0
            while let t = c.peek {
                if depth == 0, t.kind == .word, Reader.columnStops.contains(t.text.uppercased()) { break }
                if depth == 0, t.is("CHARACTER"), c.peek(1)?.is("SET") == true { break }
                if t.kind == .symbol, t.text == "(" { depth += 1 }
                if t.kind == .symbol, t.text == ")" { depth -= 1 }
                typeTokens.append(t)
                c.advance()
            }
            var column = DatabaseSchema.Column(name: name, type: Cursor.render(typeTokens))
            var constraintName: String?
            while let t = c.peek {
                if t.kind == .symbol, t.text == "(" { _ = c.symbol("("); _ = c.untilClose(); continue }
                if c.word("CONSTRAINT") { constraintName = c.name(); continue }
                if c.word("NOT") { if c.word("NULL") { column.notNull = true }; continue }
                if c.word("PRIMARY") {
                    _ = c.word("KEY")
                    b.table.primaryKey = [name]
                    b.primaryName = constraintName
                    continue
                }
                if c.word("UNIQUE") {
                    _ = c.word("KEY")
                    Reader.addUnique([name], name: constraintName, to: &b)
                    continue
                }
                if c.word("REFERENCES") {
                    if let parent = c.qualifiedName() {
                        let parentColumns = c.peekSymbol("(") ? c.columnList() : nil
                        b.table.foreignKeys.append(.init(columns: [name], parent: parent, parentColumns: parentColumns))
                        b.keyNames.append(constraintName)
                    }
                    continue
                }
                c.advance()
            }
            return column
        }

        mutating func uniqueIndex(_ c: inout Cursor) -> Bool {
            _ = c.word("CONCURRENTLY")
            _ = c.word("IF") && c.word("NOT") && c.word("EXISTS")
            var name: String?
            if !c.peekWord("ON") { name = c.qualifiedName().map(lastPart) }
            guard c.word("ON") else { return false }
            _ = c.word("ONLY")
            guard let table = c.qualifiedName(), let t = index(table) else { return false }
            if c.word("USING") { _ = c.name() }
            guard let columns = c.columnList() else { return true }
            // A partial index (`WHERE …`) is not a key of the whole table.
            if c.rest().contains(where: { $0.is("WHERE") }) { return true }
            Reader.addUnique(columns, name: name, to: &tables[t])
            return true
        }

        /// One `ALTER TABLE` action; false when not used.
        mutating func alter(_ t: Int, _ c: inout Cursor) -> Bool {
            if c.word("ADD") {
                var probe = c
                if Reader.constraint(&probe, into: &tables[t]) { return true }
                _ = c.word("COLUMN")
                _ = c.word("IF") && c.word("NOT") && c.word("EXISTS")
                guard let column = Reader.columnDefinition(&c, into: &tables[t]) else { return false }
                tables[t].table.columns.removeAll { $0.name == column.name }
                tables[t].table.columns.append(column)
                return true
            }
            if c.word("DROP") {
                if c.word("CONSTRAINT") || (c.word("FOREIGN") && c.word("KEY")) || c.anyWord(["INDEX", "KEY"]) != nil {
                    _ = c.word("IF") && c.word("EXISTS")
                    guard let name = c.name() else { return false }
                    dropConstraint(named: name, in: t)
                    return true
                }
                if c.word("PRIMARY") {
                    tables[t].table.primaryKey = []
                    return true
                }
                if c.anyWord(["CHECK", "DEFAULT"]) != nil { return false }
                _ = c.word("COLUMN")
                _ = c.word("IF") && c.word("EXISTS")
                guard let column = c.name() else { return false }
                dropColumn(column, in: t)
                return true
            }
            if c.word("RENAME") {
                if c.word("TO") || c.word("AS") {
                    guard let name = c.qualifiedName() else { return false }
                    renameTable(t, to: name)
                    return true
                }
                if c.word("CONSTRAINT") || c.anyWord(["INDEX", "KEY"]) != nil { return false }
                _ = c.word("COLUMN")
                guard let from = c.name(), c.word("TO"), let to = c.name() else { return false }
                renameColumn(from, to: to, in: t)
                return true
            }
            if c.word("ALTER") {
                _ = c.word("COLUMN")
                guard let column = c.name(), let i = tables[t].table.columns.firstIndex(where: { $0.name == column }) else { return false }
                if c.word("SET") {
                    if c.word("NOT"), c.word("NULL") { tables[t].table.columns[i].notNull = true; return true }
                    if c.word("DATA"), c.word("TYPE") { tables[t].table.columns[i].type = typeText(&c); return true }
                    return false
                }
                if c.word("DROP") {
                    if c.word("NOT"), c.word("NULL") { tables[t].table.columns[i].notNull = false; return true }
                    return false
                }
                if c.word("TYPE") { tables[t].table.columns[i].type = typeText(&c); return true }
                return false
            }
            // MySQL: CHANGE [COLUMN] old new definition, MODIFY [COLUMN] definition.
            if c.word("CHANGE") {
                _ = c.word("COLUMN")
                guard let old = c.name() else { return false }
                guard let column = Reader.columnDefinition(&c, into: &tables[t]) else { return false }
                renameColumn(old, to: column.name, in: t)
                if let i = tables[t].table.columns.firstIndex(where: { $0.name == column.name }) { tables[t].table.columns[i] = column }
                return true
            }
            if c.word("MODIFY") {
                _ = c.word("COLUMN")
                guard let column = Reader.columnDefinition(&c, into: &tables[t]) else { return false }
                guard let i = tables[t].table.columns.firstIndex(where: { $0.name == column.name }) else { return false }
                tables[t].table.columns[i] = column
                return true
            }
            return false
        }

        func typeText(_ c: inout Cursor) -> String {
            var tokens: [Token] = []
            while let t = c.peek, !t.is("USING"), !t.is("COLLATE") { tokens.append(t); c.advance() }
            return Cursor.render(tokens)
        }

        mutating func dropTable(_ name: String) {
            guard let t = index(name) else { return }
            let real = tables[t].table.name
            tables.remove(at: t)
            reindex()
            for i in tables.indices {
                let keep = tables[i].table.foreignKeys.indices.filter {
                    DatabaseSchema.asciiFolded(tables[i].table.foreignKeys[$0].parent) != DatabaseSchema.asciiFolded(real)
                }
                tables[i].table.foreignKeys = keep.map { tables[i].table.foreignKeys[$0] }
                tables[i].keyNames = keep.map { tables[i].keyNames[$0] }
            }
        }

        mutating func renameTable(_ t: Int, to name: String) {
            let old = tables[t].table.name
            tables[t].table.name = name
            reindex()
            for i in tables.indices {
                for k in tables[i].table.foreignKeys.indices
                where DatabaseSchema.asciiFolded(tables[i].table.foreignKeys[k].parent) == DatabaseSchema.asciiFolded(old) {
                    tables[i].table.foreignKeys[k].parent = name
                }
            }
        }

        mutating func dropColumn(_ column: String, in t: Int) {
            tables[t].table.columns.removeAll { $0.name == column }
            if tables[t].table.primaryKey.contains(column) { tables[t].table.primaryKey = [] }
            let uniques = tables[t].table.uniques.indices.filter { !tables[t].table.uniques[$0].contains(column) }
            tables[t].table.uniques = uniques.map { tables[t].table.uniques[$0] }
            tables[t].uniqueNames = uniques.map { tables[t].uniqueNames[$0] }
            let keys = tables[t].table.foreignKeys.indices.filter { !tables[t].table.foreignKeys[$0].columns.contains(column) }
            tables[t].table.foreignKeys = keys.map { tables[t].table.foreignKeys[$0] }
            tables[t].keyNames = keys.map { tables[t].keyNames[$0] }
        }

        mutating func renameColumn(_ from: String, to: String, in t: Int) {
            guard from != to else { return }
            func swap(_ list: [String]) -> [String] { list.map { $0 == from ? to : $0 } }
            for i in tables[t].table.columns.indices where tables[t].table.columns[i].name == from { tables[t].table.columns[i].name = to }
            tables[t].table.primaryKey = swap(tables[t].table.primaryKey)
            tables[t].table.uniques = tables[t].table.uniques.map(swap)
            for k in tables[t].table.foreignKeys.indices { tables[t].table.foreignKeys[k].columns = swap(tables[t].table.foreignKeys[k].columns) }
        }

        /// A named key, unique key or index; in one table, or (DROP INDEX) in any.
        mutating func dropConstraint(named name: String, in only: Int?) {
            for t in tables.indices where only == nil || only == t {
                if let k = tables[t].keyNames.firstIndex(of: name) {
                    tables[t].table.foreignKeys.remove(at: k)
                    tables[t].keyNames.remove(at: k)
                }
                if let u = tables[t].uniqueNames.firstIndex(of: name) {
                    tables[t].table.uniques.remove(at: u)
                    tables[t].uniqueNames.remove(at: u)
                }
                if tables[t].primaryName == name { tables[t].table.primaryKey = [] }
            }
        }

        func lastPart(_ name: String) -> String { name.split(separator: ".").last.map(String.init) ?? name }
    }

    /// A position in a statement's tokens.
    struct Cursor {
        private let tokens: [Token]
        private var i = 0

        init(_ tokens: [Token]) { self.tokens = tokens }

        var peek: Token? { i < tokens.count ? tokens[i] : nil }
        func peek(_ ahead: Int) -> Token? { i + ahead < tokens.count ? tokens[i + ahead] : nil }
        var peekName: Bool { peek?.isName == true }
        mutating func advance() { i += 1 }

        mutating func word(_ w: String) -> Bool {
            guard peek?.is(w) == true else { return false }
            i += 1
            return true
        }
        func peekWord(_ w: String) -> Bool { peek?.is(w) == true }
        mutating func anyWord(_ words: [String]) -> String? {
            for w in words where word(w) { return w }
            return nil
        }
        mutating func symbol(_ s: String) -> Bool {
            guard let t = peek, t.kind == .symbol, t.text == s else { return false }
            i += 1
            return true
        }
        func peekSymbol(_ s: String) -> Bool { peek.map { $0.kind == .symbol && $0.text == s } ?? false }

        mutating func name() -> String? {
            guard let t = peek, t.isName else { return nil }
            i += 1
            return t.text
        }

        /// `a.b.c` as written; the default schema (`public`, `main`, `dbo`) left out.
        mutating func qualifiedName() -> String? {
            guard var parts = name().map({ [$0] }) else { return nil }
            while symbol(".") {
                guard let next = name() else { break }
                parts.append(next)
            }
            if parts.count > 1, ["public", "main", "dbo"].contains(parts[0].lowercased()) { parts.removeFirst() }
            return parts.joined(separator: ".")
        }

        /// The tokens up to the `)` that closes an already-read `(` (that `)` read, not returned).
        mutating func untilClose() -> [Token] {
            var depth = 1
            var out: [Token] = []
            while let t = peek {
                i += 1
                if t.kind == .symbol, t.text == "(" { depth += 1 }
                if t.kind == .symbol, t.text == ")" {
                    depth -= 1
                    if depth == 0 { return out }
                }
                out.append(t)
            }
            return out
        }

        /// `(a, b DESC, c(10))`: column names only; nil when an element is an expression.
        mutating func columnList() -> [String]? {
            guard symbol("(") else { return nil }
            var columns: [String] = []
            for element in untilClose().split(depthZeroOn: ",") {
                guard let first = element.first, first.isName else { return nil }
                // After the name: a prefix length, a sort order or an operator class, never an operator.
                if element.dropFirst().contains(where: { $0.kind == .symbol && !["(", ")"].contains($0.text) }) { return nil }
                columns.append(first.text)
            }
            return columns.isEmpty ? nil : columns
        }

        mutating func rest() -> [Token] {
            defer { i = tokens.count }
            return Array(tokens[min(i, tokens.count)...])
        }

        /// A type as written: words with spaces, `numeric(10, 2)`, `int[]`.
        static func render(_ tokens: [Token]) -> String {
            var out = ""
            var previous: Token?
            for t in tokens {
                let glue = t.kind == .symbol && ["(", ")", "[", "]", ",", "."].contains(t.text)
                    || previous.map { $0.kind == .symbol && ["(", "[", "."].contains($0.text) } == true
                if !out.isEmpty, !glue { out += " " }
                switch t.kind {
                case .string: out += "'\(t.text)'"
                case .quoted: out += "\"\(t.text)\""
                default: out += t.text
                }
                if t.kind == .symbol, t.text == "," { out += " " }
                previous = t
            }
            return out.replacingOccurrences(of: "  ", with: " ")
        }
    }
}

extension Array where Element == SQLTokens.Token {
    /// Split at `separator` symbols outside parentheses.
    func split(depthZeroOn separator: String) -> [[SQLTokens.Token]] {
        var parts: [[SQLTokens.Token]] = [[]]
        var depth = 0
        for t in self {
            if t.kind == .symbol {
                if t.text == "(" { depth += 1 }
                if t.text == ")" { depth -= 1 }
                if depth == 0, t.text == separator {
                    parts.append([])
                    continue
                }
            }
            parts[parts.count - 1].append(t)
        }
        return parts.filter { !$0.isEmpty }
    }
}
