import Foundation

/// Copying top-level keys of Claude Code's `settings.json` from one account folder to another, only the keys the person
/// names (#858, Share Configuration stage 2). Settings change what runs and what is allowed, so nothing is copied by
/// default and there is no "all".
///
/// - Only key names are ever reported, never values.
/// - `statusLine` is not copied: "Set Up for cmds" writes each account's own.
/// - Keys that change what runs, what is allowed or which sign-in is used (`sensitiveKeys`) are marked, never
///   pre-selected by a UI.
/// - Before the target is changed, a copy is saved as `settings.json.before-cmds-DATE`. The new file is written next to
///   it and moved into place (with the old file's permissions) only if the target still holds what was read. It is
///   written anew: keys sorted, JSON's own spacing; the values of the other keys stay the same. A target that is a
///   link, is not a JSON object, or repeats a key at any depth (Claude Code would take the last) is left alone. A missing
///   target is created.
public enum SettingsKeyCopy {
    public static let fileName = "settings.json"
    public static let sensitiveKeys: Set<String> = [
        "permissions", "hooks", "mcpServers", "env", "disableAllHooks",
        "apiKeyHelper", "awsAuthRefresh", "awsCredentialExport", "otelHeadersHelper",
        "enabledPlugins", "extraKnownMarketplaces",
        "enableAllProjectMcpServers", "enabledMcpjsonServers", "disabledMcpjsonServers",
        "forceLoginMethod", "forceLoginOrgUUID",
    ]
    public static let refusedKeys: Set<String> = ["statusLine"]

    public struct KeyDifference: Codable, Equatable, Sendable {
        public var key: String
        /// The source has the key (else only the target has it: nothing to copy).
        public var inSource: Bool
        public var inTarget: Bool
        public var sensitive: Bool
    }

    public struct SettingsError: Error, CustomStringConvertible, Equatable {
        /// What went wrong reading a settings.json, so the app can say it in the person's language (#919); nil for
        /// the other errors (their English text is shown as it is).
        public enum Kind: Equatable, Sendable {
            case notAFile(path: String)
            case unreadable(path: String)
            case notAnObject(path: String)
            case repeatedKey(String, path: String)
        }

        public var description: String
        public var kind: Kind?
        public init(_ description: String, kind: Kind? = nil) {
            self.description = description
            self.kind = kind
        }
    }

    /// The top-level keys whose values differ between the two folders' settings.json (`statusLine` left out), sorted.
    public static func differences(source: String, target: String) throws -> [KeyDifference] {
        let from = try object(at: settingsPath(source)) ?? [:]
        let to = try object(at: settingsPath(target)) ?? [:]
        return Set(from.keys).union(to.keys).subtracting(refusedKeys).sorted().compactMap { key in
            if let a = from[key], let b = to[key], encoded(a) == encoded(b) { return nil }
            return KeyDifference(key: key, inSource: from[key] != nil, inTarget: to[key] != nil,
                                 sensitive: sensitiveKeys.contains(key))
        }
    }

    public struct Result: Codable, Equatable, Sendable {
        /// The keys set in the target.
        public var copied: [String]
        /// The name of the target's saved copy (nil when there was no target file).
        public var backup: String?
    }

    /// Sets `keys` in the target's settings.json to the source's values. Throws, changing nothing, when a key is
    /// refused or not in the source, or when a file is not a JSON object.
    @discardableResult
    public static func copy(keys: [String], source: String, target: String, now: Date = Date()) throws -> Result {
        let keys = Array(NSOrderedSet(array: keys)) as? [String] ?? keys
        guard !keys.isEmpty else { throw SettingsError("name the keys to copy") }
        if let refused = keys.first(where: refusedKeys.contains) {
            throw SettingsError("\(refused) is not copied: Set Up for cmds writes each account's own")
        }
        guard standardized(source) != standardized(target) else { throw SettingsError("the source and the target are the same folder") }
        let sourcePath = settingsPath(source)
        let targetPath = settingsPath(target)
        guard let from = try object(at: sourcePath, toWrite: true) else { throw SettingsError("\(sourcePath) does not exist") }
        if let missing = keys.first(where: { from[$0] == nil }) { throw SettingsError("\(missing) is not in \(sourcePath)") }
        let original = ConfigCheck.entryKind(targetPath) == .none ? nil : try read(targetPath)
        var to = try original.map { try parse($0, path: targetPath, toWrite: true) } ?? [:]
        for key in keys { to[key] = from[key] }
        return Result(copied: keys, backup: try write(to, over: original, in: target, now: now))
    }

    /// Adds `rule` to `permissions.allow` of the folder's settings.json (#1363). False: it is there already, nothing was changed.
    public static func allow(rule: String, in folder: String, now: Date = Date()) throws -> Bool {
        let path = settingsPath(folder)
        let original = ConfigCheck.entryKind(path) == .none ? nil : try read(path)
        var object = try original.map { try parse($0, path: path, toWrite: true) } ?? [:]
        guard var permissions = (object["permissions"] ?? [String: Any]()) as? [String: Any], var allow = (permissions["allow"] ?? [String]()) as? [String] else {
            throw SettingsError("the permissions in \(path) have an unknown form; left as they are")
        }
        guard !allow.contains(rule) else { return false }
        allow.append(rule)
        permissions["allow"] = allow
        object["permissions"] = permissions
        _ = try write(object, over: original, in: folder, now: now)
        return true
    }

