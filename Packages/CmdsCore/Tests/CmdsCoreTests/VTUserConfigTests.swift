import XCTest
@testable import CmdsCore

/// The user's Ghostty config, as `config/Config.zig` reads it.
final class VTUserConfigTests: XCTestCase {
    private typealias RGB = VTColorScheme.RGB

    private func config(_ text: String) -> VTUserConfig { VTUserConfig(VTConfigFile.entries(Array(text.utf8))) }

    private func load(_ files: [String: String], start: [String] = ["/c/config"]) -> VTConfigFile.Loaded {
        VTConfigFile.load(files: start, themeFolders: ["/user/themes", "/app/themes"], home: "/home") {
            files[$0].map { Array($0.utf8) }
        }
    }

    func testLines() {
        let entries = VTConfigFile.entries(Array("""
        \u{FEFF}  a = b\r
        # c = d
        \tkey="quoted = # value"\t

        flag
        empty =
        half = "x
        = y
        """.utf8))
        XCTAssertEqual(entries, [.init(key: "a", value: "b"), .init(key: "key", value: "quoted = # value"),
                                 .init(key: "flag", value: nil), .init(key: "empty", value: ""),
                                 .init(key: "half", value: "\"x"), .init(key: "", value: "y")])
        // A line that is too long ends the file.
        let long = String(repeating: "x", count: VTConfigFile.maxLineLength)
        XCTAssertEqual(VTConfigFile.entries(Array("\(long)\na=b".utf8)).count, 2)
        XCTAssertEqual(VTConfigFile.entries(Array("z=1\nx\(long)\na=b".utf8)).map(\.key), ["z"])
    }

    func testEveryKey() {
        let c = config("""
        font-family = One
        font-family = Two
        font-family-bold = Three
        font-family-italic = Four
        font-family-bold-italic = Five
        cursor-opacity = 0.5
        window-padding-color = extend-always
        font-size = 15.5
        foreground = red
        background = #123
        palette = 1=#010203
        palette = 0xff = white
        cursor-color = cell-background
        cursor-text = blue
        cursor-style = block_hollow
        cursor-style-blink = false
        selection-foreground = cell-foreground
        selection-background = 0f0
        search-foreground = #111111
        search-background = #222222
        search-selected-foreground = #333333
        search-selected-background = cell-foreground
        bold-color = bright
        faint-opacity = 0.25
        minimum-contrast = 3
        window-padding-x = 4
        window-padding-y = 5, 6
        window-padding-balance = equal
        osc-color-report-format = 8-bit
        scrollback-limit = 0x1_000
        scrollback-limit-lines = unlimited
        scrollback-limit-lines = 300
        macos-option-as-alt = left
        """)
        var e = VTUserConfig()
        e.fonts.regular = ["One", "Two"]
        (e.fonts.bold, e.fonts.italic, e.fonts.boldItalic) = (["Three"], ["Four"], ["Five"])
        e.cursorAlpha = 128
        e.paddingColor = .always
        e.fontSize = 15.5
        e.colors.foreground = RGB(255, 0, 0)
        e.colors.background = RGB(0x11, 0x22, 0x33)
        e.colors.palette[1] = RGB(1, 2, 3)
        e.colors.palette[255] = RGB(255, 255, 255)
        e.paletteKeys = [1, 255]
        e.colors.cursor = .cellBackground
        e.colors.cursorText = .color(RGB(0, 0, 255))
        e.cursorStyle = .hollowBlock
        e.cursorBlinks = false
        e.colors.selectionForeground = .cellForeground
        e.colors.selectionBackground = .color(RGB(0, 255, 0))
        e.colors.searchForeground = .color(RGB(0x11, 0x11, 0x11))
        e.colors.searchBackground = .color(RGB(0x22, 0x22, 0x22))
        e.colors.searchSelectedForeground = .color(RGB(0x33, 0x33, 0x33))
        e.colors.searchSelectedBackground = .cellForeground
        e.colors.bold = .bright
        e.colors.faintAlpha = 64
        e.minimumContrast = 3
        (e.padding.left, e.padding.right, e.padding.top, e.padding.bottom) = (4, 4, 5, 6)
        e.balance = .equal
        e.colorReplies = .narrow
        e.scrollback.bytes = 4096
        e.scrollback.lines = 300
        e.optionAsAlt = .left
        XCTAssertEqual(c, e)
        // Wrong values change nothing, empty ones give the default back.
        let keys = ["font-size", "foreground", "background", "palette", "cursor-color", "cursor-text", "cursor-style",
                    "cursor-style-blink", "selection-foreground", "selection-background", "search-foreground",
                    "search-background", "search-selected-foreground", "search-selected-background", "bold-color",
                    "faint-opacity", "minimum-contrast", "window-padding-x", "window-padding-y", "window-padding-balance",
                    "cursor-opacity", "window-padding-color", "osc-color-report-format", "scrollback-limit-bytes", "scrollback-limit-lines",
                    "macos-option-as-alt"]
        var changed = c
        for key in keys { changed.set(key, "wrong!") }
        changed.set("palette", "256=red")
        changed.set("palette", "3=wrong")
        changed.set("window-padding-x", "1,2,3")
        changed.set("window-padding-x", "-1")
        changed.set("font-size", "nan")
        changed.set("unknown", "1")
        for key in keys where key != "cursor-style-blink" { changed.set(key, nil) }
        XCTAssertEqual(changed, c)
        for key in keys + ["font-family", "font-family-bold", "font-family-italic", "font-family-bold-italic"] { changed.set(key, "") }
        XCTAssertEqual(changed, VTUserConfig())
    }

