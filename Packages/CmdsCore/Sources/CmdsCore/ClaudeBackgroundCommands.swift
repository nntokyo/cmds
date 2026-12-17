import Foundation

/// Commands Claude Code's Bash tool left running in the background (`run_in_background`), which quitting Claude Code
/// for an account switch would stop (#858, account-switch-detail.md section 6).
///
/// Claude Code runs each Bash tool command as a child shell `sh|bash|zsh -c "source …/shell-snapshots/snapshot-….sh …
/// && eval '<command>' < /dev/null && pwd -P >| /tmp/claude-…-cwd"` (without the `source` part when it has no
/// snapshot). A child of that shape that is still there while Claude Code sits idle is a background command, however
/// young. Its other children (MCP servers, language servers, `caffeinate`) never have that shape, and hooks and the
/// status line are assumed not to (they are not run through the snapshot shell), so they are not counted.
public enum ClaudeBackgroundCommands {
    /// While a switch waits for background commands, the agent's children are looked at no more often than this.
    public static let probeInterval: TimeInterval = 3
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
        let script = arguments[flag + 1]
        return script.contains("shell-snapshots/snapshot-")
            || (script.contains("eval '") && script.contains("< /dev/null && pwd -P >| "))
    }

    /// The command the agent ran, for the note: the `eval '…'` part, unquoted, on one line, cut to `summaryLimit`.
    public static func summary(_ arguments: [String]) -> String {
        guard let flag = arguments.firstIndex(of: "-c"), flag + 1 < arguments.count,
              let command = evaluated(arguments[flag + 1]) else { return "a shell command" }
        let flat = flatten(command)
        return flat.isEmpty ? "a shell command" : flat
    }

    /// A command on one line, cut to `summaryLimit`.
    public static func flatten(_ command: String) -> String {
        let flat = command.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > summaryLimit ? String(flat.prefix(summaryLimit - 1)) + "…" : flat
    }

    /// The single-quoted text after the first `&& eval '` (else the first `eval '`), with the shell's `'"'"'` and
    /// `'\''` turned back into `'`. Searched forwards: the command itself may contain `eval '`, the prelude does not.
    static func evaluated(_ script: String) -> String? {
        guard let start = script.range(of: "&& eval '") ?? script.range(of: "eval '") else { return nil }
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
