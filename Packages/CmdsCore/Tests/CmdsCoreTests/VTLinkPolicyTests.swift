@testable import CmdsCore
import Foundation
import XCTest

/// Which terminal links a click may open (#1047 stage 4 step 7).
final class VTLinkPolicyTests: XCTestCase {
    private func opens(_ link: String) -> Bool { VTLinkPolicy.target(link) != nil }

    func testSchemesOfLibghosttysURLPattern() {
        for link in ["http://example.com", "https://example.com/a?b=c#d", "HTTPS://EXAMPLE.COM", "mailto:a@example.com",
                     "ftp://example.com/f", "file:///tmp/a.txt", "ssh://host", "ssh:host", "git://example.com/r.git",
                     "tel:+81312345678", "magnet:?xt=urn:btih:abc", "ipfs://cid", "ipns://name", "gemini://example.com",
                     "gopher://example.com", "news:comp.lang"] {
            guard case .url(let url) = VTLinkPolicy.target(link) else { return XCTFail(link) }
            XCTAssertEqual(url.absoluteString, link)
        }
    }

    func testOtherSchemesDoNotOpen() {
        for link in ["javascript:alert(1)", "x-apple.systempreferences:com.apple.preference.security",
                     "vscode://file/a",
                     "smb://server/share", "data:text/html,<b>x</b>", "itms-services://?action=download-manifest",
                     "applescript://com.apple.scripteditor?action=new", "Https+evil://x", "evil:12:3:4", "evil:1x"] {
            XCTAssertFalse(opens(link), link)
        }
    }

    func testPathsOpenAsPaths() {
        for link in ["/usr/local/bin/tool", "~/notes.md", "./a/b.swift", "../c.txt", "Sources/App/main.swift",
                     "main.swift:12", "Sources/a.c:3:7", "a.c:3:7", "a b.txt"] {
            XCTAssertEqual(VTLinkPolicy.target(link), .path(link), link)
        }
    }

    func testControlCharactersAndEmptyDoNotOpen() {
        XCTAssertFalse(opens(""))
        XCTAssertFalse(opens("https://example.com/\nhttps://evil"))
        XCTAssertFalse(opens("https://example.com/\u{1B}[2J"))
        XCTAssertFalse(opens("/tmp/a\u{7F}"))
    }

    /// Review of the first version: a combining mark or joiner after the colon, line separators, bidi overrides,
    /// spaces at the ends; schemes with a number after them name files, opened only as files.
    func testSmuggledSchemesDoNotOpen() {
        for link in ["x-apple.systempreferences:\u{034F}com.apple.preference.security",
                     "javascript:\u{0301}alert(1)",
                     "smb:\u{200D}//attacker.example/share", "applescript:\u{FE0E}//x", "https://a\u{2028}b",
                     "https://a\u{202E}moc.live", " smb://server/share", "smb://server/share ",
                     "\u{00A0}javascript:1"] {
            XCTAssertNil(VTLinkPolicy.target(link), link)
        }
        XCTAssertEqual(VTLinkPolicy.target("facetime:18005550199"), .path("facetime:18005550199"))
        XCTAssertNil(VTLinkPolicy.fileURL(for: "facetime:18005550199", in: NSTemporaryDirectory()))
    }

    func testOSC8LinksAreNeverPaths() {
        XCTAssertNil(VTLinkPolicy.target("/etc/hosts", osc8: true))
        XCTAssertNil(VTLinkPolicy.target("facetime:18005550199", osc8: true))
        XCTAssertNil(VTLinkPolicy.target("main.swift:12", osc8: true))
        XCTAssertEqual(VTLinkPolicy.target("https://example.com", osc8: true),
                       .url(URL(string: "https://example.com")!))
        XCTAssertEqual(VTLinkPolicy.target("file:///etc/hosts", osc8: true), .url(URL(string: "file:///etc/hosts")!))
    }

