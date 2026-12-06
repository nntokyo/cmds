import Foundation

/// A network share a files pane connects to by mounting it (#499 part 1): SMB, WebDAV (http/https) or AFP, as
/// Finder's Connect to Server. macOS mounts it (credentials in the user's Keychain, its own login sheet) and the share
/// becomes a folder on this Mac, so everything files panes do for local folders works on it.
public enum NetworkShare {
    public static let schemes: Set<String> = ["smb", "afp", "http", "https"]
    /// Recent servers kept (Connect to Server…).
    public static let maxRecent = 10

    public struct Invalid: Error, CustomStringConvertible {
        public let description: String
    }

    /// Whether `text` looks like a share URL (so `cmds files` does not take `smb://…` for an SSH host).
    public static func looksLikeShare(_ text: String) -> Bool {
        guard let colon = text.range(of: "://") else { return false }
        return schemes.contains(text[..<colon.lowerBound].lowercased())
    }

    /// The URL to mount: one of `schemes`, with a host, without a password (macOS asks for it and keeps it in the
    /// Keychain; a password in a URL would end up in the recent list, logs and shell history). A user name is kept.
    /// Plain http is allowed, as in Finder (WebDAV servers on a LAN often use it).
    public static func parse(_ raw: String) throws -> URL {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw Invalid(description: "the address has control characters")
        }
        guard let components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
              schemes.contains(scheme) else {
            throw Invalid(description: "use an smb://, https:// (WebDAV), http:// or afp:// address")
        }
        guard let host = components.host, !host.isEmpty else { throw Invalid(description: "the address needs a server") }
        // Also `user%3Apw@`: a password hidden in the user name.
        guard components.password == nil, components.user?.contains(":") != true else {
            throw Invalid(description: "leave the password out of the address: macOS asks for it and keeps it in your Keychain")
        }
        // `.` / `..` (also %2e%2e) would lead out of the share once it is mounted.
        guard !components.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw Invalid(description: "the address cannot contain . or .. folders")
        }
        guard components.query == nil, components.fragment == nil else {
            throw Invalid(description: "the address cannot have a query or fragment")
        }
        var clean = components
        clean.scheme = scheme
        guard let url = clean.url else { throw Invalid(description: "not a valid address") }
        return url
    }

    /// Plain http (WebDAV without encryption): a password typed for it travels readable.
    public static func isUnencrypted(_ url: URL) -> Bool { url.scheme?.lowercased() == "http" }

    /// Whether a mounted volume's remount URL is the share `share`: same scheme, host (any case), port (the scheme's
    /// default when absent) and path (any case for SMB and AFP share names, exact for WebDAV), any user.
    public static func sameShare(_ mounted: URL, _ share: URL) -> Bool {
        func key(_ url: URL) -> (String, String, Int?, String)? {
            guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = c.scheme?.lowercased(),
                  let host = c.host?.lowercased() else { return nil }
            let defaults = ["smb": 445, "afp": 548, "http": 80, "https": 443]
            let port = c.port == defaults[scheme] ? nil : c.port
            var path = (c.path.removingPercentEncoding ?? c.path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if scheme == "smb" || scheme == "afp" { path = path.lowercased() }
            return (scheme, host, port, path)
        }
        guard let a = key(mounted), let b = key(share) else { return false }
        return a == b
    }

    /// `scheme://host` only: for errors that must not echo the rest of what was typed.
    public static func serverName(_ text: String) -> String {
        guard let c = URLComponents(string: text), let scheme = c.scheme, let host = c.host else { return "a network share" }
        return "\(scheme.lowercased())://\(host)"
    }

    /// `host/share` (without the user), as recent servers and confirmations show it.
    public static func displayName(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.user = nil
        return components?.string ?? url.absoluteString
    }

    /// The recent list after connecting to `url`: it first, no duplicates (by display name), at most `maxRecent`.
    public static func recent(_ list: [String], adding url: URL) -> [String] {
        let entry = url.absoluteString
        let name = displayName(url)
        let rest = list.filter { item in (try? parse(item)).map(displayName) != name }
        return Array(([entry] + rest).prefix(maxRecent))
    }

    /// The folder inside a mounted share for the rest of `url`'s path beyond the share itself (SMB: the first path
    /// component is the share; WebDAV and AFP mount the given path). Used to open `smb://host/share/sub/dir`.
    public static func subpath(of url: URL) -> String {
        let parts = url.path.split(separator: "/").map(String.init)
        guard url.scheme?.lowercased() == "smb", parts.count > 1 else { return "" }
        return parts.dropFirst().joined(separator: "/")
    }

    /// The URL to mount for `url`: SMB mounts the share (`smb://host/share`); others as given.
    public static func mountURL(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "smb" else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let share = url.path.split(separator: "/").first.map { "/" + $0 } ?? ""
        components?.path = share
        return components?.url ?? url
    }
}
