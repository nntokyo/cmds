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
            let marker = try mapMarker(ctx, default: "er")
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
            try writeBlock(output.lines, out: ctx.args[option: "out"], marker: marker)
        },
        Command(name: "roadmap", usage: roadmapUsage,
                summary: "Write a roadmap (Mermaid gantt) from GitHub issues and the start and target dates of a GitHub Project.",
                details: """
                    Reads the issues with your own gh (GitHub CLI; cmds keeps no token): --repo OWNER/NAME, else the
                    repository of this folder; --state open (default), closed or all; --limit N (default 200, up to
                    1000). Dates come from GitHub Project N (--project N, owned by --owner, default the repository's
                    owner): the date fields named Start date or Start, and Target date or Target (rename with
                    --start-field and --target-field). One date gives a one-day bar. Issues without dates are listed
                    in a closing comment, not drawn.
                    Closed issues are done; an open issue whose start has passed is active. Sections: one per label
                    given with --label A,B (an issue goes under the first it has; the rest under Other), else one per
                    milestone when issues have them. --title T names the chart.
                    Prints a ```mermaid block; --out FILE and --marker NAME (default roadmap) as in `cmds er`.
                    Titles are written as text, never as Mermaid syntax.
                    --every SECONDS (60 to 86400, with --out) writes it again at that interval until Ctrl-C; a failure
                    on the first run stops it, later ones are reported.
                    """,
                options: ["repo", "project", "owner", "start-field", "target-field", "label", "state", "limit", "title", "out", "marker", "every"]) { ctx in try repeating(ctx) { ctx in
            try ctx.args.expectPositionals(0...0, usage: roadmapUsage)
            let marker = try mapMarker(ctx, default: "roadmap")
            let state = ctx.args[option: "state"] ?? "open"
            guard ["open", "closed", "all"].contains(state) else { throw CLIError.usage("--state: open, closed or all") }
            let limit = try ctx.args.int("limit") ?? 200
            guard (1...1000).contains(limit) else { throw CLIError.usage("--limit: 1 to 1000") }
            let project = try ctx.args.int("project")
            if let project, project < 1 { throw CLIError.usage("--project: a project number") }
            for name in ["start-field", "target-field", "owner"] where ctx.args[option: name] != nil && project == nil {
                throw CLIError.usage("--\(name) needs --project N")
            }
            let labels = (ctx.args[option: "label"] ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let gh = IssueTool.findGH(environment: ctx.environment) else {
                throw CLIError.failure("gh (GitHub CLI) is not installed; see https://cli.github.com")
            }
            let folder = FileManager.default.currentDirectoryPath
            func runGH(_ arguments: [String]) throws -> Data { try ghData(gh, arguments, folder: folder) }
            var repository = ctx.args[option: "repo"] ?? ""
            if repository.isEmpty {
                repository = String(decoding: try runGH(["repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"]), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") }) else {
                throw CLIError.usage("--repo: OWNER/NAME")
            }
            var issues: [IssueRecord]
            switch RoadmapSource.issues(fromIssueList: try runGH(["issue", "list", "--repo", repository, "--state", state,
                                                                    "--limit", String(limit), "--json", "number,title,state,milestone,labels"])) {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success(let read): issues = read
            }
            if let project {
                let owner = ctx.args[option: "owner"] ?? String(parts[0])
                guard !owner.isEmpty, !owner.hasPrefix("-") else { throw CLIError.usage("--owner: a user or organization") }
                let startFields = ctx.args[option: "start-field"].map { [$0] } ?? ["start date", "start"]
                let targetFields = ctx.args[option: "target-field"].map { [$0] } ?? ["target date", "target"]
                let items = try runGH(["project", "item-list", String(project), "--owner", owner, "--format", "json", "--limit", "1000"])
                if let list = ((try? JSONSerialization.jsonObject(with: items)) as? [String: Any])?["items"] as? [Any], list.count >= 1000 {
                    printError("warning: project \(project) has 1,000 items or more; dates were read for the first 1,000 only")
                }
                switch RoadmapSource.projectDates(fromItemList: items, repository: repository, startFields: startFields, targetFields: targetFields) {
                case .failure(let failure): throw CLIError.failure(failure.message)
                case .success(let dates):
                    for index in issues.indices {
                        if let found = dates[issues[index].number] { (issues[index].start, issues[index].target) = found }
                    }
                }
            }
            let output: RoadmapSource.Output
            switch RoadmapSource.write(issues, labels: labels, title: ctx.args[option: "title"], today: .today()) {
            case .failure(let failure):
                throw CLIError.failure(project == nil && !issues.isEmpty ? "\(failure.message); dates come from a GitHub Project: add --project N" : failure.message)
            case .success(let written): output = written
            }
            if output.tooLargeToPreview {
                printError("warning: \(output.items) bars; cmds' preview draws up to \(MermaidMap.maxItemsPerDocument) per file (try --label or --limit)")
            }
            try writeBlock(output.lines, out: ctx.args[option: "out"], marker: marker)
        } },
        Command(name: "team map", usage: teamMapUsage,
                summary: "Write the team board as a Mermaid mindmap: groups, agent panes, their states and open orders.",
                details: """
                    One branch per sidebar group, one node per agent pane (id, tag, workspace, kind, state and for how
                    long; --all adds every terminal pane) and under it the instructions from `cmds team send` still
                    waiting or with a check to come. Never any text read from a pane. Workspace and group names are
                    written only when Settings › Agents › Orchestration › "Show agents the panes' last lines" is on;
                    otherwise workspaces are their ids and groups are numbered.
                    Prints a ```mermaid block; --out FILE and --marker NAME (default team) as in `cmds er`. It
                    describes this Mac's panes: keep the file outside a repository you share.
                    --every SECONDS (60 to 86400, with --out) writes it again at that interval until Ctrl-C.
                    """,
                options: ["group", "out", "marker", "every"], flags: ["all"]) { ctx in try repeating(ctx) { ctx in
            try ctx.args.expectPositionals(0...0, usage: teamMapUsage)
            let marker = try mapMarker(ctx, default: "team")
            // As an agent asks: the answer says whether the user allows names (paneText).
            let result = try callNewMethod(ctx, "team.status", [
                "all": ctx.args.has("all") ? .bool(true) : nil,
                "group": ctx.args[option: "group"].map { .string($0) },
                "pane": ctx.envPane.map { .string($0) },
                "forAgent": .bool(true),
            ])
            let board = try perform { try result.decode(TeamBoardInfo.self) }
            let orders = try perform { try (try callNewMethod(ctx, "team.orders", [:])["orders"] ?? .array([])).decode([TeamOrder].self) }
            let output: TeamMapSource.Output
            switch TeamMapSource.write(board, orders: orders, names: board.paneText) {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success(let written): output = written
            }
            if output.tooLargeToPreview {
                printError("warning: \(output.items) nodes; cmds' preview draws up to \(MermaidMap.maxItemsPerDocument) per file (try --group)")
            }
            try writeBlock(output.lines, out: ctx.args[option: "out"], marker: marker)
        } },
        Command(name: "map add", usage: mapAddUsage,
                summary: "Add a node to a Mermaid mindmap in a Markdown file, under the node with that label.",
                details: """
                    Adds TEXT as the last child of the node whose label is exactly LABEL (as the preview shows it, with
                    entity codes such as #58; decoded), indented two spaces more. The label must name one node in the
                    file's ```mermaid mindmap blocks; otherwise nothing is written and the lines of the candidates are
                    listed. TEXT is written as text, never as Mermaid syntax. The file is changed in place only when it
                    is still as it was read, and only after the edited map reads back (#852).
                    """,
                options: ["under"]) { ctx in
            // After `--`, a TEXT may start with "-".
            let words = ctx.args.positionals + (ctx.args.rest ?? [])
            guard words.count == 2 else { throw CLIError.usage(mapAddUsage) }
            guard let under = ctx.args[option: "under"]?.trimmingCharacters(in: .whitespacesAndNewlines), !under.isEmpty else {
                throw CLIError.usage(mapAddUsage)
            }
            let file = words[0], text = words[1]
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CLIError.usage("TEXT is empty") }
            switch MapFile.rewrite(path: absolutePath(file), { content in
                MapEdit.addNode(in: content, under: under, label: text).map { (text: $0, outcome: .replaced) }
                    .mapError { MapFile.Failure("\(file): \($0.message)") }
            }) {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success: print("added “\(text)” under “\(under)” in \(file)")
            }
        },
        Command(name: "map done", usage: mapDoneUsage,
                summary: "Mark a task of a Mermaid gantt chart in a Markdown file done, by its id.",
                details: """
                    Adds the done tag to the task whose id is ID (the value written before its start date, as in
                    `Login page :a1, 2026-12-01, 3d`). Tasks are named by id, never by label. An id used by several tasks
                    or by none writes nothing. A task already done is left as it is. The file is changed in place only
                    when it is still as it was read, and only after the chart reads back with the same dates (#852).
                    """) { ctx in
            let words = ctx.args.positionals + (ctx.args.rest ?? [])
            guard words.count == 2 else { throw CLIError.usage(mapDoneUsage) }
            let file = words[0], id = words[1]
            switch MapFile.rewrite(path: absolutePath(file), { content in
                MapEdit.markDone(in: content, id: id).map { $0.map { (text: $0, outcome: .replaced) } }
                    .mapError { MapFile.Failure("\(file): \($0.message)") }
            }) {
            case .failure(let failure): throw CLIError.failure(failure.message)
            case .success(.unchanged): print("\(id) is already done in \(file)")
            case .success: print("marked \(id) done in \(file)")
            }
        },
    ]

    static let roadmapUsage = "cmds roadmap [--repo OWNER/NAME] [--project N [--owner O] [--start-field F] [--target-field F]] [--label A,B] [--state open|closed|all] [--limit N] [--title T] [--out FILE [--every SECONDS]] [--marker NAME]"
    static let mapAddUsage = "cmds map add FILE --under LABEL [--] TEXT"
    static let mapDoneUsage = "cmds map done FILE [--] ID"
    static let teamMapUsage = "cmds team map [--all] [--group G] [--out FILE [--every SECONDS]] [--marker NAME]"

    /// gh's answer to `arguments` (stdout), run in `folder` with no prompts; at most 60 s.
    static func ghData(_ gh: String, _ arguments: [String], folder: String) throws -> Data {
        let result: IssueTool.Output
        do {
            result = try IssueTool.runProcess(gh, arguments, folder, nil, timeout: 60)
        } catch let failure as IssueTool.Failure {
            throw CLIError.failure(failure.message)
        }
        guard result.status == 0 else {
            let message = result.err.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("auth login") || message.contains("not logged") {
                throw CLIError.failure("gh is not signed in: run gh auth login")
            }
            throw CLIError.failure("gh \(arguments.prefix(2).joined(separator: " ")) failed: \(message.prefix(300))")
        }
        return Data(result.out.utf8)
    }

    /// `--every N` (#852 phase 3): runs `body` now and then every N seconds (60 to 86,400) until interrupted, in this
    /// CLI, not as an app timer; a later run that fails is reported and the next one still comes (the first run's
    /// failure ends it). Needs `--out`. Without `--every`, runs `body` once.
    static func repeating(_ ctx: Context, _ body: (Context) throws -> Void) throws {
        guard ctx.args[option: "every"] != nil else { return try body(ctx) }
        guard let seconds = try ctx.args.int("every"), (60...86_400).contains(seconds) else {
            throw CLIError.usage("--every: seconds, 60 to 86400")
        }
        guard ctx.args[option: "out"] != nil else { throw CLIError.usage("--every needs --out FILE") }
        try Repeater(seconds: seconds).run { try body(ctx) }
    }

    /// The loop of `--every`, with its clock and sleep replaceable for tests.
    struct Repeater {
        var seconds: Int
        var now: () -> Date = Date.init
        /// Sleeps at most this long at a time, so the wall-clock deadline is kept across the Mac's sleep (a sleep is
        /// measured in uptime, which stops while the Mac sleeps).
        var sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
        var report: (String) -> Void = { line in print(line); fflush(stdout) }
        var reportError: (String) -> Void = { printError($0) }
        /// Runs before stopping; nil: forever (tests stop after some runs).
        var runs: Int? = nil

        func run(_ body: () throws -> Void) throws {
            let clock = DateFormatter()
            clock.dateFormat = "HH:mm:ss"
            var deadline = now()
            var count = 0
            while runs.map({ count < $0 }) ?? true {
                // Each run's temporary Foundation objects go with it (a loop may run for days).
                do {
                    try autoreleasepool { try body() }
                } catch {
                    // The first run's error ends it (a wrong option, gh not signed in); later ones are reported.
                    if count == 0 { throw error }
                    reportError("\(clock.string(from: now())) \((error as? CLIError)?.message ?? "\(error)")")
                }
                count += 1
                // From the start of the run, so runs do not drift; one missed while the Mac slept runs once on waking.
                deadline = max(deadline.addingTimeInterval(TimeInterval(seconds)), now())
                report("next at \(clock.string(from: deadline)) (every \(seconds) s; Ctrl-C stops)")
                guard runs.map({ count < $0 }) ?? true else { break }
                while now() < deadline { sleep(min(deadline.timeIntervalSince(now()), 30)) }
            }
        }
    }

    /// `--marker` (only with `--out`), checked; `fallback` without it.
    static func mapMarker(_ ctx: Context, default fallback: String) throws -> String {
        let marker = ctx.args[option: "marker"] ?? fallback
        if ctx.args[option: "marker"] != nil, ctx.args[option: "out"] == nil { throw CLIError.usage("--marker needs --out FILE") }
        guard MapFile.isValidMarker(marker) else { throw CLIError.usage("--marker: letters, digits, - and _ (up to 64)") }
        return marker
    }

    /// Prints the block, or with `out` puts it between the marker's lines in that Markdown file.
    static func writeBlock(_ lines: [String], out: String?, marker: String) throws {
        guard let out else {
            print(lines.joined(separator: "\n"))
            return
        }
        // Ctrl-C waits for the write to end, so a file written in place is never left half done (`--every`).
        var block = sigset_t(), previous = sigset_t()
        sigemptyset(&block)
        sigaddset(&block, SIGINT)
        sigaddset(&block, SIGTERM)
        sigprocmask(SIG_BLOCK, &block, &previous)
        let written = MapFile.replaceBlock(path: absolutePath(out), marker: marker, with: lines)
        sigprocmask(SIG_SETMASK, &previous, nil)
        switch written {
        case .failure(let failure): throw CLIError.failure(failure.message)
        case .success(let outcome):
            switch outcome {
            case .created: print("created \(out)")
            case .replaced: print("updated the \(marker) block in \(out)")
            case .appended: print("added the \(marker) block to \(out)")
            case .unchanged: print("\(out) is up to date")
            }
        }
    }
}
