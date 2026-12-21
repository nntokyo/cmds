import Foundation

/// The slash commands an agent takes, for completion in the chat view's message box (#694): Claude Code's built-in
/// commands, the user's and the project's custom commands (`commands/**/*.md`, `/dir:name` for subfolders) and skills
/// (`skills/<name>/SKILL.md`), and those of enabled Claude Code plugins (`/plugin:name`, #712), with the `description`
/// of their front matter (else their first line of text).
public enum SlashCommands {
    public struct Command: Equatable, Sendable {
        public enum Source: String, Sendable { case builtIn, user, project, skill, plugin }
        /// Without the slash: `compact`, `frontend:review`.
        public var name: String
        public var description: String
        public var source: Source

        public init(name: String, description: String, source: Source) {
            self.name = name
            self.description = description
            self.source = source
        }
    }

    /// Claude Code's own commands (descriptions as its `/help` lists them, shortened).
    public static let claudeBuiltIns: [Command] = [
        ("add-dir", "Add a working directory"), ("agents", "Manage agent configurations"),
        ("bug", "Submit feedback about Claude Code"), ("clear", "Clear conversation history and free up context"),
        ("compact", "Clear history but keep a summary in context"), ("config", "Open the settings"),
        ("context", "Show current context usage"), ("cost", "Show the cost and duration of this session"),
        ("doctor", "Check the health of the installation"), ("exit", "Exit the REPL"),
        ("export", "Export the conversation to a file or the clipboard"), ("help", "Show help and available commands"),
        ("hooks", "Manage hook configurations"), ("ide", "Manage IDE integrations"),
        ("init", "Initialize a CLAUDE.md file with codebase documentation"), ("login", "Sign in with your account"),
        ("logout", "Sign out from your account"), ("mcp", "Manage MCP servers"),
        ("memory", "Edit memory files"), ("model", "Set the AI model"),
        ("permissions", "Manage allow and deny tool permission rules"), ("plugin", "Manage plugins"),
        ("pr-comments", "Get comments from a GitHub pull request"), ("release-notes", "View release notes"),
        ("resume", "Resume a conversation"), ("review", "Review a pull request"),
        ("rewind", "Restore the code and/or conversation to a previous point"), ("security-review", "Review the pending changes for security"),
        ("status", "Show version, model, account and connectivity"), ("statusline", "Set up the status line"),
        ("terminal-setup", "Set up Shift+Enter for new lines"), ("todos", "List the current todo items"),
        ("usage", "Show plan usage limits"), ("vim", "Toggle Vim editing mode"),
    ].map { Command(name: $0.0, description: $0.1, source: .builtIn) }

    /// Everything Claude Code offers in `cwd` with its config folder `configDir` (nil: `~/.claude`): the project's
    /// commands and skills first (they win over the user's of the same name), then the user's, then built-ins; sorted
    /// by name within the result.
    public static func claude(configDir: String?, cwd: String?, home: String = NSHomeDirectory()) -> [Command] {
        let config = URL(fileURLWithPath: configDir ?? (home as NSString).appendingPathComponent(".claude"))
        var found: [Command] = []
        if let cwd {
            let project = URL(fileURLWithPath: cwd).appendingPathComponent(".claude")
            found += commands(in: project.appendingPathComponent("commands"), source: .project)
            found += skills(in: project.appendingPathComponent("skills"))
        }
        found += commands(in: config.appendingPathComponent("commands"), source: .user)
        found += skills(in: config.appendingPathComponent("skills"))
        found += plugins(config: config, cwd: cwd)
        found += claudeBuiltIns
        var seen = Set<String>()
        return found.filter { seen.insert($0.name).inserted }.sorted { $0.name < $1.name }
    }

    /// Claude Code's commands that open a screen of their own when sent without arguments (a picker, a dialog, the
    /// settings): the chat view cannot show or answer it, so the pane shows the CLI for it (#1028).
    public static let claudeScreens: Set<String> = [
        "agents", "bug", "config", "doctor", "export", "feedback", "help", "hooks", "ide", "login", "mcp", "memory",
        "model", "output-style", "permissions", "plugin", "plugins", "resume", "rewind", "settings", "status", "theme",
        "usage",
    ]

    /// Whether `message` is one of `claudeScreens` alone (`/model`; not `/model sonnet`, which sets it at once). Only
    /// with an ASCII `/`: a full-width `／` reaches Claude Code as a command only after `asciiCommand` made it one.
    public static func opensClaudeScreen(_ message: String) -> Bool {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/"), let name = typedName(in: text) else { return false }
        return claudeScreens.contains(name.lowercased())
    }