    func testStylesWithoutAFamilyHaveTheRegularOnes() {
        let fonts = config("font-family = One\nfont-family = Two\nfont-family-italic = Three").fonts.completed
        XCTAssertEqual([fonts.regular, fonts.bold, fonts.italic, fonts.boldItalic],
                       [["One", "Two"], ["One", "Two"], ["Three"], ["One", "Two"]])
        XCTAssertEqual(config("font-family-bold = One").fonts.completed.regular, [])
    }

    func testKeysOfOlderVersions() {
        let c = config("cursor-invert-fg-bg\nselection-invert-fg-bg = true\nbold-is-bright = 1")
        XCTAssertEqual(c.colors.cursor, .cellForeground)
        XCTAssertEqual(c.colors.cursorText, .cellBackground)
        XCTAssertEqual(c.colors.selectionForeground, .cellBackground)
        XCTAssertEqual(c.colors.selectionBackground, .cellForeground)
        XCTAssertEqual(c.colors.bold, .bright)
        XCTAssertEqual(config("cursor-invert-fg-bg = false\nbold-is-bright = no"), VTUserConfig())
    }

    func testIncludedFilesComeAfterAllDefaultOnes() {
        let files = ["/c/config": "config-file = sub/more\nfont-size = 10\nforeground = red",
                     "/c/sub/more": "font-size = 11\nconfig-file = \"?../sub/last\"\nconfig-file = ~/own\nconfig-file = /c/sub/more",
                     "/c/sub/last": "font-size = 12", "/c/second": "font-size = 9", "/home/own": "font-size = 14"]
        var read = files
        let loaded = load(read, start: ["/c/config", "/c/missing", "/c/second"])
        XCTAssertEqual(loaded.light.fontSize, 14)
        XCTAssertEqual(loaded.light.colors.foreground, RGB(255, 0, 0))
        // An empty value forgets the files before it.
        read["/c/second"] = "config-file =\nfont-size = 9"
        XCTAssertEqual(load(read, start: ["/c/config", "/c/second"]).light.fontSize, 9)
    }

