import CoreText
import XCTest
@testable import CmdsCore

/// Cases of libghostty's `font/shaper/coretext.zig`, on fonts macOS has.
final class VTShaperTests: XCTestCase {
    private func shaper(_ family: String = "Menlo", points: Double = 12) throws -> (VTShaper, VTFontResolver) {
        guard let resolver = VTFontResolver(family: family, points: points, scale: 1) else {
            throw XCTSkip("\(family) is not installed")
        }
        return (VTShaper(resolver: resolver), resolver)
    }

    /// The first row of a screen after `text`.
    private func row(_ text: String, columns: Int = 30) -> [VTCell] {
        var terminal = VTTerminal(rows: 3, columns: columns)
        terminal.feed(Data(text.utf8))
        return terminal.screen.grid[0].cells
    }

    private func cells(_ texts: [String]) -> [VTCell] {
        texts.map { VTCell(text: $0, style: VTStyle(), width: 1, link: 0) }
    }

    private func scalars(_ values: UInt32...) -> String {
        String(String.UnicodeScalarView(values.compactMap(Unicode.Scalar.init)))
    }

    private func count(_ text: String, selection: ClosedRange<Int>? = nil, cursor: Int? = nil,
                       columns: Int = 10) throws -> Int {
        try shaper().0.runs(in: row(text, columns: columns), selection: selection, cursor: cursor).count
    }

    // MARK: Runs

    func testRuns() throws {
        XCTAssertEqual(try count("ABCD"), 1)
        XCTAssertEqual(try count("ABCD   EFG"), 1)
        XCTAssertEqual(try count("A😃D"), 3)
        for bad in ["fl", "fi", "st"] { XCTAssertEqual(try count(bad), 2, bad) }
        XCTAssertEqual(try count(""), 0)
        let (shaper, _) = try shaper()
        let runs = shaper.runs(in: row("A😃D"))
        XCTAssertEqual(runs.map(\.column), [0, 1, 3])
        XCTAssertEqual(runs.map(\.cells), [1, 2, 1])
    }

    func testErasedCellsWithABackgroundAreInTheRun() throws {
        let (shaper, _) = try shaper()
        // A, then the rest of the row erased in red.
        let runs = shaper.runs(in: row("A\u{1B}[41m\u{1B}[K", columns: 10))
        XCTAssertEqual(runs.map(\.cells), [10])
        XCTAssertEqual(shaper.shape(runs[0]).count, 10)
        XCTAssertEqual(shaper.runs(in: row("A\u{1B}[K", columns: 10)).map(\.cells), [1])
    }

    func testStyles() throws {
        XCTAssertEqual(try count(">="), 1)
        XCTAssertEqual(try count(">\u{1B}[1m="), 2, "bold")
        XCTAssertEqual(try count("\u{1B}[38;2;1;2;3m>\u{1B}[38;2;3;2;1m="), 2, "another colour")
        XCTAssertEqual(try count("\u{1B}[48;2;1;2;3m>\u{1B}[48;2;3;2;1m="), 1, "another background")
        XCTAssertEqual(try count("\u{1B}[48;2;1;2;3m>="), 1)
    }

    func testInvisibleTextIsInNoRun() throws {
        let (shaper, _) = try shaper()
        let runs = shaper.runs(in: row("ab\u{1B}[8mcd\u{1B}[0mef"))
        XCTAssertEqual(runs.map(\.column), [0, 4])
        XCTAssertEqual(runs.map(\.cells), [2, 2])
        XCTAssertEqual(try count("\u{1B}[8mabc"), 0)
    }

    func testSelectionBoundaries() throws {
        let text = "a1b2c3d4e5"
        XCTAssertEqual(try count(text, selection: 0...9), 1)
        XCTAssertEqual(try count(text, selection: 2...9), 2)
        XCTAssertEqual(try count(text, selection: 0...3), 2)
        XCTAssertEqual(try count(text, selection: 1...3), 3)
        XCTAssertEqual(try count(text, selection: 1...1), 3)
    }

    func testCursorBoundaries() throws {
        let text = "a1b2c3d4e5"
        XCTAssertEqual(try count(text), 1)
        XCTAssertEqual(try count(text, cursor: 0), 2)
        XCTAssertEqual(try count(text, cursor: 1), 3)
        XCTAssertEqual(try count(text, cursor: 9), 2)
        // An emoji and its skin tone stay together, on either of its cells.
        for cursor in [nil, 0, 1] { XCTAssertEqual(try count("👍🏼", cursor: cursor), 1) }
    }