    /// The new file in place of what was read (`original`; nil: there was none). Returns the name of the saved copy.
    private static func write(_ to: [String: Any], over original: Data?, in target: String, now: Date) throws -> String? {
        let targetPath = settingsPath(target)
        let data = try JSONSerialization.data(withJSONObject: to, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard let original else {
            guard ConfigCheck.isDirectory(target, .default) else { throw SettingsError("\(target) does not exist") }
            do {
                try data.write(to: URL(fileURLWithPath: targetPath), options: .withoutOverwriting)
            } catch {
                throw SettingsError("could not write \(targetPath) (it may have appeared meanwhile): \(error)")
            }
            return nil
        }
        guard ConfigCheck.entryKind(targetPath) == .file else { throw SettingsError("\(targetPath) is not a plain file; left as it is") }
        let fm = FileManager.default
        let folder = (targetPath as NSString).deletingLastPathComponent as NSString
        let backupName = ConfigSharing.backupName(for: targetPath, now: now, fileManager: fm)
        let backup = folder.appendingPathComponent(backupName)
        try fm.copyItem(atPath: targetPath, toPath: backup)
        // The new content beside the file, then moved over it in one step (a crash leaves the old or the new file,
        // never half of one), only if the file still holds what was read.
        let temporary = folder.appendingPathComponent(".settings.json.cmds-\(UUID().uuidString)")
        let mode = (try? fm.attributesOfItem(atPath: targetPath)[.posixPermissions]) ?? 0o644
        guard fm.createFile(atPath: temporary, contents: data, attributes: [.posixPermissions: mode]) else {
            throw SettingsError("could not write beside \(targetPath)")
        }
        guard ConfigCheck.entryKind(targetPath) == .file, ConfigCheck.read(targetPath) == original else {
            try? fm.removeItem(atPath: temporary)
            throw SettingsError("\(targetPath) changed meanwhile; left as it is (a copy is at \(backup))")
        }
        guard rename(temporary, targetPath) == 0 else {
            let reason = String(cString: strerror(errno))
            try? fm.removeItem(atPath: temporary)
            throw SettingsError("could not replace \(targetPath): \(reason)")
        }
        return backupName
    }

    static func settingsPath(_ folder: String) -> String { (folder as NSString).appendingPathComponent(fileName) }

    static func read(_ path: String) throws -> Data {
        guard let data = ConfigCheck.read(path) else {
            throw SettingsError("\(path) cannot be read or is larger than 1 MB", kind: .unreadable(path: path))
        }
        return data
    }

    /// `toWrite`: its values are written again, so a repeated key is refused at any depth: a `deny` of `permissions` could get lost.
    static func parse(_ data: Data, path: String, toWrite: Bool = false) throws -> [String: Any] {
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError("\(path) is not a JSON object", kind: .notAnObject(path: path))
        }
        // Foundation keeps the first of a repeated key, JavaScript the last: such a file is not rewritten.
        if let repeated = repeatedKey(data, atAnyDepth: toWrite) {
            throw SettingsError("\(path) has the key \(repeated) more than once; left as it is",
                                kind: .repeatedKey(repeated, path: path))
        }
        return object
    }

    /// A key that appears more than once in the top-level object, or in any object (a small scan of the JSON text), else nil.
    static func repeatedKey(_ data: Data, atAnyDepth: Bool) -> String? {
        let bytes = [UInt8](data)
        var index = 0
        /// The keys of each object that is open; nil for a list.
        var seen: [Set<String>?] = []
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                var end = index + 1
                while end < bytes.count, bytes[end] != UInt8(ascii: "\"") { end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1 }
                if let last = seen.indices.last, seen[last] != nil, atAnyDepth || last == 0 {
                    var next = end + 1
                    while next < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[next]) { next += 1 }
                    if next < bytes.count, bytes[next] == UInt8(ascii: ":"),
                       let key = try? JSONSerialization.jsonObject(with: Data(bytes[index...min(end, bytes.count - 1)]),
                                                                   options: .fragmentsAllowed) as? String,
                       seen[last]?.insert(key).inserted == false {
                        return key
                    }
                }
                index = end + 1
                continue
            }
            if byte == UInt8(ascii: "{") { seen.append([]) }
            if byte == UInt8(ascii: "[") { seen.append(nil) }
            if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") { _ = seen.popLast() }
            index += 1
        }
        return nil
    }

    /// A value as JSON text, keys sorted: tells `true` from `1`.
    static func encoded(_ value: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys, .fragmentsAllowed])
    }

    /// The file's object; nil when there is no file.
    static func object(at path: String, toWrite: Bool = false) throws -> [String: Any]? {
        switch ConfigSharing.resolvedKind(path) {
        case .none: return nil
        case .file: return try parse(read(path), path: path, toWrite: toWrite)
        default: throw SettingsError("\(path) is not a file", kind: .notAFile(path: path))
        }
    }

    static func standardized(_ path: String) -> String { ConfigSharing.standardized(path) }
}
