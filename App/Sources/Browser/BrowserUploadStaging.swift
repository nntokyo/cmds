import Foundation
import CmdsCore

/// Copies of an agent's files for a page's file dialog (`browser.upload` via the dialog, #540): WebKit reads a chosen
/// file from disk only when the page reads or sends it, so the copies stay until the pane closes (at most
/// `keptPerPane` uploads); what an earlier run left is removed at launch (pages are loaded anew). Under the support folder, private to the user (folders 0700, files 0600). The app writes
/// only the bytes the caller sent (the CLI or `cmds mcp` read them, with the agent's rights); it never reads the
/// agent's paths.
enum BrowserUploadStaging {
    static var root: URL { CmdsEnv.supportDirectoryURL().appendingPathComponent("upload-staging", isDirectory: true) }
    /// Uploads whose copies a pane keeps (each at most `BrowserUpload.maxStagedBytes`): older ones are removed.
    static let keptPerPane = 5

    /// A new folder with the files under their own names (each in a numbered folder: two files may share a name).
    static func stage(_ files: [BrowserUpload.File]) throws -> (folder: URL, urls: [URL]) {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A folder there already: a real folder of this user's, private.
        var info = stat()
        guard lstat(root.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else {
            throw RPCError(code: 500, message: "the folder for uploads is not usable")
        }
        if info.st_mode & 0o077 != 0 { chmod(root.path, 0o700) }
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var urls: [URL] = []
        do {
            for (index, file) in files.enumerated() {
                let holder = folder.appendingPathComponent(String(index), isDirectory: true)
                try manager.createDirectory(at: holder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let url = holder.appendingPathComponent(file.name, isDirectory: false)
                // A plain name (BrowserUpload.files): nothing outside the folder.
                guard url.deletingLastPathComponent().standardizedFileURL == holder.standardizedFileURL else {
                    throw RPCError.invalidParams("each file needs a plain name")
                }
                guard manager.createFile(atPath: url.path, contents: file.data, attributes: [.posixPermissions: 0o600]) else {
                    throw RPCError(code: 500, message: "could not keep \(file.name) for the page")
                }
                urls.append(url)
            }
        } catch {
            remove(folder)
            throw error
        }
        return (folder, urls)
    }

    // MARK: Large files (#1041)

    /// A folder handed out with `browser.upload_folder` and not used yet: for which browser pane, asked by which
    /// terminal, and when. The caller copies files over `BrowserUpload.maxBytes` into it and names it in
    /// `browser.upload` for the same pane. Unused ones go after `pendingLifetime`.
    struct Pending {
        var pane: String
        var opener: String
        var since: Date
    }
    @MainActor private static var pending: [String: Pending] = [:]
    static let pendingLifetime: TimeInterval = 15 * 60
    /// Folders handed out and not used yet, at most (each may hold up to `BrowserUpload.maxStagedBytes`).
    static let maxPending = 4

    /// A new empty private folder for `pane`'s upload (asked by terminal `opener`): its id and path.
    @MainActor
    static func prepare(pane: String, opener: String, now: Date = Date()) throws -> (id: String, url: URL) {
        dropExpired(now: now)
        guard pending.count < maxPending else {
            throw RPCError(code: 429, message: "\(maxPending) upload folders are waiting already: use them, or try again in \(Int(pendingLifetime / 60)) minutes")
        }
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try checkRoot()
        let id = UUID().uuidString
        let folder = root.appendingPathComponent(id, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        pending[id] = Pending(pane: pane, opener: opener, since: now)
        // Gone when unused, also if no other upload comes to look.
        DispatchQueue.main.asyncAfter(deadline: .now() + pendingLifetime + 1) {
            MainActor.assumeIsolated { dropExpired(now: Date()) }
        }
        return (id, folder)
    }

    /// The staged files of `pane`'s request, as `stage` returns them. The folder must have been handed out for this
    /// pane and terminal and not used yet. Each `<index>/<name>` is opened without following links at any level (a
    /// link could reach a file the agent could not or would not send) and must be a plain file of this user's with one
    /// link and the stated size; what was opened is then cloned (APFS: no time, no space) into a new folder the caller
    /// does not know, which the page's file dialog gets, so a file swapped after the check is not what the page reads.
    /// The caller's folder is removed. The app reads none of the bytes.
    @MainActor
    static func take(_ files: [BrowserUpload.File], pane: String?, now: Date = Date()) throws -> (folder: URL, urls: [URL]) {
        dropExpired(now: now)
        guard let id = files.first?.staging, files.allSatisfy({ $0.staging == id }),
              let entry = pending[id], entry.pane == pane else {
            throw RPCError.invalidParams("the staging folder was not handed out for this pane, was used already, or expired: ask for a new one")
        }
        pending[id] = nil
        let given = root.appendingPathComponent(id, isDirectory: true)
        defer { remove(given) }
        try checkRoot()
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { throw RPCError(code: 500, message: "the folder for uploads is not usable") }
        defer { close(rootFD) }
        let givenFD = openat(rootFD, id, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard givenFD >= 0 else { throw RPCError.invalidParams("the staging folder is gone") }
        defer { close(givenFD) }
        let kept = UUID().uuidString
        guard mkdirat(rootFD, kept, 0o700) == 0 else { throw RPCError(code: 500, message: "could not keep the files for the page") }
        let folder = root.appendingPathComponent(kept, isDirectory: true)
        do {
            let keptFD = openat(rootFD, kept, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard keptFD >= 0 else { throw RPCError(code: 500, message: "could not keep the files for the page") }
            defer { close(keptFD) }
            let urls = try files.enumerated().map { index, file -> URL in
                let refused = RPCError.invalidParams("\(file.name) is not in the staging folder as a plain file of \(file.size) bytes")
                let holderFD = openat(givenFD, String(index), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard holderFD >= 0 else { throw refused }
                defer { close(holderFD) }
                let fileFD = openat(holderFD, file.name, O_RDONLY | O_NOFOLLOW)
                guard fileFD >= 0 else { throw refused }
                defer { close(fileFD) }
                var info = stat()
                guard fstat(fileFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
                      info.st_nlink == 1, info.st_size == off_t(file.size) else { throw refused }
                let name = String(index)
                guard mkdirat(keptFD, name, 0o700) == 0 else { throw RPCError(code: 500, message: "could not keep \(file.name) for the page") }
                let holderKeptFD = openat(keptFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard holderKeptFD >= 0 else { throw RPCError(code: 500, message: "could not keep \(file.name) for the page") }
                defer { close(holderKeptFD) }
                try cloneOrCopy(fileFD, size: file.size, into: holderKeptFD, name: file.name)
                return folder.appendingPathComponent(name, isDirectory: true).appendingPathComponent(file.name, isDirectory: false)
            }
            return (folder, urls)
        } catch {
            remove(folder)
            throw error
        }
    }

    /// The opened file into `directory` as `name` (0600): a clone, or a copy of exactly `size` bytes where the volume
    /// cannot clone.
    private static func cloneOrCopy(_ source: Int32, size: Int, into directory: Int32, name: String) throws {
        if fclonefileat(source, directory, name, 0) == 0 {
            fchmodat(directory, name, 0o600, AT_SYMLINK_NOFOLLOW)
            return
        }
        let target = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard target >= 0 else { throw RPCError(code: 500, message: "could not keep \(name) for the page") }
        defer { close(target) }
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var left = size
        var offset: off_t = 0
        while left > 0 {
            let got = buffer.withUnsafeMutableBytes { pread(source, $0.baseAddress, min(left, $0.count), offset) }
            guard got > 0 else { throw RPCError(code: 500, message: "could not keep \(name) for the page") }
            let put = buffer.withUnsafeBytes { write(target, $0.baseAddress, got) }
            guard put == got else { throw RPCError(code: 500, message: "could not keep \(name) for the page") }
            left -= got
            offset += off_t(got)
        }
    }

    /// Whether `id` was handed out for `pane`'s upload asked by terminal `opener`, and is not used yet.
    @MainActor
    static func isPending(_ id: String, pane: String, opener: String) -> Bool {
        pending[id].map { $0.pane == pane && $0.opener == opener } ?? false
    }

    /// A handed-out folder `pane`'s request did not use (refused, or failed before the dialog).
    @MainActor
    static func discard(_ id: String, pane: String, opener: String) {
        guard let entry = pending[id], entry.pane == pane, entry.opener == opener else { return }
        pending[id] = nil
        remove(root.appendingPathComponent(id, isDirectory: true))
    }

    /// The root is a real folder of this user's, private.
    private static func checkRoot() throws {
        var info = stat()
        guard lstat(root.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else {
            throw RPCError(code: 500, message: "the folder for uploads is not usable")
        }
        if info.st_mode & 0o077 != 0 { chmod(root.path, 0o700) }
    }

    @MainActor
    private static func dropExpired(now: Date) {
        for (id, entry) in pending where now.timeIntervalSince(entry.since) > pendingLifetime {
            pending[id] = nil
            remove(root.appendingPathComponent(id, isDirectory: true))
        }
    }

    static func remove(_ folder: URL) {
        guard folder.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// At launch, before any page: everything an earlier run left (no page of this run uses it).
    static func removeLeftovers() {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for folder in folders { try? manager.removeItem(at: folder) }
    }
}
