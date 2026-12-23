import XCTest
@testable import CmdsCore

final class VTRowDrawingTests: XCTestCase {
    private typealias RGB = VTColorScheme.RGB
    private let text = RGB(200, 200, 200), screen = RGB(10, 10, 10), red = RGB(1, 2, 3), blue = RGB(4, 5, 6)
    private lazy var scheme = VTColorScheme(foreground: text, background: screen)

    private func builder(_ family: String = "Menlo") throws -> (VTRowBuilder, VTGlyphCache) {
        let builder = VTRowBuilder(resolver: VTFontResolver(families: VTFontFamilies(family), points: 13, scale: 2),
                                   metrics: VTFontMetrics(families: VTFontFamilies(family), points: 13, scale: 2))
        return (builder, builder.glyphs)
    }

    private func row(_ text: String, columns: Int = 10) -> VTRowBuilder.Row {
        var terminal = VTTerminal(rows: 2, columns: columns)
        terminal.feed(Data(text.utf8))
        return .init(cells: terminal.screen.grid[0].cells)
    }

    private let redText = "\u{1B}[38;2;1;2;3m", blueBack = "\u{1B}[48;2;4;5;6m"

    // MARK: Colours

    func testPlainText() throws {
        let (builder, cache) = try builder()
        let drawing = builder.draw(row("a b"), colors: scheme)
        XCTAssertEqual(drawing.backgrounds, Array(repeating: .init(color: screen, alpha: 0), count: 10))
        XCTAssertEqual(drawing.glyphs.map(\.column), [0, 2], "a space draws nothing")
        XCTAssertTrue(drawing.glyphs.allSatisfy { $0.color == text && $0.alpha == 255 })
        XCTAssertEqual(drawing.glyphs[0].glyph, cache.glyph(for: 0x61))
    }

    func testStyles() throws {
        let (builder, _) = try builder()
        func first(_ codes: String, _ scheme: VTColorScheme) -> (RGB, UInt8, RGB, UInt8) {
            let drawing = builder.draw(row(codes + "a"), colors: scheme)
            let glyph = drawing.glyphs[0], back = drawing.backgrounds[0]
            return (glyph.color, glyph.alpha, back.color, back.alpha)
        }
        XCTAssertTrue(first(redText + blueBack, scheme) == (red, 255, blue, 255))
        XCTAssertTrue(first(redText + blueBack + "\u{1B}[7m", scheme) == (blue, 255, red, 255))
        XCTAssertTrue(first("\u{1B}[7m", scheme) == (screen, 255, text, 255), "inverse of the default colours")
        XCTAssertTrue(first("\u{1B}[2m", scheme) == (text, 128, screen, 0), "faint")
        XCTAssertTrue(first("\u{1B}[2;4m", scheme) == (text, 128, screen, 0), "a faint line")
        XCTAssertTrue(first("\u{1B}[31m", scheme) == (scheme.palette[1], 255, screen, 0))
        XCTAssertTrue(first("\u{1B}[1;31m", scheme) == (scheme.palette[1], 255, screen, 0))
        // bold-color
        var bright = scheme
        bright.bold = .bright
        XCTAssertEqual(first("\u{1B}[1;31m", bright).0, scheme.palette[9])
        XCTAssertEqual(first("\u{1B}[1;91m", bright).0, scheme.palette[9])
        XCTAssertEqual(first("\u{1B}[1m", bright).0, text)
        bright.bold = .color(blue)
        XCTAssertEqual(first("\u{1B}[1m", bright).0, blue)
        XCTAssertEqual(first("\u{1B}[1;38;2;200;200;200m", bright).0, blue, "the default colour written out")
        XCTAssertEqual(first("\u{1B}[1;31m", bright).0, scheme.palette[9])
        XCTAssertEqual(first("\u{1B}[31m", bright).0, scheme.palette[1])
    }

