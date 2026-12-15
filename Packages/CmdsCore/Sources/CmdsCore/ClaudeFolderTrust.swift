import Foundation

/// Claude Code's folder trust question after an account switch (#775).
///
/// Each Claude account (config directory) keeps its own list of trusted folders in its `.claude.json`
/// (`projects[<path>].hasTrustDialogAccepted`; a trusted folder trusts the folders inside it). A session cmds moves to
/// another account is resumed there, and when that account never trusted the folder, Claude Code first asks whether
/// to trust it: nobody is there to answer when the switch was automatic. cmds answers it only for a folder the person
/// already trusted under another of their accounts; a folder never trusted anywhere still waits for a person.
/// Read only: cmds never writes Claude Code's config, the answer is a key press Claude Code records itself.
public enum ClaudeFolderTrust {
    /// The file Claude Code reads for `configDir`'s settings: `<configDir>/.claude.json`; for the default directory
    /// `~/.claude.json`, the file of a plain `claude`, which is how cmds runs that account (#360).
    static func configFile(configDir: String, home: String) -> String {
        let dir = ClaudeAccounts.expandedPath(configDir, home: home)
        return ClaudeAccounts.isDefaultConfigDir(dir, home: home) ? home + "/.claude.json" : dir + "/.claude.json"
    }

    /// Whether the account of `configDir` trusts `folder`: it, or a folder it is in, was accepted.
    public static func trusts(folder: String, configDir: String, home: String = NSHomeDirectory()) -> Bool {
        let wanted = standardized(ClaudeAccounts.expandedPath(folder, home: home))
        guard let data = FileManager.default.contents(atPath: configFile(configDir: configDir, home: home)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = object["projects"] as? [String: Any] else { return false }
        return projects.contains { path, value in
            guard let entry = value as? [String: Any], entry["hasTrustDialogAccepted"] as? Bool == true else { return false }
            return contains(standardized(path), wanted)
        }
    }

    /// Whether another of the person's accounts (any config directory but `except`) trusts `folder`.
    public static func trustedElsewhere(folder: String, configDirs: [String], except: String,
                                        home: String = NSHomeDirectory()) -> Bool {
        let skip = configFile(configDir: except, home: home)
        var seen: Set<String> = [skip]
        return configDirs.contains { dir in
            seen.insert(configFile(configDir: dir, home: home)).inserted && trusts(folder: folder, configDir: dir, home: home)
        }
    }

    /// The folder trust question on Claude Code's screen with "Yes" selected, and the folder it names (as shown,
    /// possibly with `~`); nil for any other screen. Only the question at its first option counts: Return there
    /// trusts the folder.
    public static func question(screen: String) -> String? {
        let lines = screen.components(separatedBy: "\n").map(trimmed)
        guard lines.contains(where: { $0.hasPrefix("Accessing workspace:") }),
              lines.contains(where: { selectedYes($0) }) else { return nil }
        // The folder: the lines after the title up to the next blank one (Claude Code 2.1: "Accessing workspace:", a
        // blank line, the path, wrapped in a narrow pane).
        guard let title = lines.firstIndex(where: { $0.hasPrefix("Accessing workspace:") }) else { return nil }
        let rest = lines[(title + 1)...].drop { $0.isEmpty }
        let path = rest.prefix { !$0.isEmpty }.joined()
        return path.hasPrefix("/") || path.hasPrefix("~") ? path : nil
    }

    /// Whether the question names `folder` (`shown` from `question(screen:)`, `~` for the home folder allowed).
    public static func names(_ shown: String, folder: String, home: String = NSHomeDirectory()) -> Bool {
        standardized(ClaudeAccounts.expandedPath(shown, home: home)) == standardized(ClaudeAccounts.expandedPath(folder, home: home))
    }

    private static func selectedYes(_ line: String) -> Bool {
        guard let marker = line.first, marker == "❯" || marker == ">" || marker == "›" else { return false }
        let rest = line.dropFirst().drop { $0 == " " }
        return rest.hasPrefix("1. Yes, I trust this folder")
    }

    private static func trimmed(_ line: String) -> String {
        String(line.drop { $0 == " " || $0 == "│" || $0 == "┃" || $0 == "|" })
            .trimmingCharacters(in: CharacterSet(charactersIn: " │┃|"))
    }

    private static func standardized(_ path: String) -> String {
        let p = (path as NSString).standardizingPath
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }

    /// `outer` is `inner` or a folder it is in.
    private static func contains(_ outer: String, _ inner: String) -> Bool {
        inner == outer || inner.hasPrefix(outer == "/" ? "/" : outer + "/")
    }

    /// Claude Code asks what to do with a session another account started (resumed under a different login): exit,
    /// change login, or copy it. Only a person can choose; a schedule run stops at it (#787).
    /// The title, then within the next rows a selected option of this question (not the words quoted elsewhere).
    public static func otherAccountQuestion(screen: String) -> Bool {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        guard let title = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "This session belongs to another account" })
        else { return false }
        return lines[(title + 1)...].prefix(10).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("❯") else { return false }
            let option = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            return option == "Exit Claude Code" || option == "Change login" || option.hasPrefix("Copy to ")
        }
    }
}
