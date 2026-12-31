import Foundation

/// Files an agent gives a page (`browser.upload`, `cmds browser upload`, MCP browser_upload): what a person would choose
/// in a file dialog or drop on a drop zone, which a WebKit pane cannot be given otherwise. The caller reads them (the
/// CLI and the MCP server, with the agent's own rights), never the app, and sends their bytes.
public enum BrowserUpload {
    public struct File: Equatable, Sendable {
        public var name: String
        public var type: String
        /// The bytes, for files sent in the request (up to `maxBytes` together); empty for a staged file.
        public var data: Data
        /// Bytes in the file.
        public var size: Int
        /// The folder the app handed out (`browser.upload_folder`) that the caller copied this file into, at
        /// `<folder>/<index>/<name>` (#1041); nil: `data` holds the file.
        public var staging: String?

        public init(name: String, type: String, data: Data) {
            self.name = name
            self.type = type
            self.data = data
            self.size = data.count
            self.staging = nil
        }

        public init(name: String, type: String, size: Int, staging: String) {
            self.name = name
            self.type = type
            self.data = Data()
            self.size = size
            self.staging = staging
        }
    }

    /// How the files reach the page. `chooser`: cmds clicks the element (a file field, its label, or a button that
    /// opens the file dialog) and answers the page's file dialog with the files, as a person choosing them would; the
    /// page gets ordinary files and trusted events, which some sites need. `drop`: dropped on the element (a drop zone).
    /// `auto`: the dialog for a file field or its label (setting the field directly when no dialog opens), a drop
    /// for anything else.
    public enum Via: String, Equatable, Sendable, CaseIterable {
        case auto, chooser, drop

        public init(params: JSONValue?) throws {
            switch params?["via"] {
            case nil, .null?: self = .auto
            case .string(let text)?:
                guard let via = Via(rawValue: text) else { throw RPCError.invalidParams("via must be auto, chooser or drop") }
                self = via
            default: throw RPCError.invalidParams("via must be auto, chooser or drop")
            }
        }
    }

    /// How long a file dialog may take to open after cmds clicked: the page's own click handler opens it.
    public static let chooserWait: TimeInterval = 3

