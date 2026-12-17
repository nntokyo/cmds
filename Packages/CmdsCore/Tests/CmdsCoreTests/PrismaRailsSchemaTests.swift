import Foundation
import XCTest
@testable import CmdsCore

final class PrismaSchemaTests: XCTestCase {
    private func keys(_ schema: DatabaseSchema, _ table: String) -> [String] {
        (schema.tables.first { $0.name == table }?.foreignKeys ?? []).map { key in
            key.columns.joined(separator: ",") + "->" + key.parent + (key.parentColumns.map { "(" + $0.joined(separator: ",") + ")" } ?? "")
        }
    }

    let schema = """
        // A blog.
        datasource db {
          provider = "postgresql"
          url      = env("DATABASE_URL")
        }

        generator client {
          provider = "prisma-client-js"
        }

        enum Role {
          USER
          ADMIN
        }

        model User {
          id        Int      @id @default(autoincrement())
          email     String   @unique
          name      String?  @db.VarChar(200) // "display name"
          role      Role     @default(USER)
          tags      String[]
          posts     Post[]
          profile   Profile?
          manager   User?    @relation("Reports", fields: [managerId], references: [id])
          managerId Int?     @map("manager_id")
          reports   User[]   @relation("Reports")
          area      Unsupported("circle")?

          @@map("users")
        }

        model Profile {
          id     Int    @id @default(autoincrement())
          bio    String
          user   User   @relation(fields: [userId], references: [id], onDelete: Cascade)
          userId Int    @unique @map("user_id")
        }

        model Post {
          id         String     @id @default(uuid())
          title      String
          author     User       @relation(fields: [authorId], references: [id])
          authorId   Int
          categories Category[]

          @@index([
            authorId,
            title
          ])
          @@unique([authorId, title(sort: Desc)])
        }

        model Category {
          id    Int    @id
          posts Post[]
        }

        model Membership {
          userId Int
          teamId Int
          @@id([userId, teamId])
        }

        view ActiveUser {
          id Int @unique
        }
        """

