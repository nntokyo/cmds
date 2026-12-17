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
        reader.read(text, mysql: SQLTokens.hints(text).isMySQL)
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
        // All read first: the dialect is told once for the folder, as one small migration rarely shows it.
        var texts: [(name: String, text: String)] = []
        var total = 0
        var hints = SQLTokens.Hints()
        for file in files {
            switch readText(file, limit: maxBytes - total) {
            case .failure(let failure): return .failure(failure)
            case .success(let read):
                total += read.bytes
                let text = upPart(read.text)
                hints.add(SQLTokens.hints(text))
                texts.append(((file as NSString).lastPathComponent, text))
            }
        }
        var reader = Reader()
        for file in texts { reader.read(file.text, file: file.name, mysql: hints.isMySQL) }
        var schema = reader.schema()
        schema.comment = "built from \(files.count) migration \(files.count == 1 ? "file" : "files"); a full schema dump is the exact source"
        return .success(schema)
    }

    /// A regular file's text, a symbolic link followed. Refused: other kinds (a pipe would wait for ever, a device never
    /// ends), more than `limit` bytes (checked before reading, and while reading should the file grow), NUL bytes.
    public static func readText(_ path: String, limit: Int = maxBytes, tooLarge message: String = "the migrations are larger than 20 MB")
        -> Result<(text: String, bytes: Int), ERText.Failure> {
        let name = (path as NSString).lastPathComponent
        let tooLarge = ERText.Failure(message)
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: real),
              attributes[.type] as? FileAttributeType == .typeRegular else {
            return .failure(.init("\(name) is not a regular file"))
        }
        guard ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= limit else { return .failure(tooLarge) }
        guard let handle = FileHandle(forReadingAtPath: real) else { return .failure(.init("cannot read \(name)")) }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: limit + 1)) ?? Data()
        guard data.count <= limit else { return .failure(tooLarge) }
        guard !data.contains(0) else { return .failure(.init("\(name) is not a text file")) }
        return .success((String(decoding: data, as: UTF8.self), data.count))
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
            /// Folded, as are all key names here.
            var names: Set<String>
        }

        struct Unique {
            var columns: [String] { didSet { key = Unique.key(columns) } }
            var names: Set<String>
            /// MySQL's name for an unnamed unique key (its first column), honoured only where one table is meant
            /// (`ALTER TABLE t DROP INDEX`, `DROP INDEX … ON t`): elsewhere it would match other tables' indexes.
            var alias: String?
            /// The columns folded and sorted, to compare sets.
            private(set) var key: [String]

            init(columns: [String], names: Set<String>, alias: String?) {
                self.columns = columns; self.names = names; self.alias = alias; key = Unique.key(columns)
            }

            static func key(_ columns: [String]) -> [String] { columns.map(fold).sorted() }
        }

        struct Building {
            var name: String
            var alive = true
            /// Columns in order; a dropped one leaves nil, so positions in the dictionaries stay right.
            private(set) var slots: [DatabaseSchema.Column?] = []
            private var exact: [String: Int] = [:]
            private var folded: [String: Int] = [:]
            private(set) var columnCount = 0
            var primaryKey: [String] = []
            var primaryNames: Set<String> = []
            private(set) var uniques: [Unique] = []
            private var uniqueAt: [[String]: Int] = [:]
            /// Unique keys by each folded column they hold.
            private var uniquesOf: [String: [Int]] = [:]
            var keys: [Key] = []
            var unnamedKeys = 0
            var tooManyColumns = false

            init(name: String) { self.name = name }

            var columns: [DatabaseSchema.Column] { slots.compactMap { $0 } }

            func column(_ name: String) -> Int? { exact[name] ?? folded[fold(name)] }
            func columnName(_ name: String) -> String? { column(name).flatMap { slots[$0]?.name } }

            /// `name` among `list`, as unquoted names match.
            func has(_ list: [String], _ name: String) -> Bool {
                let key = fold(name)
                return list.contains { fold($0) == key }
            }

            private mutating func indexColumn(_ name: String, _ i: Int) {
                if exact[name] == nil { exact[name] = i }
                let key = fold(name)
                if folded[key] == nil { folded[key] = i }
            }

            private mutating func unindexColumn(_ name: String, _ i: Int) {
                if exact[name] == i { exact[name] = nil }
                let key = fold(name)
                if folded[key] == i { folded[key] = nil }
            }

            mutating func modifyColumn(_ i: Int, _ change: (inout DatabaseSchema.Column) -> Void) {
                guard var column = slots[i] else { return }
                let old = column.name
                change(&column)
                slots[i] = column
                if column.name != old { unindexColumn(old, i); indexColumn(column.name, i) }
            }

            /// `exact`: in `CREATE TABLE`, where `"Email"` and `email` are two columns (a true duplicate is an error).
            mutating func addColumn(_ column: DatabaseSchema.Column, exact only: Bool = false) {
                if let i = only ? exact[column.name] : self.column(column.name) { modifyColumn(i) { $0 = column }; return }
                guard columnCount < maxColumns else { tooManyColumns = true; return }
                slots.append(column)
                indexColumn(column.name, slots.count - 1)
                columnCount += 1
            }

            mutating func removeColumn(_ i: Int) {
                guard let column = slots[i] else { return }
                slots[i] = nil
                unindexColumn(column.name, i)
                columnCount -= 1
            }

            mutating func addUnique(_ list: [String], names: Set<String>, alias: String?) {
                let key = Unique.key(list)
                if key == Unique.key(primaryKey) { return }
                if let i = uniqueAt[key] {
                    uniques[i].names.formUnion(names)
                    if uniques[i].alias == nil { uniques[i].alias = alias }
                    return
                }
                guard uniques.count < maxColumns else { return }
                uniques.append(Unique(columns: list, names: names, alias: alias))
                uniqueAt[key] = uniques.count - 1
                for column in Set(key) { uniquesOf[column, default: []].append(uniques.count - 1) }
            }

            mutating func changeUniques(_ change: (inout [Unique]) -> Void) {
                change(&uniques)
                uniqueAt = [:]
                uniquesOf = [:]
                for (i, u) in uniques.enumerated() {
                    if uniqueAt[u.key] == nil { uniqueAt[u.key] = i }
                    for column in Set(u.key) { uniquesOf[column, default: []].append(i) }
                }
            }

            /// A column renamed in the unique keys that hold it, their index kept in step.
            mutating func renameInUniques(_ key: String, to newKey: String, _ swap: ([String]) -> [String]) {
                guard key != newKey, let holding = uniquesOf.removeValue(forKey: key) else {
                    for u in uniquesOf[key] ?? [] { uniques[u].columns = swap(uniques[u].columns) }
                    return
                }
                for u in holding {
                    let old = uniques[u].key
                    uniques[u].columns = swap(uniques[u].columns)
                    if uniqueAt[old] == u { uniqueAt[old] = nil }
                    if uniqueAt[uniques[u].key] == nil { uniqueAt[uniques[u].key] = u }
                }
                uniquesOf[newKey, default: []].append(contentsOf: holding)
            }

            func uniquesHold(_ key: String) -> Bool { uniquesOf[key]?.isEmpty == false }

            /// Every key name the table holds.
            var keyNames: Set<String> {
                var all = primaryNames
                for u in uniques { all.formUnion(u.names) }
                for k in keys { all.formUnion(k.names) }
                return all
            }
        }

        var tables: [Building] = []
        /// Live table positions by folded name.
        private var positions: [String: [Int]] = [:]
        /// Tables that have a key, unique key or index of a folded name (checked when used).
        private var named: [String: Set<Int>] = [:]
        /// Tables holding keys to a parent not made yet, by its folded name: pointed at it once it is.
        private var waiting: [String: Set<Int>] = [:]
        private var cascaded: Set<Int> = []
        /// Storage tables of virtual tables (`docs_data`), not drawn.
        private var storage: [String: String] = [:]
        private var storageCount: [String: Int] = [:]
        var views: [String] = []
        var virtuals: [String] = []
        var unread: [String] = []
        var other = 0
        /// The text being read is MySQL's.
        var mysql = false

        func index(_ name: String) -> Int? {
            let key = fold(name)
            guard let found = positions[key] else { return nil }
            let live = found.filter { tables[$0].alive }
            return live.first { tables[$0].name == name } ?? live.last
        }

        mutating func register(_ names: Set<String>, table t: Int) {
            for name in names { named[name, default: []].insert(t) }
        }

        /// A new or renamed table at `t`: its name is listed, and keys waiting for it point at it.
        mutating func list(_ t: Int) {
            let key = fold(tables[t].name)
            positions[key, default: []].append(t)
            for holder in waiting.removeValue(forKey: key) ?? [] {
                for k in tables[holder].keys.indices {
                    if case .name(let n) = tables[holder].keys[k].target, fold(n) == key { tables[holder].keys[k].target = .table(t) }
                }
            }
        }

        mutating func unlist(_ t: Int) {
            let key = fold(tables[t].name)
            positions[key]?.removeAll { $0 == t }
            if positions[key]?.isEmpty == true { positions[key] = nil }
        }

        mutating func read(_ text: String, file: String? = nil, mysql: Bool) {
            self.mysql = mysql
            for statement in SQLTokens.statements(text, mysql: mysql) {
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
                func real(_ list: [String]) -> [String] { list.map { b.columnName($0) ?? $0 } }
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
                        } else if cascaded.contains(p) {
                            continue
                        } else if let again = lookup.real(tables[p].name) {
                            parent = again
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
                            unlist(t)
                            for key in tables[t].keyNames { named[key]?.remove(t) }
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
                list(t)
            }
            for element in inside.split(depthZeroOn: ",") {
                var e = Cursor(element)
                if !constraint(&e, table: t) {
                    var e2 = Cursor(element)
                    if let column = columnDefinition(&e2, table: t) { tables[t].addColumn(column, exact: true) }
                }
            }
            if c.word("INHERITS") { unread.append("table \(name): inherited columns (\(place))") }
            return true
        }

        /// PostgreSQL's name for an unnamed key, so `DROP CONSTRAINT users_pkey` finds it (folded).
        func defaultName(_ t: Int, _ columns: [String], _ suffix: String) -> String {
            fold(([lastPart(tables[t].name)] + (suffix == "pkey" ? [] : columns) + [suffix]).joined(separator: "_"))
        }

        mutating func addPrimary(_ columns: [String], name: String?, table t: Int) {
            tables[t].primaryKey = columns
            let names: Set<String> = [name.map(fold) ?? defaultName(t, columns, "pkey")]
            tables[t].primaryNames = names
            register(names, table: t)
        }

        mutating func addUnique(_ columns: [String], name: String?, table t: Int) {
            // Unnamed: PostgreSQL's name, and MySQL's (the first column's) as an alias.
            let names: Set<String> = [name.map(fold) ?? defaultName(t, columns, "key")]
            tables[t].addUnique(columns, names: names, alias: name == nil ? fold(columns[0]) : nil)
            register(names, table: t)
        }

        mutating func addKey(_ columns: [String], parent: String, parentColumns: [String]?, name: String?, table t: Int) {
            var names: Set<String>
            if let name {
                names = [fold(name)]
            } else {
                // PostgreSQL's name and MySQL's (`orders_ibfk_1`, numbered in the table).
                tables[t].unnamedKeys += 1
                names = [defaultName(t, columns, "fkey"), fold("\(lastPart(tables[t].name))_ibfk_\(tables[t].unnamedKeys)")]
            }
            let target: Target
            if let p = index(parent) {
                target = .table(p)
            } else {
                target = .name(parent)
                waiting[fold(parent), default: []].insert(t)
            }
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
            // In MySQL these words are reserved, so they always start an index line.
            if mysql, c.peekWord("KEY") || c.peekWord("INDEX") || c.peekWord("FULLTEXT") || c.peekWord("SPATIAL") { return true }
            var probe = c
            if probe.anyWord(["KEY", "INDEX", "FULLTEXT", "SPATIAL"]) != nil {
                _ = probe.anyWord(["KEY", "INDEX"])
                if probe.peekName {
                    // `key varchar(255)`, `spatial geometry(Point)`: a column whose type takes an argument.
                    if let t = probe.peek, t.kind == .word, Reader.typeWords.contains(t.text.lowercased()) { return false }
                    _ = probe.name()
                }
                if probe.peekSymbol("("), probe.columnList() != nil { return true }
            }
            return false
        }

        static let typeWords: Set<String> = [
            "bit", "tinyint", "smallint", "mediumint", "int", "integer", "bigint", "decimal", "dec", "numeric", "float",
            "double", "real", "char", "varchar", "nchar", "nvarchar", "character", "binary", "varbinary", "text",
            "blob", "enum", "set", "time", "timestamp", "datetime", "datetime2", "year", "interval", "geometry",
            "geography", "point", "linestring", "polygon", "multipoint", "multilinestring", "multipolygon",
            "geometrycollection", "vector", "bpchar", "varbit", "timestamptz", "timetz", "string",
        ]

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
                    if c.word("NOT"), c.word("NULL") { tables[t].modifyColumn(i) { $0.notNull = true }; return true }
                    if c.word("DATA"), c.word("TYPE") { let type = typeText(&c); tables[t].modifyColumn(i) { $0.type = type }; return true }
                    return false
                }
                if c.word("DROP") {
                    if c.word("NOT"), c.word("NULL") { tables[t].modifyColumn(i) { $0.notNull = false }; return true }
                    return false
                }
                if c.word("TYPE") { let type = typeText(&c); tables[t].modifyColumn(i) { $0.type = type }; return true }
                return false
            }
            // MySQL: CHANGE [COLUMN] old new definition, MODIFY [COLUMN] definition.
            if c.word("CHANGE") {
                _ = c.word("COLUMN")
                guard let old = c.name(), tables[t].column(old) != nil else { return false }
                guard let column = columnDefinition(&c, table: t) else { return false }
                renameColumn(old, to: column.name, in: t)
                if let i = tables[t].column(column.name) { tables[t].modifyColumn(i) { $0 = column } }
                return true
            }
            if c.word("MODIFY") {
                _ = c.word("COLUMN")
                guard let column = columnDefinition(&c, table: t), let i = tables[t].column(column.name) else { return false }
                tables[t].modifyColumn(i) { $0 = column }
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
            // MySQL renames its own foreign key names with the table (`c_ibfk_1` to `d_ibfk_1`).
            let old = fold(lastPart(tables[t].name)) + "_ibfk_", new = fold(lastPart(name)) + "_ibfk_"
            for k in tables[t].keys.indices {
                for n in tables[t].keys[k].names where n.hasPrefix(old) {
                    let renamed = new + n.dropFirst(old.count)
                    tables[t].keys[k].names.remove(n)
                    tables[t].keys[k].names.insert(renamed)
                    register([renamed], table: t)
                }
            }
            unlist(t)
            tables[t].name = name
            list(t)
        }

        mutating func dropColumn(_ column: String, in t: Int) {
            guard let i = tables[t].column(column), let real = tables[t].slots[i]?.name else { return }
            // No copy of the table is kept: changing it while one is held would copy all its columns.
            let key = fold(real)
            func holds(_ list: [String]) -> Bool { list.contains { fold($0) == key } }
            tables[t].removeColumn(i)
            if holds(tables[t].primaryKey) { tables[t].primaryKey = [] }
            if tables[t].uniquesHold(key) { tables[t].changeUniques { $0.removeAll { $0.key.contains(key) } } }
            if tables[t].keys.contains(where: { holds($0.columns) }) { tables[t].keys.removeAll { holds($0.columns) } }
        }

        mutating func renameColumn(_ from: String, to: String, in t: Int) {
            guard let i = tables[t].column(from), let real = tables[t].slots[i]?.name else { return }
            let key = fold(real)
            func swap(_ list: [String]) -> [String] { list.map { fold($0) == key ? to : $0 } }
            tables[t].modifyColumn(i) { $0.name = to }
            tables[t].primaryKey = swap(tables[t].primaryKey)
            // MySQL keeps an index's name when its column is renamed, so the alias stays.
            tables[t].renameInUniques(key, to: fold(to), swap)
            for k in tables[t].keys.indices { tables[t].keys[k].columns = swap(tables[t].keys[k].columns) }
        }

        /// Tables holding a constraint or index of this name: the given one, else any live one that registered it.
        func holders(_ key: String, in only: Int?) -> [Int] {
            if let only { return [only] }
            return (named[key] ?? []).filter { tables[$0].alive }.sorted()
        }

        /// A named key, unique key or index. `keys`: foreign keys and the primary key too (DROP CONSTRAINT), not only
        /// unique keys (DROP INDEX).
        mutating func dropConstraint(_ name: String, in only: Int?, keys: Bool, uniques: Bool = true) {
            let key = fold(name)
            for t in holders(key, in: only) {
                if uniques {
                    let hit = { (u: Unique) in u.names.contains(key) || (only != nil && u.alias == key) }
                    if tables[t].uniques.contains(where: hit) { tables[t].changeUniques { $0.removeAll(where: hit) } }
                }
                if keys {
                    tables[t].keys.removeAll { $0.names.contains(key) }
                    if uniques, tables[t].primaryNames.contains(key) { tables[t].primaryKey = [] }
                }
            }
        }

        mutating func renameConstraint(_ old: String, to new: String, in only: Int?) {
            let key = fold(old), newKey = fold(new)
            for t in holders(key, in: only) {
                func renamed(_ names: Set<String>) -> Set<String> {
                    names.contains(key) ? names.subtracting([key]).union([newKey]) : names
                }
                if tables[t].uniques.contains(where: { $0.names.contains(key) || (only != nil && $0.alias == key) }) {
                    tables[t].changeUniques { uniques in
                        for u in uniques.indices {
                            if only != nil, uniques[u].alias == key { uniques[u].alias = nil; uniques[u].names.insert(newKey) }
                            uniques[u].names = renamed(uniques[u].names)
                        }
                    }
                }
                for k in tables[t].keys.indices { tables[t].keys[k].names = renamed(tables[t].keys[k].names) }
                tables[t].primaryNames = renamed(tables[t].primaryNames)
                register([newKey], table: t)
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
