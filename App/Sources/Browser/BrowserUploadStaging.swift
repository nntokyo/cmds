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

    /// Folders handed out with `browser.upload_folder` and not used yet, with when: the caller copies files over
    /// `BrowserUpload.maxBytes` into one and names it in `browser.upload`. Unused ones go after `pendingLifetime`.
    @MainActor private static var pending: [String: Date] = [:]
    static let pendingLifetime: TimeInterval = 15 * 60

    /// A new empty private folder for a caller to copy large files into: its id and path.
    @MainActor
    static func prepare(now: Date = Date()) throws -> (id: String, url: URL) {
        dropExpired(now: now)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try checkRoot()
        let id = UUID().uuidString
        let folder = root.appendingPathComponent(id, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        pending[id] = now
        return (id, folder)
    }

    /// The staged files of a request, checked, as `stage` returns them: the folder was handed out and not used yet,
    /// and holds exactly `<index>/<name>` for each file, plain files of the stated sizes (no links: a link could point
    /// at a file the agent's check refused). The app reads none of them; the page's file dialog gets their paths.
    @MainActor
    static func take(_ files: [BrowserUpload.File], now: Date = Date()) throws -> (folder: URL, urls: [URL]) {
        dropExpired(now: now)
        guard let id = files.first?.staging, files.allSatisfy({ $0.staging == id }), pending.removeValue(forKey: id) != nil else {
            throw RPCError.invalidParams("the staging folder was not handed out, was used already, or expired: ask for a new one")
        }
        let folder = root.appendingPathComponent(id, isDirectory: true)
        do {
            try checkRoot()
            let manager = FileManager.default
            let entries = try manager.contentsOfDirectory(atPath: folder.path)
            guard Set(entries) == Set(files.indices.map(String.init)) else {
                throw RPCError.invalidParams("the staging folder holds other files than the ones named")
            }
            let urls = try files.enumerated().map { index, file -> URL in
                let holder = folder.appendingPathComponent(String(index), isDirectory: true)
                let url = holder.appendingPathComponent(file.name, isDirectory: false)
                var info = stat()
                guard (try? manager.contentsOfDirectory(atPath: holder.path)) == [file.name],
                      lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
                      info.st_nlink == 1, Int(info.st_size) == file.size else {
                    throw RPCError.invalidParams("\(file.name) is not in the staging folder as a plain file of \(file.size) bytes")
                }
                return url
            }
            return (folder, urls)
        } catch {
            remove(folder)
            throw error
        }
    }

    /// A handed-out folder the request will not use (refused before the dialog).
    @MainActor
    static func discard(_ id: String) {
        guard pending.removeValue(forKey: id) != nil else { return }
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
        for (id, since) in pending where now.timeIntervalSince(since) > pendingLifetime {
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
