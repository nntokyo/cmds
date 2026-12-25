import CryptoKit
import Foundation

public enum SessionCookieKeychainAnswer: Equatable, Sendable {
    case found(Data)
    case missing
    /// There may be an item, but it cannot be read now.
    case unreadable
}

/// The part of the Keychain that `SessionCookieVault` uses.
public protocol SessionCookieKeychain: Sendable {
    func read(_ service: String, _ account: String) -> SessionCookieKeychainAnswer
    /// Puts `data` in the place of what is there; false: what was there is still there.
    func write(_ service: String, _ account: String, _ data: Data) -> Bool
    /// True: no item of `service` is left.
    func deleteAll(_ service: String) -> Bool
}

/// Where the copy of undated cookies lies (#1314, `SessionCookieCopy`): a file only the user can read, and its key in the
/// Keychain. One copy at a time; its key goes with it. The person's choice is in the Keychain too, and not in the
/// defaults, which every `defaults write` changes.
public struct SessionCookieVault: Sendable {
    /// When undated cookies are carried over a restart (Settings › Browser).
    public enum Choice: String, CaseIterable, Sendable { case never, afterUpdates, always }

    private let directory: URL
    private let file: URL
    private let keyService: String
    private let choiceService: String
    private let keychain: any SessionCookieKeychain

    public init(directory: URL, namespace: String, keychain: any SessionCookieKeychain) {
        self.directory = directory
        self.keychain = keychain
        file = directory.appendingPathComponent("copy")
        keyService = "cmds browser sign-in copy (\(namespace))"
        choiceService = "cmds keeps browser sign-ins after quitting (\(namespace))"
    }

    public var hasCopy: Bool { (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil }

    /// Deletes the copy and its key, then gives its cookies if they may be used now. Nothing when it cannot be deleted.
    public func take(build: String, choice: Choice?, now: Date = Date()) -> [SessionCookieCopy.Cookie] {
        let data = hasCopy ? try? read() : nil
        var key: Data?
        if let data, let header = try? SessionCookieCopy.header(of: data),
           case .found(let found) = keychain.read(keyService, header.id.uuidString) { key = found }
        guard clear(), let data, let key, let choice, choice != .never else { return [] }
        do {
            let copy = try SessionCookieCopy(file: data, key: SymmetricKey(data: key))
            return try copy.usable(now: now, build: build, keepsAfterQuit: choice == .always)
        } catch {
            NSLog("cmds: the copy of browser sign-ins is not used: \(error)")
            return []
        }
    }

    public func write(_ copy: SessionCookieCopy) {
        guard clear(), !copy.cookies.isEmpty else { return }
        let key = SymmetricKey(size: .bits256)
        do {
            let data = try copy.sealed(with: key)
            guard data.count <= SessionCookieCopy.maximumSize else { return NSLog("cmds: too many browser sign-ins to keep") }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            guard keychain.write(keyService, copy.header.id.uuidString, key.withUnsafeBytes { Data($0) }) else {
                return NSLog("cmds: browser sign-ins are not kept: the Keychain did not take the key")
            }
            // Made for the user alone from the start; never over something that is there.
            let descriptor = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            NSLog("cmds: browser sign-ins are not kept: \((error as NSError).domain) \((error as NSError).code)")
            _ = clear()
        }
    }

    /// Whether neither a copy nor a key is left.
    private func clear() -> Bool {
        let keysGone = keychain.deleteAll(keyService)
        if hasCopy { try? FileManager.default.removeItem(at: file) }
        return !hasCopy && keysGone
    }

    private func read() throws -> Data {
        let descriptor = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return try handle.read(upToCount: SessionCookieCopy.maximumSize + 1) ?? Data()
    }

    /// Without one: after updates. Nil when the Keychain cannot be read, or holds something else.
    public func choice() -> Choice? {
        switch keychain.read(choiceService, "choice") {
        case .missing: .afterUpdates
        case .unreadable: nil
        case .found(let data): String(data: data, encoding: .utf8).flatMap(Choice.init)
        }
    }

    /// A choice that is not `always` also ends a copy still lying there. False: the choice stays as it was.
    public func setChoice(_ choice: Choice) -> Bool {
        guard choice == .always || clear() else { return false }
        return keychain.write(choiceService, "choice", Data(choice.rawValue.utf8))
    }
}
