import Foundation

/// Where an S3 files pane is (#499 part 2): written as the remote "host" `s3://[PROFILE@]BUCKET`, so every place that
/// keys remote panes, connections, transfers and sessions by host works unchanged. `PROFILE` is an AWS CLI profile
/// (`default` when absent).
public struct S3Location: Equatable, Hashable, Sendable {
    public var profile: String
    public var bucket: String

    public init(profile: String, bucket: String) {
        self.profile = profile
        self.bucket = bucket
    }

    public static func isS3(_ host: String) -> Bool { host.hasPrefix("s3://") }

    /// `s3://[profile@]bucket` (a host string) → the profile and bucket; throws for anything else.
    public static func parse(host: String) throws -> S3Location {
        guard isS3(host) else { throw S3Endpoint.Invalid(description: "not an S3 location") }
        let rest = host.dropFirst("s3://".count)
        let parts = rest.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let profile = parts.count == 2 ? parts[0] : "default"
        let bucket = try S3Bucket.validated(parts.last ?? "")
        guard !profile.isEmpty, profile.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) else {
            throw S3Endpoint.Invalid(description: "an AWS profile name has letters, digits, - _ or .")
        }
        return S3Location(profile: profile, bucket: bucket)
    }

    /// `s3://[profile@]bucket/path` as typed (CLI, Connect sheets) → the host and the path in the bucket (`/…`).
    public static func parseArgument(_ argument: String) throws -> (host: String, path: String) {
        guard argument.hasPrefix("s3://") else { throw S3Endpoint.Invalid(description: "not an s3:// address") }
        let rest = argument.dropFirst("s3://".count)
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        let host = "s3://" + rest[..<slash]
        _ = try parse(host: host)
        let path = try RemotePath.checked(rest[slash...].isEmpty ? "/" : String(rest[slash...]))
        guard !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else {
            throw S3Endpoint.Invalid(description: "an S3 path cannot contain . or .. folders")
        }
        return (host, path)
    }

    public var host: String { profile == "default" ? "s3://\(bucket)" : "s3://\(profile)@\(bucket)" }
}

/// The host of a remote files pane: an SSH host (`SSHLaunch.validateHost`) or an S3 bucket (`S3Location`).
public enum RemoteFilesHost {
    public static func validate(_ host: String) throws -> String {
        S3Location.isS3(host) ? try S3Location.parse(host: host).host : try SSHLaunch.validateHost(host)
    }
}

/// An S3 bucket as a `FileTree` (#499 part 2), so transfers, compare and sync, and the files pane work on it. Paths
/// are `/key` with `/` as folders: a folder is a key prefix (or an empty `prefix/` marker, as the AWS console makes
/// them). S3 has no rename, links, permissions or trash, so:
/// - `rename` is a server-side copy then delete (a folder: every object under it), refusing an existing target;
/// - `trash` moves into `/.cmds-trash/DATE/…` in the same bucket — nothing is ever deleted outright (owner, #499);
/// - links are unsupported and `setAttributes` does nothing: S3 cannot keep a file's date (an object's date is when it
///   was uploaded), so items reach transfers and compare/sync without a date and are compared by size;
///   `listWithDates` gives the upload dates for showing them.
/// Calls block (transfers make them on their own threads); network failures are `SFTPError.disconnected`, a missing
/// item `.status(noSuchFile)`, so the existing transfer and pane error handling applies.
public final class S3FileTree: FileTree, @unchecked Sendable {
    public let client: S3Client
    public var paths: FilePathStyle { .server }
    /// Where `trash` moves things.
    public static let trashFolder = "/.cmds-trash"

    public init(client: S3Client) { self.client = client }

    // MARK: Paths

    /// `/a/b` → `a/b`; `/` → "".
    static func key(_ path: String) -> String {
        String(RemotePath.normalized(path).drop { $0 == "/" })
    }

    /// The key prefix of the folder at `path` (`""` for the root, else ending in `/`).
    static func prefix(_ path: String) -> String {
        let key = key(path)
        return key.isEmpty ? "" : key + "/"
    }

    // MARK: Blocking bridge

