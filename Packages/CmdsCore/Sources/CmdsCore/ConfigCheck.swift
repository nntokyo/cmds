import CryptoKit
import Foundation

/// Which of an agent's configuration items each Claude Code account folder has like the first ("home") account, read
/// only (#858): CLAUDE.md, agents, skills, commands, output styles, settings and plugins. A switch to an account whose
/// CLAUDE.md or agents differ is a switch to other instructions; the check names those items, and changes nothing.
///
/// - Reads with lstat; regular files and folders only. A link is resolved only to say whether it points at the home
///   item, never followed for content.
/// - Files are read up to 1 MB; folders up to 2,000 files and 20 MB, past that `tooLarge`.
/// - `settings.json` is compared by top-level key, without `statusLine` and `hooks` (each account has its own by
///   design). Only key names are reported, never values.
public enum ConfigCheck {
    public enum Kind: String, Codable, Sendable { case instructionFile, instructionFolder, settings }

    public struct Item: Equatable, Sendable {
        public var path: String
        public var kind: Kind
        public var isFolder: Bool
    }

    /// Claude Code's items in a config folder (`projects/` is shared by `cmds accounts share`; anything else is not read).
    public static let claudeItems: [Item] = [
        Item(path: "CLAUDE.md", kind: .instructionFile, isFolder: false),
        Item(path: "agents", kind: .instructionFolder, isFolder: true),
        Item(path: "skills", kind: .instructionFolder, isFolder: true),
        Item(path: "commands", kind: .instructionFolder, isFolder: true),
        Item(path: "output-styles", kind: .instructionFolder, isFolder: true),
        Item(path: "settings.json", kind: .settings, isFolder: false),
        Item(path: "plugins", kind: .settings, isFolder: true),
    ]

    public enum State: String, Codable, Sendable {
        /// A link to the home item.
        case shared
        /// The same content.
        case same
        /// A CLAUDE.md that imports the home one (`@…/CLAUDE.md` as its first line) and adds lines of its own.
        case ownLines
        case differs
        /// The home has it, this account does not.
        case missing
        /// This account has it, the home does not.
        case extra
        case tooLarge
    }

    public struct Finding: Codable, Equatable, Sendable {
        public var account: String
        public var item: String
        public var state: State
        /// settings.json: the top-level keys that differ (names only).
        public var keys: [String]?
    }

    public static let maxFileBytes = 1 << 20
    public static let maxFolderFiles = 2_000
    public static let maxFolderBytes = 20 << 20
    static let ignoredSettingsKeys: Set<String> = ["statusLine", "hooks"]

    /// Every non-home account against the home (the first account whose folder exists). Items alike everywhere
    /// (`shared`, `same`) are left out unless `all`.
    public static func compare(accounts: [(name: String, folder: String)], all: Bool = false,
                               fileManager: FileManager = .default) -> [Finding] {
        let existing = accounts.filter { isDirectory($0.folder, fileManager) }
        guard let home = existing.first else { return [] }
        var findings: [Finding] = []
        for account in existing.dropFirst() {
            for item in claudeItems {
                guard let finding = compare(item, account: account, home: home.folder, fileManager: fileManager) else { continue }
                if all || (finding.state != .shared && finding.state != .same) { findings.append(finding) }
            }
        }
        return findings
    }

    static func compare(_ item: Item, account: (name: String, folder: String), home: String,
                        fileManager: FileManager) -> Finding? {
        var homePath = (home as NSString).appendingPathComponent(item.path)
        let path = (account.folder as NSString).appendingPathComponent(item.path)
        var homeKind = entryKind(homePath)
        let kind = entryKind(path)
        // A home item that is a link (dotfiles kept elsewhere): compare with what it points to. Only read, within the
        // same size limits; a link to anything but a file or a folder is not compared.
        if homeKind == .link {
            if kind == .link, resolves(path, to: homePath) { return Finding(account: account.name, item: item.path, state: .shared, keys: nil) }
            let target = URL(fileURLWithPath: homePath).resolvingSymlinksInPath().path
            let targetKind = entryKind(target)
            guard targetKind == .file || targetKind == .folder else { return nil }
            homePath = target
            homeKind = targetKind
        }
        func finding(_ state: State, keys: [String]? = nil) -> Finding {
            Finding(account: account.name, item: item.path, state: state, keys: keys)
        }
        switch (homeKind, kind) {
        case (.none, .none): return nil
        case (_, .none): return finding(.missing)
        case (.none, _), (.link, _):
            return homeKind == .none ? finding(.extra) : nil
        case (_, .link):
            return finding(resolves(path, to: homePath) ? .shared : .differs)
        case (.file, .file) where !item.isFolder:
            guard let mine = read(path), let theirs = read(homePath) else { return finding(.tooLarge) }
            if mine == theirs { return finding(.same) }
            if item.kind == .settings {
                let keys = differingKeys(mine, theirs)
                return keys.map { $0.isEmpty ? finding(.same) : finding(.differs, keys: $0) } ?? finding(.differs)
            }
            if item.kind == .instructionFile,
               let imported = importsHome(mine, homePath: homePath, accountFolder: account.folder) {
                return finding(imported ? .ownLines : .shared)
            }
            return finding(.differs)
        case (.folder, .folder) where item.isFolder:
            guard let mine = digest(path, fileManager), let theirs = digest(homePath, fileManager) else { return finding(.tooLarge) }
            return finding(mine == theirs ? .same : .differs)
        default:
            return finding(.differs)
        }
    }

