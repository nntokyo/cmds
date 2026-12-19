import Foundation
import UniformTypeIdentifiers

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

    /// Schemes an OSC 8 link may not have, though a link shown as it is may: their handlers act at once (`ssh:` runs
    /// `ssh` to the host in a terminal, `tel:` places a call), and an OSC 8 link's text can show anything (#1110).
    public static let shownOnlySchemes: Set<String> = ["ssh", "tel"]

    /// Schemes libghostty's pattern only takes with `//` after the colon (`https?://`, `ftp://`, …): `git:12` or
    /// `http:3` is a file with a line, as `main.swift:12` is.
    static let authoritySchemes: Set<String> = ["http", "https", "ftp", "git", "ipfs", "ipns", "gemini", "gopher"]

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
        let lowered = scheme.lowercased()
        if schemes.contains(lowered), !authoritySchemes.contains(lowered) || rest.hasPrefix("//") {
            if osc8, shownOnlySchemes.contains(lowered) { return nil }
            // What `NSWorkspace` will see: Foundation's own reading of the scheme must be the same allowed one.
            guard let url = URL(string: link), url.scheme?.lowercased() == lowered else { return nil }
            // A file URL names a file on this Mac by its full path: no other host, no relative path.
            if lowered == "file" {
                guard url.isFileURL, [nil, "", "localhost"].contains(url.host?.lowercased()),
                      url.path.hasPrefix("/") else { return nil }
            }
            return .url(url)
        }
        // `main.swift:12` or `a.c:3:7`: a file with a line (and column), not a scheme; opened only as a file
        // (`fileURL(for:in:)`), so `facetime:123` read this way names a file called `facetime`, never a call.
        guard !osc8 else { return nil }
        let numbers = rest.split(separator: ":", omittingEmptySubsequences: false)
        let digits = { (part: Substring) in !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } }
        return (1...2).contains(numbers.count) && numbers.allSatisfy(digits) ? .path(link) : nil
    }

    /// The existing file a `.path` target names: `~` expanded, a trailing `:line[:col]` suffix dropped when the whole
    /// does not exist, relative paths resolved against `directory` (the shell's; with none, a relative path names
    /// nothing, rather than a file in the app's own directory). Always a file URL (never parsed as a URL string), nil
    /// when nothing exists there.
    public static func fileURL(for path: String, in directory: String?) -> URL? {
        // A relative or empty directory is no directory: resolving against it would name a file in the app's own.
        let directory = directory.flatMap { $0.hasPrefix("/") ? $0 : nil }
        for candidate in [path] + lineSuffixCandidates(path) where !candidate.isEmpty {
            let expanded = (candidate as NSString).expandingTildeInPath
            let url: URL
            if expanded.hasPrefix("/") {
                url = URL(fileURLWithPath: expanded)
            } else if let directory {
                url = URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
            } else {
                continue
            }
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { continue }
            return url.standardizedFileURL
        }
        return nil
    }

    /// `path` without a trailing `:col`, then without `:line:col` (digits only; compiler output's colon after them
    /// too, as `Pane.existingFile`): each is tried in turn, so `log_12:00:42` can be the file `log_12:00` at line 42.
    static func lineSuffixCandidates(_ path: String) -> [String] {
        var rest = Substring(path)
        if rest.hasSuffix(":"), rest.dropLast().last?.isNumber == true { rest = rest.dropLast() }
        var out: [String] = []
        for _ in 0..<2 {
            guard let colon = rest.lastIndex(of: ":") else { break }
            let tail = rest[rest.index(after: colon)...]
            guard !tail.isEmpty, tail.allSatisfy({ $0.isASCII && $0.isNumber }) else { break }
            rest = rest[..<colon]
            out.append(String(rest))
        }
        return out
    }

    /// What a click does with a link's file or URL.
    public enum Opening: Equatable, Sendable {
        /// Open with the default app.
        case open(URL)
        /// Only select it in Finder: it would run something (an app, a script the default app executes).
        case reveal(URL)
    }

    /// Extensions of files and bundles that run when opened with their default app: applications and other code
    /// bundles and extensions, Terminal scripts and settings, Automator workflows and actions, installers and
    /// configuration profiles, location files (Finder's and Windows' Internet shortcuts) that can point at any of
    /// these, and disk images.
    public static let runnableExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "term", "workflow", "action", "pkg", "mpkg", "prefpane", "saver",
        "qlgenerator", "mdimporter", "bundle", "plugin", "appex", "xpc", "osax", "kext", "systemextension", "dext",
        "scpt", "scptd", "applescript", "fileloc", "inetloc", "webloc", "url", "vncloc", "afploc", "ftploc", "mailloc",
        "newsloc", "telnetloc", "jar", "shortcut", "mobileconfig", "configprofile",
        // Disk images: opening one mounts it (and can show its own Finder window with an app to run).
        "dmg", "iso", "img", "sparseimage", "sparsebundle", "cdr", "toast",
    ]

    /// What a click on `url` does: a file URL (from a `file:` link or `fileURL(for:in:)`) that would run something
    /// (`runnable(_:)`) is only revealed in Finder, so a program cannot make one click run a script (an OSC 8 link's
    /// text can show anything); other URLs open. Nil for a file URL with nothing there.
    public static func opening(_ url: URL) -> Opening? {
        guard url.isFileURL else { return .open(url) }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return runnable(url) ? .reveal(url) : .open(url)
    }

    /// Whether opening the file at `url` would run code: a runnable extension (`runnableExtensions`, on the path or
    /// on what a symlink points at), a Finder alias (opening one opens what it points at, whatever its own name), an
    /// executable type (`UTType` application, bundle, executable), or a file (not a folder) with an execute
    /// permission bit.
    public static func runnable(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        if [url, resolved].contains(where: { runnableExtensions.contains($0.pathExtension.lowercased()) }) {
            return true
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isExecutableKey, .contentTypeKey,
                                         .isAliasFileKey]
        guard let values = try? resolved.resourceValues(forKeys: keys) else { return true }
        if values.isPackage == true || values.isAliasFile == true { return true }
        let types: [UTType] = [.application, .applicationBundle, .executable, .bundle, .pluginBundle]
        if let type = values.contentType, types.contains(where: type.conforms) {
            return true
        }
        if values.isDirectory != true, values.isExecutable == true { return true }
        return false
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