    func testAFullBlocksBackgroundIsItsColour() throws {
        let (builder, _) = try builder()
        XCTAssertEqual(builder.draw(row(redText + "█"), colors: scheme).backgrounds[0], .init(color: red, alpha: 0))
        XCTAssertEqual(builder.draw(row(redText + blueBack + "█"), colors: scheme).backgrounds[0],
                       .init(color: red, alpha: 255))
        XCTAssertEqual(builder.draw(row(redText + blueBack + "\u{1B}[7m█"), colors: scheme).backgrounds[0],
                       .init(color: blue, alpha: 255))
    }

    func testSelectionAndHits() throws {
        let (builder, _) = try builder()
        var row = row(redText + blueBack + "abcdef")
        row.selection = 1...2
        row.hits = [.init(columns: 2..<4, isSelected: false), .init(columns: 4..<5, isSelected: true)]
        var drawing = builder.draw(row, colors: scheme)
        XCTAssertEqual(drawing.backgrounds.prefix(6).map(\.color),
                       [blue, text, text, RGB(0xFF, 0xE0, 0x82), RGB(0xF2, 0xA5, 0x7E), blue])
        XCTAssertEqual(drawing.glyphs.map(\.color), [red, screen, screen, RGB(0, 0, 0), RGB(0, 0, 0), red])
        // The cell's own colours, swapped for an inverse cell.
        var colors = scheme
        colors.selectionForeground = .cellBackground
        colors.selectionBackground = .cellForeground
        drawing = builder.draw(row, colors: colors)
        XCTAssertEqual(drawing.glyphs[1].color, blue)
        XCTAssertEqual(drawing.backgrounds[1], .init(color: red, alpha: 255))
        var inverse = self.row(redText + blueBack + "\u{1B}[7mab")
        inverse.selection = 1...1
        drawing = builder.draw(inverse, colors: colors)
        XCTAssertEqual(drawing.glyphs[1].color, red)
        XCTAssertEqual(drawing.backgrounds[1], .init(color: blue, alpha: 255))
        var other = scheme
        other.searchSelectedForeground = .color(blue)
        XCTAssertEqual(builder.draw(row, colors: other).glyphs[4].color, blue)
        // Where hits overlap the selected one shows, whatever their order.
        for hits in [row.hits, row.hits.reversed()] {
            row.hits = hits
            row.hits[row.hits[0].isSelected ? 1 : 0].columns = 2..<6
            XCTAssertEqual(builder.draw(row, colors: scheme).backgrounds[4].color, RGB(0xF2, 0xA5, 0x7E))
        }
        // Both cells of a wide character.
        var wide = self.row("水")
        wide.selection = 0...0
        XCTAssertEqual(builder.draw(wide, colors: scheme).backgrounds.prefix(3).map(\.alpha), [255, 255, 0])
    }

    // MARK: Glyphs

    func testLinesAndTheirOrder() throws {
        let (builder, cache) = try builder()
        let drawing = builder.draw(row("\u{1B}[4:3;53;9;58:2::4:5:6;38;2;1;2;3ma"), colors: scheme)
        XCTAssertEqual(drawing.glyphs.map(\.glyph), [
            cache.glyph(for: VTSpecialSprite.underlineCurly), cache.glyph(for: VTSpecialSprite.overline),
            cache.glyph(for: 0x61), cache.glyph(for: VTSpecialSprite.strikethrough),
        ])
        XCTAssertEqual(drawing.glyphs.map(\.color), [blue, red, red, red])
        // One line a cell, under a wide character too; on spaces as well.
        XCTAssertEqual(builder.draw(row("\u{1B}[4m水 "), colors: scheme).glyphs.map(\.column), [0, 0, 1, 2])
    }

    func testTheLinkUnderThePointer() throws {
        let (builder, cache) = try builder()
        var row = row("a\u{1B}[4mb\u{1B}[4:3mc")
        row.link = 0...2
        let single = cache.glyph(for: VTSpecialSprite.underline)
        let drawing = builder.draw(row, colors: scheme)
        XCTAssertEqual([0, 2, 4].map { drawing.glyphs[$0].glyph },
                       [single, cache.glyph(for: VTSpecialSprite.underlineDouble), single])
    }

