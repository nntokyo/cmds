import Foundation

/// A database schema read from a file for `cmds er` (#855, maps-detail.md Phase 2): tables, columns and keys. No rows.
public struct DatabaseSchema: Equatable, Sendable {
    public struct Column: Equatable, Sendable {
        public var name: String
        public var type: String
        public var notNull: Bool

        public init(name: String, type: String, notNull: Bool = false) {
            self.name = name; self.type = type; self.notNull = notNull
        }
    }

    public struct ForeignKey: Equatable, Sendable {
        /// The child's columns, in key order.
        public var columns: [String]
        public var parent: String
        /// nil: the parent's primary key.
        public var parentColumns: [String]?

        public init(columns: [String], parent: String, parentColumns: [String]? = nil) {
            self.columns = columns; self.parent = parent; self.parentColumns = parentColumns
        }
    }

    public struct Table: Equatable, Sendable {
        public var name: String
        public var columns: [Column]
        public var primaryKey: [String]
        /// Unique keys other than the primary key (each a set of columns).
        public var uniques: [[String]]
        public var foreignKeys: [ForeignKey]

        public init(name: String, columns: [Column] = [], primaryKey: [String] = [], uniques: [[String]] = [],
                    foreignKeys: [ForeignKey] = []) {
            self.name = name; self.columns = columns; self.primaryKey = primaryKey; self.uniques = uniques
            self.foreignKeys = foreignKeys
        }
    }

    public var tables: [Table]
    /// What is listed by name only or could not be read ("view recent_orders"), for the diagram's closing comment.
    public var notRead: [String]
    /// Notes for the person running the command (printed to stderr, never into the diagram).
    public var warnings: [String]

    /// A note written as a comment line at the top of the diagram ("built from migrations").
    public var comment: String?

    public init(tables: [Table] = [], notRead: [String] = [], warnings: [String] = []) {
        self.tables = tables; self.notRead = notRead; self.warnings = warnings
    }

    /// Only the named tables (and the keys between them); a failure when a name is not a table here.
    public func only(_ names: [String]) -> Result<DatabaseSchema, ERText.Failure> {
        var wanted: Set<String> = []
        for name in names {
            guard let real = realName(name) else { return .failure(ERText.Failure("no table named “\(name)”")) }
            wanted.insert(real)
        }
        var copy = self
        copy.tables = tables.filter { wanted.contains($0.name) }.map { table in
            var table = table
            table.foreignKeys = table.foreignKeys.filter { wanted.contains($0.parent) }
            return table
        }
        return .success(copy)
    }

    /// A table's real name as SQLite matches names: the exact name, else the one equal without regard to ASCII case
    /// (SQLite folds only A–Z, so `Ä` and `ä` are two tables).
    public func realName(_ name: String) -> String? {
        NameLookup(tables.map(\.name)).real(name)
    }

    /// Real table names by name, as `realName` finds them, in constant time.
    struct NameLookup {
        private var exact: Set<String> = []
        private var folded: [String: String] = [:]

        init(_ names: [String]) {
            for name in names {
                exact.insert(name)
                let key = DatabaseSchema.asciiFolded(name)
                if folded[key] == nil { folded[key] = name }
            }
        }

        func real(_ name: String) -> String? { exact.contains(name) ? name : folded[DatabaseSchema.asciiFolded(name)] }
    }

    static func asciiFolded(_ name: String) -> String {
        guard name.unicodeScalars.contains(where: { ("A"..."Z").contains($0) }) else { return name }
        return String(String.UnicodeScalarView(name.unicodeScalars.map { ("A"..."Z").contains($0) ? Unicode.Scalar($0.value + 32)! : $0 }))
    }

    /// Only the key columns: primary, unique and foreign-key columns.
    public func keysOnly() -> DatabaseSchema {
        var copy = self
        copy.tables = tables.map { table in
            var keys = Set(table.primaryKey)
            for unique in table.uniques { keys.formUnion(unique) }
            for key in table.foreignKeys { keys.formUnion(key.columns) }
            var table = table
            table.columns = table.columns.filter { keys.contains($0.name) }
            return table
        }
        return copy
    }
}
