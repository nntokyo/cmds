import AppKit
import CmdsCore
import NetFS

/// Mounts network shares for files panes (#499 part 1, `NetworkShare`): SMB, WebDAV and AFP through NetFS, as Finder's
/// Connect to Server. macOS shows its own login sheet when the server needs one and keeps the password in the user's
/// Keychain; cmds never sees it. A share already mounted is reused.
@MainActor
enum NetworkShareMounter {
    static let recentKey = "RecentNetworkShares"

    enum Failure: Error, CustomStringConvertible {
        case refused
        case mount(Int32)

        var description: String {
            switch self {
            case .refused: return String(localized: "Not connected.", comment: "Connect to Server: the user said no")
            case .mount(let code):
                switch code {
                case Int32(ECANCELED), Int32(-128): return String(localized: "Not connected.", comment: "Connect to Server: the user said no")
                case Int32(EAUTH), Int32(EACCES), Int32(EPERM):
                    return String(localized: "The server did not accept the name or password.", comment: "Connect to Server")
                case Int32(ENOENT): return String(localized: "The server has no such share or folder.", comment: "Connect to Server")
                case Int32(EHOSTUNREACH), Int32(ETIMEDOUT), Int32(ECONNREFUSED):
                    return String(localized: "The server could not be reached.", comment: "Connect to Server")
                default: return String(localized: "Couldn’t connect to the server (error \(code)).", comment: "Connect to Server")
                }
            }
        }
    }

    @MainActor static var recent: [String] { AppSettings.shared.defaults.stringArray(forKey: recentKey) ?? [] }

    /// The local folder for `url`: its share mounted (or already mounted) and the rest of its path inside it.
    static func mount(_ url: URL) async throws -> String {
        let share = NetworkShare.mountURL(url)
        let root: String
        if let mounted = mountedPath(of: share) {
            root = mounted
        } else {
            do {
                root = try await mountNew(share)
            } catch Failure.mount(let code) where code == Int32(EEXIST) {
                // Mounted after all, under an address written differently: look again.
                guard let mounted = mountedPath(of: share) else { throw Failure.mount(code) }
                root = mounted
            }
        }
        AppSettings.shared.defaults.set(NetworkShare.recent(recent, adding: url), forKey: recentKey)
        let sub = NetworkShare.subpath(of: url)
        let folder = ((sub.isEmpty ? root : (root as NSString).appendingPathComponent(sub)) as NSString).standardizingPath
        // Never a folder outside the share (parse refuses `..`; this holds whatever the path).
        guard folder == root || folder.hasPrefix(root + "/") else { throw Failure.mount(Int32(ENOENT)) }
        return folder
    }

    /// Where `share` is mounted already (same server and share, any user), if it is.
    private static func mountedPath(of share: URL) -> String? {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeURLForRemountingKey],
                                                             options: [.skipHiddenVolumes]) ?? []
        for volume in volumes {
            guard let remote = try? volume.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting,
                  NetworkShare.sameShare(remote, share)
            else { continue }
            return volume.path
        }
        return nil
    }

    private static func mountNew(_ share: URL) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let open = NSMutableDictionary()
            // macOS's own sheet for the name and password when the server asks; saved in the user's Keychain.
            open[kNAUIOptionKey] = kNAUIOptionAllowUI
            var request: AsyncRequestID?
            // Both paths run on the main queue; resumed once whatever NetFS does.
            var resumed = false
            func finish(_ result: Result<String, Error>) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            let status = NetFSMountURLAsync(share as CFURL, nil, nil, nil, open, nil, &request, .main) { code, _, mountpoints in
                let paths = (mountpoints as? [String]) ?? []
                if code == 0, let path = paths.first {
                    finish(.success(path))
                } else {
                    finish(.failure(Failure.mount(code == 0 ? Int32(ENOENT) : code)))
                }
            }
            if status != 0 { finish(.failure(Failure.mount(status))) }
        }
    }

    /// A `files.connect` confirmation is showing: others are refused meanwhile (no queue of sheets to click through).
    static private(set) var isAsking = false

    /// The line warning that plain http sends a typed password readable, or nil.
    static func unencryptedNote(_ url: URL) -> String? {
        NetworkShare.isUnencrypted(url)
            ? String(localized: "This server is not encrypted (http): a password you type for it is sent readable.", comment: "Connect to Server")
            : nil
    }

    /// For `files.connect` (CLI, API, possibly an agent): asks first, as connecting can make macOS send a saved
    /// password to the server. Cancel is the default button (a stray Return does not connect); `asker` names the
    /// terminal it came from when known. False when declined, when another request is being asked, or without a window.
    static func confirmConnection(to url: URL, asker: String?, window: NSWindow?) async -> Bool {
        guard let window, !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Connect to \(NetworkShare.displayName(url))?", comment: "Connect to Server confirmation (from the CLI/API)")
        var lines = [asker.map { String(localized: "Asked from the terminal “\($0)” (`cmds files` or the API, maybe an agent).", comment: "Connect to Server confirmation") }
                     ?? String(localized: "Asked by `cmds files` or the API, for example by an agent.", comment: "Connect to Server confirmation"),
                     String(localized: "Your Mac may send the password saved for this server. Connect only to servers you know.", comment: "Connect to Server confirmation")]
        if let note = unencryptedNote(url) { lines.append(note) }
        alert.informativeText = lines.joined(separator: " ")
        let connect = alert.addButton(withTitle: String(localized: "Connect"))
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        connect.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        NSApp.activate()
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in continuation.resume(returning: response == .alertFirstButtonReturn) }
        }
    }
}