    func testInvisibleTextDrawsNothingButItsBackground() throws {
        let (builder, _) = try builder()
        let drawing = builder.draw(row("\u{1B}[8;4;9m" + blueBack + "ab\u{1B}[0mc"), colors: scheme)
        XCTAssertEqual(drawing.glyphs.map(\.column), [2])
        XCTAssertEqual(drawing.backgrounds[0], .init(color: blue, alpha: 255))
    }

    func testMarksShapingAndSprites() throws {
        let (builder, cache) = try builder()
        let drawing = builder.draw(row("n\u{308}─水😀"), colors: scheme)
        XCTAssertEqual(drawing.glyphs.map(\.column), [0, 0, 1, 2, 4])
        XCTAssertEqual(drawing.glyphs[2].glyph, cache.glyph(for: 0x2500))
        XCTAssertEqual(drawing.glyphs.map(\.keepsColor), [false, false, true, false, false])
        XCTAssertEqual(drawing.glyphs.map(\.glyph.isColor), [false, false, false, false, true])
    }

    /// An arrow is as large as its cells let it be, as `VTSymbols` says.
    func testSymbolsAreFitted() throws {
        let (builder, cache) = try builder()
        for (text, room) in [("⇒ ", 2), ("⇒a", 1)] {
            XCTAssertEqual(builder.draw(row(text), colors: scheme).glyphs[0].glyph,
                           cache.glyph(for: 0x21D2, constraint: .symbol, room: room), text)
        }
    }

    /// Neither the cursor nor a selection's edge has a ligature over it.
    func testLigaturesBreakAtTheCursorAndTheSelection() throws {
        let (builder, _) = try builder("Hoefler Text")
        var row = row("ff")
        XCTAssertEqual(builder.draw(row, colors: scheme).glyphs.count, 1)
        row.cursor = 1
        XCTAssertEqual(builder.draw(row, colors: scheme).glyphs.count, 2)
        row.cursor = nil
        row.selection = 1...1
        XCTAssertEqual(builder.draw(row, colors: scheme).glyphs.count, 2)
    }

    /// A mark is where shaping puts it, not where its glyph would be alone.
    func testMarksArePlacedByShaping() throws {
        let (builder, cache) = try builder()
        let resolver = VTFontResolver(families: VTFontFamilies("Menlo"), points: 13, scale: 2)
        let row = row("W\u{308}\u{301}"), shaper = VTShaper(resolver: resolver)
        let run = try XCTUnwrap(shaper.runs(in: row.cells, selection: nil, cursor: nil).first)
        let shaped = shaper.shape(run), drawn = builder.draw(row, colors: scheme).glyphs
        XCTAssertEqual(shaped.count, drawn.count)
        XCTAssertTrue(shaped.contains { $0.offsetX != 0 || $0.offsetY != 0 }, "a mark that is moved")
        guard case .font(let face) = run.face else { return XCTFail("no font") }
        for (shaped, drawn) in zip(shaped, drawn) {
            let plain = try XCTUnwrap(cache.glyph(CGGlyph(shaped.glyph), face: face))
            XCTAssertEqual(drawn.glyph.offsetX, plain.offsetX + shaped.offsetX)
            XCTAssertEqual(drawn.glyph.offsetY, plain.offsetY + shaped.offsetY)
        }
    }

    // MARK: Cursor

    func testCursor() throws {
        let (builder, cache) = try builder()
        let row = row(redText + blueBack + "a水")
        var cursor = try XCTUnwrap(builder.cursor(.block, at: 0, in: row, colors: scheme))
        let block = try XCTUnwrap(cache.glyph(for: VTSpecialSprite.cursorRect))
        XCTAssertEqual(cursor.glyph, .init(column: 0, glyph: block, color: text, alpha: 255))
        XCTAssertEqual(cursor.text?.columns, 0...0)
        XCTAssertEqual(cursor.text?.color, screen)
        // On either cell of a wide character it covers both.
        for column in [1, 2] {
            cursor = try XCTUnwrap(builder.cursor(.block, at: column, in: row, colors: scheme))
            XCTAssertEqual(cursor.glyph.column, 1)
            XCTAssertEqual(cursor.glyph.glyph, cache.glyph(for: VTSpecialSprite.cursorRect, cells: 2))
            XCTAssertEqual(cursor.text?.columns, 1...2)
        }
        var colors = scheme
        colors.cursor = .cellForeground
        colors.cursorText = .cellBackground
        cursor = try XCTUnwrap(builder.cursor(.block, at: 0, in: row, colors: colors))
        XCTAssertEqual(cursor.glyph.color, red)
        XCTAssertEqual(cursor.text?.color, blue)
        XCTAssertNil(try XCTUnwrap(builder.cursor(.bar, at: 0, in: row, colors: scheme)).text)
        XCTAssertNil(builder.cursor(.bar, at: 10, in: row, colors: scheme))
    }