    /// The commands whose name starts with `typed` (after its slash; case-insensitive), then those containing it.
    public static func matching(_ typed: String, in all: [Command]) -> [Command] {
        let query = typed.lowercased()
        guard !query.isEmpty else { return all }
        let prefix = all.filter { $0.name.lowercased().hasPrefix(query) }
        let inside = all.filter { !$0.name.lowercased().hasPrefix(query) && $0.name.lowercased().contains(query) }
        return prefix + inside
    }

    /// The slash command being typed: the box holds only `/` and a name so far (no space, one line); nil otherwise.
    /// A full-width `／` and full-width letters (a Japanese input method) count as their ASCII forms (#712).
    public static func typedName(in text: String) -> String? {
        guard text.hasPrefix("/") || text.hasPrefix("\u{FF0F}") else { return nil }
        let name = text.dropFirst()
        guard !name.contains(where: { $0.isWhitespace }) else { return nil }
        return asciiWidth(String(name))
    }

    /// Full-width ASCII forms (U+FF01–FF5E) as ASCII; everything else (katakana, kanji) unchanged.
    static func asciiWidth(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (0xFF01...0xFF5E).contains(scalar.value), let ascii = Unicode.Scalar(scalar.value - 0xFEE0) {
                scalars.append(ascii)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// A message starting with a full-width `／` and one of `known`'s names (typed whole, so the list never completed
    /// it) with the ASCII `/` and name Claude Code takes as a command (#712); any other text unchanged.
    public static func asciiCommand(_ text: String, known: [Command]) -> String {
        guard text.hasPrefix("\u{FF0F}") else { return text }
        let rest = text.dropFirst()
        let end = rest.firstIndex(where: { $0.isWhitespace }) ?? rest.endIndex
        let typed = asciiWidth(String(rest[..<end]))
        guard let command = known.first(where: { $0.name.lowercased() == typed.lowercased() }) else { return text }
        return "/" + command.name + rest[end...]
    }

    /// Commands and skills of the Claude Code plugins installed in `config` (`plugins/installed_plugins.json`) and
    /// enabled (`enabledPlugins` of the user's, the project's and the project's local settings, later ones winning;
    /// installed without an entry counts as enabled). A plugin installed for a project only shows in that project.
    /// Named `plugin:command` (the plugin's name from `.claude-plugin/plugin.json`, else its key before `@`).
    static func plugins(config: URL, cwd: String?) -> [Command] {
        let installed = config.appendingPathComponent("plugins/installed_plugins.json")
        guard let data = try? Data(contentsOf: installed),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["plugins"] as? [String: Any] else { return [] }
        var settings = [config.appendingPathComponent("settings.json")]
        if let cwd {
            let project = URL(fileURLWithPath: cwd).appendingPathComponent(".claude")
            settings += [project.appendingPathComponent("settings.json"), project.appendingPathComponent("settings.local.json")]
        }
        var enabled: [String: Bool] = [:]
        for file in settings {
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let map = object["enabledPlugins"] as? [String: Any] else { continue }
            // Only `true` turns a plugin on (a version list or anything else does not).
            for (key, value) in map { enabled[key] = (value as? Bool) == true }
        }
        let here = cwd.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
        var result: [Command] = []
        for (key, value) in entries.sorted(by: { $0.key < $1.key }) where enabled[key] != false {
            let installs = (value as? [[String: Any]]) ?? []
            // A user install anywhere; a project or local install only in its project (or below it).
            guard let install = installs.first(where: { entry in
                let scope = entry["scope"] as? String ?? "user"
                if scope == "user" { return true }
                guard let project = entry["projectPath"] as? String, let here else { return false }
                let root = URL(fileURLWithPath: project).resolvingSymlinksInPath().standardizedFileURL.path
                return here == root || here.hasPrefix(root + "/")
            }), let path = install["installPath"] as? String else { continue }
            let folder = URL(fileURLWithPath: path)
            var name = String(key.split(separator: "@").first ?? Substring(key))
            let manifest = (try? Data(contentsOf: folder.appendingPathComponent(".claude-plugin/plugin.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            if let declared = manifest["name"] as? String, !declared.isEmpty { name = declared }
            // Installed without an enabledPlugins entry: on unless the plugin says `defaultEnabled: false`.
            if enabled[key] == nil, (manifest["defaultEnabled"] as? Bool) == false { continue }
            guard !name.isEmpty, !name.contains(where: { $0.isWhitespace }) else { continue }
            let own = pluginCommands(folder: folder, manifest: manifest) + pluginSkills(folder: folder, manifest: manifest)
            for command in own.prefix(200) {
                result.append(Command(name: name + ":" + command.name, description: command.description, source: .plugin))
            }
            if result.count >= 500 { break }
        }
        return result
    }

    /// A path of the manifest inside the plugin's folder (`./commands/x.md`); nil when it leads outside it.
    private static func inside(_ folder: URL, _ path: String) -> URL? {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let url = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path))
            .resolvingSymlinksInPath().standardizedFileURL
        return url.path == root || url.path.hasPrefix(root + "/") ? url : nil
    }

    /// A plugin's commands: `commands/` (subfolders join the name with `:`, `db:migrate`), or what its manifest's
    /// `commands` gives instead (a path or paths to folders or `.md` files, or a map of names to `{source,
    /// description}`).
    static func pluginCommands(folder: URL, manifest: [String: Any]) -> [Command] {
        func from(_ path: String) -> [Command] {
            guard let url = inside(folder, path) else { return [] }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return [] }
            if isFolder.boolValue { return commands(in: url, source: .plugin, nested: true) }
            guard url.pathExtension == "md" else { return [] }
            let name = url.deletingPathExtension().lastPathComponent
            guard !name.contains(where: { $0.isWhitespace }) else { return [] }
            return [Command(name: name, description: description(file(url)), source: .plugin)]
        }
        switch manifest["commands"] {
        case let path as String: return from(path)
        case let paths as [String]: return paths.prefix(100).flatMap(from)
        case let map as [String: Any]:
            return map.keys.sorted().prefix(200).compactMap { key -> Command? in
                guard !key.contains(where: { $0.isWhitespace }) else { return nil }
                let entry = map[key] as? [String: Any] ?? [:]
                var text = entry["description"] as? String ?? ""
                if text.isEmpty, let source = entry["source"] as? String, let url = inside(folder, source) {
                    text = description(file(url))
                }
                return Command(name: key, description: String(text.prefix(120)), source: .plugin)
            }
        default: return commands(in: folder.appendingPathComponent("commands"), source: .plugin, nested: true)
        }
    }

    /// A plugin's skills: `skills/`, the folders its manifest's `skills` adds (a folder of skills, or one skill's
    /// folder), and a `SKILL.md` at its root when it has no `skills/` folder.
    static func pluginSkills(folder: URL, manifest: [String: Any]) -> [Command] {
        var found = skills(in: folder.appendingPathComponent("skills"))
        let extra: [String] = (manifest["skills"] as? String).map { [$0] } ?? (manifest["skills"] as? [String]) ?? []
        for path in extra.prefix(50) {
            guard let url = inside(folder, path) else { continue }
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("SKILL.md").path) {
                found += skill(at: url)
            } else {
                found += skills(in: url)
            }
        }
        let rootSkill = folder.appendingPathComponent("SKILL.md")
        if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("skills").path),
           FileManager.default.fileExists(atPath: rootSkill.path) {
            found += skill(at: folder)
        }
        return found
    }