    enum EntryKind { case none, file, folder, link, other }

    static func entryKind(_ path: String) -> EntryKind {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .none }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .folder
        case S_IFLNK: return .link
        default: return .other
        }
    }

    public static func isDirectory(_ path: String, _ fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// The link resolves to the home item (both resolved, so a link to a link of it counts too).
    static func resolves(_ link: String, to target: String) -> Bool {
        let a = URL(fileURLWithPath: link).resolvingSymlinksInPath().standardizedFileURL.path
        let b = URL(fileURLWithPath: target).resolvingSymlinksInPath().standardizedFileURL.path
        return a == b
    }

    static func read(_ path: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxFileBytes + 1), data.count <= maxFileBytes else { return nil }
        return data
    }

    /// Top-level keys whose values differ, or are in one only; nil when either is not a JSON object.
    static func differingKeys(_ a: Data, _ b: Data) -> [String]? {
        guard let left = try? JSONSerialization.jsonObject(with: a) as? [String: Any],
              let right = try? JSONSerialization.jsonObject(with: b) as? [String: Any] else { return nil }
        let keys = Set(left.keys).union(right.keys).subtracting(ignoredSettingsKeys)
        return keys.filter { key in
            guard let l = left[key], let r = right[key] else { return true }
            return !(NSDictionary(dictionary: ["v": l]).isEqual(to: ["v": r]))
        }.sorted()
    }

    /// The first non-empty line is `@<path>` naming the home CLAUDE.md (absolute, `~/…`, or relative to the account
    /// folder): true when lines of its own follow, false when the import is all it has (the same instructions);
    /// nil when it does not import the home one.
    static func importsHome(_ data: Data, homePath: String, accountFolder: String) -> Bool? {
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first, first.hasPrefix("@") else { return nil }
        var target = String(first.dropFirst())
        if target.hasPrefix("~") { target = (target as NSString).expandingTildeInPath }
        if !target.hasPrefix("/") { target = (accountFolder as NSString).appendingPathComponent(target) }
        guard resolves(target, to: homePath) else { return nil }
        return lines.count > 1
    }

    /// SHA-256 over the sorted relative paths and contents of a folder's regular files (links named, not followed);
    /// nil past the limits.
    static func digest(_ folder: String, _ fileManager: FileManager) -> String? {
        guard let walker = fileManager.enumerator(atPath: folder) else { return nil }
        var entries: [String] = []
        while let relative = walker.nextObject() as? String {
            // Finder's folder notes are not instructions.
            if (relative as NSString).lastPathComponent == ".DS_Store" { continue }
            entries.append(relative)
            if entries.count > maxFolderFiles { return nil }
        }
        var hasher = SHA256()
        var total = 0
        for relative in entries.sorted() {
            let full = (folder as NSString).appendingPathComponent(relative)
            switch entryKind(full) {
            case .file:
                guard let data = read(full) else { return nil }
                total += data.count
                if total > maxFolderBytes { return nil }
                hasher.update(data: Data("f:\(relative)\u{0}".utf8))
                hasher.update(data: data)
            case .link:
                let target = (try? fileManager.destinationOfSymbolicLink(atPath: full)) ?? ""
                hasher.update(data: Data("l:\(relative)\u{0}\(target)\u{0}".utf8))
            case .folder:
                hasher.update(data: Data("d:\(relative)\u{0}".utf8))
            default:
                continue
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
