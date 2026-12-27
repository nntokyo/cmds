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
        ClaudeAccounts.accountID(inFile: ClaudeFolderTrust.configFile(configDir: configDir, home: home))
    }

    /// What Claude Code does when a session is resumed under an account.
    public enum Resume: Equatable, Sendable {
        /// It goes on: the account's login owns the session, or no owner is recorded.
        case continues
        /// It stops at "This session belongs to another account".
        case asks
        /// The account's login cannot be read: signed out, or an API key.
        case unknownLogin
    }

    /// What a press on "Continue with …" was made on (`afterPress`).
    public enum Pressed: Sendable {
        /// An offer.
        case offer
        /// The offer to resume again after Claude Code exited at its account question, or did not come back: the person
        /// has seen the question and chose the account.
        case resumeAgain
        /// A switch under way (an older notification's button).
        case underWay
    }

    public enum AfterPress: Equatable, Sendable {
        case goesOn
        /// The account does not take the session any more as it was offered: the offer is worked out again.
        case offersAgain
        /// The switch under way stays as it was asked for: it checks the account itself before it quits Claude Code.
        case leaves
    }

    /// What a press on the button that names an account does, when the session would now resume there as `resume` says
    /// (the account was signed in to another login or signed out since). `skippedOthers`: it was offered in place of
    /// another account (`ClaudeAccounts.Offer`) (#1385).
    public static func afterPress(_ pressed: Pressed, resume: Resume, skippedOthers: Bool) -> AfterPress {
        guard resume == .asks || (resume == .unknownLogin && skippedOthers) else { return .goesOn }
        switch pressed {
        case .offer: return .offersAgain
        case .resumeAgain: return .goesOn
        case .underWay: return .leaves
        }
    }

    /// The files that say whether a session can go on under an account: directory listings, a transcript's owner, the
    /// accounts' logins. Each is read once, when first needed: one of these is made for one offer (or one round over
    /// several panes, #1385), never kept.
    public final class Reads {
        private var transcripts: [String: String?] = [:]
        private var owners: [String: String?] = [:]
        private var ids: [String: String?] = [:]
        private let home: String
        private let readTranscript: (_ sessionID: String, _ configDir: String) -> String?
        private let readOwner: (_ transcript: String) -> String?
        private let readID: (_ file: String) -> String?

        /// `transcript`: the path of a session's transcript as seen from a config directory; `accountID`: the account id
        /// in a `.claude.json`.
        public init(home: String = NSHomeDirectory(),
                    transcript: ((_ sessionID: String, _ configDir: String) -> String?)? = nil,
                    owner: @escaping (String) -> String? = { ClaudeSessionOwner.owner(transcriptAt: $0) },
                    accountID: @escaping (String) -> String? = { ClaudeAccounts.accountID(inFile: $0) }) {
            self.home = home
            readTranscript = transcript ?? { ClaudeTurnState.transcriptPath(sessionID: $0, configDir: $1, home: home) }
            readOwner = owner
            readID = accountID
        }

        /// The session has a conversation that cannot be reached from `configDir` (sessions not shared): resumed there,
        /// Claude Code would start anew and leave it behind.
        public func leavesConversation(_ session: AgentSession, configDir: String) -> Bool {
            guard transcript(session.sessionID, configDir) == nil else { return false }
            // Other agents and SSH sessions: not checked, as `AgentResume.hasConversation`.
            guard session.agent == .claude, session.host == nil else { return true }
            return transcript(session.sessionID, session.configDir ?? ClaudeAccounts.defaultConfigDir) != nil
        }

        public func resume(_ session: AgentSession, configDir: String) -> Resume {
            guard session.agent == .claude, session.host == nil else { return .continues }
            guard let login = id(inFile: ClaudeFolderTrust.configFile(configDir: configDir, home: home)) else { return .unknownLogin }
            guard let path = transcript(session.sessionID, session.configDir ?? ClaudeAccounts.defaultConfigDir),
                  let owner = once(&owners, path, { readOwner(path) }) else { return .continues }
            return login == owner ? .continues : .asks
        }

        /// The two accounts are signed in to the same Claude account (`ClaudeAccounts.sameSignIn`): one limit for both.
        public func sameSignIn(_ account: ClaudeAccount, _ other: ClaudeAccount) -> Bool {
            guard !account.hasName(other.name), let own = signIn(of: account) else { return false }
            return signIn(of: other) == own
        }

        private func signIn(of account: ClaudeAccount) -> String? {
            ClaudeAccounts.signInFiles(of: account, home: home).lazy.compactMap { self.id(inFile: $0) }.first
        }

        private func id(inFile path: String) -> String? { once(&ids, path) { readID(path) } }

        private func transcript(_ sessionID: String, _ configDir: String) -> String? {
            let dir = ClaudeAccounts.expandedPath(configDir, home: home)
            return once(&transcripts, sessionID + "\n" + dir) { readTranscript(sessionID, dir) }
        }

        private func once(_ cache: inout [String: String?], _ key: String, _ read: () -> String?) -> String? {
            if let known = cache[key] { return known }
            let value = read()
            cache[key] = .some(value)
            return value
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
