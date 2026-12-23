@testable import CmdsCore
import XCTest

/// Which images of a screen are drawn, where and in what order; and the placeholders. After the tests of libghostty's
/// graphics_unicode.zig, terminal/render.zig and renderer/image.zig.
final class VTImageDrawingTests: XCTestCase {
    private var terminal = VTTerminal(rows: 5, columns: 10)

    override func setUp() {
        terminal = VTTerminal(rows: 5, columns: 10, scrollbackLimit: 100)
        terminal.resize(rows: 5, columns: 10, cellSize: (10, 20))
    }

    /// `~` is ESC, `#` the placeholder; `<n>` the mark for a number.
    private func feed(_ text: String) {
        var text = text.replacingOccurrences(of: "~", with: "\u{1B}").replacingOccurrences(of: "#", with: "\u{10EEEE}")
        while let open = text.firstIndex(of: "<"), let close = text[open...].firstIndex(of: ">") {
            let number = Int(text[text.index(after: open)..<close])!
            text.replaceSubrange(open...close, with: String(Unicode.Scalar(VTImagePlaceholder.marks[number])!))
        }
        terminal.feed(Array(text.utf8))
    }

    private func image(_ id: Int, _ width: Int, _ height: Int) {
        feed("~_Gs=\(width),v=\(height),i=\(id),q=2;" + Data(count: width * height * 4).base64EncodedString() + "~\\")
    }

    private func place(_ keys: String) { feed("~_Ga=p,q=2,\(keys)~\\") }

    /// Place and source of each image drawn, `x,y,width,height`.
    private var drawn: [[Float]] {
        terminal.screen.imageDrawings().map { [$0.place.x, $0.place.y, $0.place.z, $0.place.w, $0.source.x, $0.source.y, $0.source.z, $0.source.w] }
    }

    private var places: [[Float]] { drawn.map { Array($0[..<4]) } }

    private var placeholders: [VTImagePlaceholder] { VTImagePlaceholder.all(in: terminal.screen.grid[0].cells) }

    // MARK: Placements

    func testPlacements() {
        XCTAssertEqual(drawn, [])
        image(1, 25, 50)
        XCTAssertEqual(drawn, [])
        feed("~[2;3H")
        place("i=1,p=1,X=3,Y=4,x=5,y=6,w=7,h=8,C=1")
        XCTAssertEqual(drawn, [[23, 24, 7, 8, 5, 6, 7, 8]])
        place("i=1,p=1,c=4,r=2,C=1")
        XCTAssertEqual(drawn, [[20, 20, 40, 40, 0, 0, 25, 50]])
        // It goes with the text, and is drawn as long as a row of it is in the viewport.
        feed("~[5;1H\n\n")
        XCTAssertEqual(places, [[20, -20, 40, 40]])
        feed("\n")
        XCTAssertEqual(places, [])
        terminal.screen.scrollViewport(.top)
        XCTAssertEqual(places, [[20, 20, 40, 40]])
        // Nothing of the image is left to show.
        place("i=1,p=1,x=25,C=1")
        terminal.screen.scrollViewport(.active)
        XCTAssertEqual(places, [])
        // Without a cell's size nothing can be drawn.
        place("i=1,p=1,C=1")
        XCTAssertEqual(places.count, 1)
        terminal.resize(rows: 5, columns: 10, cellSize: (0, 0))
        XCTAssertEqual(places, [])
    }

    func testTheHistoryThatIsFull() {
        terminal.screen.scrollbackLimit = 1
        image(1, 10, 60)
        place("i=1,C=1")
        feed("~[5;1H\n\n")
        XCTAssertEqual(places, [[0, -40, 10, 60]])
        feed("\n")
        XCTAssertEqual(places, [])
    }

    func testOrder() {
        for id in 1...3 { image(id, id, 1) }
        place("i=3,z=1,C=1")
        place("i=2,z=1,C=1")
        place("i=1,z=2,C=1")
        place("i=2,z=-1,C=1")
        place("i=3,z=-1073741824,C=1")
        place("i=1,z=-1073741825,C=1")
        let drawings = terminal.screen.imageDrawings()
        XCTAssertEqual(drawings.map(\.image.width), [1, 3, 2, 2, 3, 1])
        XCTAssertEqual(drawings.map(\.layer), [.belowBackgrounds, .belowText, .belowText, .aboveText, .aboveText, .aboveText])
    }

