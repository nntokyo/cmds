import Foundation

/// Reads `CREATE TABLE`, `ALTER TABLE`, `CREATE UNIQUE INDEX`, `ALTER INDEX … RENAME`, `DROP TABLE` and `DROP INDEX`
/// statements from SQL text (dumps such as `pg_dump --schema-only`, `mysqldump --no-data`, `sqlite3 .schema`, and
/// migrations), applied in order, for `cmds er` (#855, maps-detail.md Phase 2 "SQLDDL"). Other statements are
/// counted, never run.
public enum SQLDDL {
    public static let maxBytes = 20 << 20
    /// Columns read per table (MySQL allows 4,096, PostgreSQL 1,600).
    static let maxColumns = 4_096

    public static func read(_ text: String) -> DatabaseSchema {
        var reader = Reader()
        reader.read(text)
        return reader.schema()
    }

    /// A migrations folder: `*.sql` files and `*/migration.sql` (Prisma), in natural name order. Left out: `*.down.sql`,
    /// Flyway undo files (`U1__…`), and the down part of dbmate (`-- migrate:down`) and goose (`-- +goose Down`) files.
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
                continue
            }
            let lower = name.lowercased()
            guard lower.hasSuffix(".sql"), !lower.hasSuffix(".down.sql"),
                  name.range(of: #"^U[0-9][^_]*__"#, options: .regularExpression) == nil else { continue }
            files.append(path)
        }
        guard !files.isEmpty else { return .failure(.init("no .sql migrations in \(folder)")) }
        guard files.count <= 10_000 else { return .failure(.init("more than 10,000 migration files")) }
        var reader = Reader()
        var total = 0
        for file in files {
            // The size before reading, so a huge file is never read whole.
            let size = ((try? fm.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.intValue ?? Int.max
            total += size
            guard total <= maxBytes else { return .failure(.init("the migrations are larger than 20 MB")) }
            guard let handle = FileHandle(forReadingAtPath: file) else { return .failure(.init("cannot read \(file)")) }
            let data = (try? handle.read(upToCount: maxBytes + 1)) ?? Data()
            try? handle.close()
            reader.read(upPart(String(decoding: data, as: UTF8.self)), file: (file as NSString).lastPathComponent)
        }
        var schema = reader.schema()
        schema.comment = "built from \(files.count) migration \(files.count == 1 ? "file" : "files"); a full schema dump is the exact source"
        return .success(schema)
    }

    /// A migration's text before its down part (dbmate, goose).
    static func upPart(_ text: String) -> String {
        guard let down = text.range(of: #"(?im)^[ \t]*--[ \t]*(migrate:down|\+goose[ \t]+down)\b"#, options: .regularExpression) else {
            return text
        }
        return String(text[..<down.lowerBound])
    }

    typealias Token = SQLTokens.Token

    struct Reader {
        enum Target: Equatable { case table(Int), name(String) }

        struct Key {
            var columns: [String]
            var target: Target
            var parent: String
            var parentColumns: [String]?
            var names: Set<String>
        }

        struct Unique {
            var columns: [String] { didSet { key = Unique.key(columns) } }
            var names: Set<String>
            /// The columns folded and sorted, to compare sets.
            private(set) var key: [String]

            init(columns: [String], names: Set<String>) {
                self.columns = columns; self.names = names; key = Unique.key(columns)
            }

            static func key(_ columns: [String]) -> [String] { columns.map(fold).sorted() }
        }

        struct Building {
            var name: String
            var alive = true
            var columns: [DatabaseSchema.Column] = []
            var primaryKey: [String] = []
            var primaryNames: Set<String> = []
            var uniques: [Unique] = []
            var keys: [Key] = []
            var tooManyColumns = false

            init(name: String) { self.name = name }

            func column(_ name: String) -> Int? {
                if let exact = columns.firstIndex(where: { $0.name == name }) { return exact }
                let folded = fold(name)
                return columns.firstIndex { fold($0.name) == folded }
            }

            /// `name` among `list`, as unquoted names match.
            func has(_ list: [String], _ name: String) -> Bool { list.contains { fold($0) == fold(name) } }

            mutating func addColumn(_ column: DatabaseSchema.Column) {
                if let i = self.column(column.name) { columns[i] = column; return }
                guard columns.count < maxColumns else { tooManyColumns = true; return }
                columns.append(column)
            }

            mutating func addUnique(_ list: [String], names: Set<String>) {
                let key = Unique.key(list)
                if key == Unique.key(primaryKey) { return }
                if let i = uniques.firstIndex(where: { $0.key == key }) {
                    uniques[i].names.formUnion(names)
                    return
                }
                guard uniques.count < maxColumns else { return }
                uniques.append(Unique(columns: list, names: names))
            }
        }

        var tables: [Building] = []
        /// Table positions by folded name, appended to (a renamed or dropped table is checked when looked up).
        private var positions: [String: [Int]] = [:]
        /// Tables that have a key, unique key or index of a folded name.
        private var named: [String: [Int]] = [:]
        private var cascaded: Set<Int> = []
        /// Storage tables of virtual tables (`docs_data`), not drawn.
        private var storage: [String: String] = [:]
        private var storageCount: [String: Int] = [:]
        var views: [String] = []
        var virtuals: [String] = []
        var unread: [String] = []
        var other = 0

        func index(_ name: String) -> Int? {
            let key = fold(name)
            guard let found = positions[key] else { return nil }
            let live = found.filter { tables[$0].alive && fold(tables[$0].name) == key }
            return live.first { tables[$0].name == name } ?? live.last
        }

        mutating func register(_ names: Set<String>, table t: Int) {
            for name in names { named[fold(name), default: []].append(t) }
        }

        mutating func read(_ text: String, file: String? = nil) {
            for statement in SQLTokens.statements(text) {
                let place = file.map { "\($0) line \(statement.line)" } ?? "line \(statement.line)"
                if statement.tooLarge {
                    unread.append("a statement too large or nested too deep (\(place))")
                    continue
                }
                var c = Cursor(statement.tokens)
                if !apply(&c, place: place) { other += 1 }
            }
        }

        func schema() -> DatabaseSchema {
            let live = tables.indices.filter { tables[$0].alive }
            let lookup = DatabaseSchema.NameLookup(live.map { tables[$0].name })
            var out = DatabaseSchema()
            for t in live {
                let b = tables[t]
                var table = DatabaseSchema.Table(name: b.name, columns: b.columns, primaryKey: b.primaryKey,
                                                 uniques: b.uniques.map(\.columns))
                // A primary key's columns are never NULL in SQL.
                for i in table.columns.indices where b.has(b.primaryKey, table.columns[i].name) { table.columns[i].notNull = true }
                // Key columns by the column's own spelling.
                func real(_ list: [String]) -> [String] { list.map { name in b.column(name).map { b.columns[$0].name } ?? name } }
                table.primaryKey = real(table.primaryKey)
                table.uniques = table.uniques.map(real)
                for key in b.keys {
                    // The parent as it is now: a table renamed since keeps its key; a dropped one is found by its
                    // name again (SQLite and Prisma rebuild tables that way), or the key goes with it (CASCADE).
                    var parent = key.parent
                    switch key.target {
                    case .table(let p):
                        if tables[p].alive {
                            parent = tables[p].name
                        } else if let again = lookup.real(tables[p].name) {
                            parent = again
                        } else if cascaded.contains(p) {
                            continue
                        } else {
                            parent = tables[p].name
                        }
                    case .name(let n):
                        parent = lookup.real(n) ?? n
                    }
                    table.foreignKeys.append(.init(columns: real(key.columns), parent: parent, parentColumns: key.parentColumns))
                }
                if b.tooManyColumns { out.notRead.append("table \(b.name): the columns after the first \(maxColumns)") }
                out.tables.append(table)
            }
            out.notRead = unread + out.notRead + views.map { "view \($0)" } + virtuals.map { name in
                storageCount[name].map { "virtual table \(name) (and its \($0) storage \($0 == 1 ? "table" : "tables"))" } ?? "virtual table \(name)"
            }
            if other > 0 { out.notRead.append("\(other) other \(other == 1 ? "statement" : "statements")") }
            return out
        }

        /// false: a statement this reader does not use.
        mutating func apply(_ c: inout Cursor, place: String) -> Bool {
            if c.word("CREATE") {
                _ = c.word("OR") && c.word("REPLACE")
                while c.anyWord(["GLOBAL", "LOCAL", "TEMP", "TEMPORARY", "UNLOGGED"]) != nil {}
                if c.word("VIRTUAL") {
                    guard c.word("TABLE") else { return false }
                    _ = c.word("IF") && c.word("NOT") && c.word("EXISTS")
                    guard let name = c.qualifiedName() else { return false }
                    virtuals.append(name)
                    if c.word("USING"), let module = c.name() {
                        for suffix in SQLiteSchema.storageSuffixes(module: module.lowercased()) { storage[fold(name + suffix)] = name }
                    }
                    return true
                }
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
                if c.word("INDEX") {
                    // PostgreSQL: ALTER INDEX [IF EXISTS] name RENAME TO new.
                    _ = c.word("IF") && c.word("EXISTS")
                    guard let old = c.qualifiedName().map(lastPart), c.word("RENAME"), c.word("TO"), let new = c.name() else { return false }
                    renameConstraint(old, to: new, in: nil)
                    return true
                }
                guard c.word("TABLE") else { return false }
                _ = c.word("IF") && c.word("EXISTS")
                _ = c.word("ONLY")
                guard let name = c.qualifiedName(), let t = index(name) else { return false }
                _ = c.symbol("*")
                for action in c.rest().split(depthZeroOn: ",") {
                    var a = Cursor(action)
                    if !alter(t, &a) { other += 1 }
                }
                return true
            }
            if c.word("DROP") {
                if c.word("TABLE") {
                    _ = c.word("IF") && c.word("EXISTS")
                    let parts = c.rest()
                    let cascade = parts.contains { $0.is("CASCADE") }
                    for part in parts.split(depthZeroOn: ",") {
                        var p = Cursor(part)
                        if let name = p.qualifiedName(), let t = index(name) {
                            tables[t].alive = false
                            if cascade { cascaded.insert(t) }
                        }
                    }
                    return true
                }
                if c.word("INDEX") {
                    _ = c.word("CONCURRENTLY")
                    _ = c.word("IF") && c.word("EXISTS")
                    let parts = c.rest()
                    // MySQL: DROP INDEX name ON table.
                    if let on = parts.firstIndex(where: { $0.is("ON") }) {
                        var n = Cursor(Array(parts[..<on])), t = Cursor(Array(parts[(on + 1)...]))
                        if let name = n.qualifiedName(), let table = t.qualifiedName(), let at = index(table) {
                            dropConstraint(lastPart(name), in: at, keys: false)
                        }
                        return true
                    }
                    for part in parts.split(depthZeroOn: ",") {
                        var p = Cursor(part)
                        if let name = p.qualifiedName() { dropConstraint(lastPart(name), in: nil, keys: false) }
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
            let ifNotExists = c.word("IF") && c.word("NOT") && c.word("EXISTS")
            guard let name = c.qualifiedName() else { return false }
            if name.lowercased().hasPrefix("sqlite_") { return true }
            if let owner = storage[fold(name)] {
                storageCount[owner, default: 0] += 1
                return true
            }
            let existing = index(name)
            if ifNotExists, existing != nil { return true }
            guard c.symbol("(") else {
                unread.append("table \(name) (made from a query or another table, \(place))")
                return true
            }
            let inside = c.untilClose()
            // A table made again keeps its place, so keys that point at it still do.
            let t: Int
            if let existing {
                tables[existing] = Building(name: name)
                t = existing
            } else {
                tables.append(Building(name: name))
                t = tables.count - 1
                positions[fold(name), default: []].append(t)
            }
            for element in inside.split(depthZeroOn: ",") {
                var e = Cursor(element)
                if !constraint(&e, table: t) {
                    var e2 = Cursor(element)
                    if let column = columnDefinition(&e2, table: t) { tables[t].addColumn(column) }
                }
            }
            if c.word("INHERITS") { unread.append("table \(name): inherited columns (\(place))") }
            return true
        }

        /// PostgreSQL's name for an unnamed key, so `DROP CONSTRAINT users_pkey` finds it.
        func defaultName(_ t: Int, _ columns: [String], _ suffix: String) -> String {
            ([lastPart(tables[t].name)] + (suffix == "pkey" ? [] : columns) + [suffix]).joined(separator: "_")
        }

        mutating func addPrimary(_ columns: [String], name: String?, table t: Int) {
            tables[t].primaryKey = columns
            let names: Set<String> = [name ?? defaultName(t, columns, "pkey")]
            tables[t].primaryNames = names
            register(names, table: t)
        }

        mutating func addUnique(_ columns: [String], name: String?, table t: Int) {
            // Unnamed: PostgreSQL's name, and MySQL's (the first column's).
            let names: Set<String> = name.map { [$0] } ?? [defaultName(t, columns, "key"), columns[0]]
            tables[t].addUnique(columns, names: names)
            register(names, table: t)
        }

        mutating func addKey(_ columns: [String], parent: String, parentColumns: [String]?, name: String?, table t: Int) {
            let names: Set<String> = [name ?? defaultName(t, columns, "fkey")]
            let target: Target = index(parent).map { .table($0) } ?? .name(parent)
            tables[t].keys.append(Key(columns: columns, target: target, parent: parent, parentColumns: parentColumns, names: names))
            register(names, table: t)
        }

        /// A table constraint (or MySQL index line); false when the element is a column.
        mutating func constraint(_ c: inout Cursor, table t: Int) -> Bool {
            var name: String?
            if c.word("CONSTRAINT") { name = c.name() }
            if c.word("PRIMARY") {
                _ = c.word("KEY")
                while c.anyWord(["USING", "BTREE", "HASH", "CLUSTERED", "NONCLUSTERED"]) != nil {}
                if let columns = c.columnList() { addPrimary(columns, name: name, table: t) }
                return true
            }
            if c.word("UNIQUE") {
                _ = c.anyWord(["KEY", "INDEX"])
                if c.word("NULLS") { _ = c.word("NOT"); _ = c.word("DISTINCT") }
                if !c.peekSymbol("("), c.peekName { let own = c.name(); name = name ?? own }
                if let columns = c.columnList() { addUnique(columns, name: name, table: t) }
                return true
            }
            if c.word("FOREIGN") {
                _ = c.word("KEY")
                if !c.peekSymbol("("), c.peekName { let own = c.name(); name = name ?? own }
                guard let columns = c.columnList(), c.word("REFERENCES"), let parent = c.qualifiedName() else { return true }
                let parentColumns = c.peekSymbol("(") ? c.columnList() : nil
                addKey(columns, parent: parent, parentColumns: parentColumns, name: name, table: t)
                return true
            }
            if name != nil || c.anyWord(["CHECK", "EXCLUDE"]) != nil { return true }
            if c.peekWord("PERIOD"), c.peek(1)?.is("FOR") == true { return true }
            if c.peekWord("LIKE"), c.peek(1)?.isName == true, c.peek(2) == nil || c.peek(2)?.kind == .word {
                unread.append("table \(tables[t].name): columns copied with LIKE")
                return true
            }
            // MySQL `KEY name (columns)`, `INDEX …`, `FULLTEXT …`, `SPATIAL …`: not a column named key
            // (`key varchar(10)`), period or fulltext, told apart by what the parentheses hold.
            var probe = c
            if probe.anyWord(["KEY", "INDEX", "FULLTEXT", "SPATIAL"]) != nil {
                _ = probe.anyWord(["KEY", "INDEX"])
                if probe.peekName { _ = probe.name() }
                if probe.peekSymbol("("), probe.columnList() != nil { return true }
            }
            return false
        }

        static let columnStops: Set<String> = [
            "NOT", "NULL", "PRIMARY", "UNIQUE", "REFERENCES", "DEFAULT", "CHECK", "CONSTRAINT", "GENERATED", "COLLATE",
            "AUTO_INCREMENT", "AUTOINCREMENT", "COMMENT", "IDENTITY", "ON", "AS", "CHARSET", "STORED", "VIRTUAL", "KEY",
            "INVISIBLE", "VISIBLE", "SRID", "FIRST", "AFTER", "ENCODE", "COMPRESSION", "STORAGE",
        ]

        /// `name type [constraints]`, with inline `PRIMARY KEY`, `UNIQUE`, `NOT NULL` and `REFERENCES`.
        mutating func columnDefinition(_ c: inout Cursor, table t: Int) -> DatabaseSchema.Column? {
            guard let name = c.name() else { return nil }
            var typeTokens: [Token] = []
            var depth = 0
            while let token = c.peek {
                if depth == 0, token.kind == .word, Reader.columnStops.contains(token.text.uppercased()) { break }
                if depth == 0, token.is("CHARACTER"), c.peek(1)?.is("SET") == true { break }
                if token.kind == .symbol, token.text == "(" { depth += 1 }
                if token.kind == .symbol, token.text == ")" { depth -= 1 }
                typeTokens.append(token)
                c.advance()
            }
            var column = DatabaseSchema.Column(name: name, type: Cursor.render(typeTokens))
            var constraintName: String?
            while let token = c.peek {
                if token.kind == .symbol, token.text == "(" { _ = c.symbol("("); _ = c.untilClose(); continue }
                if c.word("CONSTRAINT") { constraintName = c.name(); continue }
                if c.word("NOT") { if c.word("NULL") { column.notNull = true }; continue }
                if c.word("PRIMARY") {
                    _ = c.word("KEY")
                    addPrimary([name], name: constraintName, table: t)
                    continue
                }
                if c.word("UNIQUE") {
                    _ = c.word("KEY")
                    addUnique([name], name: constraintName, table: t)
                    continue
                }
                if c.word("REFERENCES") {
                    if let parent = c.qualifiedName() {
                        let parentColumns = c.peekSymbol("(") ? c.columnList() : nil
                        addKey([name], parent: parent, parentColumns: parentColumns, name: constraintName, table: t)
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
            addUnique(columns, name: name, table: t)
            return true
        }

        /// One `ALTER TABLE` action; false when not used.
        mutating func alter(_ t: Int, _ c: inout Cursor) -> Bool {
            if c.word("ADD") {
                var probe = c
                if constraint(&probe, table: t) { return true }
                _ = c.word("COLUMN")
                _ = c.word("IF") && c.word("NOT") && c.word("EXISTS")
                guard let column = columnDefinition(&c, table: t) else { return false }
                tables[t].addColumn(column)
                return true
            }
            if c.word("DROP") {
                if c.word("CONSTRAINT") {
                    _ = c.word("IF") && c.word("EXISTS")
                    guard let name = c.name() else { return false }
                    dropConstraint(name, in: t, keys: true)
                    return true
                }
                if c.word("FOREIGN") {
                    _ = c.word("KEY")
                    guard let name = c.name() else { return false }
                    dropConstraint(name, in: t, keys: true, uniques: false)
                    return true
                }
                if c.anyWord(["INDEX", "KEY"]) != nil {
                    guard let name = c.name() else { return false }
                    dropConstraint(name, in: t, keys: false)
                    return true
                }
                if c.word("PRIMARY") {
                    tables[t].primaryKey = []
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
                if c.word("CONSTRAINT") || c.anyWord(["INDEX", "KEY"]) != nil {
                    guard let old = c.name(), c.word("TO"), let new = c.name() else { return false }
                    renameConstraint(old, to: new, in: t)
                    return true
                }
                _ = c.word("COLUMN")
                guard let from = c.name(), c.word("TO"), let to = c.name() else { return false }
                renameColumn(from, to: to, in: t)
                return true
            }
            if c.word("ALTER") {
                _ = c.word("COLUMN")
                guard let column = c.name(), let i = tables[t].column(column) else { return false }
                if c.word("SET") {
                    if c.word("NOT"), c.word("NULL") { tables[t].columns[i].notNull = true; return true }
                    if c.word("DATA"), c.word("TYPE") { tables[t].columns[i].type = typeText(&c); return true }
                    return false
                }
                if c.word("DROP") {
                    if c.word("NOT"), c.word("NULL") { tables[t].columns[i].notNull = false; return true }
                    return false
                }
                if c.word("TYPE") { tables[t].columns[i].type = typeText(&c); return true }
                return false
            }
            // MySQL: CHANGE [COLUMN] old new definition, MODIFY [COLUMN] definition.
            if c.word("CHANGE") {
                _ = c.word("COLUMN")
                guard let old = c.name(), tables[t].column(old) != nil else { return false }
                guard let column = columnDefinition(&c, table: t) else { return false }
                renameColumn(old, to: column.name, in: t)
                if let i = tables[t].column(column.name) { tables[t].columns[i] = column }
                return true
            }
            if c.word("MODIFY") {
                _ = c.word("COLUMN")
                guard let column = columnDefinition(&c, table: t), let i = tables[t].column(column.name) else { return false }
                tables[t].columns[i] = column
                return true
            }
            return false
        }

        func typeText(_ c: inout Cursor) -> String {
            var tokens: [Token] = []
            while let t = c.peek, !t.is("USING"), !t.is("COLLATE") { tokens.append(t); c.advance() }
            return Cursor.render(tokens)
        }

        mutating func renameTable(_ t: Int, to name: String) {
            tables[t].name = name
            positions[fold(name), default: []].append(t)
        }

        mutating func dropColumn(_ column: String, in t: Int) {
            guard let i = tables[t].column(column) else { return }
            let real = tables[t].columns[i].name
            let b = tables[t]
            tables[t].columns.remove(at: i)
            if b.has(b.primaryKey, real) { tables[t].primaryKey = [] }
            tables[t].uniques.removeAll { b.has($0.columns, real) }
            tables[t].keys.removeAll { b.has($0.columns, real) }
        }

        mutating func renameColumn(_ from: String, to: String, in t: Int) {
            guard let i = tables[t].column(from) else { return }
            let real = tables[t].columns[i].name
            func swap(_ list: [String]) -> [String] { list.map { fold($0) == fold(real) ? to : $0 } }
            tables[t].columns[i].name = to
            tables[t].primaryKey = swap(tables[t].primaryKey)
            for u in tables[t].uniques.indices { tables[t].uniques[u].columns = swap(tables[t].uniques[u].columns) }
            for k in tables[t].keys.indices { tables[t].keys[k].columns = swap(tables[t].keys[k].columns) }
        }

        /// Tables holding a constraint or index of this name: the given one, else any that registered it.
        func holders(_ name: String, in only: Int?) -> [Int] {
            if let only { return [only] }
            return Array(Set(named[fold(name)] ?? [])).filter { tables[$0].alive }.sorted()
        }

        /// A named key, unique key or index. `keys`: foreign keys and the primary key too (DROP CONSTRAINT), not only
        /// unique keys (DROP INDEX).
        mutating func dropConstraint(_ name: String, in only: Int?, keys: Bool, uniques: Bool = true) {
            let key = fold(name)
            for t in holders(name, in: only) {
                func matches(_ names: Set<String>) -> Bool { names.contains { fold($0) == key } }
                if uniques { tables[t].uniques.removeAll { matches($0.names) } }
                if keys {
                    tables[t].keys.removeAll { matches($0.names) }
                    if uniques, matches(tables[t].primaryNames) { tables[t].primaryKey = [] }
                }
            }
        }

        mutating func renameConstraint(_ old: String, to new: String, in only: Int?) {
            let key = fold(old)
            for t in holders(old, in: only) {
                func renamed(_ names: Set<String>) -> Set<String> {
                    names.contains { fold($0) == key } ? Set(names.filter { fold($0) != key }).union([new]) : names
                }
                for u in tables[t].uniques.indices { tables[t].uniques[u].names = renamed(tables[t].uniques[u].names) }
                for k in tables[t].keys.indices { tables[t].keys[k].names = renamed(tables[t].keys[k].names) }
                tables[t].primaryNames = renamed(tables[t].primaryNames)
                register([new], table: t)
            }
        }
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

        /// A name: a word, a quoted name, or (as SQLite takes, and writes for FTS storage tables) a string.
        mutating func name() -> String? {
            guard let t = peek, t.isName || t.kind == .string else { return nil }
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
            let first = i
            while let t = peek {
                i += 1
                if t.kind == .symbol, t.text == "(" { depth += 1 }
                if t.kind == .symbol, t.text == ")" {
                    depth -= 1
                    if depth == 0 { return Array(tokens[first..<(i - 1)]) }
                }
            }
            return Array(tokens[first..<i])
        }

        /// `(a, b DESC, c(10))`: column names only; nil when an element is an expression (`lower(email)`).
        mutating func columnList() -> [String]? {
            guard symbol("(") else { return nil }
            var columns: [String] = []
            for element in untilClose().split(depthZeroOn: ",") {
                guard let first = element.first, first.isName else { return nil }
                // After the name: a prefix length `(10)`, a sort order, a collation or an operator class.
                var k = 1
                while k < element.count {
                    let t = element[k]
                    if t.kind == .symbol {
                        guard t.text == "(", k + 2 < element.count, element[k + 1].kind == .number,
                              element[k + 2].kind == .symbol, element[k + 2].text == ")" else { return nil }
                        k += 3
                        continue
                    }
                    k += 1
                }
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

/// Names as unquoted SQL names match: without regard to ASCII case.
private func fold(_ name: String) -> String { DatabaseSchema.asciiFolded(name) }

private func lastPart(_ name: String) -> String { name.split(separator: ".").last.map(String.init) ?? name }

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
