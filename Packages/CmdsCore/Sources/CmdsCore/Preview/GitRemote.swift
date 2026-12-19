import Foundation

/// The GitHub issue URL prefix of the repository a file belongs to, for `#123` links in diagrams (#853;
/// maps-detail.md section 6). Reads `.git` with care, since the repository may be someone else's: regular files
/// only (never a FIFO or device, which could block), opened non-blocking, at most 64 KB each; only `[remote
/// "origin"] url`, never `include` files; any user and password in the URL are dropped. No `git` process, no network.
public enum GitRemote {
    static let maxBytes = 64 * 1024
    static let maxDepth = 64

    /// `https://github.com/OWNER/REPO/issues/` for the file's repository, or nil.
    public static func issueBase(forFileAt path: String) -> URL? {
        guard let config = configText(forFileAt: path), let url = originURL(in: config) else { return nil }
        return issueBase(remote: url)
    }

    /// `OWNER/REPO` of the GitHub repository `folder` is in (its origin), or nil (#1119).
    public static func repository(inFolder folder: String) -> String? {
        // The folder a link points to (a link to a folder inside a repository is in that repository), and a name inside
        // it: the search starts at the folder holding the file; not ".", which URL may not drop.
        let real = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        guard let base = issueBase(forFileAt: (real as NSString).appendingPathComponent("x")) else { return nil }
        let parts = base.pathComponents.filter { $0 != "/" }
        // A GitHub account never starts with "-" (nor would it be read as one of gh's options).
        guard parts.count >= 2, !parts[0].hasPrefix("-") else { return nil }
        return "\(parts[0])/\(parts[1])"
    }

    /// The repository's config text: `.git/config`, or through a `.git` file (`gitdir:`) and a worktree's `commondir`.
    static func configText(forFileAt path: String) -> String? {
        var folder = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL
        for _ in 0..<maxDepth {
            let dotGit = folder.appendingPathComponent(".git")
            var info = stat()
            if lstat(dotGit.path, &info) == 0 {
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    return readSmall(dotGit.appendingPathComponent("config").path)
                case S_IFREG:
                    guard let text = readSmall(dotGit.path), text.hasPrefix("gitdir:") else { return nil }
                    let target = text.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
                    // Relative to the folder holding `.git` (resolved against a file inside it).
                    var gitDir = URL(fileURLWithPath: target, relativeTo: folder.appendingPathComponent("x")).standardizedFileURL
                    guard isRegular(gitDir.appendingPathComponent("HEAD").path) else { return nil }
                    if let common = readSmall(gitDir.appendingPathComponent("commondir").path) {
                        let commonPath = common.trimmingCharacters(in: .whitespacesAndNewlines)
                        gitDir = URL(fileURLWithPath: commonPath, relativeTo: gitDir.appendingPathComponent("x")).standardizedFileURL
                    }
                    return readSmall(gitDir.appendingPathComponent("config").path)
                default:
                    return nil
                }
            }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { return nil }
            folder = parent
        }
        return nil
    }

    /// `url =` of `[remote "origin"]`.
    static func originURL(in config: String) -> String? {
        var inOrigin = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inOrigin = line.replacingOccurrences(of: " ", with: "") == "[remote\"origin\"]"
                continue
            }
            guard inOrigin, let equals = line.firstIndex(of: "=") else { continue }
            if line[..<equals].trimmingCharacters(in: .whitespaces).lowercased() == "url" {
                return line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// The issue prefix for a GitHub remote URL; nil for any other host or form.
    static func issueBase(remote: String) -> URL? {
        var rest: Substring
        if remote.hasPrefix("git@github.com:") {
            rest = remote.dropFirst("git@github.com:".count)
        } else if let components = URLComponents(string: remote), let scheme = components.scheme?.lowercased(),
                  ["https", "http", "ssh", "git"].contains(scheme), components.host?.lowercased() == "github.com" {
            rest = Substring(components.path.drop { $0 == "/" })
        } else {
            return nil
        }
        if rest.hasSuffix("/") { rest = rest.dropLast() }
        if rest.hasSuffix(".git") { rest = rest.dropLast(4) }
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(allowed.contains) })
        else { return nil }
        return URL(string: "https://github.com/\(parts[0])/\(parts[1])/issues/")
    }

    private static func isRegular(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// A regular file's first 64 KB as text; nil for anything else. Opened non-blocking with no follow of a final
    /// symlink, then checked again on the open descriptor.
    static func readSmall(_ path: String) -> String? {
        guard isRegular(path) else { return nil }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        var buffer = [UInt8](repeating: 0, count: maxBytes)
        let count = read(fd, &buffer, maxBytes)
        guard count > 0 else { return count == 0 ? "" : nil }
        return String(decoding: buffer[0..<count], as: UTF8.self)
    }
}
