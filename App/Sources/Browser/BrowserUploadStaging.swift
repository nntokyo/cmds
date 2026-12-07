import Foundation
import CmdsCore

/// Copies of an agent's files for a page's file dialog (`browser.upload` via the dialog, #540): WebKit reads a chosen
/// file from disk only when the page reads or sends it, so the copies stay until the pane closes (at most
/// `keptPerPane` uploads); what an earlier run left is removed at launch (pages are loaded anew). Under the support folder, private to the user (folders 0700, files 0600). The app writes
/// only the bytes the caller sent (the CLI or `cmds mcp` read them, with the agent's rights); it never reads the
/// agent's paths.
enum BrowserUploadStaging {
    static var root: URL { CmdsEnv.supportDirectoryURL().appendingPathComponent("upload-staging", isDirectory: true) }
    /// Uploads whose copies a pane keeps (each at most `BrowserUpload.maxBytes`): older ones are removed.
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
