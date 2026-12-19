@testable import CmdsCore
import XCTest

/// Mouse selection (#1047 stage 4 item 6), ported from libghostty's tests in `terminal/SelectionGesture.zig` with
/// their expected values. Points are written `pt(x, y)` as there (column, row).
final class VTSelectionGestureTests: XCTestCase {
    private typealias Point = VTSelection.Point

    private func pt(_ x: Int, _ y: Int) -> Point { Point(row: y, column: x) }

    private func terminal(_ text: String, columns: Int, rows: Int) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: 0)
        _ = terminal.feed(Array(text.replacingOccurrences(of: "\n", with: "\r\n").utf8))
        return terminal
    }

    // MARK: dragSelection

    /// `testDragSelection`: a 10x5 grid of 10 px cells with 5 px padding; x positions in fractional cells.
    private func drag(_ clickX: Double, _ clickY: Int, _ dragX: Double, _ dragY: Int, rect: Bool) -> VTSelection? {
        let screen = terminal("", columns: 10, rows: 5).screen
        let geometry = VTSelectionGesture.Geometry(columns: 10, cellWidth: 10, paddingLeft: 5)
        return VTSelectionGesture.dragSelection(
            click: pt(Int(clickX.rounded(.down)), clickY), drag: pt(Int(dragX.rounded(.down)), dragY),
            clickX: Int((clickX * 10).rounded(.down)) + 5, dragX: Int((dragX * 10).rounded(.down)) + 5,
            rectangle: rect, geometry: geometry, screen: screen)
    }

    private func assertDrag(_ clickX: Double, _ clickY: Int, _ dragX: Double, _ dragY: Int,
                            _ start: Point, _ end: Point, rect: Bool = false, line: UInt = #line) {
        XCTAssertEqual(drag(clickX, clickY, dragX, dragY, rect: rect),
                       VTSelection(start: start, end: end, rectangle: rect), line: line)
    }

    private func assertNoDrag(_ clickX: Double, _ clickY: Int, _ dragX: Double, _ dragY: Int, rect: Bool = false,
                              line: UInt = #line) {
        XCTAssertNil(drag(clickX, clickY, dragX, dragY, rect: rect), line: line)
    }

    func testDragSelectionLogic() {
        // Left to right.
        assertDrag(3.0, 3, 3.9, 3, pt(3, 3), pt(3, 3))
        assertDrag(3.0, 3, 5.9, 3, pt(3, 3), pt(5, 3))
        assertDrag(3.0, 3, 5.0, 3, pt(3, 3), pt(4, 3))
        assertDrag(3.9, 3, 5.9, 3, pt(4, 3), pt(5, 3))
        assertDrag(3.9, 3, 5.0, 3, pt(4, 3), pt(4, 3))
        assertNoDrag(3.0, 3, 3.1, 3)
        assertNoDrag(3.8, 3, 3.9, 3)
        assertNoDrag(3.9, 3, 4.0, 3)
        // Right to left.
        assertDrag(3.9, 3, 3.0, 3, pt(3, 3), pt(3, 3))
        assertDrag(5.9, 3, 3.0, 3, pt(5, 3), pt(3, 3))
        assertDrag(5.9, 3, 3.9, 3, pt(5, 3), pt(4, 3))
        assertDrag(5.0, 3, 3.0, 3, pt(4, 3), pt(3, 3))
        assertDrag(5.0, 3, 3.9, 3, pt(4, 3), pt(4, 3))
        assertNoDrag(3.1, 3, 3.0, 3)
        assertNoDrag(3.9, 3, 3.8, 3)
        assertNoDrag(4.0, 3, 3.9, 3)
        // Excluded cells wrap to the next or previous row.
        assertDrag(9.9, 2, 0.0, 4, pt(0, 3), pt(9, 3))
        assertDrag(0.0, 4, 9.9, 2, pt(9, 3), pt(0, 3))
    }

    func testRectangleDragSelectionLogic() {
        assertDrag(3.0, 2, 3.9, 4, pt(3, 2), pt(3, 4), rect: true)
        assertDrag(3.0, 2, 5.9, 4, pt(3, 2), pt(5, 4), rect: true)
        assertDrag(3.0, 2, 5.0, 4, pt(3, 2), pt(4, 4), rect: true)
        assertDrag(3.9, 2, 5.9, 4, pt(4, 2), pt(5, 4), rect: true)
        assertDrag(3.9, 2, 5.0, 4, pt(4, 2), pt(4, 4), rect: true)
        assertNoDrag(3.0, 2, 3.1, 4, rect: true)
        assertNoDrag(3.8, 2, 3.9, 4, rect: true)
        assertNoDrag(3.9, 2, 4.0, 4, rect: true)
        assertDrag(3.9, 2, 3.0, 4, pt(3, 2), pt(3, 4), rect: true)
        assertDrag(5.9, 2, 3.0, 4, pt(5, 2), pt(3, 4), rect: true)
        assertDrag(5.9, 2, 3.9, 4, pt(5, 2), pt(4, 4), rect: true)
        assertDrag(5.0, 2, 3.0, 4, pt(4, 2), pt(3, 4), rect: true)
        assertDrag(5.0, 2, 3.9, 4, pt(4, 2), pt(4, 4), rect: true)
        assertNoDrag(3.1, 2, 3.0, 4, rect: true)
        assertNoDrag(3.9, 2, 3.8, 4, rect: true)
        assertNoDrag(4.0, 2, 3.9, 4, rect: true)
        assertDrag(9.9, 2, 0.0, 4, pt(9, 2), pt(0, 4), rect: true)
        assertDrag(0.0, 4, 9.9, 2, pt(0, 4), pt(9, 2), rect: true)
    }

    // MARK: Press and drag

    private let spaceOnly: Set<Unicode.Scalar> = [" "]
    private let geometry = VTSelectionGesture.Geometry(columns: 5, cellWidth: 10, paddingLeft: 0)

    /// `testPress`: the position is the cell's coordinates, any repeat counts.
    private func press(_ gesture: inout VTSelectionGesture, _ screen: VTScreen, _ x: Int, _ y: Int,
                       time: TimeInterval? = 0) -> VTSelection? {
        gesture.press(screen, at: pt(x, y), time: time, x: Double(x), y: Double(y), maxDistance: 1,
                      repeatInterval: .greatestFiniteMagnitude, boundaries: spaceOnly)
    }

    func testPressReturnsStandardClickSelections() {
        let screen = terminal("alpha beta\none two", columns: 20, rows: 5).screen
        var gesture = VTSelectionGesture()
        XCTAssertNil(press(&gesture, screen, 1, 0))
        XCTAssertEqual(press(&gesture, screen, 1, 0), VTSelection(start: pt(0, 0), end: pt(4, 0)))
        XCTAssertEqual(press(&gesture, screen, 1, 0), VTSelection(start: pt(0, 0), end: pt(9, 0)))
    }

    func testRepeatCountsAndResets() {
        let screen = terminal("", columns: 5, rows: 5).screen
        var gesture = VTSelectionGesture()
        for _ in 0..<4 { _ = press(&gesture, screen, 1, 1) }
        XCTAssertEqual(gesture.clickCount, 3)
        // Too far away, no time, an earlier time, too late.
        _ = press(&gesture, screen, 3, 3)
        XCTAssertEqual(gesture.clickCount, 1)
        _ = press(&gesture, screen, 3, 3, time: nil)
        XCTAssertEqual(gesture.clickCount, 1)
        _ = press(&gesture, screen, 3, 3, time: 10)
        _ = press(&gesture, screen, 3, 3, time: 5)
        XCTAssertEqual(gesture.clickCount, 1)
        _ = gesture.press(screen, at: pt(3, 3), time: 7, x: 3, y: 3, maxDistance: 1, repeatInterval: 0.5,
                          boundaries: spaceOnly)
        XCTAssertEqual(gesture.clickCount, 1)
    }

    func testScreenSwitchResetsClickCount() {
        var terminal = terminal("", columns: 5, rows: 5)
        var gesture = VTSelectionGesture()
        _ = press(&gesture, terminal.screen, 1, 1)
        _ = terminal.feed(Array("\u{1B}[?1049h".utf8))
        _ = press(&gesture, terminal.screen, 1, 1)
        XCTAssertEqual(gesture.clickCount, 1)
        // A press on the other screen is no anchor for a drag.
        _ = terminal.feed(Array("\u{1B}[?1049l".utf8))
        XCTAssertTrue(gesture.drag(terminal.screen, at: pt(3, 1), x: 39, rectangle: false, geometry: geometry,
                                   boundaries: spaceOnly) == nil)
    }

    func testDragWithoutPressReturnsNil() {
        let screen = terminal("", columns: 5, rows: 5).screen
        var gesture = VTSelectionGesture()
        XCTAssertTrue(gesture.drag(screen, at: pt(3, 1), x: 39, rectangle: false, geometry: geometry,
                                   boundaries: spaceOnly) == nil)
    }

    func testDoubleClickDragSelectsByWord() {
        let screen = terminal("alpha beta gamma", columns: 20, rows: 5).screen
        let geometry = VTSelectionGesture.Geometry(columns: 20, cellWidth: 10, paddingLeft: 0)
        let expected = VTSelection(start: pt(0, 0), end: pt(9, 0))
        var forward = VTSelectionGesture()
        _ = press(&forward, screen, 1, 0)
        _ = press(&forward, screen, 1, 0)
        XCTAssertEqual(forward.drag(screen, at: pt(7, 0), x: 70, rectangle: false, geometry: geometry,
                                    boundaries: spaceOnly), .some(expected))
        var backward = VTSelectionGesture()
        _ = press(&backward, screen, 7, 0)
        _ = press(&backward, screen, 7, 0)
        XCTAssertEqual(backward.drag(screen, at: pt(1, 0), x: 10, rectangle: false, geometry: geometry,
                                     boundaries: spaceOnly), .some(expected))
        // On an empty cell: the nearest word.
        let short = terminal("alpha beta", columns: 20, rows: 5).screen
        var empty = VTSelectionGesture()
        _ = press(&empty, short, 1, 0)
        _ = press(&empty, short, 1, 0)
        XCTAssertEqual(empty.drag(short, at: pt(15, 0), x: 150, rectangle: false, geometry: geometry,
                                  boundaries: spaceOnly), .some(expected))
    }

    func testTripleClickDragSelectsByLine() {
        let screen = terminal("alpha beta\none two\nthree four", columns: 20, rows: 5).screen
        let geometry = VTSelectionGesture.Geometry(columns: 20, cellWidth: 10, paddingLeft: 0)
        let expected = VTSelection(start: pt(0, 0), end: pt(9, 2))
        var forward = VTSelectionGesture()
        for _ in 0..<3 { _ = press(&forward, screen, 1, 0) }
        XCTAssertEqual(forward.drag(screen, at: pt(2, 2), x: 20, rectangle: false, geometry: geometry,
                                    boundaries: spaceOnly), .some(expected))
        var backward = VTSelectionGesture()
        for _ in 0..<3 { _ = press(&backward, screen, 2, 2) }
        XCTAssertEqual(backward.drag(screen, at: pt(1, 0), x: 10, rectangle: false, geometry: geometry,
                                     boundaries: spaceOnly), .some(expected))
    }

    func testReleaseRecordsDrag() {
        let screen = terminal("", columns: 5, rows: 5).screen
        var gesture = VTSelectionGesture()
        _ = press(&gesture, screen, 1, 1)
        gesture.release(screen, at: pt(1, 1))
        XCTAssertFalse(gesture.dragged)
        XCTAssertEqual(gesture.clickCount, 1)
        gesture.release(screen, at: nil)
        XCTAssertTrue(gesture.dragged)
    }

    func testShiftClickExtendsAfterRepeatInterval() {
        let screen = terminal("", columns: 5, rows: 5).screen
        var gesture = VTSelectionGesture()
        XCTAssertFalse(gesture.extends(at: 10, repeatInterval: 0.5))
        _ = gesture.press(screen, at: pt(1, 1), time: 10, x: 1, y: 1, maxDistance: 1, repeatInterval: 0.5,
                          boundaries: spaceOnly)
        XCTAssertFalse(gesture.extends(at: 10.2, repeatInterval: 0.5))
        XCTAssertTrue(gesture.extends(at: 11, repeatInterval: 0.5))
    }

    /// The press's cell follows its text while output scrolls it into the history.
    func testDragFollowsTextScrolledIntoHistory() {
        var terminal = VTTerminal(rows: 3, columns: 10, scrollbackLimit: 100)
        _ = terminal.feed(Array("one\r\ntwo\r\nthree".utf8))
        let geometry = VTSelectionGesture.Geometry(columns: 10, cellWidth: 10, paddingLeft: 0)
        var gesture = VTSelectionGesture()
        _ = gesture.press(terminal.screen, at: pt(0, 1), time: 0, x: 0, y: 0, maxDistance: 1, repeatInterval: 0,
                          boundaries: spaceOnly)
        _ = terminal.feed(Array("\r\nfour".utf8))
        // "two" is now screen row 1 still (row 0 is history), the drag on "four" (row 3).
        let selection = gesture.drag(terminal.screen, at: pt(3, 3), x: 39, rectangle: false, geometry: geometry,
                                     boundaries: spaceOnly)
        XCTAssertEqual(selection, .some(VTSelection(start: pt(0, 1), end: pt(3, 3))))
    }
}
