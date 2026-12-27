import Foundation

/// The Claude login a session belongs to (#790). Claude Code records it in the transcript (`"type":"session-owner"`,
/// `accountUuid`) and, resumed under another login, stops at "This session belongs to another account" (#787).
/// Each account's login is in its `.claude.json` (`oauthAccount.accountUuid`).
public enum ClaudeSessionOwner {
    /// The owner's account id in a transcript, nil when none is recorded. Only records made through a sign-in
    /// (`"via":"login"`) count: those are the ones seen to stop a resume under another login; sessions whose records
    /// lack it resumed under another login without a question (#794).
    public static func owner(transcript data: Data) -> String? {
        let marker = Data(#""type":"session-owner""#.utf8)
        var owner: String?
        var start = data.startIndex
        // The last record wins; transcripts are read once per restored session.
        while let found = data.range(of: marker, in: start..<data.endIndex) {
            let lineStart = data[..<found.lowerBound].lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? data.startIndex
            let lineEnd = data[found.upperBound...].firstIndex(of: UInt8(ascii: "\n")) ?? data.endIndex
            if let entry = try? JSONSerialization.jsonObject(with: data[lineStart..<lineEnd]) as? [String: Any],
               entry["via"] as? String == "login", let id = entry["accountUuid"] as? String, !id.isEmpty {
                owner = id
            }
            start = lineEnd
        }
        return owner
    }

    /// `owner(transcript:)` of the file at `path`: Claude Code writes the record first and again on every resume, so its
    /// end is read, else its start (transcripts run to megabytes; this runs for every restored pane).
    public static func owner(transcriptAt path: String, window: Int = 256 * 1024) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(window) ? size - UInt64(window) : 0)
        if let owner = owner(transcript: handle.readDataToEndOfFile()) { return owner }
        guard size > UInt64(window) else { return nil }
        try? handle.seek(toOffset: 0)
        return (try? handle.read(upToCount: window)).flatMap(owner(transcript:))
    }

    /// The account id `configDir` is signed in with (nil: not signed in, or not readable).
    public static func login(configDir: String, home: String = NSHomeDirectory()) -> String? {
        guard let data = FileManager.default.contents(atPath: ClaudeFolderTrust.configFile(configDir: configDir, home: home)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = json["oauthAccount"] as? [String: Any], let id = account["accountUuid"] as? String,
              !id.isEmpty else { return nil }
        return id
    }

    /// Whether Claude Code would stop at "This session belongs to another account" when a session is resumed under an
    /// account. Each transcript's owner and each account's login is read once, when first needed: one of these is made
    /// for one offer (or one round over several panes, #1385), never kept.
    public final class Reads {
        private var owners: [String: String?] = [:]
        private var logins: [String: String?] = [:]
        private let readOwner: (_ transcript: String) -> String?
        private let readLogin: (_ configDir: String) -> String?

        public init(owner: @escaping (String) -> String? = { ClaudeSessionOwner.owner(transcriptAt: $0) },
                    login: @escaping (String) -> String? = { ClaudeSessionOwner.login(configDir: $0) }) {
            readOwner = owner
            readLogin = login
        }

        /// The owner of the transcript at `path` is not the login of `configDir`. False when either is unknown.
        public func asks(transcript path: String, configDir: String) -> Bool {
            let owner = owners[path] ?? readOwner(path)
            owners[path] = .some(owner)
            guard let owner else { return false }
            let login = logins[configDir] ?? readLogin(configDir)
            logins[configDir] = .some(login)
            return login.map { $0 != owner } ?? false
        }
    }

    /// The account to resume `sessionID` (owned by `owner`) under, when `current` (its config directory; nil = the
    /// default) is signed in with another login: the first account signed in as the owner that can reach the
    /// transcript (else `--resume` would find nothing and start anew) and is not at its limit (a switch away from it
    /// stays). nil: keep the current one. `login` reads an account's login (cached by the caller).
    public static func accountToResume(sessionID: String, owner: String, current: String?, accounts: [ClaudeAccount],
                                       now: Date = Date(), home: String = NSHomeDirectory(),
                                       login: (String) -> String?) -> ClaudeAccount? {
        guard login(current ?? ClaudeAccounts.defaultConfigDir) != owner else { return nil }
        return accounts.first {
            login($0.configDir) == owner && !($0.limit?.isActive(at: now) ?? false)
                && ClaudeSessionSharing.transcriptReachable(sessionID: sessionID, configDir: $0.configDir, home: home)
        }
    }

    /// The question Claude Code asks, in place of its input box, when it resumes a session another login started
    /// (#787, #858). An account and data decision (the other organization's admins may be able to read the
    /// conversation): like a permission prompt, cmds never answers it.
    public enum AccountQuestion: String, Equatable, Sendable {
        /// "This session belongs to another account": Exit Claude Code, Change login, Copy to … and continue.
        case belongsToAnother = "belongs-to-another"
        /// "Continue this session as …?" (Claude Code 2.1.3xx): Continue, Continue and don't ask again, Change login,
        /// Exit Claude Code.
        case continueAs = "continue-as"
    }

    /// Rows below the title the selected option is looked for in.
    static let questionRows = 24

    /// The account question on `screen` (a pane's visible rows), nil for any other screen. One detector for both
    /// wordings: the title as a line of its own (not words quoted in output), then within the next rows one of its
    /// options with the selection marker. Its text (it names an e-mail address) is never kept: only the kind.
    public static func accountQuestion(screen: String) -> AccountQuestion? {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map(unframed)
        guard let title = lines.lastIndex(where: { kind(title: $0) != nil }), let kind = kind(title: lines[title])
        else { return nil }
        // The selected option and at least one other of its options (a line typed or echoed with `❯` is alone).
        let rows = lines[(title + 1)...].prefix(questionRows)
        guard rows.contains(where: { selectedOption($0, of: kind) }),
              rows.filter({ option($0, of: kind, selected: false) }).count >= 2 else { return nil }
        return kind
    }

    /// The question shown in place of Claude Code's input box: words that merely look like it above a box are output.
    public static func accountQuestionShown(screen: String) -> Bool {
        accountQuestion(screen: screen) != nil && AgentInputBox.state(rows: screen.components(separatedBy: "\n")) == .missing
    }

    private static func kind(title line: String) -> AccountQuestion? {
        if line == "This session belongs to another account" { return .belongsToAnother }
        // In a narrow pane the account wraps to the next row.
        if line == "Continue this session as" || line.hasPrefix("Continue this session as ") { return .continueAs }
        return nil
    }

    /// `❯ Exit Claude Code`, `❯ 2. Change login`: an option of `kind` with the selection marker.
    private static func selectedOption(_ line: String, of kind: AccountQuestion) -> Bool {
        option(line, of: kind, selected: true)
    }

    /// An option line of `kind`: with the selection marker, or (`selected` false) with or without it.
    private static func option(_ line: String, of kind: AccountQuestion, selected: Bool) -> Bool {
        var rest = Substring(line)
        if let marker = rest.first, marker == "❯" || marker == "›" {
            rest = rest.dropFirst()
        } else if selected {
            return false
        }
        var option = rest.drop { $0 == " " }
        // A numbered list (`1. Continue`).
        let digits = option.prefix { $0.isNumber }
        if !digits.isEmpty, option.dropFirst(digits.count).first == "." {
            option = option.dropFirst(digits.count + 1).drop { $0 == " " }
        }
        if option == "Exit Claude Code" || option == "Change login" { return true }
        switch kind {
        case .belongsToAnother: return option.hasPrefix("Copy to ")
        case .continueAs: return option == "Continue" || option.hasPrefix("Continue ") || option.hasPrefix("Continue,")
        }
    }

    /// A row without the dialog's border and surrounding blanks.
    private static func unframed(_ line: Substring) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: " │┃|\t"))
    }
}
