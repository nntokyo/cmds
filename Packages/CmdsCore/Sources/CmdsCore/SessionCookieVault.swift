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
    /// True: that item is gone. The others of `service` stay.
    func delete(_ service: String, _ account: String) -> Bool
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
    /// A second copy of one quit while it is written; then it is renamed over `file`.
    private let newFile: URL
    /// Lies there once the person has chosen: a choice that is gone from the Keychain then is no choice, not the usual one.
    private let chosen: URL
    private let keyService: String
    private let choiceService: String
    private let keychain: any SessionCookieKeychain
    private let steps: SessionCookieSteps?

    public init(directory: URL, namespace: String, keychain: any SessionCookieKeychain, steps: SessionCookieSteps? = nil) {
        self.directory = directory
        self.keychain = keychain
        self.steps = steps
        file = directory.appendingPathComponent("copy")
        newFile = directory.appendingPathComponent("copy.new")
        chosen = directory.appendingPathComponent("chosen")
        keyService = "cmds browser sign-in copy (\(namespace))"
        choiceService = "cmds keeps browser sign-ins after quitting (\(namespace))"
    }

    /// Also one that was not finished: it is never used, only deleted.
    public var hasCopy: Bool { [file, newFile].contains { (try? FileManager.default.attributesOfItem(atPath: $0.path)) != nil } }

    /// Holds the folder for this process: with two cmds on one support folder, the second neither uses nor writes a copy.
    /// The descriptor stays open until the process ends; nil: another one has it, or the folder cannot be made.
    public func lock() -> Int32? {
        guard (try? makeDirectory()) != nil else { return nil }
        let descriptor = Darwin.open(directory.appendingPathComponent("lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Deletes the copy and its key, then gives its cookies if they may be used now. Nothing when it cannot be deleted.
    /// The file goes first, before the Keychain is asked anything (`choice` too): a Keychain that does not answer must not
    /// leave a copy for the launch after this one.
    public func take(build: String, now: Date = Date(), choice: () -> Choice?) -> [SessionCookieCopy.Cookie] {
        let data = hasCopy ? try? read() : nil
        discardFile()
        let choice = choice()
        guard !hasCopy else {
            _ = clear()
            return []
        }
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

    /// `replacing`: this quit has written a copy already (#1463). It stays as it is until the new one is complete, and if that fails or has no
    /// cookies. Otherwise nothing that lies there is from this quit, and it goes first.
    public func write(_ copy: SessionCookieCopy, replacing: Bool = false) {
        guard replacing || clear() else { return mark(.keysNotCleared) }
        guard !copy.cookies.isEmpty else { return mark(.nothingToKeep) }
        if !replacing { mark(.keysCleared) }
        let target = replacing ? newFile : file
        let account = copy.header.id.uuidString
        let key = SymmetricKey(size: .bits256)
        do {
            let data = try copy.sealed(with: key)
            guard data.count <= SessionCookieCopy.maximumSize else {
                mark(.tooLarge)
                return NSLog("cmds: too many browser sign-ins to keep")
            }
            mark(.sealed)
            try makeDirectory()
            guard keychain.write(keyService, account, key.withUnsafeBytes { Data($0) }) else {
                mark(.keyRefused)
                return NSLog("cmds: browser sign-ins are not kept: the Keychain did not take the key")
            }
            mark(.keyWritten)
            // Made for the user alone from the start; never over something that is there.
            let descriptor = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            if replacing {
                let earlier = (try? read()).flatMap { try? SessionCookieCopy.header(of: $0) }
                guard rename(newFile.path, file.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                // A key that stays opens nothing any more, and goes with the next `take`.
                if let earlier { _ = keychain.delete(keyService, earlier.id.uuidString) }
            }
            mark(.fileWritten)
        } catch {
            mark(.fileFailed)
            NSLog("cmds: browser sign-ins are not kept: \((error as NSError).domain) \((error as NSError).code)")
            guard replacing else { return _ = clear() }
            try? FileManager.default.removeItem(at: newFile)
            _ = keychain.delete(keyService, account)
        }
    }

    private func mark(_ step: SessionCookieSteps.Step) { steps?.mark(step) }

    private func makeDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    /// Deletes the file alone, without asking the Keychain; its key goes with the next `take`.
    public func discardFile() { for file in [file, newFile] { try? FileManager.default.removeItem(at: file) } }

    /// Whether neither a copy nor a key is left.
    private func clear() -> Bool {
        if hasCopy { discardFile() }
        return keychain.deleteAll(keyService) && !hasCopy
    }

    private func read() throws -> Data {
        let descriptor = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return try handle.read(upToCount: SessionCookieCopy.maximumSize + 1) ?? Data()
    }

    /// Without one: after updates. Nil when the Keychain cannot be read or holds something else, and when the person had
    /// chosen and the choice is gone (another program can delete it, or write over it, which makes it unreadable).
    public func choice() -> Choice? {
        switch keychain.read(choiceService, "choice") {
        case .missing: FileManager.default.fileExists(atPath: chosen.path) ? nil : .afterUpdates
        case .unreadable: nil
        case .found(let data): String(data: data, encoding: .utf8).flatMap(Choice.init)
        }
    }

    /// A choice that is not `always` also ends a copy still lying there. False: the choice stays as it was.
    public func setChoice(_ choice: Choice) -> Bool {
        guard choice == .always || clear() else { return false }
        let data = Data(choice.rawValue.utf8)
        // First: should the choice get lost below, it counts as none.
        try? makeDirectory()
        try? Data().write(to: chosen)
        guard keychain.write(choiceService, "choice", data) else { return false }
        if keychain.read(choiceService, "choice") == .found(data) { return true }
        // An item another program made: cmds may write into it but not read it. cmds makes its own again.
        return keychain.deleteAll(choiceService) && keychain.write(choiceService, "choice", data)
            && keychain.read(choiceService, "choice") == .found(data)
    }
}