    static func commands(in folder: URL, source: Command.Source, nested: Bool = false) -> [Command] {
        // The folder itself may be a symlink (dotfiles): the enumerator does not follow it, so walk its real path.
        // Paths relative to it, as the enumerator gives them (a real path may or may not start with /private).
        let base = folder.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(atPath: base.path) else { return [] }
        var result: [Command] = []
        var visited = 0
        while let relative = walker.nextObject() as? String {
            visited += 1
            if visited > 5000 || result.count >= 500 { break } // a huge tree is not walked whole
            let parts = relative.split(separator: "/").map(String.init)
            if parts.contains(where: { $0.hasPrefix(".") }) { continue } // hidden files and folders
            guard (relative as NSString).pathExtension == "md" else { continue }
            let url = base.appendingPathComponent(relative)
            let stem = (parts.last! as NSString).deletingPathExtension
            // Plugins name nested commands by their folders (`db:migrate`); elsewhere subfolders only label them.
            let name = nested ? (parts.dropLast() + [stem]).joined(separator: ":") : stem
            // A name with blanks cannot be typed as a command.
            guard !name.isEmpty, !name.contains(where: { $0.isWhitespace }) else { continue }
            // Subfolders only label the command in Claude Code ("(project:team)"): the name is the file's.
            var description = Self.description(file(url))
            if parts.count > 1, !nested { description += (description.isEmpty ? "" : " ") + "(\(parts.dropLast().joined(separator: "/")))" }
            result.append(Command(name: name, description: description, source: source))
        }
        return result
    }

