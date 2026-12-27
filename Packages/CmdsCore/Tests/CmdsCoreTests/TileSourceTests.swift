import XCTest
@testable import CmdsCore

/// #1385: in "tile all" only the person's own filter text gives the keyboard to another workspace.
final class TileSourceTests: XCTestCase {
    private let all = ["w1", "w2", "w3", "w4"]

    func testTheShownWorkspaceStaysInItsPlaceWithoutARow() {
        // Its row went: renamed while filtered, or put into a collapsed group.
        XCTAssertEqual(TileSource.tiled(visible: ["w1", "w2", "w4"], all: all, shown: "w3"), all)
        XCTAssertEqual(TileSource.tiled(visible: ["w2", "w4"], all: all, shown: "w1"), ["w1", "w2", "w4"])
        XCTAssertEqual(TileSource.tiled(visible: ["w1"], all: all, shown: "w4"), ["w1", "w4"])
        // Every group collapsed, and one workspace taken out of its group: both, not only the new row.
        XCTAssertEqual(TileSource.tiled(visible: ["w4"], all: all, shown: "w2"), ["w2", "w4"])
        XCTAssertEqual(TileSource.tiled(visible: [], all: all, shown: "w2"), ["w2"])
        // Grouped by project the rows have their own order.
        XCTAssertEqual(TileSource.tiled(visible: ["w4", "w2", "w1"], all: all, shown: "w3"), ["w4", "w2", "w3", "w1"])
    }

    func testRowsAloneDecideOtherwise() {
        XCTAssertEqual(TileSource.tiled(visible: ["w3", "w1"], all: all, shown: "w1"), ["w3", "w1"])
        XCTAssertEqual(TileSource.tiled(visible: ["w1"], all: all, shown: nil), ["w1"])
        // Being closed: no longer a workspace.
        XCTAssertEqual(TileSource.tiled(visible: ["w1"], all: all, shown: "w9"), ["w1"])
    }

    func testOnlyThePersonsFilterTextMovesOn() {
        XCTAssertNil(TileSource.next(visible: ["w1", "w2"], shown: "w3", filtering: false))
        XCTAssertNil(TileSource.next(visible: ["w1"], shown: "w3", filtering: false))
        XCTAssertEqual(TileSource.next(visible: ["w1", "w2"], shown: "w3", filtering: true), "w1")
        XCTAssertEqual(TileSource.next(visible: ["w2"], shown: "w3", filtering: true), "w2")
        // Still a match, or nothing matches: stays.
        XCTAssertNil(TileSource.next(visible: ["w1", "w3"], shown: "w3", filtering: true))
        XCTAssertNil(TileSource.next(visible: [], shown: "w3", filtering: true))
    }

    /// `cmds focus` on a workspace the filter leaves out, with one row left: it alone, as when nothing is tiled.
    func testAWorkspaceSelectedWithoutARowDoesNotStartTiling() {
        XCTAssertEqual(TileSource.tiled(visible: ["w1"], all: all, shown: "w3", cameWithoutRow: true), ["w1"])
        XCTAssertEqual(TileSource.tiled(visible: [], all: all, shown: "w3", cameWithoutRow: true), [])
        // Several rows are tiled anyway: it must be among them.
        XCTAssertEqual(TileSource.tiled(visible: ["w1", "w4"], all: all, shown: "w3", cameWithoutRow: true), ["w1", "w3", "w4"])
        XCTAssertEqual(TileSource.tiled(visible: ["w3"], all: all, shown: "w3", cameWithoutRow: true), ["w3"])
    }

    func testClosingATileShowsOneThatWasOnScreen() {
        // The row-less w1 beside w4: w4, not w2 of a collapsed group.
        XCTAssertEqual(TileSource.afterClosing("w1", before: ["w1", "w4"], left: []), "w4")
        XCTAssertEqual(TileSource.afterClosing("w4", before: ["w1", "w4"], left: []), "w1")
        // Tiles left: the one now in its place, else the last.
        XCTAssertEqual(TileSource.afterClosing("w2", before: ["w1", "w2", "w3"], left: ["w1", "w3"]), "w3")
        XCTAssertEqual(TileSource.afterClosing("w3", before: ["w1", "w2", "w3"], left: ["w1", "w2"]), "w2")
        // Not a tile: the caller's own rule.
        XCTAssertNil(TileSource.afterClosing("w1", before: [], left: []))
    }
}
