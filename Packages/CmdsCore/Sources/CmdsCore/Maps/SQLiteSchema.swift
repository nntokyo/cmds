import Foundation
import SQLite3

/// Reads the schema of a SQLite file that is not trusted, for `cmds er` (#855, maps-detail.md Phase 2): opened
/// read-only and immutable (no lock, no journal, nothing written), hardened before any read, and only the schema is
/// read, never a row. Virtual tables and views are listed by name, because reading their columns would run a module
/// or compile the view.
public enum SQLiteSchema {
    public struct Failure: Error, Equatable, CustomStringConvertible, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
    }

    public static let maxTables = 1_000
    public static let maxSchemaBytes = 64 << 20
    /// Tables, views and virtual tables listed at most.
    public static let maxObjects = 4 * maxTables

    /// The first 16 bytes of a SQLite file.
    public static func isSQLite(_ head: Data) -> Bool {
        head.count >= 16 && head.prefix(16) == Data("SQLite format 3\0".utf8)
    }

    public static func read(path: String) -> Result<DatabaseSchema, Failure> {
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return .failure(Failure("not a regular file: \(path)"))
        }
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        components.queryItems = [URLQueryItem(name: "mode", value: "ro"), URLQueryItem(name: "immutable", value: "1")]
        guard let uri = components.string else { return .failure(Failure("cannot open \(path)")) }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(handle)
            return .failure(Failure("\(path): \(message)"))
        }
        defer { sqlite3_close(db) }

        // Hardening before any read. SQLITE_DBCONFIG_DEFENSIVE cannot be set from Swift (sqlite3_db_config is a C
        // variadic function); what it blocks are writes, which a read-only, immutable, query-only connection cannot
        // make. Functions in the file's schema run only when SQLite marks them harmless (trusted_schema off).
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(maxSchemaBytes))
        sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, Int32(maxSchemaBytes))
        sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 200)
        sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
        for pragma in ["PRAGMA trusted_schema = OFF", "PRAGMA query_only = 1", "PRAGMA mmap_size = 0", "PRAGMA cell_size_check = ON"] {
            guard sqlite3_exec(db, pragma, nil, nil, nil) == SQLITE_OK else {
                return .failure(Failure("\(path): \(String(cString: sqlite3_errmsg(db)))"))
            }
        }

        func rows(_ sql: String, _ parameter: String? = nil, _ row: (OpaquePointer) -> Void) -> String? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                return String(cString: sqlite3_errmsg(db))
            }
            defer { sqlite3_finalize(statement) }
            if let parameter {
                // SQLITE_TRANSIENT: SQLite copies the text.
                sqlite3_bind_text(statement, 1, parameter, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: row(statement)
                case SQLITE_DONE: return nil
                default: return String(cString: sqlite3_errmsg(db))
                }
            }
        }

        var schema = DatabaseSchema()
        if FileManager.default.fileExists(atPath: url.path + "-wal") {
            schema.warnings.append("a -wal file is next to the database: changes not yet written into the file may be missing")
        }

        // SQLite has parsed the whole schema by the first statement, so this bounds what cmds goes through, not what
        // SQLite loads (each stored statement is bounded by SQLITE_LIMIT_SQL_LENGTH above).
        var size: Int64 = 0
        if let error = rows("SELECT total(length(CAST(sql AS BLOB))) FROM sqlite_schema", nil, { size = Int64(sqlite3_column_double($0, 0)) }) {
            return .failure(Failure("\(path): \(error)"))
        }
        guard size <= Int64(maxSchemaBytes) else { return .failure(Failure("\(path): the schema is larger than 64 MB")) }

        var objects: [(type: String, name: String, sql: String)] = []
        let listed = rows("SELECT type, name, sql FROM sqlite_schema WHERE type IN ('table', 'view') ORDER BY rowid LIMIT \(maxObjects + 1)") { s in
            guard let type = string(s, 0), let name = string(s, 1) else { return }
            objects.append((type, name, string(s, 2) ?? ""))
        }
        if let listed { return .failure(Failure("\(path): \(listed)")) }
        let tooMany = objects.count > maxObjects
        if tooMany { objects.removeLast() }

        // A virtual table keeps its data in ordinary tables named after it with a suffix its module fixes
        // (`docs_data`, `docs_content` for FTS5; `places_node` for R-Tree). They are its storage, not the schema, so
        // they are counted with it. Other tables that only start with its name are ordinary tables.
        var owners: [String: String] = [:]
        for object in objects where object.type == "table" && leadingStatement(object.sql).hasPrefix("CREATE VIRTUAL TABLE") {
            for suffix in storageSuffixes(module: module(object.sql)) { owners[object.name + suffix] = object.name }
        }
        var storage: [String: Int] = [:]
        var tables = 0, skipped = 0
        for object in objects {
            if object.name.hasPrefix("sqlite_") { continue }
            if object.type == "table", let owner = owners[object.name] {
                storage[owner, default: 0] += 1
                continue
            }
            if object.type == "view" {
                schema.notRead.append("view \(object.name)")
                continue
            }
            let statement = leadingStatement(object.sql)
            if statement.hasPrefix("CREATE VIRTUAL TABLE") {
                schema.notRead.append("virtual table \(object.name)")
                continue
            }
            guard statement.hasPrefix("CREATE TABLE") || statement.hasPrefix("CREATE TEMP") else {
                schema.notRead.append("table \(object.name)")
                continue
            }
            tables += 1
            guard tables <= maxTables else {
                skipped += 1
                continue
            }
            switch table(object.name, rows: rows) {
            case .success(let read): schema.tables.append(read)
            case .failure(let failure): schema.notRead.append("table \(object.name) (\(failure.message))")
            }
        }
        schema.notRead = schema.notRead.map { item in
            guard item.hasPrefix("virtual table "), let count = storage[String(item.dropFirst(14))] else { return item }
            return item + " (and its \(count) storage \(count == 1 ? "table" : "tables"))"
        }
        // The limits first, so the comment's cut never hides them.
        var limits: [String] = []
        if tooMany { limits.append("the objects after the first \(maxObjects) (cmds lists up to \(maxObjects))") }
        if skipped > 0 { limits.append("\(skipped) more tables (cmds reads up to \(maxTables))") }
        schema.notRead = limits + schema.notRead

        // SQLite matches table names without regard to ASCII case, and a key names its parent as the REFERENCES
        // clause wrote it: the parent is the table's real name.
        let lookup = DatabaseSchema.NameLookup(schema.tables.map(\.name))
        for t in schema.tables.indices {
            for k in schema.tables[t].foreignKeys.indices {
                if let name = lookup.real(schema.tables[t].foreignKeys[k].parent) { schema.tables[t].foreignKeys[k].parent = name }
            }
        }
        return .success(schema)
    }

    private typealias Rows = (String, String?, (OpaquePointer) -> Void) -> String?

    private static func string(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    private static func table(_ name: String, rows: Rows) -> Result<DatabaseSchema.Table, Failure> {
        var table = DatabaseSchema.Table(name: name)
        var keyOrder: [(Int, String)] = []
        if let error = rows("SELECT name, type, \"notnull\", pk FROM pragma_table_xinfo(?)", name, { s in
            guard let column = string(s, 0) else { return }
            let type = string(s, 1) ?? ""
            let pk = Int(sqlite3_column_int64(s, 3))
            table.columns.append(.init(name: column, type: type, notNull: sqlite3_column_int64(s, 2) != 0))
            if pk > 0 { keyOrder.append((pk, column)) }
        }) { return .failure(Failure(error)) }
        table.primaryKey = keyOrder.sorted { $0.0 < $1.0 }.map(\.1)
        // An INTEGER PRIMARY KEY is the row id, which is never NULL.
        if table.primaryKey.count == 1, let i = table.columns.firstIndex(where: { $0.name == table.primaryKey[0] }),
           table.columns[i].type.uppercased() == "INTEGER" {
            table.columns[i].notNull = true
        }

        var indexes: [String] = []
        if let error = rows("SELECT name FROM pragma_index_list(?) WHERE \"unique\" = 1 AND partial = 0 AND origin IN ('u', 'pk', 'c')", name, { s in
            if let index = string(s, 0) { indexes.append(index) }
        }) { return .failure(Failure(error)) }
        for index in indexes {
            var columns: [String] = []
            var expression = false
            if let error = rows("SELECT name FROM pragma_index_info(?) ORDER BY seqno", index, { s in
                if let column = string(s, 0) { columns.append(column) } else { expression = true }
            }) { return .failure(Failure(error)) }
            if expression || columns.isEmpty || Set(columns) == Set(table.primaryKey) { continue }
            if !table.uniques.contains(where: { Set($0) == Set(columns) }) { table.uniques.append(columns) }
        }

        var keys: [Int: DatabaseSchema.ForeignKey] = [:]
        var order: [Int] = []
        var anyParentDefault = [Int: Bool]()
        if let error = rows("SELECT id, \"table\", \"from\", \"to\" FROM pragma_foreign_key_list(?) ORDER BY id, seq", name, { s in
            let id = Int(sqlite3_column_int64(s, 0))
            guard let parent = string(s, 1), let from = string(s, 2) else { return }
            let to = string(s, 3)
            if keys[id] == nil {
                keys[id] = .init(columns: [], parent: parent, parentColumns: [])
                order.append(id)
            }
            keys[id]!.columns.append(from)
            if let to { keys[id]!.parentColumns!.append(to) } else { anyParentDefault[id] = true }
        }) { return .failure(Failure(error)) }
        table.foreignKeys = order.compactMap { id in
            guard var key = keys[id] else { return nil }
            // A NULL `to` means the parent's primary key.
            if anyParentDefault[id] == true { key.parentColumns = nil }
            return key
        }
        return .success(table)
    }

    /// The module a `CREATE VIRTUAL TABLE … USING module(…)` names, lower-cased.
    static func module(_ sql: String) -> String {
        guard let range = sql.range(of: #"\bUSING\s+([A-Za-z0-9_]+)"#, options: [.regularExpression, .caseInsensitive]) else { return "" }
        return sql[range].split(whereSeparator: { $0.isWhitespace }).last.map { $0.lowercased() } ?? ""
    }

    /// The storage tables SQLite's own modules make for a virtual table, by suffix.
    static func storageSuffixes(module: String) -> [String] {
        switch module {
        case "fts5": return ["_data", "_idx", "_content", "_docsize", "_config"]
        case "fts3", "fts4": return ["_content", "_segments", "_segdir", "_docsize", "_stat"]
        case "rtree", "rtree_i32", "geopoly": return ["_node", "_rowid", "_parent"]
        default: return []
        }
    }

    /// The statement's first words, upper-cased, after leading spaces and comments, with runs of spaces as one.
    static func leadingStatement(_ sql: String) -> String {
        var rest = Substring(sql)
        while true {
            rest = rest.drop { $0.isWhitespace }
            if rest.hasPrefix("--") {
                rest = rest.drop { $0 != "\n" }
            } else if rest.hasPrefix("/*") {
                guard let end = rest.range(of: "*/") else { return "" }
                rest = rest[end.upperBound...]
            } else {
                break
            }
        }
        let words = rest.prefix(64).uppercased().split(whereSeparator: { $0.isWhitespace || $0 == "(" }).prefix(3)
        return words.joined(separator: " ")
    }
}
