import Foundation

/// A new Claude Code session under another account, in a pane of its own, that is told of the one that met its limit (#1434). Claude Code
/// gets the text as its first prompt when it starts: nothing is typed, nothing is waited for, and nothing of the old pane changes. After
/// Start the new pane is a pane like any other. The states are in docs/internals/account-switch-detail.md.
public enum SessionCarryOn {
    /// Why Start opens no pane. The sheet says it and keeps the text.
    public enum Refusal: Equatable, Sendable {
        case emptyText, tooLong
        /// The account was removed in Settings meanwhile.
        case accountGone
        case accountLimited
        case notSignedIn
        /// The folder the session works in is not there any more.
        case folderGone
        /// The pane the sheet belongs to was closed, or is no local terminal.
        case paneGone
    }

    /// What is so at the moment of Start, looked at anew: the sheet may have been open for hours.
    public struct Moment: Sendable {
        public var text: String
        public var hasPane: Bool
        public var account: ClaudeAccount?
        public var hasConfigDir: Bool
        public var hasFolder: Bool

        public init(text: String, hasPane: Bool, account: ClaudeAccount?, hasConfigDir: Bool, hasFolder: Bool) {
            self.text = text
            self.hasPane = hasPane
            self.account = account
            self.hasConfigDir = hasConfigDir
            self.hasFolder = hasFolder
        }
    }

    /// Only while the pane's own account is at its limit: a switch a person asked for can stop for the same reasons without one. nil: an account
    /// that is not set up in cmds. And only with a shell that can start the new session (`startShell`).
    public static func isOffered(from account: ClaudeAccount?, shell: String?, now: Date = Date()) -> Bool {
        (account?.isLimited(at: now) ?? false) && startShell(shell) != nil
    }

    public static func refusal(_ moment: Moment, now: Date = Date()) -> Refusal? {
        if let problem = problem(ofText: moment.text) { return problem }
        guard moment.hasPane else { return .paneGone }
        guard let account = moment.account else { return .accountGone }
        if account.isLimited(at: now) { return .accountLimited }
        if account.signInFailed(at: now) || !moment.hasConfigDir { return .notSignedIn }
        return moment.hasFolder ? nil : .folderGone
    }

    public static func problem(ofText text: String) -> Refusal? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyText }
        return text.utf8.count > ScheduleLimits.maxPromptBytes ? .tooLong : nil
    }

    // MARK: The start

    public static func workingFolder(_ session: AgentSession, home: String = NSHomeDirectory()) -> String {
        let folder = session.cwd ?? home
        return folder == "~" || folder.hasPrefix("~/") ? home + folder.dropFirst() : folder
    }

    /// What `/bin/sh` runs in the new pane. nil: the account's folder cannot be written in a command.
    ///
    /// Claude Code starts with the account's own settings: the options of the earlier session, such as one that skips the permission questions, are
    /// not repeated. The text is read from its file and the files are removed before Claude Code starts, so it is given once. When Claude
    /// Code cannot start, the text is shown in the pane, to use it by hand.
    static func script(workingFolder: String, configDir: String, folder: String, notStarted: String, home: String) -> String? {
        guard let claude = AgentResume.claudeCommand(configDir: ClaudeAccounts.expandedPath(configDir, home: home), home: home) else { return nil }
        let quoted = SSHLaunch.singleQuoted(folder)
        return """
        text=$(cat \(quoted)/text)
        rm -f \(quoted)/text \(quoted)/start
        rmdir \(quoted)
        if cd \(SSHLaunch.singleQuoted(workingFolder)) && command -v claude >/dev/null 2>&1; then
          exec \(claude) -- "$text"
        fi
        printf '%s\\n\\n%s\\n\\n' \(SSHLaunch.singleQuoted(notStarted)) "$text"

        """
    }

    /// Writes what the pane starts with into a folder of its own in `parent`, for this user only, and returns it with the pane's command: the person's
    /// own shell, which knows where `claude` is, runs the script, and a shell stays when Claude Code ends. nil: it could not be written.
    public static func prepare(text: String, workingFolder: String, configDir: String, notStarted: String, in parent: URL, shell: String?,
                               home: String = NSHomeDirectory()) -> (command: String, folder: URL)? {
        let files = FileManager.default, folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard let shell = startShell(shell), let script = script(workingFolder: workingFolder, configDir: configDir, folder: folder.path, notStarted: notStarted, home: home),
              (try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        for (name, content) in [("text", text), ("start", script)] {
            guard files.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data(content.utf8), attributes: [.posixPermissions: 0o600]) else {
                try? files.removeItem(at: folder)
                return nil
            }
        }
        return (command(running: folder.appendingPathComponent("start").path, shell: shell), folder)
    }

    /// Ctrl-Z stops Claude Code and hands the terminal to the shell: it is brought back at once, as the shell that stays is a new one and would not
    /// know it. 1 is what `fg` ends with when it cannot, and the loop ends then. Ctrl-C before Claude Code takes it must not end the shell with it.
    static func command(running start: String, shell: String) -> String {
        let lines = "trap : INT; /bin/sh \(SSHLaunch.singleQuoted(start)); while [ -n \"$(builtin jobs -s)\" ]; do builtin fg || [ $? -ne 1 ] || break; done; exec \(shell) -l"
        return "\(shell) -lic \(SSHLaunch.singleQuoted(lines))"
    }

    /// zsh alone, macOS' own: bash 3.2 leaves the loop of `command` at the second Ctrl-Z. With another shell the function is not offered.
    static func startShell(_ shell: String?) -> String? {
        guard let shell, shell.hasPrefix("/"), (shell as NSString).lastPathComponent == "zsh",
              shell.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }) else { return nil }
        return shell
    }

    /// Folders of panes that never started, such as when cmds ended in that moment: no text stays. Called when cmds starts, before any pane.
    public static func removeLeftovers(in parent: URL) { try? FileManager.default.removeItem(at: parent) }
}
