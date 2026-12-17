import CmdsCore
import Foundation

// `cmds er`: generated diagrams (#855, docs/internals/maps-detail.md Phase 2). Runs in the CLI only: no app, no socket.
extension CLI {
    static let erUsage = "cmds er SOURCE [--out FILE] [--marker NAME] [--keys-only] [--tables A,B]"

    /// The schema of SOURCE by its kind (maps-detail.md Phase 2 "Choosing a reader").
    /// The `.prisma` files under `folder` (subfolders too, not `migrations` or hidden ones), regular files only, each
    /// once (a link to a file already listed is left out), in natural order.
    static func prismaFiles(in folder: String) -> [String] {
        let root = URL(fileURLWithPath: folder)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var seen: Set<String> = []
        var files: [String] = []
        for case let url as URL in walk {
            if url.lastPathComponent == "migrations" || url.lastPathComponent == "node_modules" { walk.skipDescendants(); continue }
            guard url.pathExtension.lowercased() == "prisma" else { continue }
            let real = url.resolvingSymlinksInPath()
            guard (try? real.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true, seen.insert(real.path).inserted else { continue }
            files.append(url.path)
            if files.count > 10_000 { break }
        }
        return files.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func readSchema(_ source: String) throws -> DatabaseSchema {
        if source == "-" {
            let data = FileHandle.standardInput.readData(ofLength: SQLDDL.maxBytes + 1)
            guard data.count <= SQLDDL.maxBytes else { throw CLIError.failure("stdin is larger than 20 MB") }
            if SQLiteSchema.isSQLite(data.prefix(16)) { throw CLIError.failure("give a SQLite database as a file path, not on stdin") }
            guard !data.contains(0) else { throw CLIError.failure("stdin is not SQL text") }
            return SQLDDL.read(String(decoding: data, as: UTF8.self))
        }
        let path = absolutePath(source)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { throw CLIError.failure("no such file: \(source)") }
        func text(_ file: String, limit: Int = SQLDDL.maxBytes) throws -> (text: String, bytes: Int) {
            switch SQLDDL.readText(file, limit: limit, tooLarge: "\(source) is larger than 20 MB") {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success(let read): return read
            }
        }
        if isFolder.boolValue {
            // A Rails db folder; a Prisma schema in several files (a .prisma file at the top, then subfolders too); else
            // migrations. A .prisma file deeper down (vendored code) does not make a folder Prisma's.
            let rails = (path as NSString).appendingPathComponent("schema.rb")
            if FileManager.default.fileExists(atPath: rails) { return RailsSchema.read(try text(rails).text) }
            let top = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            let prisma = top.contains { $0.lowercased().hasSuffix(".prisma") && !$0.hasPrefix(".") } ? prismaFiles(in: path) : []
            if !prisma.isEmpty {
                var texts: [String] = []
                var total = 0
                for file in prisma {
                    let read = try text(file, limit: SQLDDL.maxBytes - total)
                    total += read.bytes
                    texts.append(read.text)
                }
                return PrismaSchema.read(files: texts)
            }
            switch SQLDDL.migrations(folder: path) {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success(let schema): return schema
            }
        }
        let name = (path as NSString).lastPathComponent.lowercased()
        if name.hasSuffix(".prisma") { return PrismaSchema.read(try text(path).text) }
        if name.hasSuffix(".rb") { return RailsSchema.read(try text(path).text) }
        guard let handle = FileHandle(forReadingAtPath: path) else { throw CLIError.failure("cannot read \(source)") }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 16)) ?? Data()
        if SQLiteSchema.isSQLite(head) {
            switch SQLiteSchema.read(path: path) {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success(let schema): return schema
            }
        }
        let rest = (try? handle.read(upToCount: SQLDDL.maxBytes + 1 - head.count)) ?? Data()
        let data = head + rest
        guard data.count <= SQLDDL.maxBytes else { throw CLIError.failure("\(source) is larger than 20 MB") }
        guard !data.contains(0) else { throw CLIError.failure("\(source) is neither a SQLite database nor SQL text") }
        return SQLDDL.read(String(decoding: data, as: UTF8.self))
    }