    func testFacesOfRuns() throws {
        let (shaper, resolver) = try shaper()
        let runs = shaper.runs(in: row("a─b\u{1B}[1mc水"))
        XCTAssertEqual(runs.count, 5)
        XCTAssertEqual(runs[0].face, .font(0))
        XCTAssertEqual(runs[1].face, .sprite)
        XCTAssertEqual(shaper.shape(runs[1]), [VTShapedGlyph(cell: 0, glyph: 0x2500)])
        XCTAssertEqual(runs[3].face, .font(try XCTUnwrap(resolver.resolve(0x63, style: .bold)).faceIndex))
        XCTAssertEqual(runs[4].face, .font(try XCTUnwrap(resolver.resolve(0x6C34)).faceIndex))
    }

    // MARK: Shaping

    func testPlainText() throws {
        let (shaper, resolver) = try shaper()
        let runs = shaper.runs(in: row("A\u{1B}[5CB"))
        XCTAssertEqual(runs.count, 1)
        let glyphs = shaper.shape(runs[0])
        XCTAssertEqual(glyphs.map(\.cell), Array(0...6))
        XCTAssertTrue(glyphs.allSatisfy { $0.offsetX == 0 && $0.offsetY == 0 })
        XCTAssertEqual(glyphs.first?.glyph, resolver.resolve(0x41).map { UInt32($0.glyph) })
        XCTAssertEqual(glyphs.last?.glyph, resolver.resolve(0x42).map { UInt32($0.glyph) })
    }

    func testEmojiAndVariationSelectors() throws {
        let (shaper, resolver) = try shaper()
        for (text, emoji) in [("👍👍🏽", true), ("✌\u{FE0E}", false), ("✌\u{FE0F}", true), ("👨‍👩‍👧", true), ("🇯🇵", true)] {
            let runs = shaper.runs(in: row(text))
            XCTAssertEqual(runs.count, 1, text)
            let glyphs = shaper.shape(runs[0])
            XCTAssertEqual(glyphs.count, text.count, text)
            guard case .font(let face) = runs[0].face else { return XCTFail(text) }
            XCTAssertEqual(CTFontCopyPostScriptName(resolver.faces[face].font) as String == "AppleColorEmoji", emoji,
                           text)
        }
    }

    func testCombiningMarks() throws {
        let (shaper, _) = try shaper()
        let runs = shaper.runs(in: row("n\u{308}\u{308}a"))
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(shaper.shape(runs[0]).map(\.cell), [0, 0, 0, 1])
    }

    func testLigature() throws {
        let (shaper, resolver) = try shaper("Hoefler Text")
        let runs = shaper.runs(in: row("offx"))
        XCTAssertEqual(runs.count, 1)
        let glyphs = shaper.shape(runs[0])
        XCTAssertEqual(glyphs.map(\.cell), [0, 1, 3], "one glyph for ff, then the next cell in its place")
        XCTAssertNotEqual(glyphs[1].glyph, resolver.resolve(0x66).map { UInt32($0.glyph) })
        XCTAssertEqual(glyphs[2].offsetX, 0)
        // The cursor on the second f shows both.
        XCTAssertEqual(shaper.runs(in: row("offx"), cursor: 2).flatMap(shaper.shape).count, 4)
    }

    /// Core Text sets a character with a joiner Menlo or PT Mono lacks in another font, where these characters have
    /// other glyph numbers (letters of ASCII often have the same).
    func testAJoinerTheFaceLacksDoesNotChangeTheGlyphs() throws {
        for family in ["PT Mono", "Menlo", "Monaco"] {
            let (shaper, resolver) = try shaper(family)
            let runs = shaper.runs(in: cells(["é\u{200D}", "→\u{200D}", "g"]))
            XCTAssertEqual(runs.count, 1, family)
            let glyphs = shaper.shape(runs[0])
            for (cell, codepoint) in [(0, UInt32(0xE9)), (1, 0x2192), (2, 0x67)] {
                XCTAssertEqual(glyphs.first { $0.cell == cell }?.glyph,
                               resolver.resolve(codepoint).map { UInt32($0.glyph) }, family)
            }
        }
    }