    /// Whether a frame's origin is that of `page`. A page from a file has no host, and all files are one origin here: only a page from
    /// a file can hold a frame of another one.
    public static func isOrigin(scheme: String, host: String, port: Int, of page: URL?) -> Bool {
        guard let page, let pageScheme = page.scheme?.lowercased(), scheme.lowercased() == pageScheme else { return false }
        if page.isFileURL { return true }
        // An IPv6 address: WebKit names it with its brackets, `URL` without.
        func bare(_ name: String) -> String { name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) }
        guard let pageHost = page.host(), bare(host) == bare(pageHost) else { return false }
        let defaultPort = ["http": 80, "https": 443][pageScheme]
        return (port == defaultPort ? 0 : port) == (page.port == defaultPort ? 0 : page.port ?? 0)
    }

    public static let maxFiles = 10
    /// All files together sent in the request (base64 makes it about a third larger). Larger ones are copied into a
    /// folder the app hands out instead (`prepare`), up to `maxStagedBytes`.
    public static let maxBytes = 20 * 1024 * 1024
    /// All files together through a staging folder (#1041): they reach only the page's file dialog, never a script.
    public static let maxStagedBytes = 1024 * 1024 * 1024

    /// Why large files are not dropped (said before any folder is asked for, and by the app).
    public static var largeDropRefusal: String {
        "files over \(describe(maxBytes)) together go only through the page's file dialog: aim at its file field or label, or use via chooser on the button that opens it"
    }

    /// "20 MB", "1 GB": a limit as said in messages.
    public static func describe(_ bytes: Int) -> String {
        bytes >= 1024 * 1024 * 1024 ? "\(bytes / 1024 / 1024 / 1024) GB" : "\(bytes / 1024 / 1024) MB"
    }

    public struct Invalid: Error, CustomStringConvertible {
        public var description: String
        public init(description: String) { self.description = description }
    }

    /// The file at `path` (relative to the current folder): a regular file within the size limit, and not where secrets
    /// are kept (`refusal`, judged on the real path after symbolic links): a page could talk an agent into sending one.
    public static func read(path: String, home: String = NSHomeDirectory(), fileManager: FileManager = .default) throws -> File {
        let (url, _) = try check(path: path, limit: maxBytes, home: home, fileManager: fileManager)
        let data = try Data(contentsOf: url)
        return File(name: url.lastPathComponent, type: SyncFile.mimeType(forFileName: url.lastPathComponent), data: data)
    }

    /// The file at `path` checked as `read` does, not read: its real location and size (at most `limit`).
    public static func check(path: String, limit: Int, home: String = NSHomeDirectory(),
                             fileManager: FileManager = .default) throws -> (url: URL, size: Int) {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath()
        if let reason = refusal(realPath: url.path, home: URL(fileURLWithPath: home).resolvingSymlinksInPath().path) {
            throw Invalid(description: "\(path) is not uploaded: \(reason)")
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { throw Invalid(description: "no such file: \(path)") }
        guard !isDirectory.boolValue else { throw Invalid(description: "\(path) is a folder") }
        // A plain file only (not /dev/zero, a pipe or a socket), its size read for sure.
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw Invalid(description: "cannot read \(path)") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw Invalid(description: "\(path) is not a plain file") }
        let size = Int(info.st_size)
        guard size <= limit else { throw Invalid(description: "\(path) is larger than \(describe(limit))") }
        return (url, size)
    }

    /// The files at `paths`, ready to send: read into the request when they are `maxBytes` or less together; else
    /// copied (a clone on APFS: no time, no memory) into the folder `folder` gets from the app, at
    /// `<folder>/<index>/<name>`, up to `maxStagedBytes` together. `folder` returns the folder's id and path.
    public static func prepare(paths: [String], home: String = NSHomeDirectory(), fileManager: FileManager = .default,
                               folder: () throws -> (id: String, path: String)) throws -> [File] {
        guard paths.count <= maxFiles else { throw Invalid(description: "at most \(maxFiles) files") }
        let checked = try paths.map { try check(path: $0, limit: maxStagedBytes, home: home, fileManager: fileManager) }
        let total = checked.reduce(0) { $0 + $1.size }
        if total <= maxBytes {
            return try checked.map { url, _ in
                File(name: url.lastPathComponent, type: SyncFile.mimeType(forFileName: url.lastPathComponent), data: try Data(contentsOf: url))
            }
        }
        guard total <= maxStagedBytes else { throw Invalid(description: "the files are larger than \(describe(maxStagedBytes)) together") }
        let (id, root) = try folder()
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        // A copy that fails halfway leaves nothing behind (the app also drops an unused folder after a while).
        do {
            return try copy(checked, into: rootURL, id: id, fileManager: fileManager)
        } catch {
            try? fileManager.removeItem(at: rootURL)
            throw error
        }
    }

    private static func copy(_ checked: [(url: URL, size: Int)], into rootURL: URL, id: String,
                             fileManager: FileManager) throws -> [File] {
        try checked.enumerated().map { index, item in
            let holder = rootURL.appendingPathComponent(String(index), isDirectory: true)
            try fileManager.createDirectory(at: holder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let target = holder.appendingPathComponent(item.url.lastPathComponent, isDirectory: false)
            try fileManager.copyItem(at: item.url, to: target)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            return File(name: item.url.lastPathComponent, type: SyncFile.mimeType(forFileName: item.url.lastPathComponent),
                        size: item.size, staging: id)
        }
    }

    /// Why a file must not be uploaded (nil: it may): under `~/.ssh`, `~/.aws`, `~/.config/gcloud`, `~/.gemini`,
    /// `~/.claude*`, `~/Library/Keychains`, inside a `.git` folder, or named `.env` / `.env.*`, `*credentials*`,
    /// `*.pem`, `*.key`, `id_*`. `realPath` and `home` are real paths (symbolic links resolved).
    public static func refusal(realPath: String, home: String) -> String? {
        let components = realPath.split(separator: "/").map(String.init)
        let name = components.last ?? ""
        let lower = name.lowercased()
        if components.dropLast().contains(".git") { return "it is inside a .git folder" }
        if lower == ".env" || lower.hasPrefix(".env.") { return "an .env file holds secrets" }
        if lower.contains("credentials") { return "a credentials file" }
        if lower.hasSuffix(".pem") || lower.hasSuffix(".key") || lower.hasPrefix("id_") { return "a key file" }
        let homeParts = home.split(separator: "/").map(String.init)
        guard components.count > homeParts.count, Array(components.prefix(homeParts.count)) == homeParts else { return nil }
        let inHome = Array(components.dropFirst(homeParts.count))
        let first = inHome.first ?? ""
        if [".ssh", ".aws", ".gemini"].contains(first) || first.hasPrefix(".claude") { return "~/\(first) holds keys or sign-ins" }
        if inHome.starts(with: [".config", "gcloud"]) { return "~/.config/gcloud holds sign-ins" }
        if inHome.starts(with: ["Library", "Keychains"]) { return "~/Library/Keychains holds the Keychain" }
        return nil
    }

    /// `files` of a request, checked: 1 to `maxFiles`, plain names, `maxBytes` in all; or all staged in one folder
    /// (`staging` and `size`, no `data`), `maxStagedBytes` in all.
    public static func files(params: JSONValue?) throws -> [File] {
        guard case .array(let items)? = params?["files"], !items.isEmpty else {
            throw RPCError.invalidParams("files must be a list of {name, type, data}")
        }
        guard items.count <= maxFiles else { throw RPCError.invalidParams("at most \(maxFiles) files") }
        var total = 0
        let staging = items.first?["staging"]?.stringValue
        return try items.map { item in
            // No control characters (a name goes into uploads.log and the sidebar text).
            guard let name = item["name"]?.stringValue, !name.isEmpty, name.utf8.count <= 255, !name.contains("/"),
                  name != ".", name != "..", !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                throw RPCError.invalidParams("each file needs a plain name")
            }
            let type = item["type"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? SyncFile.mimeType(forFileName: name)
            if let staging {
                // A folder name the app made (a UUID), the same for every file.
                // The size checked as a number first (`Int(_:)` traps on one too large).
                guard item["staging"]?.stringValue == staging, UUID(uuidString: staging) != nil, item["data"] == nil,
                      case .number(let raw)? = item["size"], raw >= 0, raw <= Double(maxStagedBytes), raw.rounded() == raw else {
                    throw RPCError.invalidParams("staged files need the same staging folder and a size, and no data")
                }
                let size = Int(raw)
                total += size
                guard total <= maxStagedBytes else {
                    throw RPCError.invalidParams("the files are larger than \(describe(maxStagedBytes)) together")
                }
                return File(name: name, type: type, size: size, staging: staging)
            }
            guard item["staging"] == nil else { throw RPCError.invalidParams("staged files need the same staging folder") }
            guard let encoded = item["data"]?.stringValue, let data = Data(base64Encoded: encoded) else {
                throw RPCError.invalidParams("\(name): data must be base64")
            }
            total += data.count
            guard total <= maxBytes else {
                throw RPCError.invalidParams("the files are larger than \(describe(maxBytes)) together (larger ones go through a staging folder)")
            }
            return File(name: name, type: type, data: data)
        }
    }

    public static func json(_ files: [File]) -> JSONValue {
        .array(files.map { file in
            if let staging = file.staging {
                return ["name": .string(file.name), "type": .string(file.type), "size": .number(Double(file.size)), "staging": .string(staging)]
            }
            return ["name": .string(file.name), "type": .string(file.type), "data": .string(file.data.base64EncodedString())]
        })
    }
}