    func testCursorStyle() {
        func style(_ shape: Int, visible: Bool = true, blinking: Bool = false, focused: Bool = true,
                   on: Bool = true) -> VTCursorStyle? {
            VTCursorStyle(shape: shape, standard: .bar, isVisible: visible, isBlinking: blinking, isFocused: focused,
                          isBlinkOn: on)
        }
        XCTAssertEqual((0...6).map { style($0) }, [.bar, .block, .block, .underline, .underline, .bar, .bar])
        XCTAssertNil(style(1, visible: false))
        XCTAssertNil(style(1, visible: false, focused: false))
        XCTAssertNil(style(1, blinking: true, on: false))
        XCTAssertEqual(style(2, on: false), .block, "steady")
        XCTAssertEqual(style(1, blinking: true, focused: false, on: false), .hollowBlock)
    }

    // MARK: Composing

    /// Neither the selection, a hit nor the link shows on it, and a cut character leaves its background.
    func testComposedTextIsPlain() throws {
        let (builder, _) = try builder()
        var row = row(blueBack + "水火cdefgh")
        row.selection = 0...3
        row.hits = [.init(columns: 0..<10, isSelected: true)]
        row.link = 0...9
        XCTAssertEqual(row.compose("x", at: 1), 1..<2)
        let drawing = builder.draw(row, colors: scheme)
        XCTAssertEqual(drawing.backgrounds[1], .init(color: screen, alpha: 0))
        XCTAssertEqual(drawing.glyphs.filter { $0.column == 1 }.map(\.color), [text, text], "one line and the letter")
        row.selection = nil
        row.hits = []
        XCTAssertEqual(builder.draw(row, colors: scheme).backgrounds[0], .init(color: blue, alpha: 255))
    }

    func testComposedText() {
        func compose(_ text: String, at column: Int, over cells: String = "",
                     columns: Int = 6) -> ([String], Range<Int>?) {
            var row = row(cells, columns: columns)
            let range = row.compose(text, at: column)
            XCTAssertEqual(row.cells.count, columns)
            for (index, cell) in row.cells.enumerated() {
                XCTAssertEqual(cell.style.underline == .single, range?.contains(index) ?? false)
                XCTAssertEqual(cell.width == 2, index + 1 < columns && row.cells[index + 1].isWideTail)
            }
            return (row.cells.map(\.text), range)
        }
        XCTAssertTrue(compose("にh", at: 1, over: "abcdef") == (["a", "に", "", "h", "e", "f"], 1..<4))
        XCTAssertTrue(compose("にほ", at: 4) == (["", "", "に", "", "ほ", ""], 2..<6), "moved left")
        XCTAssertTrue(compose("にほんご", at: 0) == (["ほ", "", "ん", "", "ご", ""], 0..<6), "its end shows")
        XCTAssertTrue(compose("x", at: 1, over: "水火") == (["", "x", "火", "", "", ""], 1..<2), "no half beside it")
        XCTAssertTrue(compose("xy", at: 1, over: "水火") == (["", "x", "y", "", "", ""], 1..<3))
        XCTAssertTrue(compose("", at: 1).1 == nil)
        XCTAssertTrue(compose("に", at: 0, columns: 1).1 == nil, "no room")
        XCTAssertTrue(compose("か\u{3099}", at: 0) == (["か\u{3099}", "", "", "", "", ""], 0..<2))
    }
}