    static let mapCommands: [Command] = [
        Command(name: "er", usage: "er SOURCE [--out FILE] [--marker NAME] [--keys-only] [--tables A,B]",
                summary: "Write an ER diagram (Mermaid erDiagram) from a SQLite database, SQL schema, migrations, Prisma or Rails schema.",
                details: """
                    SOURCE is one of:
                      a SQLite file, opened read-only and immutable: cmds never writes to it, locks it or reads its
                      rows, and never opens its views or virtual tables (they are listed by name in a comment);
                      a SQL file (pg_dump --schema-only, mysqldump --no-data, sqlite3 .schema): CREATE TABLE,
                      ALTER TABLE, CREATE UNIQUE INDEX and DROP statements are read in order, never run;
                      a migrations folder: its .sql files (and */migration.sql) in name order, *.down.sql left out;
                      a Prisma schema: schema.prisma, or a folder of .prisma files (models, @map, @id, @unique,
                      @relation, and the join tables of implicit many-to-many relations);
                      a Rails db/schema.rb, read as text and never run (create_table, t.index, add_index,
                      add_foreign_key);
                      - for SQL on stdin, e.g. pg_dump --schema-only mydb | cmds er - (cmds never asks for a password).
                    Columns, types and keys become attributes; each foreign key becomes a relationship from the table
                    holding it: }o--|| required, }o--o| nullable, |o-- when the key is also unique, and a solid line
                    only when the key is inside the table's primary key. Names Mermaid would not read get a safe name
                    (T1, T2…) with the real name shown.
                    Prints a ```mermaid block. --out FILE writes it into a Markdown file instead, between
                    <!-- cmds:NAME --> and <!-- /cmds:NAME --> (NAME from --marker, default er): running it again
                    replaces only that block, and a file changed meanwhile is not written. --keys-only keeps only key
                    columns; --tables keeps the named tables and the keys between them.
                    """,
                options: ["out", "marker", "tables"], flags: ["keys-only"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: erUsage)
            let source = ctx.args.positionals[0]
            let marker = ctx.args[option: "marker"] ?? "er"
            if ctx.args[option: "marker"] != nil, ctx.args[option: "out"] == nil { throw CLIError.usage("--marker needs --out FILE") }
            guard MapFile.isValidMarker(marker) else { throw CLIError.usage("--marker: letters, digits, - and _ (up to 64)") }
            var schema = try readSchema(source)
            if let tables = ctx.args[option: "tables"] {
                let names = tables.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard !names.isEmpty else { throw CLIError.usage("--tables: give table names separated by commas") }
                switch schema.only(names) {
                case .failure(let failure): throw CLIError.failure(failure.message)
                case .success(let only): schema = only
                }
            }
            if ctx.args.has("keys-only") { schema = schema.keysOnly() }
            guard !schema.tables.isEmpty else { throw CLIError.failure("\(source) has no tables cmds can read") }
            let output: ERText.Output
            switch ERText.write(schema) {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success(let written): output = written
            }
            for warning in schema.warnings { printError("warning: \(warning)") }
            if output.tooLongForMermaid {
                printError("warning: longer than the \(ERText.Output.mermaidTextLimit) characters Mermaid draws by default (GitHub too); try --keys-only or --tables")
            }
            if output.tooLargeToPreview {
                printError("warning: \(output.items) items; cmds' preview draws up to \(MermaidMap.maxItemsPerDocument) per file (try --keys-only or --tables)")
            }
            guard let out = ctx.args[option: "out"] else {
                print(output.lines.joined(separator: "\n"))
                return
            }
            let outPath = absolutePath(out)
            switch MapFile.replaceBlock(path: outPath, marker: marker, with: output.lines) {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success(let outcome):
                switch outcome {
                case .created: print("created \(out)")
                case .replaced: print("updated the \(marker) block in \(out)")
                case .appended: print("added the \(marker) block to \(out)")
                case .unchanged: print("\(out) is up to date")
                }
            }
        },
    ]
}