    func testACharacterNoFontHasIsTheReplacement() throws {
        let (shaper, resolver) = try shaper()
        resolver.discover = { _, _, _ in [] }
        let runs = shaper.runs(in: cells(["a", "\u{10FFFD}", "b\u{0E33}"]))
        let drawn = runs.flatMap { run in shaper.shape(run).map { (run.column + $0.cell, $0.glyph) } }
        XCTAssertEqual(drawn.map(\.0), [0, 1, 2])
        let replacement = try XCTUnwrap(resolver.resolve(0xFFFD) ?? resolver.resolve(0x20))
        XCTAssertEqual(drawn[1].1, UInt32(replacement.glyph))
        XCTAssertEqual(drawn[2].1, UInt32(replacement.glyph), "nor one no font has all of")
    }

    /// Core Text gives these glyphs out of order.
    func testDevanagari() throws {
        let (shaper, _) = try shaper("Arial Unicode MS")
        let runs = shaper.runs(in: cells(["अ", "प", "\u{93E}", "र\u{94D}", "ट", "म\u{947}\u{902}", "ट"]))
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(shaper.shape(runs[0]).map(\.cell), [0, 1, 2, 4, 4, 5, 5, 6])
    }

    func testTaiTham() throws {
        let (shaper, resolver) = try shaper("Noto Sans Tai Tham")
        let vowel = shaper.runs(in: cells([scalars(0x1A2F, 0x1A70)]))
        XCTAssertEqual(vowel.count, 1)
        let glyphs = shaper.shape(vowel[0])
        XCTAssertEqual(glyphs.map(\.cell), [0, 0])
        XCTAssertGreaterThan(glyphs[0].offsetX, 0, "the letter goes after its vowel")
        XCTAssertEqual(glyphs[1].offsetX, 0)
        XCTAssertEqual(CTFontCopyFamilyName(resolver.faces[0].font) as String, "Noto Sans Tai Tham")
        // The second cell joins the first in a ligature; its vowel is below the line.
        let letters = shaper.runs(in: cells([scalars(0x1A49, 0x1A60), scalars(0x1A3F, 0x1A69)]))
        XCTAssertEqual(letters.count, 1)
        let joined = shaper.shape(letters[0])
        XCTAssertEqual(joined.map(\.cell), [0, 0, 0])
        XCTAssertEqual(joined.last?.offsetY, -3)
    }

    func testJavanese() throws {
        let (shaper, _) = try shaper("Noto Sans Javanese")
        let runs = shaper.runs(in: cells([scalars(0xA9A4, 0xA9C0), scalars(0xA9B2, 0xA9B8)]))
        XCTAssertEqual(runs.count, 1)
        let glyphs = shaper.shape(runs[0])
        XCTAssertEqual(glyphs.map(\.cell), [0, 0, 0])
        XCTAssertGreaterThan(try XCTUnwrap(glyphs.last).offsetX, 12)
    }

    func testChakmaVowelBeforeItsLetter() throws {
        let (shaper, _) = try shaper("Noto Sans Chakma")
        let runs = shaper.runs(in: cells([scalars(0x1111D), scalars(0x11116, 0x11133), scalars(0x11120, 0x1112C)]))
        XCTAssertEqual(runs.count, 1)
        let glyphs = shaper.shape(runs[0])
        XCTAssertEqual(glyphs.map(\.cell), [0, 0, 0, 0])
        XCTAssertLessThan(glyphs[1].offsetX, glyphs[2].offsetX)
    }

    func testBengaliVowelBeforeItsLetter() throws {
        let (shaper, _) = try shaper("Arial Unicode MS")
        let runs = shaper.runs(in: cells([scalars(0x9B0, 0x9BE), scalars(0x9B7, 0x9CD), scalars(0x99F, 0x9CD),
                                          scalars(0x9B0, 0x9C7)]))
        XCTAssertEqual(runs.count, 1)
        let glyphs = shaper.shape(runs[0])
        XCTAssertEqual(glyphs.map(\.cell), [Int](repeating: 0, count: 8))
        XCTAssertLessThan(glyphs[2].offsetX, glyphs[3].offsetX)
    }

    func testARunIsTheSameAnywhereInTheRowAndAfterManyOthers() throws {
        let (shaper, _) = try shaper()
        let first = shaper.shape(shaper.runs(in: row("hello"))[0])
        let moved = shaper.runs(in: row("水hello"))[1]
        XCTAssertEqual(moved.column, 2)
        XCTAssertEqual(shaper.shape(moved), first)
        for i in 0..<(VTShaper.cacheLimit * 2 + 10) { _ = shaper.shape(shaper.runs(in: row("\(i)"))[0]) }
        XCTAssertEqual(shaper.shape(moved), first)
    }
}
