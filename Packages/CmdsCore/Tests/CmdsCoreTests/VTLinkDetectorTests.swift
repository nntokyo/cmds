import XCTest
@testable import CmdsCore

final class VTLinkDetectorTests: XCTestCase {
    /// libghostty's `test "url regex"` table (vendor/ghostty/src/config/url.zig): input and the first match. Every
    /// case there has `num_matches` 1 (the pattern has no capture groups).
    static let cases: [(input: String, expect: String)] = [
        ("hello https://example.com world", "https://example.com"),
        ("https://example.com/foo(bar) more", "https://example.com/foo(bar)"),
        ("https://example.com/foo(bar)baz more", "https://example.com/foo(bar)baz"),
        ("Link inside (https://example.com) parens", "https://example.com"),
        ("Link period https://example.com. More text.", "https://example.com"),
        ("Link trailing comma https://example.com, more text.", "https://example.com"),
        (#"Link in double quotes "https://example.com" and more"#, "https://example.com"),
        ("Link in single quotes 'https://example.com' and more", "https://example.com"),
        ("some file with https://google.com https://duckduckgo.com links.", "https://google.com"),
        ("and links in it. links https://yahoo.com mailto:test@example.com ssh://1.2.3.4",
         "https://yahoo.com"),
        ("also match http://example.com non-secure links", "http://example.com"),
        ("match tel://+12123456789 phone numbers", "tel://+12123456789"),
        ("match with query url https://example.com?query=1&other=2 and more text.",
         "https://example.com?query=1&other=2"),
        ("url with dashes [mode 2027](https://github.com/contour-terminal/terminal-unicode-core)"
            + " for better unicode support",
         "https://github.com/contour-terminal/terminal-unicode-core"),
        ("dot.http://example.com", "http://example.com"),
        ("weird characters https://example.com/~user/?query=1&other=2#hash and more",
         "https://example.com/~user/?query=1&other=2#hash"),
        ("square brackets https://example.com/[foo] and more", "https://example.com/[foo]"),
        ("[13]:TooManyStatements: TempFile#assign_temp_file_to_entity has approx 7 statements"
            + " [https://example.com/docs/Too-Many-Statements.md]",
         "https://example.com/docs/Too-Many-Statements.md"),
        ("match ftp://example.com ftp links", "ftp://example.com"),
        ("match file://example.com file links", "file://example.com"),
        ("match ssh://example.com ssh links", "ssh://example.com"),
        ("match git://example.com git links", "git://example.com"),
        ("/tmp/test.txt http://www.google.com", "/tmp/test.txt"),
        ("match tel:+18005551234 tel links", "tel:+18005551234"),
        ("match magnet:?xt=urn:btih:1234567890 magnet links", "magnet:?xt=urn:btih:1234567890"),
        ("match ipfs://QmSomeHashValue ipfs links", "ipfs://QmSomeHashValue"),
        ("match ipns://QmSomeHashValue ipns links", "ipns://QmSomeHashValue"),
        ("match gemini://example.com gemini links", "gemini://example.com"),
        ("match gopher://example.com gopher links", "gopher://example.com"),
        ("match news:comp.infosystems.www.servers.unix news links",
         "news:comp.infosystems.www.servers.unix"),
        ("/Users/ghostty.user/code/example.py", "/Users/ghostty.user/code/example.py"),
        ("/Users/ghostty.user/code/../example.py", "/Users/ghostty.user/code/../example.py"),
        ("/Users/ghostty.user/code/../example.py hello world", "/Users/ghostty.user/code/../example.py"),
        ("../example.py", "../example.py"),
        ("../example.py ", "../example.py"),
        ("first time ../example.py contributor ", "../example.py"),
        ("[link](/home/user/ghostty.user/example)", "/home/user/ghostty.user/example"),
        ("Serving HTTP on :: port 8000 (http://[::]:8000/)", "http://[::]:8000/"),
        ("IPv6 address https://[2001:db8::1]:8080/path", "https://[2001:db8::1]:8080/path"),
        ("IPv6 localhost http://[::1]:3000", "http://[::1]:3000"),
        ("Complex IPv6 https://[2001:db8:85a3:8d3:1319:8a2e:370:7348]:443/",
         "https://[2001:db8:85a3:8d3:1319:8a2e:370:7348]:443/"),
        ("IPv6 with path https://[2001:db8::1]/path/to/resource",
         "https://[2001:db8::1]/path/to/resource"),
        ("IPv6 with query https://[2001:db8::1]:8080/api?param=value&other=123",
         "https://[2001:db8::1]:8080/api?param=value&other=123"),
        ("IPv6 compressed http://[2001:db8::]:80/", "http://[2001:db8::]:80/"),
        ("IPv6 multiple zeros http://[2001:0:0:0:0:0:0:1]", "http://[2001:0:0:0:0:0:0:1]"),
        ("IPv6 link-local https://[fe80::1234:5678:9abc]", "https://[fe80::1234:5678:9abc]"),
        ("IPv6 multicast http://[ff02::1]/stream", "http://[ff02::1]/stream"),
        ("IPv6 in markdown [link](http://[2001:db8::1]/docs)", "http://[2001:db8::1]/docs"),
        ("./spaces-end.   ", "./spaces-end."),
        ("./space middle", "./space middle"),
        ("../test folder/file.txt", "../test folder/file.txt"),
        ("/tmp/test folder/file.txt", "/tmp/test folder/file.txt"),
        ("/tmp/test  folder/file.txt", "/tmp/test"),
        ("diff --git a/src/font/shaper/harfbuzz.zig b/src/font/shaper/harfbuzz.zig",
         "a/src/font/shaper/harfbuzz.zig"),
        ("/tmp/foo /tmp/bar", "/tmp/foo"),
        ("/tmp/foo.txt /tmp/bar.txt", "/tmp/foo.txt"),
        ("src/config/url.zig", "src/config/url.zig"),
        ("app/folder/file.rb:1", "app/folder/file.rb:1"),
        ("modified:   src/config/url.zig", "src/config/url.zig"),
        ("lib/ghostty/terminal.zig:42:10", "lib/ghostty/terminal.zig:42:10"),
        ("some-pkg/src/file.txt more text", "some-pkg/src/file.txt"),
        ("src/foo.c,baz.txt", "src/foo.c"),
        ("~/foo/bar.txt", "~/foo/bar.txt"),
        ("open ~/Documents/notes.md please", "~/Documents/notes.md"),
        ("~/.config/ghostty/config", "~/.config/ghostty/config"),
        ("directory: ~/src/ghostty-org/ghostty", "~/src/ghostty-org/ghostty"),
        ("$HOME/src/config/url.zig", "$HOME/src/config/url.zig"),
        ("project dir: $PWD/src/ghostty/main.zig", "$PWD/src/ghostty/main.zig"),
        ("foo/$BAR/baz", "foo/$BAR/baz"),
        (".foo/bar/$VAR", ".foo/bar/$VAR"),
        (".config/ghostty/config", ".config/ghostty/config"),
        ("loaded from .local/share/ghostty/state.db now", ".local/share/ghostty/state.db"),
        ("../some/where", "../some/where"),
        ("  - shared/src/foo/SomeItem.m:12, shared/src/", "shared/src/foo/SomeItem.m:12"),
        ("foo.local/share", "foo.local/share"),
        ("2024/report.txt", "2024/report.txt"),
        ("./foo bar,baz", "./foo bar"),
        ("/tmp/foo bar,baz", "/tmp/foo bar"),
        ("./.config/ghostty: Needs upstream (main)", "./.config/ghostty"),
        ("./Downloads: Operation not permitted", "./Downloads"),
    ]

    /// url.zig's `no_match_cases`.
    static let noMatchCases: [String] = [
        "input/output",
        "foo/bar",
        "$10/bar",
        "$10/$20",
        "$10/bar.txt",
        "foo/bar,baz.txt",
        "foo$BAR/baz.txt",
        "foo~/bar.txt",
        "// foo bar",
        "//foo",
    ]

    func testURLRegexTable() {
        XCTAssertEqual(Self.cases.count, 80)
        for (input, expect) in Self.cases {
            let range = NSRange(input.startIndex..., in: input)
            guard let match = VTLinkDetector.regex.firstMatch(in: input, range: range) else {
                XCTFail("no match in \(input)")
                continue
            }
            XCTAssertEqual(match.numberOfRanges, 1, input)
            XCTAssertEqual((input as NSString).substring(with: match.range), expect, input)
        }
    }

    func testURLRegexNoMatch() {
        XCTAssertEqual(Self.noMatchCases.count, 10)
        for input in Self.noMatchCases {
            let range = NSRange(input.startIndex..., in: input)
            XCTAssertNil(VTLinkDetector.regex.firstMatch(in: input, range: range), input)
        }
    }

    func testLinksInTextSteppingFromMatchEnd() {
        let text = "some file with https://google.com https://duckduckgo.com links. /tmp/a.txt"
        XCTAssertEqual(VTLinkDetector.links(in: text).map { String(text[$0]) },
                       ["https://google.com", "https://duckduckgo.com", "/tmp/a.txt"])
        XCTAssertEqual(VTLinkDetector.links(in: "nothing here").count, 0)
    }

    func testNonASCIIWordCharactersInPaths() {
        let text = "見て ~/書類/メモ.txt だよ"
        XCTAssertEqual(VTLinkDetector.links(in: text).map { String(text[$0]) }, ["~/書類/メモ.txt"])
    }

    // MARK: Cells

    /// Rows of `columns` cells printed from `lines` (one row each, wide characters taking two cells).
    private func rows(_ lines: [String], columns: Int = 40, wrapped: Set<Int> = []) -> [VTRow] {
        lines.enumerated().map { index, line in
            var row = VTRow(columns: columns)
            var column = 0
            for character in line {
                let width = VTWidth.width(of: character.unicodeScalars.first!)
                row.cells[column].text = String(character)
                if width == 2 {
                    row.cells[column].width = 2
                    row.cells[column + 1].width = 0
                }
                column += max(1, width)
            }
            row.wrapped = wrapped.contains(index)
            return row
        }
    }

    func testLinkAtColumn() {
        let grid = rows(["see https://example.com/a. ok"])
        let link = VTLinkDetector.link(in: grid, row: 0, column: 10)
        XCTAssertEqual(link, VTLinkMatch(text: "https://example.com/a", startRow: 0, startColumn: 4,
                                         endRow: 0, endColumn: 24))
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 4)?.text, "https://example.com/a")
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 24)?.text, "https://example.com/a")
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 3))
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 25)) // the trailing period
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 39)) // an empty cell
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 1, column: 0))
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 40))
    }

    func testSecondLinkOnARow() {
        let grid = rows(["a /tmp/x.txt b https://e.com c"])
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 3)?.text, "/tmp/x.txt")
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 20)?.text, "https://e.com")
    }

    func testWideCharactersBeforeALink() {
        // "日本" takes columns 0-3, the space 4, the URL starts at column 5.
        let grid = rows(["日本 https://例え.jp/x 終"])
        let link = VTLinkDetector.link(in: grid, row: 0, column: 5)
        XCTAssertEqual(link?.text, "https://例え.jp/x")
        XCTAssertEqual(link?.startColumn, 5)
        // "https://" 5-12, "例" 13-14, "え" 15-16, ".jp/x" 17-21.
        XCTAssertEqual(link?.endColumn, 21)
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 14)?.text, "https://例え.jp/x") // a wide tail
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 1))
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 22))
    }

    func testLinkEndingInAWideCharacterCoversItsTail() {
        // "./" 0-1, "メ" 2-3, "モ" 4-5, "/" 6, "日" 7-8.
        let grid = rows(["./メモ/日"])
        let expected = VTLinkMatch(text: "./メモ/日", startRow: 0, startColumn: 0, endRow: 0, endColumn: 8)
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 8), expected)
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 3), expected)
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 9))
    }

    func testLinkWrappedOverTwoRows() {
        // 10 columns: "go https:/" wraps into "/e.com/abc".
        let grid = rows(["go https:/", "/e.com/abc", "next"], columns: 10, wrapped: [0])
        let expected = VTLinkMatch(text: "https://e.com/abc", startRow: 0, startColumn: 3, endRow: 1, endColumn: 9)
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 5), expected)
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 1, column: 2), expected)
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 1))
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 2, column: 1))
        // Without the soft wrap the rows are searched apart.
        let hard = rows(["go https:/", "/e.com/abc"], columns: 10)
        XCTAssertNil(VTLinkDetector.link(in: hard, row: 0, column: 5)) // "https:/" alone is not a URL
        XCTAssertEqual(VTLinkDetector.link(in: hard, row: 1, column: 2)?.text, "/e.com/abc")
    }

    func testSemanticBoundaryKeepsThePromptOut() {
        // A prompt "dir/" right before typed input "x.txt": joined they would read "dir/x.txt".
        var grid = rows(["dir/x.txt"])
        for column in 0..<4 { grid[0].cells[column].semantic = .prompt }
        for column in 4..<grid[0].cells.count { grid[0].cells[column].semantic = .input }
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 5))
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 1))
        grid[0].cells[0..<4].indices.forEach { grid[0].cells[$0].semantic = .input }
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 5)?.text, "dir/x.txt")
    }

    func testScreenLookup() {
        var screen = VTScreen(rows: 2, columns: 20)
        for scalar in "cat ./a.txt".unicodeScalars { screen.printScalar(scalar) }
        XCTAssertEqual(screen.link(atRow: 0, column: 6)?.text, "./a.txt")
        XCTAssertNil(screen.link(atRow: 0, column: 1))
    }

    // MARK: Review of the first version

    /// Nested quantifiers rewritten: trailing dots after a URL, an unclosed IPv6 bracket and a long line of path
    /// characters all finish quickly (they backtracked exponentially or scanned quadratically).
    func testLongLinesDoNotBacktrack() {
        let start = Date()
        let dots = "https://example.com" + String(repeating: ".", count: 2000)
        XCTAssertEqual(VTLinkDetector.links(in: dots).map { String(dots[$0]) }, ["https://example.com"])
        let bracket = "http://[" + String(repeating: "0", count: 2000)
        _ = VTLinkDetector.links(in: bracket)
        let commas = "see https://a.b/c" + String(repeating: ",", count: 2000) + " end"
        XCTAssertEqual(VTLinkDetector.links(in: commas).map { String(commas[$0]) }, ["https://a.b/c"])
        let grid = rows([String(repeating: "-", count: 3000) + " /tmp/a.txt"], columns: 3020)
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 3003)?.text, "/tmp/a.txt")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(VTLinkDetector.links(in: "http://[::1]:8080/x").count, 1)
    }

    /// ZWJ and ZWNJ end a link as in Oniguruma (ICU's `\w` counts them).
    func testJoinControlsEndLinks() {
        for (text, expected) in [("https://example.com/a\u{200D}b", "https://example.com/a"),
                                 ("\u{200D}/etc/hosts", "/etc/hosts"), ("a\u{200C}b/c.txt", "b/c.txt")] {
            XCTAssertEqual(VTLinkDetector.links(in: text).map { String(text[$0]) }, [expected], text)
        }
    }

    /// A match that starts inside a cell's cluster covers that cell.
    func testMatchStartingInsideACell() {
        var grid = rows([" /foo.txt"])
        grid[0].cells[0].text = "(\u{0301}"
        let link = VTLinkDetector.link(in: grid, row: 0, column: 0)
        XCTAssertEqual(link?.startColumn, 0)
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 3)?.startColumn, 0)
    }

    /// The empty cell a wide character leaves when it wraps adds no space to the line and is in no link.
    func testWrapSpacerAddsNothing() {
        var grid = rows(["https://example.com/", "あ.txt"], columns: 21, wrapped: [0])
        grid[0].hasEdge = true
        XCTAssertTrue(grid[0].cells[20].text.isEmpty)
        let link = VTLinkDetector.link(in: grid, row: 1, column: 0)
        XCTAssertEqual(link?.text, "https://example.com/あ.txt")
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 3)?.endRow, 1)
        XCTAssertNil(VTLinkDetector.link(in: grid, row: 0, column: 20))
        grid[1] = rows(["x"], columns: 21)[0]
        grid[0].hasEdge = false
        XCTAssertEqual(VTLinkDetector.link(in: grid, row: 0, column: 3)?.text, "https://example.com/",
                       "without a wide character next, the empty cell is a space")
    }
}
