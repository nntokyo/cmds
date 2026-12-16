import Foundation

/// Sharing Claude Code's instructions between account folders on request (#858, "Share Configuration", stage 1): the
/// folders `agents/`, `skills/`, `commands/` and `output-styles/` become links to the *home* account's, and a
/// CLAUDE.md imports the home's. Planned first (read only), applied only when the person asks
/// (`cmds accounts share-config --yes`).
///
/// - Never deletes or overwrites: a folder of the account's own is renamed to `NAME.before-cmds-DATE` before the link
///   is made, and what it has that the home lacks is copied into the home; a file the home has with other content is
///   not copied but listed as a conflict. A rename whose target exists, or a link where something appeared meanwhile,
///   fails that step.
/// - CLAUDE.md is never linked (an editor's save would cut the link): an account without one gets a new file that
///   imports the home's (`@<home>/CLAUDE.md`); one with its own is kept and listed, and with `addImport` the import
///   line is put at its top after a copy is saved as `CLAUDE.md.before-cmds-DATE`.
/// - Settings (`settings.json`, `plugins/`), sign-ins and `projects/` are not touched.
public enum ConfigSharing {
    public static let folders = ["agents", "skills", "commands", "output-styles"]
    public static let instructionFile = "CLAUDE.md"

    public struct Step: Codable, Equatable, Sendable {
        public enum Action: String, Codable, Sendable {
            /// Already shared (a link to the home's, or a CLAUDE.md that imports it).
            case none
            /// No folder: a link to the home's is made.
            case link
            /// A folder of its own: renamed to `backup`, linked, and what the home lacks copied into the home.
            case moveAside
            /// No CLAUDE.md: a new one that imports the home's.
            case addImportFile
            /// A CLAUDE.md of its own, with `addImport`: a copy saved as `backup`, then the import line put at the top.
            case addImportLine
            /// A CLAUDE.md of its own, left as it is.
            case keep
            /// Left alone; `reason` says why.
            case skip
        }

        public var account: String
        /// `agents`, `CLAUDE.md`…
        public var item: String
        public var path: String
        public var action: Action
        /// The name the account's own folder or CLAUDE.md is saved under (`moveAside`, `addImportLine`).
        public var backup: String?
        /// `moveAside`: paths (relative to the folder) copied into the home's folder.
        public var copies: [String]?
        /// `moveAside`: paths the home has with other content; not copied (the renamed folder keeps them).
        public var conflicts: [String]?
        public var reason: String?

        public init(account: String, item: String, path: String, action: Action, backup: String? = nil,
                    copies: [String]? = nil, conflicts: [String]? = nil, reason: String? = nil) {
            self.account = account
            self.item = item
            self.path = path
            self.action = action
            self.backup = backup
            self.copies = copies
            self.conflicts = conflicts
            self.reason = reason
        }
    }

    public struct Plan: Codable, Equatable, Sendable {
        public var home: String
        public var homeFolder: String
        public var steps: [Step]
    }

    public struct SharingError: Error, CustomStringConvertible, Equatable {
        public var description: String
        init(_ description: String) { self.description = description }
    }

    /// The home account: `named` when given (its folder must exist), else the one whose folder is `~/.claude` (other
    /// Claude tools read it too), else the first whose folder exists. nil when no folder exists.
    public static func home(accounts: [(name: String, folder: String)], named: String? = nil,
                            userHome: String = NSHomeDirectory(), fileManager: FileManager = .default) throws -> (name: String, folder: String)? {
        let existing = accounts.filter { ConfigCheck.isDirectory($0.folder, fileManager) }
        if let named {
            guard let account = accounts.first(where: { $0.name == named }) else { throw SharingError("no account named \(named)") }
            guard existing.contains(where: { $0.name == named }) else {
                throw SharingError("\(named)'s folder does not exist; sign in with claude first")
            }
            return account
        }
        let standard = standardized((userHome as NSString).appendingPathComponent(".claude"))
        return existing.first { standardized($0.folder) == standard } ?? existing.first
    }

