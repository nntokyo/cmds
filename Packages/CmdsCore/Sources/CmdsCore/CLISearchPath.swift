import Foundation

/// Where cmds looks for command-line tools it runs or offers (`gh` for the issues pane, `ollama` and agent CLIs for
/// agents on a local model): an app started from the Finder has only the system's PATH.
public enum CLISearchPath {
    /// Homebrew's, MacPorts', the system's, a user's own (`~/.local/bin`, Claude Code's own install, npm's global
    /// folder, Bun), Nix's, mise's and asdf's, then the absolute folders of `path` (the app's PATH); each once.
    public static func folders(home: String, user: String, path: String?) -> [String] {
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", home + "/.local/bin",
                       home + "/.claude/local", home + "/.npm-global/bin", home + "/.bun/bin", home + "/.nix-profile/bin",
                       "/run/current-system/sw/bin", "/etc/profiles/per-user/\(user)/bin",
                       home + "/.local/share/mise/shims", home + "/.asdf/shims"]
            + (path ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        var seen = Set<String>()
        return folders.filter { seen.insert($0).inserted }
    }

    /// The first `name` in `folders` that is an executable file (not a folder).
    public static func find(_ name: String, in folders: [String]) -> String? {
        folders.lazy.map { ($0 as NSString).appendingPathComponent(name) }.first { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
    }
}
