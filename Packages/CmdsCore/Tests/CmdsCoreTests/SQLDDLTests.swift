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
            # mysql comment; here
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
        XCTAssertEqual(schema.tables.map(\.name), ["users", "sqlite_sequence", "posts"])
        XCTAssertEqual(schema.tables[1].columns.map(\.type), ["", ""])
        XCTAssertEqual(schema.tables[2].foreignKeys.first?.parent, "users")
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
        XCTAssertTrue(schema.notRead.contains { $0.hasPrefix("a statement nested too deep (line 1)") }, "\(schema.notRead)")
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

    func testRender() {
        let tokens = SQLTokens.statements("x numeric ( 10 , 2 ) int [ ] timestamp with time zone").first!.tokens
        XCTAssertEqual(SQLDDL.Cursor.render(tokens), "x numeric(10, 2) int[] timestamp with time zone")
    }
}
