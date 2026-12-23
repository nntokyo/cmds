import Foundation

/// Reads the user's Ghostty config files as `config/Config.zig` does: the default files, those they include
/// (`config-file`), the theme under them.
public struct VTConfigFile {
    struct Entry: Equatable {
        var key: String
        /// Nil: the line has no `=`.
        var value: String?
    }

    /// Longest line; the rest of a file with a longer one is not read, as there.
    static let maxLineLength = 4094

    private var entries: [Entry] = []
    /// `config-file`, made absolute.
    private var includes: [String] = []
    private let home: String
    private let read: (String) -> [UInt8]?

    /// An included file is read once, however often it is named. `themeFolders`: where a theme's name is looked up, the first one that has it wins.
    public static func load(files: [String], themeFolders: [String], home: String,
                            read: @escaping (String) -> [UInt8]? = VTConfigFile.contents) -> VTConfigFile.Loaded {
        var file = VTConfigFile(home: home, read: read)
        for path in files { file.add(path) }
        var next = 0, seen: Set<String> = []
        while next < file.includes.count { // the files may include more
            if seen.insert(file.includes[next]).inserted { file.add(file.includes[next]) }
            next += 1
        }
        let theme = file.theme
        func config(_ name: String?) -> VTUserConfig {
            let paths = name.map { name in
                name.hasPrefix("/") ? [name] : name.contains("/") ? [] : themeFolders.map { $0 + "/" + name }
            }
            // The user's own lines come after the theme's.
            return VTUserConfig((paths?.lazy.compactMap(read).first.map(Self.entries) ?? []) + file.entries)
        }
        let light = config(theme?.light)
        return Loaded(light: light, dark: theme?.dark == theme?.light ? light : config(theme?.dark))
    }

    /// The config for each appearance; they differ only with `theme = light:…,dark:…`.
    public struct Loaded: Equatable, Sendable {
        public var light: VTUserConfig
        public var dark: VTUserConfig
    }

    /// The files libghostty reads, in its order; those that are not there are left out while reading.
    public static func defaultFiles(home: String, environment: [String: String]) -> [String] {
        let xdg = configFolder(home, environment), support = home + "/Library/Application Support/com.mitchellh.ghostty"
        return [xdg, support].flatMap { [$0 + "/config", $0 + "/config.ghostty"] }
    }

    /// The user's own themes, then those of the app.
    public static func themeFolders(home: String, environment: [String: String], resources: String?) -> [String] {
        [configFolder(home, environment) + "/themes"] + (resources.map { [$0 + "/themes"] } ?? [])
    }

    private static func configFolder(_ home: String, _ environment: [String: String]) -> String {
        let folder = environment["XDG_CONFIG_HOME"] ?? ""
        return (folder.isEmpty ? home + "/.config" : folder) + "/ghostty"
    }

    /// A regular file's; not that of a pipe or a device, which might never end.
    public static func contents(of path: String) -> [UInt8]? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return FileManager.default.contents(atPath: path).map(Array.init)
    }

    private mutating func add(_ path: String) {
        guard let bytes = read(path) else { return }
        let new = Self.entries(bytes), folder = (path as NSString).deletingLastPathComponent
        for entry in new where entry.key == "config-file" {
            guard let value = entry.value else { continue }
            guard !value.isEmpty else {
                includes = []
                continue
            }
            // `?`: the file may be missing. No file is reported here, so both are the same.
            let name = Self.unquoted(value.hasPrefix("?") ? String(value.dropFirst()) : value)
            guard !name.isEmpty else { continue }
            includes.append(name.hasPrefix("~/") ? home + name.dropFirst() : name.hasPrefix("/") ? name
                : Self.resolved((folder as NSString).appendingPathComponent(name)))
        }
        entries += new
    }

    /// The file a link leads to (what it includes is next to it, not to the link), and one name for each file.
    private static func resolved(_ path: String) -> String {
        if let real = realpath(path, nil) {
            defer { free(real) }
            return String(cString: real)
        }
        // Not there: by its text alone. (`standardizingPath` would also take a leading /private away.)
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// `theme`: one for both appearances, or `light:NAME,dark:NAME`.
    private var theme: (light: String, dark: String)? {
        var theme: (light: String, dark: String)?
        for entry in entries where entry.key == "theme" {
            guard let value = entry.value else { continue }
            if value.isEmpty { theme = nil } else { theme = Self.theme(value) ?? theme }
        }
        func expanded(_ name: String) -> String { name.hasPrefix("~/") ? home + name.dropFirst() : name }
        return theme.map { (expanded($0.light), expanded($0.dark)) }
    }

    private static func theme(_ value: String) -> (light: String, dark: String)? {
        guard value.contains(where: { ",=:".contains($0) }) else {
            let name = value.trimmingCharacters(in: blanks)
            return (name, name)
        }
        var names: [String: String] = [:]
        for part in (value.hasSuffix(",") ? value.dropLast() : value[...])
            .split(separator: ",", omittingEmptySubsequences: false) {
            guard let colon = part.firstIndex(of: ":") else { return nil }
            let key = part[..<colon].trimmingCharacters(in: blanks)
            guard key == "light" || key == "dark" else { return nil }
            names[key] = unquoted(part[part.index(after: colon)...].trimmingCharacters(in: blanks))
        }
        guard let light = names["light"], let dark = names["dark"] else { return nil }
        return (light, dark)
    }

    private static let blanks = CharacterSet(charactersIn: " \t")

    private static func unquoted(_ value: String) -> String {
        value.utf8.count >= 2 && value.hasPrefix("\"") && value.hasSuffix("\"") ? String(value.dropFirst().dropLast())
            : value
    }

    /// `cli/args.zig` `LineIterator`: `key = value` a line, a value may be in quotes, `#` starts a comment line.
    static func entries(_ bytes: [UInt8]) -> [Entry] {
        var entries: [Entry] = []
        let text = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? bytes.dropFirst(3) : bytes[...]
        for line in text.split(separator: 0x0A) {
            guard line.count <= maxLineLength else { break }
            let line = String(decoding: line, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let equals = line.firstIndex(of: "=") else {
                entries.append(Entry(key: line, value: nil))
                continue
            }
            entries.append(Entry(key: line[..<equals].trimmingCharacters(in: blanks),
                                 value: unquoted(line[line.index(after: equals)...].trimmingCharacters(in: blanks))))
        }
        return entries
    }
}