    func testModelsFieldsAndKeys() {
        let s = PrismaSchema.read(schema)
        XCTAssertEqual(s.tables.map(\.name), ["users", "Profile", "Post", "Category", "Membership", "_CategoryToPost"])
        let users = s.tables[0]
        XCTAssertEqual(users.columns.map(\.name), ["id", "email", "name", "role", "tags", "manager_id", "area"])
        XCTAssertEqual(users.columns.map(\.type), ["Int", "String", "String", "Role", "String[]", "Int", #"Unsupported("circle")"#])
        XCTAssertEqual(users.columns.map(\.notNull), [true, true, false, true, true, false, false])
        XCTAssertEqual(users.primaryKey, ["id"])
        XCTAssertEqual(users.uniques, [["email"]])
        XCTAssertEqual(keys(s, "users"), ["manager_id->users(id)"])
        XCTAssertEqual(keys(s, "Profile"), ["user_id->users(id)"])
        XCTAssertEqual(s.tables[1].uniques, [["user_id"]])
        XCTAssertEqual(s.tables[2].uniques, [["authorId", "title"]])
        XCTAssertEqual(s.tables[4].primaryKey, ["userId", "teamId"])
        let join = s.tables[5]
        XCTAssertEqual(join.columns.map(\.name), ["A", "B"])
        XCTAssertEqual(join.columns.map(\.type), ["Int", "String"])
        XCTAssertEqual(keys(s, "_CategoryToPost"), ["A->Category(id)", "B->Post(id)"])
        XCTAssertEqual(s.notRead, ["view ActiveUser"])
    }

    func testNamedManyToManyAndSeveralFiles() {
        let a = "model Tag {\n  id Int @id\n  items Item[] @relation(\"ItemTags\")\n}"
        let b = "model Item {\n  id Int @id\n  tags Tag[] @relation(\"ItemTags\")\n}"
        let s = PrismaSchema.read(files: [a, b])
        XCTAssertEqual(s.tables.map(\.name), ["Tag", "Item", "_ItemTags"])
        XCTAssertEqual(keys(s, "_ItemTags"), ["A->Item(id)", "B->Tag(id)"])
    }

    func testMapWithNameArgumentAndLargeSchemasStayFast() {
        let s = PrismaSchema.read("model User {\n  id Int @id\n  authorId Int @map(name: \"author_id\")\n  @@map(name: \"users\")\n}")
        XCTAssertEqual(s.tables.first?.name, "users")
        XCTAssertEqual(s.tables.first?.columns.map(\.name), ["id", "author_id"])
        var many = ""
        for i in 0..<5_000 { many += "model M\(i) {\n  id Int @id\n  x Int\n}\n" }
        var wide = "model W {\n  id Int @id\n"
        for i in 0..<5_000 { wide += "  f\(i) Int\n" }
        wide += "  @@unique([" + (0..<5_000).map { "f\($0)" }.joined(separator: ", ") + "])\n}\n"
        let start = Date()
        XCTAssertEqual(PrismaSchema.read(many).tables.count, 5_000)
        XCTAssertEqual(PrismaSchema.read(wide).tables.first?.uniques.first?.count, 5_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testDiagramReadsBack() throws {
        let output = try ERText.write(PrismaSchema.read(schema)).get()
        XCTAssertTrue(output.lines.contains("  Post }o..|| users : \"authorId\""))
        XCTAssertTrue(output.lines.contains("  _CategoryToPost }o..|| Category : \"A\""))
    }
}

final class RailsSchemaTests: XCTestCase {
    private func keys(_ schema: DatabaseSchema, _ table: String) -> [String] {
        (schema.tables.first { $0.name == table }?.foreignKeys ?? []).map { key in
            key.columns.joined(separator: ",") + "->" + key.parent
        }
    }

    let schema = #"""
        # This file is auto-generated from the current state of the database.
        ActiveRecord::Schema[7.1].define(version: 2024_05_01_120000) do
          # These are extensions that must be enabled in order to support this database
          enable_extension "plpgsql"

          create_table "accounts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
            t.string "name", null: false
            t.timestamps
          end

          create_table "people", force: :cascade do |t|
            t.uuid "account_id", null: false
            t.string "email", null: false
            t.string "nicknames", default: [], array: true
            t.jsonb "settings", default: {}, null: false
            t.datetime "created_at", null: false
            t.index "lower((email)::text)", name: "index_people_on_lower_email", unique: true
            t.index ["account_id", "email"], name: "index_people_on_account_id_and_email", unique: true
            t.index ["email"], name: "index_people_on_email", where: "(deleted_at IS NULL)", unique: true
          end

          create_table "categories_posts", id: false, force: :cascade do |t|
            t.bigint "category_id", null: false
            t.bigint "post_id", null: false
          end

          create_table "posts", force: :cascade do |t|
            t.bigint "person_id"
            t.bigint "editor_id"
            t.text "body"
            t.index ["person_id"], name: "index_posts_on_person_id"
          end

          create_table "countries", primary_key: "code", id: :string, force: :cascade do |t|
            t.string "name"
          end

          create_table "line_items", primary_key: ["order_id", "position"], force: :cascade do |t|
            t.bigint "order_id", null: false
            t.integer "position", null: false
          end

          create_view "recent_posts", sql_definition: <<-SQL
              SELECT posts.id,
                 posts.body
                FROM posts
               WHERE (posts.id > 10);
          SQL

          add_index "posts", ["body"], unique: true
          add_foreign_key "people", "accounts"
          add_foreign_key "posts", "people"
          add_foreign_key "posts", "people", column: "editor_id"
          add_foreign_key "categories_posts", "posts"
          add_foreign_key "categories_posts", "categories"
        end
        """#

    func testTablesColumnsAndKeys() {
        let s = RailsSchema.read(schema)
        XCTAssertEqual(s.tables.map(\.name), ["accounts", "people", "categories_posts", "posts", "countries", "line_items"])
        XCTAssertEqual(s.tables[0].columns.map(\.name), ["id", "name", "created_at", "updated_at"])
        XCTAssertEqual(s.tables[0].columns[0].type, "uuid")
        XCTAssertEqual(s.tables[0].columns.map(\.notNull), [true, true, true, true])
        let people = s.tables[1]
        XCTAssertEqual(people.columns.map(\.name), ["id", "account_id", "email", "nicknames", "settings", "created_at"])
        XCTAssertEqual(people.columns.map(\.type), ["bigint", "uuid", "string", "string[]", "jsonb", "datetime"])
        XCTAssertEqual(people.uniques, [["account_id", "email"]], "expression and partial indexes are not keys")
        XCTAssertEqual(s.tables[2].primaryKey, [])
        XCTAssertEqual(s.tables[3].uniques, [["body"]])
        XCTAssertEqual(s.tables[4].columns.map(\.name), ["code", "name"])
        XCTAssertEqual(s.tables[4].primaryKey, ["code"])
        XCTAssertEqual(s.tables[5].primaryKey, ["order_id", "position"])
        XCTAssertEqual(s.tables[5].columns.map(\.name), ["order_id", "position"])
        XCTAssertEqual(keys(s, "people"), ["account_id->accounts"])
        XCTAssertEqual(keys(s, "posts"), ["person_id->people", "editor_id->people"])
        XCTAssertEqual(keys(s, "categories_posts"), ["post_id->posts", "category_id->categories"])
        XCTAssertEqual(s.notRead, ["view recent_posts"])
    }

    func testSecondReviewCases() {
        let s = RailsSchema.read("""
            create_table "orders", primary_key: ["shop_id", "id"], force: :cascade do |t|
              t.bigint "shop_id", null: false
              t.bigint "id", null: false
            end
            create_table "items", id: { :type => :string, limit: 36 }, force: :cascade do |t|
              t.bigint "shop_id"
              t.bigint "order_id"
              t.virtual "total", type: :decimal, as: "1", stored: true
              t.string "email", :null => false
              t.string :"odd name"
              t.references :buyer, foreign_key: { to_table: :orders }
            end
            add_foreign_key "items", "orders", column: ["shop_id", "order_id"], primary_key: ["shop_id", "id"]
            add_foreign_key "items", "orders", column: "buyer_id"
            """)
        let items = s.tables[1]
        XCTAssertEqual(items.columns.map(\.name), ["id", "shop_id", "order_id", "total", "email", "odd name", "buyer_id"])
        XCTAssertEqual(items.columns.map(\.type), ["string", "bigint", "bigint", "decimal", "string", "string", "bigint"])
        XCTAssertEqual(items.columns[4].notNull, true)
        XCTAssertEqual(items.foreignKeys, [.init(columns: ["buyer_id"], parent: "orders"),
                                           .init(columns: ["shop_id", "order_id"], parent: "orders", parentColumns: ["shop_id", "id"])])
    }

    func testCRLFHeredocsAndNestingStayRead() {
        let crlf = "create_view \"v\", sql_definition: <<-SQL\r\n  SELECT 1;\r\n  SQL\r\ncreate_table \"users\" do |t|\r\n  t.string \"name\"\r\nend\r\n"
        let s = RailsSchema.read(crlf)
        XCTAssertEqual(s.tables.map(\.name), ["users"])
        XCTAssertEqual(s.notRead, ["view v"])
        let deep = "create_table \"x\" do |t|\n  t.index " + String(repeating: "[", count: 20_000) + "\"a\"" + String(repeating: "]", count: 20_000) + ", unique: true\nend\n"
        let start = Date()
        XCTAssertEqual(RailsSchema.read(deep).tables.map(\.name), ["x"])
        var many = ""
        for i in 0..<10_000 { many += "create_table \"t\(i)\" do |t|\n  t.bigint \"t\(i + 1)_id\"\nend\n" }
        for i in 0..<10_000 { many += "add_foreign_key \"t\(i)\", \"t\(i + 1)\"\n" }
        let read = RailsSchema.read(many)
        XCTAssertEqual(read.tables.count, 10_000)
        XCTAssertEqual(read.tables[0].foreignKeys.first?.columns, ["t1_id"])
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testGuessedColumnIsListed() {
        let s = RailsSchema.read("""
            create_table "a" do |t|
            end
            add_foreign_key "a", "boxes"
            """)
        XCTAssertEqual(keys(s, "a"), ["box_id->boxes"])
        XCTAssertEqual(s.notRead, ["foreign key a → boxes (column box_id not found)"])
    }

    func testMigrationStyleReferences() {
        let s = RailsSchema.read("""
            create_table(:comments) do |t|
              t.references :post, null: false, foreign_key: true
              t.belongs_to :owner, polymorphic: true
              t.string :title, :subtitle
            end
            """)
        XCTAssertEqual(s.tables.first?.columns.map(\.name), ["id", "post_id", "owner_id", "owner_type", "title", "subtitle"])
        XCTAssertEqual(keys(s, "comments"), ["post_id->posts"])
    }

    func testSingulars() {
        XCTAssertEqual(RailsSchema.singulars("people").first, "person")
        XCTAssertEqual(RailsSchema.singulars("categories").first, "category")
        XCTAssertEqual(RailsSchema.singulars("boxes").first, "box")
        XCTAssertEqual(RailsSchema.singulars("users").first, "user")
        XCTAssertEqual(RailsSchema.plural("category"), "categories")
    }
}