    static func skills(in folder: URL) -> [Command] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder.resolvingSymlinksInPath(),
                                                                         includingPropertiesForKeys: nil,
                                                                         options: [.skipsHiddenFiles]) else { return [] }
        return entries.prefix(500).flatMap { skill(at: $0) }
    }

    /// The skill in `folder` (its `SKILL.md`): named by its front matter's `name`, else the folder.
    static func skill(at folder: URL) -> [Command] {
        let path = folder.appendingPathComponent("SKILL.md")
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        let parsed = file(path)
        let name = parsed.front["name"].flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
        guard !name.contains(where: { $0.isWhitespace }) else { return [] }
        return [Command(name: name, description: description(parsed), source: .skill)]
    }

    /// A file's front matter (`key: value` lines between the first two `---` lines; quotes taken off; `>` and `|`
    /// values are the indented lines after them, joined) and the text after it. CRLF and a byte order mark are fine.
    static func file(_ url: URL) -> (front: [String: String], body: [String]) {
        guard var text = head(of: url) else { return ([:], []) }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            return ([:], lines)
        }
        var front: [String: String] = [:]
        var index = 1
        while index < end {
            let line = lines[index]
            index += 1
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("\t") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if [">", "|", ">-", "|-", ">+", "|+"].contains(value) {
                var block: [String] = []
                while index < end, lines[index].hasPrefix(" ") || lines[index].hasPrefix("\t") || lines[index].isEmpty {
                    let piece = lines[index].trimmingCharacters(in: .whitespaces)
                    if !piece.isEmpty { block.append(piece) }
                    index += 1
                }
                value = block.joined(separator: " ")
            } else if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            front[key] = value
        }
        return (front, Array(lines[(end + 1)...]))
    }

    /// `description` of the front matter, else the first line of text (headings without their #), at most 120 characters.
    static func description(_ parsed: (front: [String: String], body: [String])) -> String {
        if let text = parsed.front["description"], !text.isEmpty { return String(text.prefix(120)) }
        let first = parsed.body.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return String(first.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces).prefix(120))
    }

    /// The file's first 8 KB as text.
    private static func head(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 8192) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: Pasted slash commands (#895)

extension SlashCommands {
    /// Claude Code shows a paste longer than this many characters (UTF-16 units, as JavaScript counts) collapsed as
    /// `[Pasted text #1]`, and a line that starts with such a token is sent as a message: the command does not run.
    /// Measured with Claude Code 2.1.349: 800 characters stay typed, 801 collapse.
    public static let maxPastedCommandLength = 800

    /// Why an instruction cmds pastes into an agent (a queued instruction, `team send`) would not run as the slash
    /// command it starts with; nil when it runs, or is not a command Claude Code has. Only a paste longer than
    /// `maxPastedCommandLength` is refused, and only when its first word is a built-in command or one of the user's
    /// commands or skills (`commands`): text that merely starts with a path (`/tmp is full…`) goes as text, as before.
    public static func pastedCommandProblem(_ text: String, commands: () -> [String] = { userCommandNames() }) -> String? {
        guard let pasted = ChatMessageText.pasteable(text) else { return nil }
        let length = pasted.utf16.count
        guard length > maxPastedCommandLength else { return nil }
        let line = pasted.drop { $0 == " " || $0 == "\t" }
        guard line.hasPrefix("/") else { return nil }
        let name = String(line.dropFirst().prefix { !$0.isWhitespace })
        guard !name.isEmpty, claudeBuiltIns.contains(where: { $0.name == name }) || commands().contains(name) else { return nil }
        return "/\(name) with its text is \(length) characters: Claude Code takes more than \(maxPastedCommandLength) pasted characters as pasted text and sends them as a message, so the command does not run; shorten it"
    }

    /// The names of the user's own commands, skills and plugin commands (`~/.claude`; `CLAUDE_CONFIG_DIR` when set).
    public static func userCommandNames() -> [String] {
        let configDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        return claude(configDir: configDir, cwd: nil).map(\.name)
    }
}
