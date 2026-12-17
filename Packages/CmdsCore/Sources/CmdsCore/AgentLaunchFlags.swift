import Foundation

/// The options an agent was started with that its resume command repeats (#919): a session started with
/// `claude --dangerously-skip-permissions --model opus` comes back the same way after a restart or an account switch,
/// not with the defaults. Only options listed here, with values made of plain characters (or a folder every shell
/// quotes the same way), are kept: everything kept is typed into a shell. A prompt, `--resume`/`--continue`, `-p`
/// and options not listed are left out.
public enum AgentLaunchFlags {
    /// At most this many words are kept.
    public static let maxWords = 16

    private enum Value { case none, word, path, assignment }

    private static let claude: [String: Value] = [
        "--dangerously-skip-permissions": .none, "--allow-dangerously-skip-permissions": .none,
        "--verbose": .none, "--chrome": .none, "--no-chrome": .none, "--ide": .none,
        "--model": .word, "--permission-mode": .word, "--agent": .word, "--fallback-model": .word,
        "--add-dir": .path,
    ]

    /// Options `codex resume` takes as well as `codex` (codex-cli 0.165). Not `--full-auto`, which newer versions
    /// refuse (a session started with it would never resume), nor `--oss` (it needs its provider).
    private static let codex: [String: Value] = [
        "--dangerously-bypass-approvals-and-sandbox": .none, "--yolo": .none, "--search": .none,
        "-m": .word, "--model": .word, "-s": .word, "--sandbox": .word, "-a": .word, "--ask-for-approval": .word,
        "-p": .word, "--profile": .word, "--add-dir": .path, "-c": .assignment, "--config": .assignment,
    ]

    /// The options to repeat from `arguments` (argv, the program first; a `node …/codex.js` wrapper is skipped), each
    /// already safe to type: flags, then their values as separate words.
    public static func kept(agent: AgentKind, arguments: [String]) -> [String] {
        let table: [String: Value]
        switch agent {
        case .claude: table = claude
        case .codex: table = codex
        default: return []
        }
        var rest = Array(arguments.dropFirst())
        if let script = rest.first, script.hasSuffix(".js") || script.hasSuffix("/codex") || script.hasSuffix("/claude") {
            rest.removeFirst()
        }
        var kept: [String] = []
        var index = 0
        while index < rest.count {
            let argument = rest[index]
            index += 1
            if argument == "--" { break }
            guard argument.hasPrefix("-") else { continue }
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            let flag = parts[0]
            guard let kind = table[flag] else { continue }
            if kind == .none {
                if parts.count == 1, !kept.contains(flag) { kept.append(flag) }
                continue
            }
            let value: String
            if parts.count == 2 {
                value = parts[1]
            } else {
                guard index < rest.count else { break }
                value = rest[index]
                index += 1
            }
            guard let typed = safe(value, kind) else { continue }
            kept += [flag, typed]
        }
        return kept.count <= maxWords ? kept : []
    }

    /// Kept options read back from a saved session: nil unless every word passes again.
    public static func validated(agent: AgentKind, saved: [String]?) -> [String]? {
        guard let saved, !saved.isEmpty else { return nil }
        // Saved values are the typed form: a quoted folder or model is read back without its quotes.
        var argv = ["agent"]
        var index = 0
        let table = agent == .claude ? claude : agent == .codex ? codex : [:]
        while index < saved.count {
            let word = saved[index]
            argv.append(word)
            if let kind = table[word], kind != .none, index + 1 < saved.count {
                let value = saved[index + 1]
                argv.append(kind == .assignment ? value : unquoted(value) ?? (kind == .path ? "\u{0}" : value))
                index += 1
            }
            index += 1
        }
        let again = kept(agent: agent, arguments: argv)
        return again == saved ? saved : nil
    }

    private static let plain = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:/@+-[]")

    private static func isPlain(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 200 && !text.hasPrefix("-") && text.unicodeScalars.allSatisfy(plain.contains)
    }

    private static func safe(_ value: String, _ kind: Value) -> String? {
        switch kind {
        case .none: return nil
        case .word:
            // `opus[1m]`: brackets are a glob in zsh, so such a value is typed in single quotes.
            guard isPlain(value) else { return nil }
            return value.contains("[") || value.contains("]") ? "'\(value)'" : value
        case .path: return value.hasPrefix("/") ? AgentResume.quotedPath(value) : nil
        case .assignment:
            let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, isPlain(parts[0]), isPlain(parts[1]),
                  !value.contains("["), !value.contains("]") else { return nil }
            return value
        }
    }

    private static func unquoted(_ text: String) -> String? {
        guard text.count >= 2, text.hasPrefix("'"), text.hasSuffix("'") else { return nil }
        return String(text.dropFirst().dropLast())
    }
}