    /// What `apply` would do for every account but the home, item by item. Reads only.
    public static func plan(accounts: [(name: String, folder: String)], home: (name: String, folder: String),
                            addImport: Bool = false, now: Date = Date(), fileManager: FileManager = .default) -> Plan {
        var steps: [Step] = []
        for account in accounts where account.name != home.name {
            guard ConfigCheck.isDirectory(account.folder, fileManager) else { continue }
            if standardized(account.folder) == standardized(home.folder) { continue }
            for item in folders {
                if let step = folderStep(item, account: account, home: home.folder, now: now, fileManager: fileManager) {
                    steps.append(step)
                }
            }
            if let step = instructionStep(account: account, home: home.folder, addImport: addImport, now: now) {
                steps.append(step)
            }
        }
        return Plan(home: home.name, homeFolder: home.folder, steps: steps)
    }

    static func folderStep(_ item: String, account: (name: String, folder: String), home: String, now: Date,
                           fileManager: FileManager) -> Step? {
        let homePath = (home as NSString).appendingPathComponent(item)
        let path = (account.folder as NSString).appendingPathComponent(item)
        func step(_ action: Step.Action, backup: String? = nil, copies: [String]? = nil, conflicts: [String]? = nil,
                  reason: String? = nil) -> Step {
            Step(account: account.name, item: item, path: path, action: action, backup: backup, copies: copies,
                 conflicts: conflicts, reason: reason)
        }
        let homeKind = resolvedKind(homePath)
        let kind = ConfigCheck.entryKind(path)
        if homeKind != .none, homeKind != .folder {
            return kind == .none ? nil : step(.skip, reason: "the home's \(item) is not a folder")
        }
        switch kind {
        case .none:
            return homeKind == .none ? nil : step(.link)
        case .link:
            if homeKind != .none, ConfigCheck.resolves(path, to: homePath) { return step(.none) }
            return step(.skip, reason: "\(item) is a link to another place; move it yourself to share")
        case .folder:
            let (copies, conflicts) = compareTree(path, into: homePath, fileManager: fileManager)
            return step(.moveAside, backup: backupName(for: path, now: now, fileManager: fileManager), copies: copies,
                        conflicts: conflicts)
        case .file, .other:
            return step(.skip, reason: "\(item) is not a folder")
        }
    }

    static func instructionStep(account: (name: String, folder: String), home: String, addImport: Bool,
                                now: Date) -> Step? {
        let item = instructionFile
        let homePath = (home as NSString).appendingPathComponent(item)
        let path = (account.folder as NSString).appendingPathComponent(item)
        func step(_ action: Step.Action, backup: String? = nil, reason: String? = nil) -> Step {
            Step(account: account.name, item: item, path: path, action: action, backup: backup, reason: reason)
        }
        let homeKind = resolvedKind(homePath)
        let kind = ConfigCheck.entryKind(path)
        guard homeKind == .file else {
            return kind == .none ? nil : step(.skip, reason: "the home account has no CLAUDE.md to import")
        }
        switch kind {
        case .none:
            return step(.addImportFile)
        case .link:
            if ConfigCheck.resolves(path, to: homePath) { return step(.none) }
            return step(.skip, reason: "CLAUDE.md is a link to another file; left as it is")
        case .file:
            guard let data = ConfigCheck.read(path) else { return step(.skip, reason: "CLAUDE.md is larger than 1 MB; left as it is") }
            if let ownLines = ConfigCheck.importsHome(data, homePath: homePath, accountFolder: account.folder) {
                return step(.none, reason: ownLines ? "imports the home's and adds lines of its own" : nil)
            }
            if addImport { return step(.addImportLine, backup: backupName(for: path, now: now, fileManager: .default)) }
            return step(.keep, reason: "has its own CLAUDE.md; left as it is (--add-import puts the import line at its top after saving a copy)")
        case .folder, .other:
            return step(.skip, reason: "CLAUDE.md is not a file")
        }
    }