    func testFileURLForPaths() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vt-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("src/main.swift")
        try Data("x".utf8).write(to: file)
        let expected = file.standardizedFileURL.resolvingSymlinksInPath().path
        func resolved(_ path: String) -> String? {
            VTLinkPolicy.fileURL(for: path, in: folder.path)?.resolvingSymlinksInPath().path
        }
        XCTAssertEqual(resolved("src/main.swift"), expected)
        XCTAssertEqual(resolved("./src/main.swift:12"), expected)
        XCTAssertEqual(resolved("src/main.swift:12:7"), expected)
        XCTAssertEqual(resolved(file.path), expected)
        XCTAssertNil(resolved("src/missing.swift"))
        XCTAssertTrue(VTLinkPolicy.fileURL(for: "src/main.swift", in: folder.path)?.isFileURL ?? false)
    }

    func testScheme() {
        XCTAssertEqual(VTLinkPolicy.scheme(of: "https://a"), "https")
        XCTAssertEqual(VTLinkPolicy.scheme(of: "x-a.b+c:d"), "x-a.b+c")
        XCTAssertNil(VTLinkPolicy.scheme(of: "1http://a"), "a scheme starts with a letter")
        XCTAssertNil(VTLinkPolicy.scheme(of: "/a:b"))
        XCTAssertNil(VTLinkPolicy.scheme(of: ":x"))
    }

    /// Security review: a file that would run when opened (an OSC 8 link's text can show anything) is only revealed.
    func testRunnableFilesAreOnlyRevealed() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("vt-run-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        func file(_ name: String, executable: Bool = false) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data("echo hi\n".utf8).write(to: url)
            if executable { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            return url
        }
        for name in ["x.command", "x.tool", "x.terminal", "x.workflow", "x.fileloc", "x.scpt", "x.pkg"] {
            let url = try file(name)
            XCTAssertEqual(VTLinkPolicy.opening(url), .reveal(url), name)
        }
        let script = try file("run", executable: true)
        XCTAssertEqual(VTLinkPolicy.opening(script), .reveal(script))
        let app = folder.appendingPathComponent("A.app/Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        let bundle = folder.appendingPathComponent("A.app")
        XCTAssertEqual(VTLinkPolicy.opening(bundle), .reveal(bundle))
        // A symlink with a harmless name to a script is judged by what it points at.
        let link = folder.appendingPathComponent("notes.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("x.command"))
        XCTAssertEqual(VTLinkPolicy.opening(link), .reveal(link))

        let text = try file("notes.md")
        XCTAssertEqual(VTLinkPolicy.opening(text), .open(text))
        let plainFolder = folder.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: plainFolder, withIntermediateDirectories: true)
        XCTAssertEqual(VTLinkPolicy.opening(plainFolder), .open(plainFolder))
        XCTAssertNil(VTLinkPolicy.opening(folder.appendingPathComponent("missing.command")))
        let web = URL(string: "https://example.com/x.command")!
        XCTAssertEqual(VTLinkPolicy.opening(web), .open(web))
    }

    /// #1110: links whose handler acts at once stay off OSC 8; file URLs name a local file by its full path.
    func testHiddenSchemesAndFileURLs() {
        XCTAssertNil(VTLinkPolicy.target("ssh://host.example", osc8: true))
        XCTAssertNil(VTLinkPolicy.target("TEL:+15550100", osc8: true))
        XCTAssertEqual(VTLinkPolicy.target("ssh://host.example"), .url(URL(string: "ssh://host.example")!))
        XCTAssertEqual(VTLinkPolicy.target("tel:+15550100"), .url(URL(string: "tel:+15550100")!))
        XCTAssertNil(VTLinkPolicy.target("file://host.example/etc/hosts", osc8: true))
        XCTAssertNil(VTLinkPolicy.target("file:relative.txt", osc8: true))
        XCTAssertNil(VTLinkPolicy.target("file:relative.txt"))
        // Schemes libghostty takes only with `//`: without it, a file with a line.
        XCTAssertEqual(VTLinkPolicy.target("git:12"), .path("git:12"))
        XCTAssertEqual(VTLinkPolicy.target("http:3:4"), .path("http:3:4"))
        XCTAssertNil(VTLinkPolicy.target("http:x"))
        XCTAssertEqual(VTLinkPolicy.target("FILE:///etc/hosts"), .url(URL(string: "FILE:///etc/hosts")!))
        XCTAssertEqual(VTLinkPolicy.target("file://localhost/etc/hosts", osc8: true),
                       .url(URL(string: "file://localhost/etc/hosts")!))
    }

    /// #1110: a relative path with no shell directory names nothing; only a trailing `:line[:col]` is dropped.
    func testRelativePathsAndLineSuffixes() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("vt-sfx-\(UUID().uuidString)")
        let inner = folder.appendingPathComponent("a:b", isDirectory: true)
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = inner.appendingPathComponent("main.swift")
        try Data("x".utf8).write(to: file)
        XCTAssertNil(VTLinkPolicy.fileURL(for: "a:b/main.swift", in: nil))
        // "." exists in every current directory: with no shell directory (or an empty one) it still names nothing.
        XCTAssertNil(VTLinkPolicy.fileURL(for: ".", in: nil))
        XCTAssertNil(VTLinkPolicy.fileURL(for: ".", in: ""))
        // A file whose own name ends in `:digits`, at a line.
        let clock = inner.appendingPathComponent("log_12:00")
        try Data("x".utf8).write(to: clock)
        XCTAssertEqual(VTLinkPolicy.fileURL(for: clock.path + ":42", in: nil)?.resolvingSymlinksInPath().path,
                       clock.resolvingSymlinksInPath().path)
        XCTAssertEqual(VTLinkPolicy.fileURL(for: "a:b/main.swift:12", in: folder.path)?.resolvingSymlinksInPath().path,
                       file.resolvingSymlinksInPath().path)
        XCTAssertEqual(VTLinkPolicy.fileURL(for: file.path + ":3:7", in: nil)?.resolvingSymlinksInPath().path,
                       file.resolvingSymlinksInPath().path)
        XCTAssertEqual(VTLinkPolicy.lineSuffixCandidates("a:b/c.swift:1:2"), ["a:b/c.swift:1", "a:b/c.swift"])
        XCTAssertEqual(VTLinkPolicy.lineSuffixCandidates("c.swift:12"), ["c.swift"])
        XCTAssertEqual(VTLinkPolicy.lineSuffixCandidates("a:b/c.swift"), [])
        XCTAssertEqual(VTLinkPolicy.lineSuffixCandidates("c.swift:"), [])
        XCTAssertEqual(VTLinkPolicy.lineSuffixCandidates("c.swift:3:7:"), ["c.swift:3", "c.swift"])
        XCTAssertEqual(VTLinkPolicy.lineSuffixCandidates("a1:"), [])
    }

    /// #1110: Finder aliases and Internet shortcuts open something else, whatever their own name.
    func testAliasesAndShortcutsAreOnlyRevealed() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("vt-alias-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let script = folder.appendingPathComponent("x.command")
        try Data("echo hi\n".utf8).write(to: script)
        let alias = folder.appendingPathComponent("readme")
        try URL.writeBookmarkData(try script.bookmarkData(options: .suitableForBookmarkFile), to: alias)
        XCTAssertEqual(VTLinkPolicy.opening(alias), .reveal(alias))
        for name in ["x.url", "x.appex", "x.osax", "x.mobileconfig", "x.term", "x.vncloc", "x.dmg", "x.iso"] {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            XCTAssertEqual(VTLinkPolicy.opening(url), .reveal(url), name)
        }
    }
}