    /// Blocks the calling thread until `body` is done. Only from GCD threads and transfer threads, never the main
    /// thread nor an async context (it would starve the cooperative pool).
    private func wait<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<T, Error>!
        Task.detached(priority: .userInitiated) {
            do { result = .success(try await body()) } catch { result = .failure(error) }
            semaphore.signal()
        }
        semaphore.wait()
        return try result.get().self
    }

    /// S3 and network errors as the transfer code knows them.
    static func mapped(_ error: Error) -> Error {
        switch error {
        case S3Error.service(let code, let message, let status):
            if status == 404 || code == "NoSuchKey" { return SFTPError.status(code: SFTP.StatusCode.noSuchFile.rawValue, message: "No such file or folder") }
            if status == 403 || code == "AccessDenied" {
                return SFTPError.status(code: SFTP.StatusCode.permissionDenied.rawValue, message: message.isEmpty ? "Access denied" : message)
            }
            return SFTPError.status(code: SFTP.StatusCode.failure.rawValue, message: S3Error.service(code: code, message: message, status: status).description)
        case let error as URLError:
            return SFTPError.disconnected(error.localizedDescription)
        default:
            return error
        }
    }

    private func call<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        do { return try wait(body) } catch { throw Self.mapped(error) }
    }

    private static func exists(_ path: String) -> SFTPError {
        .status(code: SFTP.StatusCode.failure.rawValue, message: "\(RemotePath.name(path)) exists already")
    }

    private static let unsupported = SFTPError.status(code: SFTP.StatusCode.unsupported.rawValue, message: "Not supported on S3")

    // MARK: FileTree

    public func item(at path: String) throws -> FileItem? {
        let key = Self.key(path)
        let name = RemotePath.name(path)
        if key.isEmpty { return FileItem(name: "/", kind: .folder) }
        let client = self.client
        if let head = try call({ try await client.head(key: key) }) {
            return FileItem(name: name, kind: .file, size: head.size)
        }
        let page = try call({ try await client.list(prefix: key + "/", limit: 1) })
        if !page.objects.isEmpty || !page.prefixes.isEmpty { return FileItem(name: name, kind: .folder) }
        // An empty folder made in the console is just its `key/` marker, which `list` leaves out.
        if try call({ try await client.head(key: key + "/") }) != nil { return FileItem(name: name, kind: .folder) }
        return nil
    }

    public func list(_ path: String) throws -> [FileItem] {
        try listWithDates(path).map { item in
            var item = item
            item.modified = nil
            return item
        }
    }

    /// `list` with each object's upload date (for the files pane's Date column).
    public func listWithDates(_ path: String) throws -> [FileItem] {
        let prefix = Self.prefix(path)
        let client = self.client
        let page = try call({ try await client.list(prefix: prefix) })
        if page.objects.isEmpty, page.prefixes.isEmpty, !prefix.isEmpty, try item(at: path) == nil {
            throw SFTPError.status(code: SFTP.StatusCode.noSuchFile.rawValue, message: "No such file or folder")
        }
        let folders = page.prefixes.map { FileItem(name: RemotePath.name("/" + $0.dropLast()), kind: .folder) }
        let files = page.objects.map { FileItem(name: RemotePath.name("/" + $0.key), kind: .file, size: $0.size, modified: $0.modified) }
        return folders + files
    }

    public func makeFolder(_ path: String, permissions: UInt32?) throws {
        if try item(at: path) != nil { throw Self.exists(path) }
        let client = self.client
        let prefix = Self.prefix(path)
        try call({ try await client.makeFolder(prefix: prefix) })
    }

    public func openForReading(_ path: String) throws -> FileTreeReader {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-s3-\(UUID().uuidString)")
        let client = self.client
        let key = Self.key(path)
        try call({ try await client.download(key: key, to: file) })
        do {
            return try TemporaryFileReader(file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    public func createFile(_ path: String, permissions: UInt32?) throws -> FileTreeWriter {
        if try item(at: path) != nil { throw Self.exists(path) }
        return try UploadWriter(tree: self, key: Self.key(path))
    }

    public func rename(_ path: String, to newPath: String) throws {
        guard let source = try item(at: path) else {
            throw SFTPError.status(code: SFTP.StatusCode.noSuchFile.rawValue, message: "No such file or folder")
        }
        if try item(at: newPath) != nil { throw Self.exists(newPath) }
        try move(path, source.kind, to: newPath)
    }

    public func renameReplacing(_ path: String, to newPath: String) throws {
        // Each object is replaced in one step on S3, so a copy over the target then removing the source is safe.
        try move(path, .file, to: newPath)
    }

    public func trash(_ path: String) throws {
        guard let source = try item(at: path) else {
            throw SFTPError.status(code: SFTP.StatusCode.noSuchFile.rawValue, message: "No such file or folder")
        }
        guard RemotePath.normalized(path) != "/" else {
            throw SFTPError.status(code: SFTP.StatusCode.permissionDenied.rawValue, message: "The whole bucket cannot go to \(Self.trashFolder)")
        }
        guard !RemotePath.isSameOrInside(RemotePath.normalized(path), Self.trashFolder) else {
            throw SFTPError.status(code: SFTP.StatusCode.permissionDenied.rawValue, message: "Already in \(Self.trashFolder)")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        let place = RemotePath.join(Self.trashFolder, formatter.string(from: Date()) + "-" + UUID().uuidString.prefix(8))
        try move(path, source.kind, to: RemotePath.join(place, RemotePath.name(path)))
    }

    public func removePart(_ path: String) throws {
        guard TransferNames.isPart(RemotePath.name(path)) else { throw Self.unsupported }
        let client = self.client
        let key = Self.key(path)
        try call({ try await client.delete(key: key) })
    }

    public func readLink(_ path: String) throws -> String { throw Self.unsupported }
    public func makeLink(_ path: String, target: String) throws { throw Self.unsupported }
    public func setAttributes(_ path: String, modified: Date?, permissions: UInt32?) {}

    // MARK: Moving

    /// Copy then delete: a file, or every object under a folder (and its marker).
    private func move(_ path: String, _ kind: FileItem.Kind, to newPath: String) throws {
        let client = self.client
        if kind != .folder {
            let (from, to) = (Self.key(path), Self.key(newPath))
            try call({ try await client.copy(from: from, to: to) })
            try verifyCopy(from: from, to: to)
            try call({ try await client.delete(key: from) })
            return
        }
        let (fromPrefix, toPrefix) = (Self.prefix(path), Self.prefix(newPath))
        let keys = try call({ try await client.listAll(prefix: fromPrefix) })
        for key in keys {
            let target = String(toPrefix + key.dropFirst(fromPrefix.count))
            try call({ try await client.copy(from: key, to: target) })
            try verifyCopy(from: key, to: target)
        }
        // Only after every copy succeeded.
        for key in keys { try call({ try await client.delete(key: key) }) }
    }

    /// The copy is there with the source's size before the source is deleted (a server answering 200 without copying
    /// must not cost data).
    private func verifyCopy(from source: String, to target: String) throws {
        let client = self.client
        let original = try call({ try await client.head(key: source) })
        let copied = try call({ try await client.head(key: target) })
        guard let copied, copied.size == original?.size else {
            throw SFTPError.status(code: SFTP.StatusCode.failure.rawValue,
                                   message: "The copy of \(RemotePath.name("/" + source)) did not arrive; nothing was removed")
        }
    }

    func upload(file: URL, key: String) throws {
        let client = self.client
        try call({ try await client.upload(file: file, key: key) })
    }
}

/// Reads a downloaded object in chunks, then removes it.
private final class TemporaryFileReader: FileTreeReader {
    private let url: URL
    private let handle: FileHandle

    init(_ url: URL) throws {
        self.url = url
        handle = try FileHandle(forReadingFrom: url)
    }

    func read() throws -> Data { try handle.read(upToCount: 1 << 20) ?? Data() }

    func close() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    deinit { close() }
}

/// Collects a new object in a temporary file and uploads it on `finish` (S3 objects appear whole or not at all, so
/// there is no partial object to clean up on `abandon`).
private final class UploadWriter: FileTreeWriter {
    private weak var tree: S3FileTree?
    private let key: String
    private let url: URL
    private let handle: FileHandle

    init(tree: S3FileTree, key: String) throws {
        self.tree = tree
        self.key = key
        url = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-s3-up-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw SFTPError.status(code: SFTP.StatusCode.failure.rawValue, message: "Could not make a temporary file")
        }
        handle = try FileHandle(forWritingTo: url)
    }

    func write(_ data: Data) throws { try handle.write(contentsOf: data) }

    func finish() throws {
        try handle.close()
        defer { try? FileManager.default.removeItem(at: url) }
        guard let tree else { throw SFTPError.disconnected("The S3 connection was closed") }
        try tree.upload(file: url, key: key)
    }

    func abandon() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    deinit { abandon() }
}
