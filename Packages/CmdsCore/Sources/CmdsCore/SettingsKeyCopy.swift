import Foundation

/// Copying top-level keys of Claude Code's `settings.json` from one account folder to another, only the keys the person
/// names (#858, Share Configuration stage 2). Settings change what runs and what is allowed, so nothing is copied by
/// default and there is no "all".
///
/// - Only key names are ever reported, never values.
/// - `statusLine` is not copied: "Set Up for cmds" writes each account's own.
/// - `permissions`, `hooks`, `mcpServers` and `env` are *sensitive*: listed, never pre-selected by a UI.
/// - Before the target is changed, a copy is saved as `settings.json.before-cmds-DATE`; the file is then rewritten in
///   place (mode and links kept) only if it still holds what was read. A missing target is created.
public enum SettingsKeyCopy {
    public static let fileName = "settings.json"
    public static let sensitiveKeys: Set<String> = ["permissions", "hooks", "mcpServers", "env"]
    public static let refusedKeys: Set<String> = ["statusLine"]

    public struct KeyDifference: Codable, Equatable, Sendable {
        public var key: String
        /// The source has the key (else only the target has it: nothing to copy).
        public var inSource: Bool
        public var inTarget: Bool
        public var sensitive: Bool
    }

    public struct SettingsError: Error, CustomStringConvertible, Equatable {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    /// The top-level keys whose values differ between the two folders' settings.json (`statusLine` left out), sorted.
    public static func differences(source: String, target: String) throws -> [KeyDifference] {
        let from = try object(at: settingsPath(source)) ?? [:]
        let to = try object(at: settingsPath(target)) ?? [:]
        return Set(from.keys).union(to.keys).subtracting(refusedKeys).sorted().compactMap { key in
            if let a = from[key], let b = to[key], NSDictionary(dictionary: ["v": a]).isEqual(to: ["v": b]) { return nil }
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
        guard let from = try object(at: sourcePath) else { throw SettingsError("\(sourcePath) does not exist") }
        if let missing = keys.first(where: { from[$0] == nil }) { throw SettingsError("\(missing) is not in \(sourcePath)") }
        let original = ConfigCheck.entryKind(targetPath) == .none ? nil : try read(targetPath)
        var to = try original.map(parse) ?? [:]
        for key in keys { to[key] = from[key] }
        let data = try JSONSerialization.data(withJSONObject: to, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard let original else {
            guard ConfigCheck.isDirectory(target, .default) else { throw SettingsError("\(target) does not exist") }
            do {
                try data.write(to: URL(fileURLWithPath: targetPath), options: .withoutOverwriting)
            } catch {
                throw SettingsError("could not write \(targetPath) (it may have appeared meanwhile): \(error)")
            }
            return Result(copied: keys, backup: nil)
        }
        guard ConfigCheck.entryKind(targetPath) == .file else { throw SettingsError("\(targetPath) is not a plain file; left as it is") }
        let backupName = ConfigSharing.backupName(for: targetPath, now: now, fileManager: .default)
        let backup = ((targetPath as NSString).deletingLastPathComponent as NSString).appendingPathComponent(backupName)
        try FileManager.default.copyItem(atPath: targetPath, toPath: backup)
        guard let handle = FileHandle(forUpdatingAtPath: targetPath) else { throw SettingsError("cannot open \(targetPath)") }
        defer { try? handle.close() }
        guard try handle.readToEnd() ?? Data() == original else {
            throw SettingsError("\(targetPath) changed meanwhile; left as it is (a copy is at \(backup))")
        }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: data)
        try handle.truncate(atOffset: UInt64(data.count))
        return Result(copied: keys, backup: backupName)
    }

    static func settingsPath(_ folder: String) -> String { (folder as NSString).appendingPathComponent(fileName) }

    static func read(_ path: String) throws -> Data {
        guard let data = ConfigCheck.read(path) else { throw SettingsError("\(path) cannot be read or is larger than 1 MB") }
        return data
    }

    static func parse(_ data: Data) throws -> [String: Any] {
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError("settings.json is not a JSON object")
        }
        return object
    }

    /// The file's object; nil when there is no file.
    static func object(at path: String) throws -> [String: Any]? {
        switch ConfigSharing.resolvedKind(path) {
        case .none: return nil
        case .file: return try parse(read(path))
        default: throw SettingsError("\(path) is not a file")
        }
    }

    static func standardized(_ path: String) -> String { ConfigSharing.standardized(path) }
}