    /// What a linked file includes is next to the file, not to the link; a file with two names is read once.
    func testIncludesThroughLinks() throws {
        let manager = FileManager.default
        // By its real path: /var is a link itself.
        let temporary = try XCTUnwrap(realpath(manager.temporaryDirectory.path, nil))
        defer { free(temporary) }
        let folder = URL(fileURLWithPath: String(cString: temporary)).appendingPathComponent("vt-config-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: folder) }
        for name in ["c", "real"] {
            try manager.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        func write(_ name: String, _ text: String) throws {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("c/config", "config-file = link\nconfig-file = one\nconfig-file = two\nconfig-file = ./one")
        try write("c/more", "background = red")
        try write("c/one", "font-size = 11")
        try write("c/two", "font-size = 12")
        try write("real/colors", "config-file = more")
        try write("real/more", "background = blue")
        try manager.createSymbolicLink(atPath: folder.path + "/c/link", withDestinationPath: "../real/colors")
        let loaded = VTConfigFile.load(files: [folder.path + "/c/config"], themeFolders: [], home: "/home")
        XCTAssertEqual(loaded.light.colors.background, RGB(0, 0, 255))
        XCTAssertEqual(loaded.light.fontSize, 12)
        // Round in circles, each time under other names.
        var reads = 0
        try write("c/config", "config-file = real/../a\nconfig-file = ../real/../c/a")
        try write("c/a", "config-file = ./a\nconfig-file = ../c/a\nconfig-file = gone/../b")
        try write("c/b", "config-file = gone/../a\nconfig-file = ../real/../c/b\nfont-size = 13")
        let circle = VTConfigFile.load(files: [folder.path + "/c/config"], themeFolders: [], home: "/home") {
            reads += 1
            return reads < 100 ? VTConfigFile.contents(of: $0) : nil
        }
        XCTAssertEqual(circle.light.fontSize, 13)
        XCTAssertEqual(reads, 3)
    }

    func testNumbersWithUnderscores() {
        let c = config("palette = 1_0=red\npalette = 0x1_1=red\nwindow-padding-x = 1_0\nfont-size = 1_4.5\n"
            + "minimum-contrast = _3\nwindow-padding-y = 3_")
        XCTAssertEqual(c.colors.palette[10], RGB(255, 0, 0))
        XCTAssertEqual(c.colors.palette[17], RGB(255, 0, 0))
        XCTAssertEqual(c.padding.left, 10)
        XCTAssertEqual(c.fontSize, 14.5)
        XCTAssertEqual(c.minimumContrast, 1)
        XCTAssertEqual(c.padding.top, VTUserConfig().padding.top)
    }

    func testThemes() {
        let themes = ["/user/themes/Day": "background = #ffffff\nforeground = #000000\npalette = 1=#aa0000\ntheme = Night",
                      "/app/themes/Day": "background = #999999", "/app/themes/Night": "background = #000000",
                      "/home/own": "background = #101010"]
        func load(_ text: String) -> VTConfigFile.Loaded {
            self.load(themes.merging(["/c/config": text]) { $1 })
        }
        // The user's lines win, wherever they are.
        let one = load("foreground = red\ntheme = Day")
        XCTAssertEqual(one.light, one.dark)
        XCTAssertEqual(one.light.colors.background, RGB(255, 255, 255), "the user's own theme of that name")
        XCTAssertEqual(one.light.colors.foreground, RGB(255, 0, 0))
        XCTAssertEqual(one.light.colors.palette[1], RGB(0xAA, 0, 0))
        let two = load("theme = dark: Night , light:\"Day\"")
        XCTAssertEqual(two.light.colors.background, RGB(255, 255, 255))
        XCTAssertEqual(two.dark.colors.background, RGB(0, 0, 0))
        XCTAssertEqual(load("theme = ~/own").light.colors.background, RGB(0x10, 0x10, 0x10))
        for text in ["theme = Missing", "theme = ../themes/Day", "theme = light:Day", "theme = light:Day,,dark:Night", "theme = Day\ntheme ="] {
            XCTAssertEqual(load(text).light, VTUserConfig(), text)
        }
        XCTAssertEqual(load("theme = Night\ntheme = light:Day").light.colors.background, RGB(0, 0, 0), "a wrong one")
    }

    func testWhereTheFilesAre() {
        XCTAssertEqual(VTConfigFile.defaultFiles(home: "/h", environment: [:]), [
            "/h/.config/ghostty/config", "/h/.config/ghostty/config.ghostty",
            "/h/Library/Application Support/com.mitchellh.ghostty/config",
            "/h/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
        ])
        XCTAssertEqual(VTConfigFile.themeFolders(home: "/h", environment: ["XDG_CONFIG_HOME": "/x"], resources: "/r"),
                       ["/x/ghostty/themes", "/r/themes"])
        XCTAssertNil(VTConfigFile.contents(of: "/dev/zero"))
        XCTAssertNil(VTConfigFile.contents(of: "/dev"))
    }

    func testTheGeneratedPalette() {
        XCTAssertEqual(config("palette-generate = true").drawnColors, VTUserConfig().colors, "no colour of the user's")
        let text = "palette-generate\nbackground = #000000\nforeground = #ffffff\npalette = 1=#ff0000\npalette = 20=#123456"
        let c = config(text).drawnColors
        XCTAssertEqual(Array(c.palette[2..<16]), Array(VTColorScheme.standardPalette[2..<16]))
        XCTAssertEqual(c.palette[16], RGB(0, 0, 0))
        XCTAssertEqual(c.palette[231], RGB(255, 255, 255))
        XCTAssertEqual(c.palette[196], RGB(255, 0, 0), "red's corner")
        XCTAssertEqual(c.palette[20], RGB(0x12, 0x34, 0x56), "the user's own stays")
        // On a light background: from dark to light all the same, or the other way round when harmonious.
        let light = text.replacingOccurrences(of: "background = #000000\nforeground = #ffffff",
                                              with: "background = #ffffff\nforeground = #000000")
        XCTAssertEqual(config(light).drawnColors.palette[16], RGB(0, 0, 0))
        XCTAssertEqual(config(light + "\npalette-harmonious = true").drawnColors.palette[16], RGB(255, 255, 255))
    }

    func testTheGridInTheView() throws {
        func layout(_ text: String, _ width: Int = 205, _ height: Int = 119) -> VTGridLayout? {
            VTGridLayout(width: width, height: height, cellWidth: 10, cellHeight: 20, scale: 2, config: config(text))
        }
        var l = try XCTUnwrap(layout(""))
        XCTAssertEqual([l.columns, l.rows, l.left, l.top], [19, 5, 4, 4])
        l = try XCTUnwrap(layout("window-padding-x = 1,20\nwindow-padding-y = 0,10"))
        XCTAssertEqual([l.columns, l.rows, l.left, l.top], [16, 4, 2, 0])
        l = try XCTUnwrap(layout("window-padding-balance = equal"))
        XCTAssertEqual([l.columns, l.rows, l.left, l.top], [19, 5, 7, 9])
        l = try XCTUnwrap(layout("window-padding-balance = equal\nwindow-padding-y = 5"))
        XCTAssertEqual([l.rows, l.top], [4, 19])
        l = try XCTUnwrap(layout("window-padding-balance = true\nwindow-padding-y = 5"))
        XCTAssertEqual([l.rows, l.top], [4, 9], "half of the padding on both sides and a cell")
        XCTAssertNil(layout("", 9, 100))
        l = try XCTUnwrap(layout("window-padding-x = 4000000000"))
        XCTAssertEqual([l.columns, l.rows, l.left], [1, 5, 200_000], "no room left: still a cell, outside")
        l = try XCTUnwrap(layout("window-padding-x = 200\nwindow-padding-balance = equal"))
        XCTAssertEqual([l.columns, l.left], [1, 97])
        XCTAssertNil(VTGridLayout(width: 10, height: 10, cellWidth: 0, cellHeight: 1, scale: 1, config: .init()))
    }
}
