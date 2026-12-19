import Foundation

/// What a click on a terminal link may open (#1047 stage 4 step 7): a URL whose scheme is one of libghostty's URL
/// pattern (`config/url.zig`'s `url_schemes`), or an existing file named by a plain path. The same rule covers OSC 8
/// links, which libghostty opens with any scheme: a program in the terminal cannot make a click run a custom URL
/// handler (`javascript:`, an app's own scheme, `x-apple.systempreferences:`, `facetime:` and the like).
public enum VTLinkPolicy {
    /// `config/url.zig`: `https?://|mailto:|ftp://|file:|ssh:|git://|ssh://|tel:|magnet:|ipfs://|ipns://|gemini://|
    /// gopher://|news:`.
    public static let schemes: Set<String> = [
        "http", "https", "mailto", "ftp", "file", "ssh", "git", "tel", "magnet", "ipfs", "ipns", "gemini", "gopher",
        "news",
    ]

    public enum Target: Equatable, Sendable {
        /// A URL with an allowed scheme, for the default app.
        case url(URL)
        /// A path (no scheme), to be opened only through `fileURL(for:in:)`.
        case path(String)
    }

    /// The target `link` may open, nil when it may not: an unlisted scheme, characters that do not belong in one line
    /// of link text (controls, line and paragraph separators, format characters such as bidi overrides, whitespace
    /// at either end), or nothing at all. An OSC 8 link is a URI (the program wrote it as one), so it is never taken
    /// as a path.
    public static func target(_ link: String, osc8: Bool = false) -> Target? {
        guard let first = link.unicodeScalars.first, let last = link.unicodeScalars.last,
              !first.properties.isWhitespace, !last.properties.isWhitespace,
              !link.unicodeScalars.contains(where: { forbidden.contains($0.properties.generalCategory) })
        else { return nil }
        guard let (scheme, rest) = split(link) else { return osc8 ? nil : .path(link) }
        if schemes.contains(scheme.lowercased()) {
            // What `NSWorkspace` will see: Foundation's own reading of the scheme must be the same allowed one.
            guard let url = URL(string: link), url.scheme?.lowercased() == scheme.lowercased() else { return nil }
            return .url(url)
        }
        // `main.swift:12` or `a.c:3:7`: a file with a line (and column), not a scheme; opened only as a file
        // (`fileURL(for:in:)`), so `facetime:123` read this way names a file called `facetime`, never a call.
        guard !osc8 else { return nil }
        let numbers = rest.split(separator: ":", omittingEmptySubsequences: false)
        let digits = { (part: Substring) in !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } }
        return (1...2).contains(numbers.count) && numbers.allSatisfy(digits) ? .path(link) : nil
    }

    /// The existing file a `.path` target names: `~` expanded, a `:line[:col]` suffix dropped when the whole does not
    /// exist, relative paths resolved against `directory` (the shell's). Always a file URL (never parsed as a URL
    /// string), nil when nothing exists there.
    public static func fileURL(for path: String, in directory: String?) -> URL? {
        var candidates = [path]
        if let colon = path.unicodeScalars.firstIndex(of: ":") { candidates.append(String(path[..<colon])) }
        for candidate in candidates where !candidate.isEmpty {
            let expanded = (candidate as NSString).expandingTildeInPath
            let url: URL
            if let directory, !expanded.hasPrefix("/") {
                url = URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
            } else {
                url = URL(fileURLWithPath: expanded)
            }
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { continue }
            return url.standardizedFileURL
        }
        return nil
    }

    private static let forbidden: Set<Unicode.GeneralCategory> = [
        .control, .lineSeparator, .paragraphSeparator, .format,
    ]

    /// RFC 3986's scheme (a letter, then letters, digits, `+`, `-` or `.`, ended by `:`) and what follows the colon;
    /// nil when `link` does not start with one. Read by Unicode scalars: a colon followed by a combining mark is one
    /// `Character` but still the scheme's end for Foundation.
    static func split(_ link: String) -> (scheme: String, rest: Substring)? {
        let scalars = link.unicodeScalars
        guard let colon = scalars.firstIndex(of: ":") else { return nil }
        let name = scalars[..<colon]
        guard let first = name.first, first.isASCIILetter,
              name.allSatisfy({ $0.isASCIILetter || ("0"..."9").contains($0) || "+-.".unicodeScalars.contains($0) })
        else { return nil }
        return (String(name), Substring(scalars[scalars.index(after: colon)...]))
    }

    static func scheme(of link: String) -> String? { split(link)?.scheme }
}

private extension Unicode.Scalar {
    var isASCIILetter: Bool { ("a"..."z").contains(self) || ("A"..."Z").contains(self) }
}