    func testRelative() {
        image(1, 10, 20)
        feed("~[3;3H")
        place("i=1,p=1,C=1,z=5")
        place("i=1,p=2,P=1,Q=1,H=2,V=-1")
        place("i=1,p=3,P=1,Q=2,H=-3,V=-1,z=1")
        XCTAssertEqual(places, [[40, 20, 10, 20], [10, 0, 10, 20], [20, 40, 10, 20]])
        // The parent is out of sight, the child not.
        place("i=1,p=2,P=1,Q=1,V=3")
        feed("~[5;1H\n\n\n")
        // The third is left of the grid now.
        XCTAssertEqual(places, [[20, 40, 10, 20]])
        place("i=1,p=3,P=1,Q=2,H=-3,V=-1,c=2,r=1,z=1")
        XCTAssertEqual(places, [[20, 40, 10, 20], [-10, 20, 20, 20]])
        for keys in ["H=8", "V=3"] {
            place("i=1,p=3,P=1,Q=2,\(keys)")
            XCTAssertEqual(places.count, 1, keys)
        }
        // The parent is below what is shown.
        setUp()
        image(1, 10, 20)
        feed("~[5;1H\n\n")
        place("i=1,p=1,C=1")
        place("i=1,p=2,P=1,Q=1,V=-3")
        terminal.screen.scrollViewport(.top)
        XCTAssertEqual(places, [[0, 60, 10, 20]])
    }

    func testOrderOfOneImage() {
        image(1, 10, 20)
        place("i=1,C=1")
        feed("~[1;2H")
        place("i=1,p=2,C=1")
        feed("~[1;3H")
        place("i=1,p=1,C=1")
        XCTAssertEqual(places.map { $0[0] }, [20, 10, 0])
    }

    // MARK: Placeholders

    func testMarks() {
        XCTAssertEqual(VTImagePlaceholder.marks.count, 297)
        XCTAssertEqual(VTImagePlaceholder.marks, VTImagePlaceholder.marks.sorted())
        XCTAssertEqual([0, 30, 294, 296].map { VTImagePlaceholder.marks[$0] }, [0x305, 0x483, 0x1D242, 0x1D244])
    }

    func testRuns() {
        func run(_ columns: Range<Int>, _ image: UInt32, _ row: Int, _ column: Int, placement: UInt32 = 0) -> VTImagePlaceholder {
            .init(columns: columns, image: image, placement: placement, partRow: row, partColumn: column)
        }
        let cases: [(text: String, runs: [VTImagePlaceholder])] = [
            ("#<0><0>", [run(0..<1, 0, 0, 0)]),
            ("#<0><0>#<0><1>#<0><2>", [run(0..<3, 0, 0, 0)]),
            // What is left out goes on.
            ("#<1><4>##<1>#<1><7>", [run(0..<4, 0, 1, 4)]),
            ("###", [run(0..<3, 0, 0, 0)]),
            // Another row or column, a gap, other colours: a new one.
            ("#<0><0>#<1><1>", [run(0..<1, 0, 0, 0), run(1..<2, 0, 1, 1)]),
            ("#<0><0>#<0><2>", [run(0..<1, 0, 0, 0), run(1..<2, 0, 0, 2)]),
            ("#<2><3> #", [run(0..<1, 0, 2, 3), run(2..<3, 0, 0, 0)]),
            ("~[38;5;42m#~[38;5;43m#", [run(0..<1, 42, 0, 0), run(1..<2, 43, 0, 0)]),
            ("~[38;2;1;2;3m~[58;2;0;0;21m#<0><0>", [run(0..<1, 0x010203, 0, 0, placement: 21)]),
            ("~[58;5;21m#~[58;5;22m#", [run(0..<1, 0, 0, 0, placement: 21), run(1..<2, 0, 0, 0, placement: 22)]),
            // The upper bits of the id.
            ("~[38;5;42m#<0><0><2>##<0><2><2>", [run(0..<3, 42 | 2 << 24, 0, 0)]),
            ("~[38;5;42m#<0><0><2>#<0><1><3>", [run(0..<1, 42 | 2 << 24, 0, 0), run(1..<2, 42 | 3 << 24, 0, 1)]),
            ("~[38;5;42m#<0><0>#<0><1><0>", [run(0..<1, 42, 0, 0), run(1..<2, 42, 0, 1)]),
            ("~[38;5;42m#<0><0><256>", [run(0..<1, 42, 0, 0)]),
            // A mark that is no number.
            ("\u{10EEEE}\u{301}<3>", [run(0..<1, 0, 0, 3)]),
            ("ab", []),
        ]
        for (text, runs) in cases {
            setUp()
            feed(text)
            XCTAssertEqual(placeholders, runs, text)
        }
    }

    func testPlaceholdersShowTheirPart() {
        // 40 by 40 in 4 by 2 cells: as it is.
        image(1, 40, 40)
        place("i=1,U=1,c=4,r=2")
        XCTAssertEqual(drawn, [])
        feed("~[2;3H~[38;5;1m#<0><0>###~[3;3H#<1><0>#<1><1>")
        XCTAssertEqual(drawn, [[20, 20, 40, 20, 0, 0, 40, 20], [20, 40, 20, 20, 0, 20, 20, 20]])
        XCTAssertEqual(terminal.screen.imageDrawings().map(\.layer), [.belowText, .belowText])
        // Without a size it has the image's.
        place("i=1,p=9,U=1")
        feed("~[2J~[H~[58;5;9m#<1><3>")
        XCTAssertEqual(drawn, [[0, 0, 10, 20, 30, 20, 10, 20]])
        // Cells that show no placement there is, or a part past the end.
        feed("~[2J~[H~[58;5;8m#<0><0>~[2;1H~[59;38;5;7m#<0><0>~[3;1H~[38;5;1;58;5;9m#<2><0>")
        XCTAssertEqual(drawn, [])
    }

