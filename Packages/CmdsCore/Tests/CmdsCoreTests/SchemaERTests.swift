import Foundation
import SQLite3
import XCTest
@testable import CmdsCore

/// `cmds er` (#855): the erDiagram writer, the SQLite reader and the marker blocks.
final class ERTextTests: XCTestCase {
    private typealias T = DatabaseSchema.Table
    private typealias C = DatabaseSchema.Column

    private func lines(_ schema: DatabaseSchema, file: StaticString = #filePath, line: UInt = #line) -> [String] {
        switch ERText.write(schema) {
        case .failure(let failure):
            XCTFail("\(failure)", file: file, line: line)
            return []
        case .success(let output): return output.lines
        }
    }

    private func diagram(_ lines: [String]) -> ERDiagram? {
        guard let prepared = MermaidMap.prepare(Array(lines.dropFirst().dropLast()), firstLine: 2) else { return nil }
        return try? ERDiagram.parse(prepared.lines).get()
    }

    /// Every row of the foreign-key table in maps-detail.md Phase 2, and the line kind.
    func testForeignKeyRows() {
        let parent = T(name: "users", columns: [C(name: "id", type: "integer", notNull: true)], primaryKey: ["id"])
        func row(notNull: Bool, unique: Bool, inKey: Bool) -> String {
            let child = T(name: "child", columns: [C(name: "id", type: "integer", notNull: true), C(name: "user_id", type: "integer", notNull: notNull)],
                          primaryKey: inKey ? ["id", "user_id"] : ["id"], uniques: unique ? [["user_id"]] : [],
                          foreignKeys: [.init(columns: ["user_id"], parent: "users")])
            return lines(DatabaseSchema(tables: [parent, child])).first { $0.contains(" : ") }?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        XCTAssertEqual(row(notNull: true, unique: false, inKey: false), #"child }o..|| users : "user_id""#)
        XCTAssertEqual(row(notNull: false, unique: false, inKey: false), #"child }o..o| users : "user_id""#)
        XCTAssertEqual(row(notNull: true, unique: true, inKey: false), #"child |o..|| users : "user_id""#)
        XCTAssertEqual(row(notNull: false, unique: true, inKey: false), #"child |o..o| users : "user_id""#)
        XCTAssertEqual(row(notNull: true, unique: false, inKey: true), #"child }o--|| users : "user_id""#)
        // The primary key itself as the foreign key: one-to-one and identifying.
        let profile = T(name: "profiles", columns: [C(name: "user_id", type: "integer", notNull: true)], primaryKey: ["user_id"],
                        foreignKeys: [.init(columns: ["user_id"], parent: "users")])
        let written = lines(DatabaseSchema(tables: [parent, profile]))
        XCTAssertTrue(written.contains(#"  profiles |o--|| users : "user_id""#), "\(written)")
        let read = diagram(written)
        XCTAssertEqual(read?.relationships.first?.fromEnd, .zeroOrOne)
        XCTAssertEqual(read?.relationships.first?.toEnd, .exactlyOne)
        XCTAssertEqual(read?.relationships.first?.identifying, true)
        XCTAssertEqual(read?.relationships.first?.label, "user_id")
    }

    func testNamesThatAreNotPlainWordsGetAnAlias() {
        let schema = DatabaseSchema(tables: [
            T(name: "T1", columns: [C(name: "id", type: "int")]),
            T(name: "order items", columns: [C(name: "id", type: "int")]),
            T(name: "class"), T(name: "to"), T(name: "u"),
            T(name: #"say "hi" #1; 50% [x] {y} | `z` * \ <b> ~"#),
            T(name: "注文", foreignKeys: [.init(columns: ["x"], parent: "order items")]),
        ])
        let written = lines(schema)
        XCTAssertTrue(written.contains(#"  T2["order items"] {"#), "\(written)")
        XCTAssertTrue(written.contains(#"  T3["class"]"#))
        XCTAssertTrue(written.contains("  T1 {"), "a table named T1 keeps its name; generated names skip it")
        guard let read = diagram(written) else { return XCTFail("did not read back: \(written)") }
        XCTAssertEqual(read.entities.map(\.shown), ["T1", "order items", "class", "to", "u", #"say "hi" #1; 50% [x] {y} | `z` * \ <b> ～"#, "注文"])
        XCTAssertEqual(read.relationships.count, 1)
    }

    func testAttributeWords() {
        XCTAssertEqual(ERText.attributeWord("character varying", fallback: "x"), "character_varying")
        XCTAssertEqual(ERText.attributeWord("numeric(10, 2)", fallback: "x"), "numeric(10_2)")
        XCTAssertEqual(ERText.attributeWord("2nd", fallback: "x"), "_2nd")
        XCTAssertEqual(ERText.attributeWord("pk", fallback: "x"), "_pk")
        XCTAssertEqual(ERText.attributeWord("名前", fallback: "column3"), "column3")
        XCTAssertEqual(ERText.attributeWord("decimal(10", fallback: "x"), "decimal_10")
        XCTAssertEqual(ERText.attributeWord("a~b*c", fallback: "x"), "a_b_c")
        let table = T(name: "t", columns: [
            C(name: "unit price", type: "numeric(10, 2)"), C(name: "unit_price", type: "int"), C(name: "名前", type: ""),
            C(name: "fk", type: "FK"), C(name: #"a "b""#, type: "text"),
        ], primaryKey: ["unit price"])
        let written = lines(DatabaseSchema(tables: [table]))
        XCTAssertTrue(written.contains(#"    numeric(10_2) unit_price PK "unit price · numeric(10, 2)""#), "\(written)")
        XCTAssertTrue(written.contains(#"    int unit_price_2 "unit_price""#), "\(written)")
        XCTAssertTrue(written.contains(#"    untyped column3 "名前""#), "\(written)")
        XCTAssertTrue(written.contains(#"    _FK _fk "fk · FK""#), "\(written)")
        XCTAssertTrue(written.contains(#"    text a_b_ "a 'b'""#), "\(written)")
        let read = diagram(written)
        XCTAssertEqual(read?.entities.first?.attributes.count, 5)
        XCTAssertEqual(read?.entities.first?.attributes.last?.comment, "a 'b'")
    }

    /// The closing comment goes through the same writer: no name can end the comment or become a directive.
    func testNotReadComment() {
        let schema = DatabaseSchema(tables: [T(name: "a")], notRead: ["view {init: x}%%\nerDiagram", "virtual table %%{init}%%"])
        let written = lines(schema)
        let comment = written.first { $0.contains("not read") } ?? ""
        XCTAssertTrue(comment.hasPrefix("  %% not read: "))
        XCTAssertFalse(comment.contains("{"))
        XCTAssertFalse(comment.contains("%%{"))
        XCTAssertEqual(written.filter { $0.trimmingCharacters(in: .whitespaces) == "erDiagram" }.count, 1)
        XCTAssertNotNil(diagram(written))
    }

    /// Names that open another kind of line, empty names and "direction LR" inside text are written so the block
    /// still reads back.
    func testNamesThatWouldChangeTheLine() {
        let schema = DatabaseSchema(tables: [
            T(name: "subgraph", columns: [C(name: "id", type: "int")]), T(name: "accDescr", columns: [C(name: "id", type: "int")]),
            T(name: "AccTitle"), T(name: "end"), T(name: ""), T(name: "\u{7}"),
            T(name: "log direction lr", columns: [C(name: "sort direction  TB", type: "int")],
              foreignKeys: [.init(columns: ["sort direction  TB"], parent: "subgraph")]),
        ])
        let written = lines(schema)
        XCTAssertTrue(written.contains(#"  T5["(unnamed)"]"#), "\(written)")
        XCTAssertFalse(written.contains { $0.range(of: #"direction\s+(lr|tb)"#, options: [.regularExpression, .caseInsensitive]) != nil }, "\(written)")
        let read = diagram(written)
        XCTAssertEqual(read?.entities.count, 7, "\(written)")
        XCTAssertEqual(read?.entities.last?.shown, "log direction lr")
        XCTAssertEqual(read?.relationships.first?.label, "sort direction  TB")
    }

    func testLongNotReadListIsCut() {
        let schema = DatabaseSchema(tables: [T(name: "a")], notRead: (1...200).map { "view v\($0)" })
        let comment = lines(schema).first { $0.contains("not read") } ?? ""
        XCTAssertTrue(comment.hasSuffix("view v50, and 150 more"), comment)
    }

    func testSelfReferenceAndMissingParent() {
        let tree = T(name: "nodes", columns: [C(name: "id", type: "int", notNull: true), C(name: "parent_id", type: "int")], primaryKey: ["id"],
                     foreignKeys: [.init(columns: ["parent_id"], parent: "nodes"), .init(columns: ["parent_id"], parent: "other schema.nodes")])
        let written = lines(DatabaseSchema(tables: [tree]))
        XCTAssertTrue(written.contains(#"  nodes }o..o| nodes : "parent_id""#), "\(written)")
        XCTAssertTrue(written.contains(#"  T1["other schema.nodes"]"#), "\(written)")
        XCTAssertEqual(diagram(written)?.entities.count, 2)
    }

    func testOnlyAndKeysOnly() {
        let schema = DatabaseSchema(tables: [
            T(name: "a", columns: [C(name: "id", type: "int"), C(name: "note", type: "text"), C(name: "b_id", type: "int"), C(name: "code", type: "text")],
              primaryKey: ["id"], uniques: [["code"]], foreignKeys: [.init(columns: ["b_id"], parent: "b"), .init(columns: ["id"], parent: "c")]),
            T(name: "b"), T(name: "c"),
        ])
        XCTAssertEqual(schema.keysOnly().tables[0].columns.map(\.name), ["id", "b_id", "code"])
        let only = try? schema.only(["a", "b"]).get()
        XCTAssertEqual(only?.tables.map(\.name), ["a", "b"])
        XCTAssertEqual(only?.tables[0].foreignKeys.map(\.parent), ["b"])
        guard case .failure = schema.only(["a", "zz"]) else { return XCTFail("an unknown table is refused") }
    }
}

final class SQLiteSchemaTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-er-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeDatabase(_ name: String, _ sql: String) throws -> String {
        let path = folder.appendingPathComponent(name).path
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw NSError(domain: "sqlite", code: 1) }
        defer { sqlite3_close(db) }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "?"
            sqlite3_free(error)
            throw NSError(domain: "sqlite", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return path
    }

    private let sample = """
        CREATE TABLE users(id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE, name TEXT);
        CREATE TABLE orders(id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users, coupon TEXT REFERENCES coupons(code),
                            total numeric(10, 2) GENERATED ALWAYS AS (1) VIRTUAL);
        CREATE TABLE coupons(code TEXT PRIMARY KEY, a INT, b INT, UNIQUE(a, b));
        CREATE TABLE "order items"(order_id INTEGER NOT NULL, line INTEGER NOT NULL, PRIMARY KEY(order_id, line),
                                   FOREIGN KEY(order_id) REFERENCES orders(id));
        CREATE UNIQUE INDEX users_name ON users(name);
        CREATE UNIQUE INDEX users_lower ON users(lower(name));
        CREATE UNIQUE INDEX users_partial ON users(email) WHERE name IS NOT NULL;
        CREATE VIEW recent AS SELECT * FROM orders;
        CREATE VIRTUAL TABLE docs USING fts5(body);
        INSERT INTO users(email) VALUES ('a@example.com');
        """

    func testReadsTablesKeysAndListsViewsAndVirtualTables() throws {
        let path = try makeDatabase("app.db", sample)
        let schema = try SQLiteSchema.read(path: path).get()
        XCTAssertEqual(schema.tables.map(\.name), ["users", "orders", "coupons", "order items"])
        let users = schema.tables[0]
        XCTAssertEqual(users.primaryKey, ["id"])
        XCTAssertEqual(users.columns.first?.notNull, true, "an INTEGER PRIMARY KEY is never NULL")
        XCTAssertEqual(Set(users.uniques.map { Set($0) }), [["email"], ["name"]], "expression and partial indexes are not keys")
        let orders = schema.tables[1]
        XCTAssertEqual(orders.columns.map(\.name), ["id", "user_id", "coupon", "total"], "generated columns included")
        XCTAssertEqual(orders.foreignKeys.count, 2)
        XCTAssertTrue(orders.foreignKeys.contains(.init(columns: ["user_id"], parent: "users", parentColumns: nil)))
        XCTAssertTrue(orders.foreignKeys.contains(.init(columns: ["coupon"], parent: "coupons", parentColumns: ["code"])))
        XCTAssertEqual(schema.tables[2].uniques, [["a", "b"]])
        XCTAssertEqual(schema.tables[3].primaryKey, ["order_id", "line"])
        XCTAssertEqual(schema.notRead, ["view recent", "virtual table docs (and its 5 storage tables)"])
        XCTAssertTrue(schema.warnings.isEmpty)
        let written = try ERText.write(schema).get().lines
        XCTAssertTrue(written.contains(#"  T1 }o--|| orders : "order_id""#), "\(written)")
        XCTAssertTrue(written.contains(#"  orders }o..|| users : "user_id""#))
        XCTAssertTrue(written.contains(#"  orders }o..o| coupons : "coupon""#))
    }

    /// The written block, inside its markers, is drawn by the preview (not shown as code with a "Not drawn" note) and
    /// the marker lines are hidden.
    func testPreviewDrawsTheWrittenBlock() throws {
        let path = try makeDatabase("draw.db", sample)
        let lines = try ERText.write(try SQLiteSchema.read(path: path).get()).get().lines
        let markdown = "# Schema\n\n<!-- cmds:er -->\n" + lines.joined(separator: "\n") + "\n<!-- /cmds:er -->\n"
        let html = MarkdownHTML.render(markdown, context: MermaidMap.Context())
        XCTAssertTrue(html.contains("<svg"), html)
        XCTAssertFalse(html.contains("Not drawn"), html)
        XCTAssertFalse(html.contains("cmds:er"), html)
        XCTAssertTrue(html.contains("order items"), html)
    }

    /// Reading changes nothing: same bytes and date, and no journal, WAL or shared-memory file appears.
    func testReadingLeavesTheFileAsItIs() throws {
        let path = try makeDatabase("same.db", sample + "PRAGMA journal_mode = DELETE;")
        let before = try Data(contentsOf: URL(fileURLWithPath: path))
        let date = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        let listed = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        _ = try SQLiteSchema.read(path: path).get()
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date, date)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), listed.sorted())
    }

    /// Only a virtual table's own storage tables are hidden; parents named in another case are the real table.
    func testStorageTablesAndParentCase() throws {
        let path = try makeDatabase("case.db", """
            CREATE VIRTUAL TABLE search USING fts5(body);
            CREATE TABLE search_history(id INTEGER PRIMARY KEY, q TEXT);
            CREATE TABLE users(id INTEGER PRIMARY KEY);
            CREATE TABLE posts(id INTEGER PRIMARY KEY, uid INTEGER NOT NULL REFERENCES Users(id));
            """)
        let schema = try SQLiteSchema.read(path: path).get()
        XCTAssertEqual(schema.tables.map(\.name), ["search_history", "users", "posts"])
        XCTAssertEqual(schema.notRead, ["virtual table search (and its 5 storage tables)"])
        XCTAssertEqual(schema.tables[2].foreignKeys.first?.parent, "users")
        let only = try schema.only(["Users", "POSTS"]).get()
        XCTAssertEqual(only.tables.map(\.name), ["users", "posts"])
        XCTAssertEqual(only.tables[1].foreignKeys.count, 1)
        let written = try ERText.write(schema).get().lines
        XCTAssertEqual(written.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Users") }, [])
        XCTAssertTrue(written.contains(#"  posts }o..|| users : "uid""#), "\(written)")
    }

    /// SQLite folds only ASCII letters: `Ä` and `ä` are two tables, and an exact name wins.
    func testNonASCIICaseStaysApart() throws {
        let path = try makeDatabase("umlaut.db", """
            CREATE TABLE "Ä"(id INTEGER PRIMARY KEY); CREATE TABLE "ä"(id INTEGER PRIMARY KEY);
            CREATE TABLE c(a INT REFERENCES "ä", b INT REFERENCES "Ä");
            """)
        let schema = try SQLiteSchema.read(path: path).get()
        XCTAssertEqual(schema.tables[2].foreignKeys.map(\.parent).sorted(), ["Ä", "ä"])
        XCTAssertEqual(try schema.only(["ä"]).get().tables.map(\.name), ["ä"])
    }

    func testWALFileWarns() throws {
        let path = try makeDatabase("wal.db", "CREATE TABLE a(id INTEGER PRIMARY KEY);")
        try Data("not a real log".utf8).write(to: URL(fileURLWithPath: path + "-wal"))
        let schema = try SQLiteSchema.read(path: path).get()
        XCTAssertEqual(schema.tables.map(\.name), ["a"])
        XCTAssertEqual(schema.warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path + "-wal")), Data("not a real log".utf8))
    }

    func testPathsWithURISigns() throws {
        let path = try makeDatabase("a ?#%&=b.db", "CREATE TABLE a(id INTEGER PRIMARY KEY);")
        XCTAssertEqual(try SQLiteSchema.read(path: path).get().tables.map(\.name), ["a"])
    }

    func testRefusesFoldersAndOtherFiles() throws {
        guard case .failure = SQLiteSchema.read(path: folder.path) else { return XCTFail("a folder is refused") }
        let text = folder.appendingPathComponent("x.txt")
        try Data("hello".utf8).write(to: text)
        guard case .failure = SQLiteSchema.read(path: text.path) else { return XCTFail("a text file is refused") }
        XCTAssertFalse(SQLiteSchema.isSQLite(Data("hello".utf8)))
        XCTAssertTrue(SQLiteSchema.isSQLite(Data("SQLite format 3\0abc".utf8)))
    }

    func testLeadingStatement() {
        XCTAssertEqual(SQLiteSchema.leadingStatement("  -- x\n /* y */ create   virtual\ttable t using fts5(a)"), "CREATE VIRTUAL TABLE")
        XCTAssertEqual(SQLiteSchema.leadingStatement("CREATE TABLE \"a\"(x)"), "CREATE TABLE \"A\"")
        XCTAssertEqual(SQLiteSchema.leadingStatement("/* open"), "")
    }
}

final class MapFileTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-map-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String, _ text: String) throws -> String {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url.path
    }

    private func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    func testCreatesAppendsReplacesAndLeavesUnchanged() throws {
        let path = folder.appendingPathComponent("new.md").path
        XCTAssertEqual(MapFile.replaceBlock(path: path, marker: "er", with: ["one"]), .success(.created))
        XCTAssertEqual(read(path), "<!-- cmds:er -->\none\n<!-- /cmds:er -->\n")
        XCTAssertEqual(MapFile.replaceBlock(path: path, marker: "er", with: ["one"]), .success(.unchanged))
        XCTAssertEqual(MapFile.replaceBlock(path: path, marker: "er", with: ["two", "three"]), .success(.replaced))
        XCTAssertEqual(read(path), "<!-- cmds:er -->\ntwo\nthree\n<!-- /cmds:er -->\n")

        let notes = try file("notes.md", "# Notes\ntext")
        XCTAssertEqual(MapFile.replaceBlock(path: notes, marker: "er", with: ["x"]), .success(.appended))
        XCTAssertEqual(read(notes), "# Notes\ntext\n\n<!-- cmds:er -->\nx\n<!-- /cmds:er -->\n")
    }

    func testKeepsTheRestCRLFAndBOM() throws {
        let text = "\u{FEFF}a\r\n<!-- cmds:er -->\r\nold\r\n<!-- /cmds:er -->\r\nb\r\n"
        let path = try file("crlf.md", text)
        XCTAssertEqual(MapFile.replaceBlock(path: path, marker: "er", with: ["new", "lines"]), .success(.replaced))
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertTrue(data.starts(with: [0xEF, 0xBB, 0xBF]))
        XCTAssertEqual(String(decoding: data.dropFirst(3), as: UTF8.self), "a\r\n<!-- cmds:er -->\r\nnew\r\nlines\r\n<!-- /cmds:er -->\r\nb\r\n")
        let ended = try file("crlf3.md", "a\r\nb\r\n")
        XCTAssertEqual(MapFile.replaceBlock(path: ended, marker: "er", with: ["x"]), .success(.appended))
        XCTAssertEqual(read(ended), "a\r\nb\r\n\r\n<!-- cmds:er -->\r\nx\r\n<!-- /cmds:er -->\r\n")
        let appended = try file("crlf2.md", "a\r\nb")
        XCTAssertEqual(MapFile.replaceBlock(path: appended, marker: "er", with: ["x"]), .success(.appended))
        XCTAssertEqual(read(appended), "a\r\nb\r\n\r\n<!-- cmds:er -->\r\nx\r\n<!-- /cmds:er -->\r\n")
    }

    func testRefusesBrokenOrDoubleBlocks() throws {
        let missing = try file("missing.md", "<!-- cmds:er -->\nold\n")
        guard case .failure(let a) = MapFile.replaceBlock(path: missing, marker: "er", with: ["x"]) else { return XCTFail() }
        XCTAssertTrue(a.message.contains("line 1"), a.message)
        let two = try file("two.md", "<!-- cmds:er -->\n<!-- /cmds:er -->\n<!-- cmds:er -->\n<!-- /cmds:er -->\n")
        guard case .failure = MapFile.replaceBlock(path: two, marker: "er", with: ["x"]) else { return XCTFail() }
        XCTAssertEqual(read(missing), "<!-- cmds:er -->\nold\n")
        // Another marker's block and markers inside a code fence do not count.
        let fenced = try file("fenced.md", "```\n<!-- cmds:er -->\n```\n<!-- cmds:roadmap -->\nr\n<!-- /cmds:roadmap -->\n")
        XCTAssertEqual(MapFile.replaceBlock(path: fenced, marker: "er", with: ["x"]), .success(.appended))
        XCTAssertTrue(read(fenced).hasPrefix("```\n<!-- cmds:er -->\n```\n<!-- cmds:roadmap -->\nr\n<!-- /cmds:roadmap -->\n\n<!-- cmds:er -->\nx\n"))
        guard case .failure = MapFile.replaceBlock(path: fenced, marker: "bad name", with: ["x"]) else { return XCTFail() }
    }

    /// Inline code at a line start is not a fence; indented markers are code; an open fence at the end is refused.
    func testFencesAndIndentedMarkers() throws {
        let inline = try file("inline.md", "```js``` is inline code\ntext\n")
        XCTAssertEqual(MapFile.replaceBlock(path: inline, marker: "er", with: ["x"]), .success(.appended))
        XCTAssertEqual(MapFile.replaceBlock(path: inline, marker: "er", with: ["y"]), .success(.replaced))
        let indented = try file("indented.md", "Example:\n\n    <!-- cmds:er -->\n    keep\n    <!-- /cmds:er -->\n")
        XCTAssertEqual(MapFile.replaceBlock(path: indented, marker: "er", with: ["x"]), .success(.appended))
        XCTAssertTrue(read(indented).hasPrefix("Example:\n\n    <!-- cmds:er -->\n    keep\n    <!-- /cmds:er -->\n\n<!-- cmds:er -->\nx\n"))
        let open = try file("open.md", "text\n~~~~\ncode\n~~~\n")
        guard case .failure(let failure) = MapFile.replaceBlock(path: open, marker: "er", with: ["x"]) else { return XCTFail() }
        XCTAssertTrue(failure.message.contains("line 2"), failure.message)
        XCTAssertEqual(read(open), "text\n~~~~\ncode\n~~~\n")
        let tabbed = try file("tab.md", "\t<!-- cmds:er -->\n\t<!-- /cmds:er -->\n")
        XCTAssertEqual(MapFile.replaceBlock(path: tabbed, marker: "er", with: ["x"]), .success(.appended))
        let closed = try file("closed.md", "````\n<!-- cmds:er -->\n```\n````\n")
        XCTAssertEqual(MapFile.replaceBlock(path: closed, marker: "er", with: ["x"]), .success(.appended))
    }

    func testWritesThroughASymlink() throws {
        let real = try file("real.md", "<!-- cmds:er -->\nold\n<!-- /cmds:er -->\n")
        let link = folder.appendingPathComponent("link.md").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        XCTAssertEqual(MapFile.replaceBlock(path: link, marker: "er", with: ["new"]), .success(.replaced))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), real)
        XCTAssertEqual(read(real), "<!-- cmds:er -->\nnew\n<!-- /cmds:er -->\n")
    }

    func testRefusesAFileChangedMeanwhile() throws {
        let path = try file("busy.md", "<!-- cmds:er -->\nold\n<!-- /cmds:er -->\n")
        let result = MapFile.replaceBlock(path: path, marker: "er", with: ["new"]) {
            try? Data("<!-- cmds:er -->\nsomeone else\n<!-- /cmds:er -->\n".utf8).write(to: URL(fileURLWithPath: path))
        }
        guard case .failure(let failure) = result else { return XCTFail("written over a change") }
        XCTAssertTrue(failure.message.contains("changed meanwhile"))
        XCTAssertEqual(read(path), "<!-- cmds:er -->\nsomeone else\n<!-- /cmds:er -->\n")
    }
}
