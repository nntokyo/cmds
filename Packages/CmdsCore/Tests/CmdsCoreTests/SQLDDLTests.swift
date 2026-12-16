import Foundation
import XCTest
@testable import CmdsCore

/// `cmds er` from SQL text (#855 stage 2): the tokenizer, dumps, migrations.
final class SQLDDLTests: XCTestCase {
    /// `pg_dump --schema-only --no-owner` of PostgreSQL 16 (comment lines and blank lines removed).
    private let pgDump = #"""
        \restrict eUp0mUkleeVWC2gkczNhFkZ0s84aUV7ImTdj89qraHH29QUmMcdgUso8YmEokXO
        SET statement_timeout = 0;
        SET lock_timeout = 0;
        SET idle_in_transaction_session_timeout = 0;
        SET client_encoding = 'UTF8';
        SET standard_conforming_strings = on;
        SELECT pg_catalog.set_config('search_path', '', false);
        SET check_function_bodies = false;
        SET xmloption = content;
        SET client_min_messages = warning;
        SET row_security = off;
        CREATE SCHEMA sales;
        CREATE FUNCTION public.touch() RETURNS trigger
            LANGUAGE plpgsql
            AS $$ BEGIN NEW.note := 'x;y''z'; RETURN NEW; END; $$;
        SET default_tablespace = '';
        SET default_table_access_method = heap;
        CREATE TABLE public."Order Items" (
            order_id bigint NOT NULL,
            line integer NOT NULL,
            price numeric(10,2)
        );
        CREATE TABLE public.coupons (
            code text NOT NULL,
            region text NOT NULL
        );
        CREATE TABLE public.profiles (
            user_id bigint NOT NULL,
            bio text
        );
        CREATE TABLE sales.orders (
            id bigint NOT NULL,
            user_id bigint NOT NULL,
            coupon text,
            tags text[],
            note text DEFAULT 'a;b''c'::text
        );
        CREATE VIEW public.recent AS
         SELECT id,
            user_id,
            coupon,
            tags,
            note
           FROM sales.orders;
        CREATE TABLE public.users (
            id bigint NOT NULL,
            email text NOT NULL,
            name character varying(80),
            created_at timestamp with time zone DEFAULT now()
        );
        COMMENT ON TABLE public.users IS 'people; with "quotes"';
        CREATE SEQUENCE public.users_id_seq
            START WITH 1
            INCREMENT BY 1
            NO MINVALUE
            NO MAXVALUE
            CACHE 1;
        ALTER SEQUENCE public.users_id_seq OWNED BY public.users.id;
        ALTER TABLE sales.orders ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
            SEQUENCE NAME sales.orders_id_seq
            START WITH 1
            INCREMENT BY 1
            NO MINVALUE
            NO MAXVALUE
            CACHE 1
        );
        ALTER TABLE ONLY public.users ALTER COLUMN id SET DEFAULT nextval('public.users_id_seq'::regclass);
        ALTER TABLE ONLY public."Order Items"
            ADD CONSTRAINT "Order Items_pkey" PRIMARY KEY (order_id, line);
        ALTER TABLE ONLY public.profiles
            ADD CONSTRAINT profiles_pkey PRIMARY KEY (user_id);
        ALTER TABLE ONLY public.users
            ADD CONSTRAINT users_email_key UNIQUE (email);
        ALTER TABLE ONLY public.users
            ADD CONSTRAINT users_pkey PRIMARY KEY (id);
        ALTER TABLE ONLY sales.orders
            ADD CONSTRAINT orders_pkey PRIMARY KEY (id);
        CREATE UNIQUE INDEX coupons_code_region ON public.coupons USING btree (code, region);
        CREATE UNIQUE INDEX coupons_partial ON public.coupons USING btree (code) WHERE (region <> 'x'::text);
        CREATE UNIQUE INDEX users_lower_name ON public.users USING btree (lower((name)::text));
        CREATE TRIGGER t BEFORE UPDATE ON sales.orders FOR EACH ROW EXECUTE FUNCTION public.touch();
        ALTER TABLE ONLY public."Order Items"
            ADD CONSTRAINT items_order FOREIGN KEY (order_id) REFERENCES sales.orders(id);
        ALTER TABLE ONLY public.profiles
            ADD CONSTRAINT profiles_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);
        ALTER TABLE ONLY sales.orders
            ADD CONSTRAINT orders_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;
        \unrestrict eUp0mUkleeVWC2gkczNhFkZ0s84aUV7ImTdj89qraHH29QUmMcdgUso8YmEokXO
        """#

    func testPostgresDump() throws {
        let schema = SQLDDL.read(pgDump)
        XCTAssertEqual(Set(schema.tables.map(\.name)), ["Order Items", "coupons", "profiles", "sales.orders", "users"])
        func table(_ name: String) -> DatabaseSchema.Table? { schema.tables.first { $0.name == name } }
        XCTAssertEqual(table("users")?.primaryKey, ["id"])
        XCTAssertEqual(table("users")?.uniques, [["email"]], "lower(name) is an expression index")
        XCTAssertEqual(table("users")?.columns.map(\.type), ["bigint", "text", "character varying(80)", "timestamp with time zone"])
        XCTAssertEqual(table("coupons")?.uniques, [["code", "region"]], "the partial index is not a key")
        XCTAssertEqual(table("Order Items")?.primaryKey, ["order_id", "line"])
        XCTAssertEqual(table("Order Items")?.foreignKeys, [.init(columns: ["order_id"], parent: "sales.orders", parentColumns: ["id"])])
        XCTAssertEqual(table("sales.orders")?.foreignKeys, [.init(columns: ["user_id"], parent: "users", parentColumns: ["id"])])
        XCTAssertEqual(table("sales.orders")?.columns.first { $0.name == "tags" }?.type, "text[]")
        XCTAssertTrue(schema.notRead.contains("view sales.recent") || schema.notRead.contains("view recent"), "\(schema.notRead)")
        let lines = try ERText.write(schema).get().lines
        XCTAssertTrue(lines.contains(#"  profiles |o--|| users : "user_id""#), "\(lines)")
    }

    func testTokenizerKeepsSemicolonsInsideStringsBodiesAndComments() {
        let sql = """
            -- a comment; with a semicolon
            /* outer /* inner; */ still comment; */
            CREATE TABLE a (id int PRIMARY KEY, note text DEFAULT 'x;''y', e text DEFAULT E'it\\'s; fine');
            -- in PostgreSQL text a hash sign is an operator, not a comment
            CREATE FUNCTION f() RETURNS int AS $body$ SELECT 1; SELECT ';'; $body$ LANGUAGE sql;
            CREATE TABLE "b;c" (id int REFERENCES a);
            """
        let statements = SQLTokens.statements(sql)
        XCTAssertEqual(statements.count, 3, "\(statements.map { $0.tokens.map(\.text) })")
        XCTAssertEqual(statements[0].line, 3)
        let schema = SQLDDL.read(sql)
        XCTAssertEqual(schema.tables.map(\.name), ["a", "b;c"])
        XCTAssertEqual(schema.tables[1].foreignKeys.first?.parent, "a")
        XCTAssertEqual(schema.notRead, ["1 other statement"])
    }

    func testMySQLDump() {
        let sql = """
            /*!40101 SET @OLD_CHARACTER_SET_CLIENT=@@CHARACTER_SET_CLIENT */;
            DROP TABLE IF EXISTS `users`;
            CREATE TABLE `users` (
              `id` int unsigned NOT NULL AUTO_INCREMENT,
              `email` varchar(255) CHARACTER SET utf8mb4 NOT NULL,
              `key` varchar(10) DEFAULT NULL,
              PRIMARY KEY (`id`),
              UNIQUE KEY `users_email` (`email`),
              KEY `users_key` (`key`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
            CREATE TABLE `posts` (
              `id` int NOT NULL,
              `user_id` int unsigned DEFAULT NULL,
              PRIMARY KEY (`id`),
              CONSTRAINT `posts_user` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`) ON DELETE SET NULL
            ) ENGINE=InnoDB;
            DELIMITER ;;
            CREATE TRIGGER t BEFORE INSERT ON posts FOR EACH ROW BEGIN SET NEW.id = 1; END ;;
            DELIMITER ;
            CREATE TABLE `tags` (`id` int);
            """
        let schema = SQLDDL.read(sql)
        XCTAssertEqual(schema.tables.map(\.name), ["users", "posts", "tags"])
        XCTAssertEqual(schema.tables[0].columns.map(\.name), ["id", "email", "key"], "a column named key is a column")
        XCTAssertEqual(schema.tables[0].columns.map(\.type), ["int unsigned", "varchar(255)", "varchar(10)"])
        XCTAssertEqual(schema.tables[0].uniques, [["email"]])
        XCTAssertEqual(schema.tables[1].foreignKeys, [.init(columns: ["user_id"], parent: "users", parentColumns: ["id"])])
        XCTAssertEqual(schema.tables[1].columns[1].notNull, false)
    }

    func testSQLiteSchemaText() {
        let sql = """
            CREATE TABLE users(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT);
            CREATE TABLE sqlite_sequence(name,seq);
            CREATE TABLE posts(id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL, FOREIGN KEY(user_id) REFERENCES users(id));
            """
        let schema = SQLDDL.read(sql)
        XCTAssertEqual(schema.tables.map(\.name), ["users", "posts"], "SQLite's own tables are left out")
        XCTAssertEqual(schema.tables[1].foreignKeys.first?.parent, "users")
        XCTAssertEqual(SQLDDL.read("CREATE TABLE t(a, b TEXT);").tables.first?.columns.map(\.type), ["", "TEXT"])
    }

    /// Migrations applied in order: added, renamed and dropped columns, keys dropped by name, renamed and dropped tables.
    func testAlterStatementsInOrder() {
        let sql = """
            CREATE TABLE accounts (id int PRIMARY KEY);
            CREATE TABLE users (id int PRIMARY KEY, old_name text, account int);
            ALTER TABLE users ADD COLUMN email text NOT NULL, ADD CONSTRAINT users_email UNIQUE (email);
            ALTER TABLE users RENAME COLUMN old_name TO name;
            ALTER TABLE users ADD CONSTRAINT users_account FOREIGN KEY (account) REFERENCES accounts (id);
            ALTER TABLE users ALTER COLUMN account SET NOT NULL;
            ALTER TABLE users DROP CONSTRAINT users_email;
            CREATE UNIQUE INDEX users_name ON users (name);
            DROP INDEX users_name;
            ALTER TABLE accounts RENAME TO teams;
            CREATE TABLE temp (id int REFERENCES teams);
            DROP TABLE temp;
            ALTER TABLE users DROP COLUMN gone, OWNER TO someone;
            """
        let schema = SQLDDL.read(sql)
        XCTAssertEqual(schema.tables.map(\.name), ["teams", "users"])
        let users = schema.tables[1]
        XCTAssertEqual(users.columns.map(\.name), ["id", "name", "account", "email"])
        XCTAssertEqual(users.uniques, [])
        XCTAssertEqual(users.foreignKeys, [.init(columns: ["account"], parent: "teams", parentColumns: ["id"])])
        XCTAssertEqual(users.columns[2].notNull, true)
    }

    func testTooDeepAndBrokenStatements() {
        let deep = "CREATE TABLE d (x int CHECK (" + String(repeating: "(", count: 300) + String(repeating: ")", count: 300) + "));"
        let schema = SQLDDL.read(deep + "\nCREATE TABLE ok (id int);\nCREATE TABLE copy AS SELECT 1;\nCREATE TABLE open (id int")
        XCTAssertEqual(schema.tables.map(\.name), ["ok", "open"])
        XCTAssertTrue(schema.notRead.contains { $0.hasPrefix("a statement too large or nested too deep (line 1)") }, "\(schema.notRead)")
        XCTAssertTrue(schema.notRead.contains { $0.hasPrefix("table copy") }, "\(schema.notRead)")
    }

    func testMigrationsFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-mig-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("1_init"), withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        try write("1_init/migration.sql", "CREATE TABLE a (id int PRIMARY KEY);")
        try write("2_add.sql", "ALTER TABLE a ADD COLUMN b int;")
        try write("10_rename.sql", "ALTER TABLE a RENAME COLUMN b TO c;")
        try write("10_rename.down.sql", "ALTER TABLE a RENAME COLUMN c TO b;")
        try write("notes.txt", "DROP TABLE a;")
        let schema = try SQLDDL.migrations(folder: folder.path).get()
        XCTAssertEqual(schema.tables.first?.columns.map(\.name), ["id", "c"], "1_init (a Prisma folder), then 2_ before 10_")
        XCTAssertEqual(schema.comment, "built from 3 migration files; a full schema dump is the exact source")
        XCTAssertNotNil(try? ERText.write(schema).get())
    }

    private func keys(_ schema: DatabaseSchema, _ table: String) -> [String] {
        schema.tables.first { $0.name == table }?.foreignKeys.map { "\($0.columns.joined(separator: ","))->\($0.parent)" } ?? []
    }

    /// Tables made again, and SQLite/Prisma's rebuild (new table, DROP, RENAME), keep the keys that point at them.
    func testTablesMadeAgainKeepKeysPointingAtThem() {
        let again = SQLDDL.read("""
            CREATE TABLE IF NOT EXISTS a(id int PRIMARY KEY);
            CREATE TABLE b(id int PRIMARY KEY, a_id int NOT NULL REFERENCES a(id));
            CREATE TABLE IF NOT EXISTS a(id int PRIMARY KEY);
            CREATE TABLE a(id int PRIMARY KEY, extra text);
            """)
        XCTAssertEqual(keys(again, "b"), ["a_id->a"])
        XCTAssertEqual(again.tables.first { $0.name == "a" }?.columns.count, 2)
        let prisma = SQLDDL.read("""
            CREATE TABLE "User" ("id" INTEGER NOT NULL PRIMARY KEY, "name" TEXT);
            CREATE TABLE "Post" ("id" INTEGER NOT NULL PRIMARY KEY, "authorId" INTEGER NOT NULL, CONSTRAINT "Post_authorId_fkey" FOREIGN KEY ("authorId") REFERENCES "User" ("id"));
            PRAGMA foreign_keys=OFF;
            CREATE TABLE "new_User" ("id" INTEGER NOT NULL PRIMARY KEY, "email" TEXT NOT NULL);
            INSERT INTO "new_User" ("id") SELECT "id" FROM "User";
            DROP TABLE "User";
            ALTER TABLE "new_User" RENAME TO "User";
            """)
        XCTAssertEqual(prisma.tables.map(\.name), ["Post", "User"])
        XCTAssertEqual(keys(prisma, "Post"), ["authorId->User"])
        let cascade = SQLDDL.read("CREATE TABLE a(id int PRIMARY KEY); CREATE TABLE b(a_id int REFERENCES a); DROP TABLE a CASCADE;")
        XCTAssertEqual(keys(cascade, "b"), [])
    }

    func testColumnsNamedLikeKeywordsAndCase() {
        let schema = SQLDDL.read("""
            CREATE TABLE s (id int PRIMARY KEY, period text NOT NULL, spatial int, fulltext text, Email text, Old int);
            ALTER TABLE s ADD period2 text;
            ALTER TABLE S DROP COLUMN email;
            ALTER TABLE s ALTER COLUMN old SET NOT NULL;
            """)
        XCTAssertEqual(schema.tables[0].columns.map(\.name), ["id", "period", "spatial", "fulltext", "Old", "period2"])
        XCTAssertEqual(schema.tables[0].columns[4].notNull, true)
    }

    func testPostgresHashOperatorsAndCopyData() {
        let schema = SQLDDL.read("""
            CREATE TABLE t (id int NOT NULL, data jsonb, name text GENERATED ALWAYS AS (data #>> '{n}') STORED, other_id int NOT NULL);
            CREATE VIEW v AS SELECT * FROM t WHERE ((t.data #>> '{a}'::text[]) = 'x'::text);
            COPY public.t (id, data) FROM stdin;
            1\t{"a": "it's; fine"}
            2\tO'Brien; x
            \\.
            ALTER TABLE ONLY public.t ADD CONSTRAINT t_pkey PRIMARY KEY (id);
            """)
        XCTAssertEqual(schema.tables[0].columns.map(\.name), ["id", "data", "name", "other_id"])
        XCTAssertEqual(schema.tables[0].primaryKey, ["id"])
    }

    func testMySQLEscapesDelimitersAndComments() {
        let schema = SQLDDL.read("""
            /* note /* not nested in mysql */
            CREATE TABLE `a` (id int, note varchar(10) COMMENT 'user\\'s note; x');
            DELIMITER $$
            CREATE PROCEDURE p() BEGIN SELECT 1; END$$
            DELIMITER ;
            CREATE TABLE `b` (id int);
            CREATE TABLE `c` (id int, UNIQUE KEY email (id)); CREATE TABLE `d` (id int, UNIQUE KEY email (id));
            DROP INDEX email ON c;
            """)
        XCTAssertEqual(schema.tables.map(\.name), ["a", "b", "c", "d"])
        XCTAssertEqual(schema.tables[2].uniques, [])
        XCTAssertEqual(schema.tables[3].uniques, [["id"]], "DROP INDEX … ON c leaves d alone")
    }

    func testBOMAndNamedConstraints() {
        let schema = SQLDDL.read("""
            \u{FEFF}CREATE TABLE a (id int PRIMARY KEY, u text UNIQUE);
            CREATE TABLE "User" (id int NOT NULL, email text);
            CREATE UNIQUE INDEX "User_email_key" ON "User" (email);
            ALTER INDEX "User_email_key" RENAME TO "User_mail_key";
            DROP INDEX "User_mail_key";
            ALTER TABLE "User" ADD CONSTRAINT "User_pkey" PRIMARY KEY (id);
            ALTER TABLE "User" RENAME CONSTRAINT "User_pkey" TO "Account_pkey";
            ALTER TABLE "User" DROP CONSTRAINT "Account_pkey";
            ALTER TABLE a DROP CONSTRAINT a_pkey, DROP CONSTRAINT a_u_key;
            CREATE UNIQUE INDEX f ON a (lower(u));
            ALTER TABLE a OWNER TO someone;
            """)
        XCTAssertEqual(schema.tables.map(\.name), ["a", "User"])
        XCTAssertEqual(schema.tables[1].uniques, [])
        XCTAssertEqual(schema.tables[1].primaryKey, [])
        XCTAssertEqual(schema.tables[0].primaryKey, [], "PostgreSQL's default names are known")
        XCTAssertEqual(schema.tables[0].uniques, [], "and lower(u) is no key")
        XCTAssertEqual(schema.notRead, ["1 other statement"], "an unknown ALTER action is counted once")
    }

    func testSQLiteSchemaInternals() {
        let schema = SQLDDL.read("""
            CREATE TABLE sqlite_sequence(name,seq);
            CREATE VIRTUAL TABLE docs USING fts5(body);
            CREATE TABLE IF NOT EXISTS 'docs_data'(id INTEGER PRIMARY KEY, block BLOB);
            CREATE TABLE IF NOT EXISTS 'docs_idx'(segid, term, pgno, PRIMARY KEY(segid, term)) WITHOUT ROWID;
            CREATE TABLE docs_history(id int);
            """)
        XCTAssertEqual(schema.tables.map(\.name), ["docs_history"])
        XCTAssertEqual(schema.notRead, ["virtual table docs (and its 2 storage tables)"])
    }

    func testMigrationDownParts() throws {
        XCTAssertEqual(SQLDDL.upPart("-- migrate:up\nCREATE TABLE a(id int);\n-- migrate:down\nDROP TABLE a;\n"), "-- migrate:up\nCREATE TABLE a(id int);\n")
        XCTAssertEqual(SQLDDL.upPart("-- +goose Up\nCREATE TABLE a(id int);\n-- +goose Down\nDROP TABLE a;"), "-- +goose Up\nCREATE TABLE a(id int);\n")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-flyway-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("CREATE TABLE a(id int);".utf8).write(to: folder.appendingPathComponent("V1__init.sql"))
        try Data("DROP TABLE a;".utf8).write(to: folder.appendingPathComponent("U1__init.sql"))
        XCTAssertEqual(try SQLDDL.migrations(folder: folder.path).get().tables.map(\.name), ["a"])
    }

    /// Crafted input stays fast: drops, renames, unique indexes and added columns are not quadratic.
    func testManyStatementsStayFast() {
        var sql = ""
        for i in 0..<5_000 { sql += "CREATE TABLE t\(i) (id int PRIMARY KEY); DROP TABLE t\(i); DROP INDEX x\(i);\n" }
        sql += "CREATE TABLE big (id int);\n"
        for i in 0..<3_000 { sql += "CREATE UNIQUE INDEX u\(i) ON big (id); ALTER TABLE big ADD COLUMN Col\(i) int;\n" }
        for _ in 0..<2_000 { sql += "ALTER TABLE big RENAME TO big2; ALTER TABLE big2 RENAME TO big;\n" }
        let start = Date()
        let schema = SQLDDL.read(sql)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertEqual(schema.tables.map(\.name), ["big"])
        XCTAssertEqual(schema.tables[0].columns.count, 3_001)
        XCTAssertEqual(schema.tables[0].uniques.count, 1)
    }

    func testDialectIsToldOutsideStringsAndComments() {
        func names(_ sql: String) -> [String] { SQLDDL.read(sql).tables.map(\.name) }
        // PostgreSQL text that mentions backticks or ENGINE= only in strings keeps # as an operator.
        let pg = SQLDDL.read("""
            CREATE TABLE t (id int, data jsonb, CONSTRAINT t_pkey PRIMARY KEY (id));
            COMMENT ON COLUMN public.t.data IS 'JSON, see `docs`';
            CREATE VIEW v AS SELECT data #>> '{x}' AS x FROM t; CREATE TABLE u (id int PRIMARY KEY, note text DEFAULT 'ENGINE=v8');
            """)
        XCTAssertEqual(pg.tables.map(\.name), ["t", "u"])
        XCTAssertEqual(pg.tables[0].primaryKey, ["id"])
        XCTAssertEqual(names("CREATE TABLE a (id int, p text DEFAULT 'C:\\'); COMMENT ON TABLE a IS '`a`'; CREATE TABLE b (id int);"), ["a", "b"])
        let generated = SQLDDL.read("CREATE TABLE a (id int, note text DEFAULT 'ENGINE=v8', data jsonb, x text GENERATED ALWAYS AS (data #>> '{x}') STORED, y int);")
        XCTAssertEqual(generated.tables.first?.columns.map(\.name), ["id", "note", "data", "x", "y"])
        // MySQL without backticks: a column comment with an escaped quote, a hash comment line.
        XCTAssertEqual(names("CREATE TABLE a (id int PRIMARY KEY, note varchar(10) COMMENT 'user\\'s note'); CREATE TABLE b (id int PRIMARY KEY);"), ["a", "b"])
        XCTAssertEqual(names("# user's table\nCREATE TABLE a (id int);\nCREATE TABLE b (id int);"), ["a", "b"])
    }

    func testMigrationsFolderHasOneDialect() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-dialect-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("CREATE TABLE `a` (`id` int NOT NULL AUTO_INCREMENT, PRIMARY KEY (`id`)) ENGINE=InnoDB;".utf8).write(to: folder.appendingPathComponent("1.sql"))
        try Data("ALTER TABLE a ADD COLUMN note varchar(10) DEFAULT 'it\\'s';\nCREATE TABLE b (id int);".utf8).write(to: folder.appendingPathComponent("2.sql"))
        let schema = try SQLDDL.migrations(folder: folder.path).get()
        XCTAssertEqual(schema.tables.map(\.name), ["a", "b"])
        XCTAssertEqual(schema.tables[0].columns.map(\.name), ["id", "note"])
    }

    func testMigrationsFolderReadsOnlyRegularFiles() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("cmds-files-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("CREATE TABLE a (id int);".utf8).write(to: folder.appendingPathComponent("1.sql"))
        func failure() -> String? {
            if case .failure(let f) = SQLDDL.migrations(folder: folder.path) { return f.message }
            return nil
        }
        // A pipe would wait for ever.
        let pipe = folder.appendingPathComponent("2.sql")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        XCTAssertEqual(failure(), "2.sql is not a regular file")
        try fm.removeItem(at: pipe)
        // A device behind a link.
        try fm.createSymbolicLink(atPath: pipe.path, withDestinationPath: "/dev/zero")
        XCTAssertEqual(failure(), "2.sql is not a regular file")
        try fm.removeItem(at: pipe)
        // Links count with the size of what they point at.
        let big = fm.temporaryDirectory.appendingPathComponent("cmds-big-\(UUID().uuidString).txt")
        defer { try? fm.removeItem(at: big) }
        try Data(repeating: 0x20, count: 11 << 20).write(to: big)
        try fm.createSymbolicLink(atPath: pipe.path, withDestinationPath: big.path)
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent("3.sql").path, withDestinationPath: big.path)
        XCTAssertEqual(failure(), "the migrations are larger than 20 MB")
        try fm.removeItem(at: pipe)
        try fm.removeItem(at: folder.appendingPathComponent("3.sql"))
        try Data([0x41, 0, 0x42]).write(to: pipe)
        XCTAssertEqual(failure(), "2.sql is not a text file")
    }

    func testKeyNamesStayInTheirTables() {
        func uniques(_ schema: DatabaseSchema, _ table: String) -> [[String]] { schema.tables.first { $0.name == table }?.uniques ?? [] }
        let cascade = SQLDDL.read("""
            CREATE TABLE a(id int PRIMARY KEY); CREATE TABLE b(id int, a_id int NOT NULL REFERENCES a(id));
            DROP TABLE a CASCADE; CREATE TABLE a(id int PRIMARY KEY);
            """)
        XCTAssertEqual(keys(cascade, "b"), [])
        let index = """
            CREATE TABLE x(id int PRIMARY KEY, email text UNIQUE); CREATE TABLE y(id int PRIMARY KEY, email text UNIQUE);
            CREATE INDEX email ON x (email);
            """
        let unscoped = SQLDDL.read(index + "DROP INDEX email;")
        XCTAssertEqual(uniques(unscoped, "x"), [["email"]])
        XCTAssertEqual(uniques(unscoped, "y"), [["email"]])
        let scoped = SQLDDL.read(index + "DROP INDEX email ON x;")
        XCTAssertEqual(uniques(scoped, "x"), [])
        XCTAssertEqual(uniques(scoped, "y"), [["email"]])
        let mysql = SQLDDL.read("""
            CREATE TABLE p (id int PRIMARY KEY); CREATE TABLE c (id int, p_id int, FOREIGN KEY (p_id) REFERENCES p (id));
            ALTER TABLE c DROP FOREIGN KEY c_ibfk_1;
            """)
        XCTAssertEqual(keys(mysql, "c"), [])
        let later = SQLDDL.read("CREATE TABLE b (id int, a_id INT REFERENCES a(id)); CREATE TABLE a (id int PRIMARY KEY); ALTER TABLE a RENAME TO a2;")
        XCTAssertEqual(later.tables.map(\.name), ["b", "a2"])
        XCTAssertEqual(keys(later, "b"), ["a_id->a2"])
        let typed = SQLDDL.read("CREATE TABLE g (id int, spatial geometry(Point), key varchar(10), KEY idx (id), SPATIAL INDEX sp (spatial));")
        XCTAssertEqual(typed.tables.first?.columns.map(\.name), ["id", "spatial", "key"])
    }

    func testLongDelimitersAndWords() {
        let words = String(repeating: "aaaaaaaaaaaaaaaa ", count: 20_000)
        let start = Date()
        let schema = SQLDDL.read("DELIMITER aaaaaaaaaaaaaaab\nCREATE TABLE a (id int)aaaaaaaaaaaaaaab\nSELECT \(words)aaaaaaaaaaaaaaab\n")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(schema.tables.map(\.name), ["a"])
    }

    func testThirdReviewCases() {
        func uniques(_ schema: DatabaseSchema, _ table: String) -> [[String]] { schema.tables.first { $0.name == table }?.uniques ?? [] }
        // MySQL index lines named like types stay indexes.
        let ev = SQLDDL.read("CREATE TABLE `ev` (id int PRIMARY KEY, time datetime, year int, INDEX time (time), KEY year (year), KEY point (year));")
        XCTAssertEqual(ev.tables.first?.columns.map(\.name), ["id", "time", "year"])
        // Quoted names differing in case are two columns.
        let cased = SQLDDL.read(#"CREATE TABLE t (id int PRIMARY KEY, "Email" text, email text NOT NULL); ALTER TABLE t DROP COLUMN "Email";"#)
        XCTAssertEqual(cased.tables.first?.columns.map(\.name), ["id", "email"])
        // MySQL keeps an index name when its column is renamed.
        let renamed = SQLDDL.read("CREATE TABLE `t` (id int PRIMARY KEY, a int, UNIQUE (a)); ALTER TABLE t RENAME COLUMN a TO b; ALTER TABLE t DROP INDEX a;")
        XCTAssertEqual(uniques(renamed, "t"), [])
        // MySQL renames its foreign key names with the table.
        let ibfk = SQLDDL.read("CREATE TABLE p (id int PRIMARY KEY); CREATE TABLE c (id int, p_id int, FOREIGN KEY (p_id) REFERENCES p (id)); RENAME TABLE c TO d; ALTER TABLE d DROP FOREIGN KEY d_ibfk_1;")
        XCTAssertEqual(keys(ibfk, "d"), [])
        // Unmarked MySQL: a hash comment without a space, an escaped quote.
        XCTAssertEqual(SQLDDL.read("#user's table\nCREATE TABLE a (id int);\nCREATE TABLE b (id int);").tables.map(\.name), ["a", "b"])
        XCTAssertEqual(SQLDDL.read("CREATE TABLE a (id int, n varchar(9) DEFAULT 'it\\'s'); CREATE TABLE b (id int);").tables.map(\.name), ["a", "b"])
        // PostgreSQL's #> at a line start stays an operator.
        let pg = SQLDDL.read("CREATE VIEW v AS SELECT data\n#> '{a}' AS x FROM t; CREATE TABLE u (id int);")
        XCTAssertEqual(pg.tables.map(\.name), ["u"])
    }

    func testRender() {
        let tokens = SQLTokens.statements("x numeric ( 10 , 2 ) int [ ] timestamp with time zone").first!.tokens
        XCTAssertEqual(SQLDDL.Cursor.render(tokens), "x numeric(10, 2) int[] timestamp with time zone")
    }
}
