import Foundation

/// The account a pane's Claude Code reports its config directory for (`ClaudeAccounts.account(forConfigDir:in:)`), and
/// that account's folder as its sessions record it (`ClaudeAccounts.expandedPath`), kept while the directory and the
/// accounts' names and folders stay the same (#1165): both read the disk (symbolic links), and Claude Code reports
/// about once a second. `keptFor` only covers a symbolic link changed on disk meanwhile; any change to the accounts
/// or the reported directory looks again at once.
public struct ClaudeAccountLookup: Sendable {
    public static let keptFor: TimeInterval = 60

    private var configDir: String?
    private var accounts: [String] = []
    private var name: String?
    private var at: TimeInterval = 0
    private var expanded: (raw: String, path: String, at: TimeInterval)?

    public init() {}

    /// The name of the account for `configDir` ("" = not set). `now`: a monotonic clock in seconds (system uptime).
    public mutating func name(forConfigDir configDir: String, in accounts: [ClaudeAccount], now: TimeInterval,
                              find: (String, [ClaudeAccount]) -> String? = ClaudeAccountLookup.find) -> String? {
        let key = accounts.flatMap { [$0.name, $0.configDir] }
        if self.configDir == configDir, self.accounts == key, now - at < Self.keptFor, now >= at { return name }
        let found = find(configDir, accounts)
        (self.configDir, self.accounts, name, at) = (configDir, key, found, now)
        return found
    }

    /// `ClaudeAccounts.expandedPath(raw)`, worked out again for another folder or after `keptFor`.
    public mutating func expandedPath(_ raw: String, now: TimeInterval,
                                      expand: (String) -> String = { ClaudeAccounts.expandedPath($0) }) -> String {
        if let known = expanded, known.raw == raw, now - known.at < Self.keptFor, now >= known.at { return known.path }
        let path = expand(raw)
        expanded = (raw, path, now)
        return path
    }

    public static func find(_ configDir: String, _ accounts: [ClaudeAccount]) -> String? {
        ClaudeAccounts.account(forConfigDir: configDir, in: accounts)?.name
    }
}
