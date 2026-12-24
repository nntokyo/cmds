import Foundation

/// Failure that ends the CLI with a message and exit code.
struct CLIError: Error {
    enum Code: Int32 {
        /// The API returned an error (bad pane id, …).
        case failure = 1
        /// Bad command line.
        case usage = 2
        /// The app is not running / socket unreachable.
        case unavailable = 3
        /// `cmds send`: nothing was typed, to keep out of a person's way (`PaneSendGate`, #1305).
        case refused = 4
    }

    var message: String
    var code: Code

    static func usage(_ message: String) -> CLIError { CLIError(message: message, code: .usage) }
    static func failure(_ message: String) -> CLIError { CLIError(message: message, code: .failure) }

    /// The app does not know the method (`RPCError.methodNotFound`): it is older than the feature.
    var isMethodNotFound: Bool { message.contains("method not found") }

    /// What a command or MCP tool says when the app has no `method`.
    static func olderApp(_ method: String) -> String { "this cmds app has no \(method); update cmds" }
}

/// Parsed command line of one subcommand: `--opt value`, `--opt=value`, `--flag`, positionals and `-- rest…`.
struct Arguments {
    var positionals: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []
    /// Everything after a bare `--` (nil when there was none).
    var rest: [String]?

    /// Options accepted by every command.
    static let globalFlags: Set<String> = ["json", "help"]
    static let globalOptions: Set<String> = ["socket"]

    /// - Parameters:
    ///   - valueOptions: long names taking a value (short aliases map via `aliases`).
    ///   - flagNames: long names without a value.
    init(_ args: [String], options valueOptions: Set<String> = [], flags flagNames: Set<String> = [],
         aliases: [Character: String] = [:]) throws {
        let ownNames = valueOptions.union(flagNames)
        let valueOptions = valueOptions.union(Self.globalOptions)
        let flagNames = flagNames.union(Self.globalFlags)
        let aliases = aliases.merging(["h": "help"]) { current, _ in current }
        var index = 0
        while index < args.count {
            let arg = args[index]
            index += 1
            if arg == "--" {
                rest = Array(args[index...])
                break
            }
            var name: String
            var inlineValue: String?
            if arg.hasPrefix("--") {
                name = String(arg.dropFirst(2))
                if let equals = name.firstIndex(of: "=") {
                    inlineValue = String(name[name.index(after: equals)...])
                    name = String(name[..<equals])
                }
            } else if arg.hasPrefix("-"), arg.count == 2, let alias = aliases[arg.last!] {
                name = alias
            } else if arg.hasPrefix("-"), arg.count > 1, Double(arg) == nil {
                throw CLIError.usage("unknown option: \(arg)")
            } else {
                positionals.append(arg)
                continue
            }
            if valueOptions.contains(name) {
                if let inlineValue {
                    options[name] = inlineValue
                } else {
                    guard index < args.count else { throw CLIError.usage("option --\(name) needs a value") }
                    options[name] = args[index]
                    index += 1
                }
            } else if flagNames.contains(name) {
                guard inlineValue == nil else { throw CLIError.usage("option --\(name) takes no value") }
                flags.insert(name)
            } else {
                throw CLIError.usage(Self.unknownOption(name, known: ownNames))
            }
        }
    }

    /// "unknown option: --x", with the nearest of the command's own options (a typo or a prefix: "did you mean"),
    /// else the list of them when it is short (#821).
    static func unknownOption(_ name: String, known: Set<String>) -> String {
        let message = "unknown option: --\(name)"
        let names = known.sorted()
        let lowered = name.lowercased()
        // Every command also takes --json and --help: matched too (`--jsn`), and named after a command's own list.
        let scored = (names + ["help", "json"]).map { ($0, editDistance(lowered, $0)) }
        let near = scored.filter { candidate, distance in
            distance <= max(1, min(2, candidate.count / 3)) || (lowered.count >= 3 && candidate.hasPrefix(lowered))
        }
        if let best = near.min(by: { $0.1 < $1.1 || ($0.1 == $1.1 && $0.0 < $1.0) }) {
            return message + " (did you mean --\(best.0)?)"
        }
        guard !names.isEmpty else { return message + " (this command takes only --json and --help)" }
        guard names.count <= 8 else { return message + " (see --help)" }
        return message + " (options: " + names.map { "--" + $0 }.joined(separator: ", ") + ", and --json, --help)"
    }

    /// Edit distance where swapping two neighbouring letters is one edit (optimal string alignment).
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }

    subscript(option name: String) -> String? { options[name] }
    func has(_ flag: String) -> Bool { flags.contains(flag) }

    func int(_ name: String) throws -> Int? {
        guard let raw = options[name] else { return nil }
        guard let value = Int(raw), value >= 0 else { throw CLIError.usage("--\(name) expects a non-negative number") }
        return value
    }

    func expectPositionals(_ range: ClosedRange<Int>, usage: String) throws {
        guard range.contains(positionals.count) else { throw CLIError.usage("usage: \(usage)") }
    }
}

/// Joins argv-style words into one shell command line (single words are passed through verbatim).
func shellCommand(_ words: [String]) -> String? {
    guard !words.isEmpty else { return nil }
    if words.count == 1 { return words[0] }
    return words.map(shellQuote).joined(separator: " ")
}

func shellQuote(_ word: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@%+=:,./-_"))
    if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) { return word }
    return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
