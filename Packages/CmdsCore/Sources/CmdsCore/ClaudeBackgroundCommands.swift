import Foundation

/// Commands Claude Code's Bash tool left running in the background (`run_in_background`), which quitting Claude Code
/// for an account switch would stop (#858, account-switch-detail.md section 6).
///
/// Claude Code runs each Bash tool command as a child shell `sh|bash|zsh -c "source …/shell-snapshots/snapshot-….sh …
/// && eval '<command>' …"`. A child of that shape that is still there while Claude Code sits idle is a background
/// command. Its other children (MCP servers, language servers, `caffeinate`, hooks, the status line) never have that
/// shape, so they are not counted, whenever they were started.
public enum ClaudeBackgroundCommands {
    /// A child younger than this is ignored (a hook or a command that is just ending).
    public static let minimumAge: TimeInterval = 5
    /// How long a switch waits for background commands before it quits Claude Code anyway (they are then named in the
    /// note). The limited account can do no more turns meanwhile, so waiting costs nothing.
    public static let waitLimit: TimeInterval = 30 * 60
    /// A summary is cut to this many characters.
    public static let summaryLimit = 60

    /// Whether a process's arguments are a Claude Code Bash tool command.
    public static func isBashTool(_ arguments: [String]) -> Bool {
        guard let shell = arguments.first.map({ ($0 as NSString).lastPathComponent }),
              ["sh", "bash", "zsh"].contains(shell),
              let flag = arguments.firstIndex(of: "-c"), flag + 1 < arguments.count else { return false }
        return arguments[flag + 1].contains("shell-snapshots/snapshot-")
    }

    /// The command the agent ran, for the note: the `eval '…'` part, unquoted, on one line, cut to `summaryLimit`.
    public static func summary(_ arguments: [String]) -> String {
        guard let flag = arguments.firstIndex(of: "-c"), flag + 1 < arguments.count,
              let command = evaluated(arguments[flag + 1]) else { return "a shell command" }
        let flat = command.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return "a shell command" }
        return flat.count > summaryLimit ? String(flat.prefix(summaryLimit - 1)) + "…" : flat
    }

    /// The single-quoted text after the last `eval '`, with the shell's `'"'"'` and `'\''` turned back into `'`.
    static func evaluated(_ script: String) -> String? {
        guard let start = script.range(of: "eval '", options: .backwards) else { return nil }
        var result = ""
        var rest = script[start.upperBound...]
        while let quote = rest.firstIndex(of: "'") {
            result += rest[..<quote]
            let after = rest[rest.index(after: quote)...]
            if after.hasPrefix("\"'\"'") {
                result += "'"
                rest = after.dropFirst(4)
            } else if after.hasPrefix("\\''") {
                result += "'"
                rest = after.dropFirst(3)
            } else {
                return result
            }
        }
        return nil
    }
}