    func testPlaceholdersKeepTheShape() {
        // 20 by 20 in 4 by 2 cells of 40 by 40: twice as large. In 6 by 2: with a cell of nothing on both sides.
        image(1, 20, 20)
        place("i=1,p=1,U=1,c=6,r=2")
        feed("~[38;5;1m#<0><0>#####~[2;1H#<1><0>~[3;1H#<1><2>")
        XCTAssertEqual(drawn, [[10, 0, 40, 20, 0, 0, 20, 10], [0, 40, 10, 20, 5, 10, 5, 10]])
        // Higher than wide: above and below, also within a cell.
        place("i=1,p=1,U=1,c=1,r=1")
        feed("~[2J~[H#<0><0>")
        XCTAssertEqual(drawn, [[0, 5, 10, 10, 0, 0, 20, 20]])
        place("i=1,p=1,U=1,c=2,r=3")
        feed("~[2J~[H#<0><0>#~[2;1H#<1><0>#~[3;1H#<2><0>#")
        XCTAssertEqual(drawn, [[0, 20, 20, 20, 0, 0, 20, 20]])
    }

    func testRelativeToPlaceholders() {
        image(1, 20, 20)
        image(2, 10, 20)
        place("i=1,p=1,U=1,c=2,r=2")
        place("i=2,p=1,P=1,Q=1,H=1,V=1,z=5")
        // Nowhere without its parent's cells.
        XCTAssertEqual(drawn, [])
        // From the first row and the first column of them, each for itself.
        feed("~[2;5H~[38;5;1m#<0><0>~[3;4H#<1><0>")
        XCTAssertEqual(places.last, [40, 40, 10, 20])
        XCTAssertEqual(places.count, 3)
        // Also from cells that show nothing themselves; and gone with them.
        feed("~[1;1H#<9><0>")
        XCTAssertEqual(places.last, [10, 20, 10, 20])
        feed("~[1;1H ~[2;5H ")
        XCTAssertEqual(places.last, [40, 60, 10, 20])
        feed("~[3;4H ")
        XCTAssertEqual(places, [])
    }

    func testPlaceholdersBelowAHistory() {
        terminal.screen.scrollbackLimit = 1
        image(1, 10, 20)
        place("i=1,p=1,U=1,c=1,r=1")
        place("i=1,p=2,P=1,Q=1,H=1,z=5")
        feed("~[5;1H\n\n~[2;1H~[38;5;1m#<0><0>")
        XCTAssertEqual(places, [[0, 20, 10, 20], [10, 20, 10, 20]])
        terminal.screen.scrollViewport(.top)
        XCTAssertEqual(places, [[0, 40, 10, 20], [10, 40, 10, 20]])
    }

    func testPlaceholdersWithoutAPlacement() {
        // The first virtual one, not another.
        image(1, 40, 40)
        place("i=1,p=1,c=1,r=1,C=1")
        place("i=1,U=1,c=2,r=2")
        place("i=1,p=3,U=1,c=2,r=2")
        place("i=1,p=2,U=1,c=4,r=2")
        feed("~[3;1H~[38;5;1m#<1><1>")
        XCTAssertEqual(drawn.first, [0, 40, 10, 20, 10, 20, 10, 20])
    }

    func testPlaceholdersOfAnImageThatDoesNotFillItsCells() {
        image(1, 15, 20)
        place("i=1,U=1")
        feed("~[38;5;1m#<0><0>")
        XCTAssertEqual(drawn, [[2.5, 0, 7.5, 20, 0, 0, 7.5, 20]])
        image(2, 20, 30)
        place("i=2,U=1")
        feed("~[2J")
        image(2, 20, 30)
        place("i=2,U=1")
        feed("~[H~[38;5;2m#<0><0>#")
        XCTAssertEqual(drawn, [[0, 5, 20, 15, 0, 0, 20, 15]])
    }

    /// Each cell names another image: they are looked up without going through all placements each time.
    func testManyPlaceholders() {
        terminal = VTTerminal(rows: 60, columns: 200)
        terminal.resize(rows: 60, columns: 200, cellSize: (10, 20))
        image(1, 10, 20)
        place("i=1,U=1")
        let command = Array("\u{1B}_Ga=p,i=1,C=1,q=2\u{1B}\\".utf8)
        terminal.feed(Array(repeatElement(command, count: 10_000).joined()))
        feed((0..<12_000).map { "~[38;2;\($0 >> 8);\($0 & 255);7m#" }.joined())
        let start = ContinuousClock.now
        XCTAssertEqual(terminal.screen.imageDrawings().count, 10_000)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
    }
}