    /// The line that imports the home's CLAUDE.md.
    public static func importLine(home: String) -> String {
        "@" + (home as NSString).appendingPathComponent(instructionFile)
    }

    /// Carries out the plan's steps, each checked again against the disk first; returns the steps as done, with the
    /// copies and conflicts found while copying. Throws on the first failure (earlier steps stay done).
    @discardableResult
    public static func apply(_ plan: Plan, fileManager: FileManager = .default) throws -> [Step] {
        var done: [Step] = []
        for var step in plan.steps {
            let homePath = (plan.homeFolder as NSString).appendingPathComponent(step.item)
            switch step.action {
            case .none, .keep, .skip:
                break
            case .link:
                guard ConfigCheck.entryKind(step.path) == .none else { throw SharingError("\(step.path) appeared meanwhile; nothing done there") }
                guard resolvedKind(homePath) == .folder else { throw SharingError("\(homePath) is not a folder any more") }
                try fileManager.createSymbolicLink(atPath: step.path, withDestinationPath: homePath)
            case .moveAside:
                guard let backupName = step.backup else { throw SharingError("no backup name for \(step.path)") }
                let backup = ((step.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(backupName)
                guard ConfigCheck.entryKind(step.path) == .folder else { throw SharingError("\(step.path) is not a folder any more") }
                guard ConfigCheck.entryKind(backup) == .none else { throw SharingError("\(backup) already exists") }
                switch resolvedKind(homePath) {
                case .none:
                    guard ConfigCheck.entryKind(homePath) == .none else { throw SharingError("\(homePath) is a link to nothing") }
                    try fileManager.createDirectory(atPath: homePath, withIntermediateDirectories: false)
                case .folder: break
                default: throw SharingError("\(homePath) is not a folder")
                }
                try fileManager.moveItem(atPath: step.path, toPath: backup)
                do {
                    try fileManager.createSymbolicLink(atPath: step.path, withDestinationPath: homePath)
                } catch {
                    do {
                        try fileManager.moveItem(atPath: backup, toPath: step.path)
                    } catch let restoreError {
                        throw SharingError("could not link \(step.path) (\(error)); the folder stays at \(backup) because moving it back failed: \(restoreError)")
                    }
                    throw error
                }
                do {
                    let target = URL(fileURLWithPath: homePath).resolvingSymlinksInPath().path
                    let result = try copyMissing(from: backup, into: target, fileManager: fileManager)
                    step.copies = result.copies
                    step.conflicts = result.conflicts
                } catch {
                    throw SharingError("\(step.path) is shared now, but copying from \(backup) into the home stopped: \(error)")
                }
            case .addImportFile:
                let data = Data((importLine(home: plan.homeFolder) + "\n").utf8)
                do {
                    try data.write(to: URL(fileURLWithPath: step.path), options: .withoutOverwriting)
                } catch {
                    throw SharingError("could not write \(step.path) (it may have appeared meanwhile): \(error)")
                }
            case .addImportLine:
                guard let backupName = step.backup else { throw SharingError("no backup name for \(step.path)") }
                let backup = ((step.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(backupName)
                guard ConfigCheck.entryKind(step.path) == .file, let data = ConfigCheck.read(step.path) else {
                    throw SharingError("\(step.path) is not a file of at most 1 MB any more")
                }
                if ConfigCheck.importsHome(data, homePath: homePath, accountFolder: (step.path as NSString).deletingLastPathComponent) != nil {
                    step.action = .none
                    break
                }
                guard ConfigCheck.entryKind(backup) == .none else { throw SharingError("\(backup) already exists") }
                try fileManager.copyItem(atPath: step.path, toPath: backup)
                var text = Data((importLine(home: plan.homeFolder) + "\n\n").utf8)
                text.append(data)
                try text.write(to: URL(fileURLWithPath: step.path), options: .atomic)
            }
            done.append(step)
        }
        return done
    }

    /// What copying `source` into `destination` would do: the paths it would copy (what the destination lacks;
    /// a folder the destination lacks counts once) and those the destination has with other content.
    static func compareTree(_ source: String, into destination: String, fileManager: FileManager,
                            prefix: String = "") -> (copies: [String], conflicts: [String]) {
        var copies: [String] = []
        var conflicts: [String] = []
        guard let names = try? fileManager.contentsOfDirectory(atPath: source) else { return ([], []) }
        for name in names.sorted() where name != ".DS_Store" {
            let from = (source as NSString).appendingPathComponent(name)
            let to = (destination as NSString).appendingPathComponent(name)
            let relative = prefix + name
            let toKind = resolvedKind(to)
            let fromKind = ConfigCheck.entryKind(from)
            if toKind == .none, ConfigCheck.entryKind(to) == .none {
                copies.append(relative)
            } else if fromKind == .folder, toKind == .folder {
                let inner = compareTree(from, into: to, fileManager: fileManager, prefix: relative + "/")
                copies += inner.copies
                conflicts += inner.conflicts
            } else if fromKind == .file, toKind == .file, fileManager.contentsEqual(atPath: from, andPath: to) {
                continue
            } else if fromKind == .link, ConfigCheck.entryKind(to) == .link,
                      (try? fileManager.destinationOfSymbolicLink(atPath: from)) == (try? fileManager.destinationOfSymbolicLink(atPath: to)) {
                continue
            } else {
                conflicts.append(relative)
            }
        }
        return (copies, conflicts)
    }

    /// Copies each item of `source` that `destination` lacks, going into folders both have. Never overwrites, never
    /// follows a link out of `source` (links are copied as links).
    static func copyMissing(from source: String, into destination: String, fileManager: FileManager,
                            prefix: String = "") throws -> (copies: [String], conflicts: [String]) {
        var copies: [String] = []
        var conflicts: [String] = []
        for name in try fileManager.contentsOfDirectory(atPath: source).sorted() where name != ".DS_Store" {
            let from = (source as NSString).appendingPathComponent(name)
            let to = (destination as NSString).appendingPathComponent(name)
            let relative = prefix + name
            let fromKind = ConfigCheck.entryKind(from)
            if ConfigCheck.entryKind(to) == .none {
                try fileManager.copyItem(atPath: from, toPath: to)
                copies.append(relative)
            } else if fromKind == .folder, resolvedKind(to) == .folder {
                let inner = try copyMissing(from: from, into: to, fileManager: fileManager, prefix: relative + "/")
                copies += inner.copies
                conflicts += inner.conflicts
            } else if fromKind == .file, resolvedKind(to) == .file, fileManager.contentsEqual(atPath: from, andPath: to) {
                continue
            } else if fromKind == .link, ConfigCheck.entryKind(to) == .link,
                      (try? fileManager.destinationOfSymbolicLink(atPath: from)) == (try? fileManager.destinationOfSymbolicLink(atPath: to)) {
                continue
            } else {
                conflicts.append(relative)
            }
        }
        return (copies, conflicts)
    }

    /// `agents.before-cmds-20261217-0450` (with `-2`, `-3`… if taken).
    static func backupName(for path: String, now: Date, fileManager: FileManager) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let base = "\((path as NSString).lastPathComponent).before-cmds-\(formatter.string(from: now))"
        let parent = (path as NSString).deletingLastPathComponent as NSString
        var name = base
        var counter = 2
        while ConfigCheck.entryKind(parent.appendingPathComponent(name)) != .none {
            name = "\(base)-\(counter)"
            counter += 1
        }
        return name
    }

    /// The kind of what `path` is, through links (a link to nothing is `.none`).
    static func resolvedKind(_ path: String) -> ConfigCheck.EntryKind {
        let kind = ConfigCheck.entryKind(path)
        guard kind == .link else { return kind }
        return ConfigCheck.entryKind(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
