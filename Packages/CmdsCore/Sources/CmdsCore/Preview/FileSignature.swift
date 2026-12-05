import Foundation

/// What identifies a file's content for the app's file watchers (`FileWatcher` in App/Sources/Preview/PreviewPane.swift):
/// inode, size and modification time. Reading a file updates its access time (and macOS may touch its extended
/// attributes), which a vnode watch reports as an attribute change; comparing signatures tells those apart from real
/// changes (a write, `touch`, a file replaced in place). Without that, a Quick Look preview of an HTML file reloaded
/// itself about three times a second: each reload read the file, which fired another attribute event.
public struct FileSignature: Equatable, Sendable {
    public var device: Int64
    public var inode: UInt64
    public var size: Int64
    public var modifiedSeconds: Int
    public var modifiedNanoseconds: Int

    public init(device: Int64, inode: UInt64, size: Int64, modifiedSeconds: Int, modifiedNanoseconds: Int) {
        self.device = device
        self.inode = inode
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
    }

    /// The signature of what is at `path` now (links followed), nil when nothing is there.
    public static func of(path: String) -> FileSignature? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileSignature(device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: Int64(info.st_size),
                             modifiedSeconds: Int(info.st_mtimespec.tv_sec),
                             modifiedNanoseconds: Int(info.st_mtimespec.tv_nsec))
    }

    /// Whether a watch event means the file changed: always for a write or a replaced/removed file; for an
    /// attribute-only event only when the signature differs (so reading the file, which updates the access time,
    /// is not a change, while `touch` is).
    public static func isChange(attributesOnly: Bool, before: FileSignature?, after: FileSignature?) -> Bool {
        !attributesOnly || before != after
    }
}
