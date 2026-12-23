@testable import CmdsCore
import XCTest

/// Kitty graphics commands carried out: sending, placing and removing images, and how those move with the text. After the tests of
/// libghostty's graphics_exec.zig, graphics_storage.zig and Terminal.zig.
final class VTImagePlacementTests: XCTestCase {
    private var terminal = VTTerminal(rows: 5, columns: 10)

    /// 5 rows of 10 cells, each 10 by 20 pixels.
    override func setUp() { make() }

    private func make(rows: Int = 5, columns: Int = 10, history: Int = 100) {
        terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: history)
        terminal.resize(rows: rows, columns: columns, cellSize: (10, 20))
    }

    /// Feeds text (`~` is ESC) and gives back what the program is told.
    @discardableResult
    private func feed(_ text: String) -> String {
        let events = terminal.feed(Array(text.replacingOccurrences(of: "~", with: "\u{1B}").utf8))
        return events.compactMap { event -> String? in
            guard case .reply(let bytes) = event else { return nil }
            return String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\u{1B}", with: "~")
        }.joined()
    }

    /// Carries out graphics commands; the answers without what is around them.
    @discardableResult
    private func send(_ commands: String...) -> String {
        commands.map { feed("~_G\($0)~\\") }.joined()
            .replacingOccurrences(of: "~_G", with: "").replacingOccurrences(of: "~\\", with: "")
    }

    /// Sends an image of this size with other keys, by default for the id 1 without an answer.
    @discardableResult
    private func image(_ width: Int, _ height: Int, _ keys: String = "i=1,q=2") -> String {
        send("s=\(width),v=\(height),\(keys);" + Data(count: width * height * 4).base64EncodedString())
    }

    private var store: VTImageStore { terminal.screen.images }
    private var ids: [UInt32] { store.images.keys.sorted() }

    /// The placements: image, placement (`*`: one without an id), and the row and column on the screen, `v` or `r` for the others.
    private var places: String { places(store, base: terminal.screen.removedRows + terminal.screen.historyRowCount) }

    private func places(_ store: VTImageStore, base: Int) -> String {
        store.placements.map { key, placement in
            let place = switch placement.place {
            case .cell(let row, let column): "\(row - base),\(column)"
            case .virtual: "v"
            case .relative(let parent, let rows, let columns): "r\(parent.image).\(parent.placement)+\(rows),\(columns)"
            }
            return "\(key.image).\(key.isInternal ? "*" : "\(key.placement)")@\(place)"
        }.sorted().joined(separator: " ")
    }

    private var cursor: [Int] { [terminal.screen.cursorRow, terminal.screen.cursorColumn] }

    // MARK: Sending

    func testQuery() {
        XCTAssertEqual(send("a=q,i=31,s=1,v=1,f=24;AAAA"), "i=31;OK")
        XCTAssertEqual(send("a=q,i=31,p=2,s=1,v=1,f=24;AA"), "i=31,p=2;EINVAL: invalid data")
        XCTAssertEqual(send("a=q,s=1,v=1,f=24;AAAA"), "")
        XCTAssertEqual(send("a=q,i=31,s=1,v=1,f=24,q=1;AAAA"), "")
        XCTAssertEqual(send("a=q,i=31,s=1,v=1,f=24,q=1;AA"), "i=31;EINVAL: invalid data")
        XCTAssertEqual(send("a=q,i=31,s=1,v=1,f=24,q=2;AA"), "")
        XCTAssertEqual(ids, [])
    }

    func testTransmit() {
        XCTAssertEqual(image(2, 3, "i=7"), "i=7;OK")
        XCTAssertEqual(store.images[7]?.image.height, 3)
        XCTAssertEqual(store.bytes, 24)
        XCTAssertEqual(places, "")
        XCTAssertEqual(image(1, 1, "i=7,I=8"), "i=7,I=8;EINVAL: image ID and number are mutually exclusive")
        XCTAssertEqual(store.bytes, 24)
        // The same id again: another image, and the old one's placements are gone, even when the new one is none.
        send("a=p,i=7,p=1")
        XCTAssertEqual(image(1, 1, "i=7"), "i=7;OK")
        XCTAssertEqual([store.bytes, store.placements.count], [4, 0])
        XCTAssertEqual(send("i=7,s=1,v=1;AA"), "i=7;EINVAL: invalid data")
        XCTAssertEqual(ids, [])
        XCTAssertEqual(store.bytes, 0)
    }

    func testNumbers() {
        XCTAssertEqual(image(1, 1, "i=1"), "i=1;OK")
        XCTAssertEqual(image(1, 1, "I=5"), "i=2,I=5;OK")
        XCTAssertEqual(image(2, 1, "I=5"), "i=3,I=5;OK")
        // The newest one with the number is meant.
        XCTAssertEqual(send("a=p,I=5"), "i=3,I=5;OK")
        XCTAssertEqual(send("a=p,I=6"), "I=6;ENOENT: image not found")
        XCTAssertEqual(send("a=d,d=N,I=5"), "")
        XCTAssertEqual(ids, [1, 2])
    }

    func testWithoutAName() {
        XCTAssertEqual(image(1, 1, "a=T"), "")
        XCTAssertEqual(ids, [.max / 2])
        XCTAssertEqual(places, "\(UInt32.max / 2).*@0,0")
        image(1, 1, "a=t")
        XCTAssertEqual(ids, [.max / 2, .max / 2 + 1])
        XCTAssertEqual(send("s=1,v=1;AA"), "")
    }

    func testInParts() {
        XCTAssertEqual(send("a=T,i=3,p=4,s=1,v=1,m=1,c=2,r=1;AAA="), "")
        XCTAssertEqual(ids, [])
        XCTAssertEqual(send("m=1;AA=="), "")
        XCTAssertEqual(send("m=0;AA=="), "i=3,p=4;OK")
        XCTAssertEqual(ids, [3])
        XCTAssertEqual(places, "3.4@0,0")
        XCTAssertNil(store.loading)
        // Quiet as it began, or from when a part says so.
        XCTAssertEqual(send("i=3,s=1,v=1,m=1,q=2;AAA=", "m=0;AA=="), "")
        XCTAssertEqual(send("i=3,s=1,v=1,m=1;AAA=", "m=1,q=1;", "m=0;AAA="), "")
        XCTAssertEqual(ids, [3])
        XCTAssertEqual(send("i=3,s=1,v=1,m=1;AAA=", "m=1;", "m=0;AA=="), "i=3;EINVAL: invalid data")
        XCTAssertNil(store.loading)
    }

    func testPartsThatStop() throws {
        // A command to delete ends it, and so does an image from elsewhere.
        send("i=3,s=1,v=1,m=1;AAA=", "a=d,d=i,i=99")
        XCTAssertNil(store.loading)
        send("i=3,s=1,v=1,m=1;AAA=")
        XCTAssertEqual(send("i=4,t=f,s=1,v=1;" + Data("/nowhere".utf8).base64EncodedString()), "i=4;EINVAL: invalid data")
        XCTAssertNil(store.loading)
        // Others may come between.
        send("i=3,s=1,v=1,m=1;AAA=")
        XCTAssertEqual(send("a=q,i=5,s=1,v=1,f=24;AAAA"), "i=5;OK")
        XCTAssertEqual(send("m=0;AAA="), "i=3;OK")
        // Too much data: what still comes of it is no image of its own.
        send("i=3,s=1,v=1,m=1;AAA=")
        let begun = try XCTUnwrap(store.loading)
        terminal.screen.images.loading = .init(loader: try VTImageLoader(.init(width: 1, height: 1), payload: [0, 0, 0], limit: 3),
                                               stored: begun.stored, purpose: .image(nil), response: begun.response, quiet: .no)
        XCTAssertEqual(send("m=1;AAA="), "i=3;EINVAL: invalid data")
        XCTAssertEqual(send("m=0;AAA="), "i=3;EINVAL: invalid data")
        XCTAssertNil(store.loading)
        XCTAssertEqual(ids, [])
    }

    func testSwitchedOff() {
        terminal.screen.images.limit = 0
        XCTAssertEqual(send("a=q,i=31,s=1,v=1,f=24;AAAA"), "")
        XCTAssertEqual(image(1, 1, "i=1"), "")
        XCTAssertEqual(ids, [])
    }

    // MARK: Room

    func testRoom() {
        terminal.screen.images.limit = 16
        XCTAssertEqual(image(5, 1, "i=1"), "i=1;ENOMEM: out of memory")
        for id in 1...4 { image(1, 1, "i=\(id),q=2" + (id == 3 ? ",N=1" : "")) }
        send("a=p,i=1,p=1", "a=p,i=2,p=1")
        // First what shows nowhere and is transient, then what shows nowhere, then the oldest.
        image(1, 1, "i=5,q=2")
        XCTAssertEqual(ids, [1, 2, 4, 5])
        image(1, 1, "i=6,q=2")
        XCTAssertEqual(ids, [1, 2, 5, 6])
        image(3, 1, "i=7,q=2")
        XCTAssertEqual(ids, [2, 7])
        XCTAssertEqual(places, "2.1@0,1")
        XCTAssertEqual(store.bytes, 16)
        // An image takes the room of the one with its id.
        image(3, 1, "i=7,q=2")
        XCTAssertEqual(ids, [2, 7])
        terminal.screen.images.limit = 12
        XCTAssertEqual(ids, [2])
        // One that shows stays before one that does not, transient or not.
        make()
        terminal.screen.images.limit = 8
        image(1, 1)
        image(1, 1, "i=2,N=1,q=2")
        send("a=p,i=2,p=1,q=2")
        image(1, 1, "i=3,q=2")
        XCTAssertEqual(ids, [2, 3])
        // One that has left the history does not show.
        make(history: 0)
        terminal.screen.images.limit = 8
        image(1, 1)
        send("a=p,i=1,C=1,q=2")
        feed("~[5;1H\n")
        image(1, 1, "i=2,q=2")
        image(1, 1, "i=3,q=2")
        XCTAssertEqual(ids, [2, 3])
        // Nor for a frame.
        make(history: 0)
        terminal.screen.images.limit = 12
        image(1, 1)
        send("a=p,i=1,C=1,q=2")
        feed("~[5;1H\n")
        image(1, 1, "i=2,q=2")
        image(1, 1, "i=3,q=2")
        send("a=f,i=3,s=1,v=1,q=2;AAAAAA==")
        XCTAssertEqual(ids, [2, 3])
    }

    func testTooManyPlacements() {
        image(1, 1)
        send("a=p,i=1,p=1,C=1,q=2")
        feed("~[2;1H")
        let command = Array("\u{1B}_Ga=p,i=1,C=1,q=2\u{1B}\\".utf8)
        terminal.feed(Array(repeatElement(command, count: VTImageStore.maxPlacements).joined()))
        XCTAssertEqual(store.placements.count, VTImageStore.maxPlacements * 3 / 4 + 1)
        XCTAssertNil(store.placements[.init(image: 1, placement: 1)])
        XCTAssertEqual(store.images[1]?.uses, store.placements.count)
    }

    // MARK: Placing

    func testPlace() {
        image(20, 30)
        feed("ab")
        XCTAssertEqual(send("a=p,i=1,p=2"), "i=1,p=2;OK")
        XCTAssertEqual(send("a=p"), "")
        XCTAssertEqual(send("a=p,i=9"), "i=9;ENOENT: image not found")
        XCTAssertEqual(places, "1.2@0,2")
        // The same placement again moves it; without an id there are more and more.
        send("a=p,i=1,p=2,C=1", "a=p,i=1,C=1", "a=p,i=1,C=1")
        XCTAssertEqual(places, "1.*@1,4 1.*@1,4 1.2@1,4")
        XCTAssertEqual(store.images[1]?.uses, 3)
    }

    func testTheKeysOfAPlacement() {
        image(10, 20)
        send("a=p,i=1,p=3,x=1,y=2,w=3,h=4,X=5,Y=6,c=7,r=8,z=-9,C=1")
        XCTAssertEqual(store.placements[.init(image: 1, placement: 3)], .init(
            place: .cell(row: 0, column: 0), offsetX: 5, offsetY: 6, sourceX: 1, sourceY: 2, sourceWidth: 3, sourceHeight: 4,
            columns: 7, rows: 8, z: -9))
    }

    func testSizes() {
        let image = VTImage(width: 100, height: 40, pixels: [])
        func size(_ placement: VTImageStore.Placement) -> [Int] {
            let size = placement.size(image, (10, 20)), cells = placement.cells(image, (10, 20))
            return [size.width, size.height, cells.columns, cells.rows]
        }
        XCTAssertEqual(size(.init(place: .virtual)), [100, 40, 10, 2])
        XCTAssertEqual(size(.init(place: .virtual, offsetX: 1, offsetY: 1)), [100, 40, 11, 3])
        // An offset ends in the first cell.
        XCTAssertEqual(size(.init(place: .virtual, offsetX: 99, offsetY: 99, columns: 5, rows: 5)), [41, 81, 5, 5])
        XCTAssertEqual(size(.init(place: .virtual, columns: 5)), [50, 20, 5, 1])
        XCTAssertEqual(size(.init(place: .virtual, columns: 6)), [60, 24, 6, 2])
        XCTAssertEqual(size(.init(place: .virtual, rows: 1)), [50, 20, 5, 1])
        XCTAssertEqual(size(.init(place: .virtual, sourceX: 90, sourceY: 10, sourceWidth: 50, sourceHeight: 20)), [10, 20, 1, 1])
        XCTAssertEqual(size(.init(place: .virtual, sourceX: 200)), [0, 40, 0, 2])
        XCTAssertEqual(size(.init(place: .virtual, sourceX: 200, columns: 3)), [30, 0, 3, 0])
        XCTAssertTrue(VTImageStore.Placement(place: .virtual).cells(image, (0, 0)) == (0, 0))
        XCTAssertTrue(VTImageStore.Placement(place: .virtual, columns: 2, rows: 3).cells(image, (0, 0)) == (3, 2))
        // As large as a program can ask for.
        let most = Int(UInt32.max)
        XCTAssertEqual(size(.init(place: .virtual, columns: most, rows: most))[2...], [most, most])
        XCTAssertGreaterThan(size(.init(place: .virtual, columns: most))[3], 0)
    }

    func testTheCursorMovesPastIt() {
        image(25, 50)
        send("a=p,i=1")
        XCTAssertEqual(cursor, [2, 3])
        // Up to the end of the line: on to the next.
        feed("~[1;8H")
        send("a=p,i=1")
        XCTAssertEqual(cursor, [3, 0])
        // At the bottom the screen scrolls, and the image with it.
        make()
        image(25, 50)
        feed("~[4;1H")
        send("a=p,i=1,p=1")
        XCTAssertEqual(cursor, [4, 3])
        XCTAssertEqual(places, "1.1@2,0")
        XCTAssertEqual(terminal.screen.scrollback.count, 1)
        // A tall one goes up past the top of the screen.
        make()
        image(1, 1)
        send("a=p,i=1,p=1,c=10,r=8", "a=p,i=1,p=2,C=1")
        XCTAssertEqual(places, "1.1@-4,0 1.2@4,0")
        make()
        image(25, 50)
        feed("~[4;1H")
        send("a=p,i=1,p=1")
        // Not with C=1, nor for placements without a cell; and not for ever.
        send("a=p,i=1,C=1", "a=p,i=1,U=1", "a=p,i=1,P=1,Q=1")
        XCTAssertEqual(cursor, [4, 3])
        send("a=p,i=1,c=1,r=4294967295")
        XCTAssertEqual(terminal.screen.scrollback.count, 6)
        // Text before it ends its wait at the edge.
        feed("~[1;1H0123456789")
        XCTAssertTrue(terminal.screen.pendingWrap)
        send("a=p,i=1,r=1,c=1")
        XCTAssertFalse(terminal.screen.pendingWrap)
        XCTAssertEqual(cursor, [1, 0])
    }

    func testRelative() {
        image(10, 20)
        XCTAssertEqual(send("a=p,i=1,p=2,P=9"), "i=1,p=2;ENOPARENT: parent image not found")
        XCTAssertEqual(send("a=p,i=1,p=2,P=1"), "i=1,p=2;ENOPARENT: parent placement not found")
        send("a=p,i=1,p=1,C=1,q=2")
        XCTAssertEqual(send("a=p,i=1,p=2,P=1,Q=7"), "i=1,p=2;ENOPARENT: parent placement not found")
        XCTAssertEqual(send("a=p,i=1,p=1,P=1,Q=1"), "i=1,p=1;EINVAL: placement cannot be its own parent")
        XCTAssertEqual(send("a=p,i=1,p=2,P=1,U=1"), "i=1,p=2;EINVAL: virtual placement cannot refer to a parent")
        XCTAssertEqual(send("a=p,i=1,p=2,P=1,H=3,V=-1"), "i=1,p=2;OK")
        XCTAssertEqual(places, "1.1@0,0 1.2@r1.1+-1,3")
        XCTAssertEqual(send("a=p,i=1,p=1,P=1,Q=2"), "i=1,p=1;ECYCLE: parent chain creates a cycle")
        for id in 3...9 { XCTAssertEqual(send("a=p,i=1,p=\(id),P=1,Q=\(id - 1),H=1,V=2"), "i=1,p=\(id);OK") }
        XCTAssertEqual(send("a=p,i=1,p=10,P=1,Q=9"), "i=1,p=10;ETOODEEP: parent chain too deep")
        let last = store.placements[.init(image: 1, placement: 9)]!
        let root = store.root(of: last)
        XCTAssertEqual(root?.key, .init(image: 1, placement: 1))
        XCTAssertEqual([root?.rows, root?.columns], [13, 10])
        // They go with it.
        send("a=d,d=i,i=1,p=1")
        XCTAssertEqual(places, "")
        XCTAssertEqual(store.images[1]?.uses, 0)
    }

    func testParents() {
        // Of several the lowest id is meant, and those without one only when there is no other.
        image(10, 20)
        image(10, 20, "i=2,q=2")
        send("a=p,i=1,C=1", "a=p,i=1,p=7,C=1", "a=p,i=1,p=3,C=1", "a=p,i=2,p=1,P=1")
        XCTAssertEqual(places, "1.*@0,0 1.3@0,0 1.7@0,0 2.1@r1.3+0,0")
        // Another image with the id: what was placed relative to the old one goes, with its image.
        image(10, 20)
        XCTAssertEqual(ids, [1])
        // One that has left the history is none.
        make(history: 0)
        image(10, 20)
        send("a=p,i=1,p=1,C=1,q=2")
        feed("~[5;1H\n")
        XCTAssertEqual(send("a=p,i=1,p=2,P=1,Q=1"), "i=1,p=2;ENOPARENT: parent placement not found")
    }

    func testAChainMadeLongerLater() {
        image(10, 20)
        send("a=p,i=1,p=100,C=1,q=2", "a=p,i=1,p=1,C=1,q=2")
        for id in 2...9 { send("a=p,i=1,p=\(id),P=1,Q=\(id - 1),q=2") }
        send("a=p,i=1,p=1,P=1,Q=100,q=2")
        XCTAssertNil(store.root(of: store.placements[.init(image: 1, placement: 9)]!))
        XCTAssertNotNil(store.root(of: store.placements[.init(image: 1, placement: 8)]!))
    }

    // MARK: Removing

    /// Image 1 on the cells (0,0) to (1,1), z 1; 2 on (1,1) to (2,2), z 2; 3 virtual; 4 nowhere.
    private func several() {
        make()
        for id in 1...4 { image(20, 40, "i=\(id),q=2") }
        send("a=p,i=1,p=1,z=1,C=1,q=2")
        feed("~[2;2H")
        send("a=p,i=2,p=1,z=2,C=1,q=2", "a=p,i=3,p=1,z=1,U=1,q=2")
    }

    func testDelete() {
        let cases: [(command: String, left: String, images: [UInt32])] = [
            ("d=a", "3.1@v", [3, 4]), ("d=i,i=1", "2.1@1,1 3.1@v", [2, 3, 4]), ("d=i,i=1,p=1", "2.1@1,1 3.1@v", [2, 3, 4]),
            ("d=i,i=1,p=9", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]), ("d=i,i=4", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3]),
            ("d=i,i=4,p=1", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]),
            ("d=c", "3.1@v", [3, 4]), ("d=p,x=1,y=1", "2.1@1,1 3.1@v", [2, 3, 4]), ("d=p,x=3,y=3", "1.1@0,0 3.1@v", [1, 3, 4]),
            ("d=p,x=1,y=3", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]), ("d=p,x=0,y=1", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]),
            ("d=p,x=1", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]),
            ("d=q,x=2,y=2,z=2", "1.1@0,0 3.1@v", [1, 3, 4]), ("d=q,x=2,y=2,z=3", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]),
            ("d=x,x=1", "2.1@1,1 3.1@v", [2, 3, 4]), ("d=x,x=2", "3.1@v", [3, 4]), ("d=x", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]),
            ("d=y,y=3", "1.1@0,0 3.1@v", [1, 3, 4]), ("d=y", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]),
            ("d=y,y=4294967295", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]),
            ("d=z,z=1", "2.1@1,1 3.1@v", [2, 3, 4]), ("d=r,x=2,y=4", "1.1@0,0", [1]), ("d=r,x=4,y=2", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]),
            ("d=r,x=1", "1.1@0,0 2.1@1,1 3.1@v", [1, 2, 3, 4]), ("d=f,i=1", "2.1@1,1 3.1@v", [2, 3, 4]),
        ]
        for (command, left, images) in cases {
            several()
            XCTAssertEqual(send("a=d,\(command)"), "")
            // An image without more frames is not touched by d=f.
            XCTAssertEqual(places, command.hasPrefix("d=f") ? "1.1@0,0 2.1@1,1 3.1@v" : left, command)
            XCTAssertEqual(ids, [1, 2, 3, 4], command)
            several()
            send("a=d," + command.prefix(2) + command.dropFirst(2).prefix(1).uppercased() + command.dropFirst(3))
            XCTAssertEqual(places, left, command)
            XCTAssertEqual(ids, images, "upper case \(command)")
            XCTAssertEqual(store.bytes, images.count * 3200)
        }
    }

    func testDeleteWithAHistory() {
        for command in ["d=p,x=2,y=2", "d=y,y=2", "d=c"] {
            several()
            feed("~[5;1H\n~[2;2H")
            send("a=d,\(command)")
            XCTAssertEqual(places, "1.1@-1,0 3.1@v", command)
        }
        // Without an id or a number there is nothing to delete.
        for command in ["d=F", "d=N"] {
            several()
            send("a=d,\(command)")
            XCTAssertEqual(ids, [1, 2, 3, 4], command)
        }
    }

    func testDeletingWhatOthersDependOn() {
        image(10, 20)
        image(10, 20, "i=2,q=2")
        send("a=p,i=1,p=1,q=2", "a=p,i=2,p=1,P=1,q=2", "a=d,d=R,x=1,y=1")
        XCTAssertEqual(ids, [])
        image(10, 20)
        image(10, 20, "i=2,q=2")
        send("a=p,i=1,p=1,q=2", "a=p,i=2,p=1,P=1,q=2", "a=d,d=I,i=1")
        XCTAssertEqual(ids, [])
        XCTAssertEqual(store.bytes, 0)
    }

    func testClearing() {
        several()
        feed("~[2J")
        XCTAssertEqual(places, "3.1@v")
        XCTAssertEqual(ids, [3])
        // What is only in the history stays; what still reaches the screen goes.
        several()
        feed("~[5;1H\n\n")
        XCTAssertEqual(places, "1.1@-2,0 2.1@-1,1 3.1@v")
        feed("~[2J")
        XCTAssertEqual(places, "1.1@-2,0 3.1@v")
        feed("~[3J")
        XCTAssertEqual(places, "3.1@v")
        // ED 22 moves the rows with text into the history, and what stays on the screen goes.
        several()
        feed("~[22J")
        XCTAssertEqual(places, "3.1@v")
        several()
        feed("~[3;1Hx~[22J")
        XCTAssertEqual(places, "1.1@-3,0 2.1@-2,1 3.1@v")
        // The history erased: also what begins in it and ends on the screen.
        several()
        feed("~[5;1H\n\n~[3J")
        XCTAssertEqual(places, "3.1@v")
        several()
        terminal.screen.images.limit = 5000
        feed("~c")
        XCTAssertEqual(ids, [])
        XCTAssertEqual([store.limit, terminal.screen.inactive.images.limit], [5000, 5000])
        image(20, 40)
        send("a=p,i=1")
        XCTAssertEqual(cursor, [1, 2])
    }

    // MARK: Moving with the text

    func testIntoTheHistory() {
        make(history: 3)
        image(20, 40)
        send("a=p,i=1,p=1,C=1,q=2")
        feed("~[5;1H\n\n\n\n")
        // Its first row has left the history, its second not yet.
        XCTAssertEqual(places, "1.1@-4,0")
        send("a=d,d=i,i=9")
        XCTAssertEqual(places, "1.1@-4,0")
        feed("\n")
        send("a=d,d=i,i=9")
        XCTAssertEqual(places, "")
        XCTAssertEqual(ids, [1])
    }

    func testMany() {
        make(history: 0)
        image(10, 20)
        for _ in 0..<1000 { send("a=p,i=1,q=2") ; feed("\r\n") }
        XCTAssertLessThan(store.placements.count, 100)
        XCTAssertEqual(store.images[1]?.uses, store.placements.count)
    }

    func testScrollingARegion() {
        // Rows 2 to 4 scroll. In it an image of two rows, another half above it.
        func start(_ history: Int = 100, region: String = "~[2;4r") {
            make(history: history)
            image(20, 40)
            image(20, 40, "i=2,q=2")
            feed(region + "~[3;1H")
            send("a=p,i=1,p=1,C=1,q=2")
            feed("~[1;5H")
            send("a=p,i=2,p=1,C=1,q=2")
        }
        func source(_ id: UInt32 = 1) -> [Int] {
            let placement = store.placements[.init(image: id, placement: 1)]
            return [placement?.sourceY ?? -1, placement?.sourceHeight ?? -1]
        }
        start()
        feed("~[S")
        XCTAssertEqual(places, "1.1@1,0 2.1@0,4")
        XCTAssertEqual(source(), [0, 0])
        // Past the edge it loses its first row, then it is gone; its image stays.
        feed("~[S")
        XCTAssertEqual(places, "1.1@1,0 2.1@0,4")
        XCTAssertEqual(source(), [20, 20])
        feed("~[S")
        XCTAssertEqual(places, "2.1@0,4")
        XCTAssertEqual(ids, [1, 2])
        start()
        feed("~[T")
        XCTAssertEqual(places, "1.1@3,0 2.1@0,4")
        XCTAssertEqual(source(), [0, 20])
        feed("~[T")
        XCTAssertEqual(places, "2.1@0,4")
        // A line feed and RI do the same, lines inserted and deleted nothing.
        start()
        feed("~[4;1H\n")
        XCTAssertEqual(places, "1.1@1,0 2.1@0,4")
        feed("~[2;1H~M")
        XCTAssertEqual(places, "1.1@2,0 2.1@0,4")
        feed("~[2;1H~[L~[M~[M")
        XCTAssertEqual(places, "1.1@2,0 2.1@0,4")
        // A region at the top of the screen feeds the history: what is below stays where it is, with or without a history.
        for history in [0, 100] {
            start(history, region: "~[1;4r")
            feed("~[4;1H\n")
            XCTAssertEqual(places, "1.1@1,0 2.1@0,4")
            XCTAssertEqual(source(2), [20, 20])
            start(history, region: "~[1;2r")
            feed("~[2;1H\n")
            XCTAssertEqual(places, "1.1@2,0 2.1@0,4")
        }
        // With left and right margins only what is between them.
        start(region: "~[?69h~[1;4s~[2;5r")
        feed("~[S")
        XCTAssertEqual(places, "1.1@1,0 2.1@0,4")
        start(region: "~[?69h~[2;4s~[2;5r")
        feed("~[S")
        XCTAssertEqual(places, "1.1@2,0 2.1@0,4")
        start(region: "~[?69h~[1;2s~[2;5r")
        feed("~[3;2H")
        send("a=p,i=1,p=1,C=1,q=2")
        feed("~[S")
        XCTAssertEqual(places, "1.1@2,1 2.1@0,4")
        // The alternate screen has no history for the rows.
        make()
        feed("~[?1049h~[1;4r~[3;1H")
        image(20, 40)
        send("a=p,i=1,p=1,C=1,q=2")
        feed("~[S")
        XCTAssertEqual(places, "1.1@1,0")
        // What is in the history stays there.
        make()
        image(10, 20)
        send("a=p,i=1,p=1,C=1,q=2")
        feed("~[5;1H\n\n~[1;4r~[4;1H\n")
        XCTAssertEqual(places, "1.1@-3,0")
    }

    func testCuttingAScaledImage() {
        let image = VTImage(width: 10, height: 100, pixels: []), cell = (width: 10, height: 20)
        let placement = VTImageStore.Placement(place: .virtual, sourceY: 10, sourceHeight: 80, columns: 1, rows: 4)
        let top = placement.withoutTop(1, of: 4, image, cell), bottom = placement.withoutBottom(1, of: 4, image, cell)
        XCTAssertEqual([top?.sourceY, top?.sourceHeight, top?.rows], [30, 60, 3])
        XCTAssertEqual([bottom?.sourceY, bottom?.sourceHeight, bottom?.rows], [10, 60, 3])
        XCTAssertNil(placement.withoutTop(4, of: 4, image, cell))
        XCTAssertNil(placement.withoutBottom(4, of: 4, image, cell))
        // In its own size it loses a cell's height each, and begins where it did.
        let own = VTImageStore.Placement(place: .virtual, offsetY: 5)
        XCTAssertEqual(own.withoutBottom(1, of: 6, image, cell)?.sourceHeight, 95)
        XCTAssertEqual(own.withoutTop(1, of: 6, image, cell)?.sourceY, 20)
        XCTAssertNil(own.withoutTop(5, of: 6, image, cell))
        // With only a number of columns it shows larger than it is: 20 by 200 here, two pixels for one.
        let wide = VTImageStore.Placement(place: .virtual, columns: 2)
        XCTAssertEqual(wide.withoutTop(1, of: 10, image, cell)?.sourceY, 10)
        XCTAssertEqual(wide.withoutBottom(1, of: 10, image, cell)?.sourceHeight, 90)
    }

    func testTheOtherScreen() {
        image(10, 20)
        send("a=p,i=1,p=1,C=1,q=2")
        feed("~[5;1H\n~[?1049h")
        XCTAssertEqual(ids, [])
        XCTAssertEqual(places(terminal.screen.inactive.images, base: 0), "1.1@0,0")
        image(10, 20, "i=5,q=2")
        send("a=p,i=5,p=1,q=2")
        // The alternate screen scrolls without a history.
        feed("~[5;1H\n\n")
        XCTAssertEqual(places, "5.1@2,0")
        feed("\n\n\n")
        XCTAssertEqual(places, "5.1@-1,0")
        // A smaller history takes its rows from the primary screen.
        terminal.screen.scrollbackLimit = 0
        feed("~[?1049l")
        XCTAssertEqual(places, "1.1@-1,0")
        feed("~[?1049h")
        XCTAssertEqual(ids, [])
        make(history: 0)
        image(10, 20)
        feed("~[5;1H\n\n")
        send("a=p,i=1,p=1,C=1,q=2")
        feed("~[?1049h~[?1049l")
        XCTAssertEqual(places, "1.1@4,0")
    }

    func testResizing() {
        // An image at text that is wrapped goes with it.
        feed("0123456789\r\nabcdefghi\u{8}")
        image(10, 20)
        send("a=p,i=1,p=1,C=1,q=2")
        XCTAssertEqual(places, "1.1@1,8")
        terminal.resize(rows: 5, columns: 6)
        XCTAssertEqual(places, "1.1@3,2")
        terminal.resize(rows: 2, columns: 6)
        XCTAssertEqual(places, "1.1@1,2")
        terminal.resize(rows: 5, columns: 10)
        XCTAssertEqual(places, "1.1@1,8")
        // With the selection and the viewport, and the alternate screen's own.
        make()
        feed("1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7")
        image(10, 20)
        send("a=p,i=1,p=1,C=1,q=2")
        terminal.screen.selection = VTSelection(start: .init(row: 5, column: 0), end: .init(row: 6, column: 0), rectangle: false)
        terminal.screen.scrollViewport(.top)
        terminal.resize(rows: 5, columns: 8)
        XCTAssertEqual(places, "1.1@4,1")
        XCTAssertEqual(terminal.screen.selection?.start.row, 5)
        XCTAssertEqual(terminal.screen.viewportTop, 0)
        feed("~[?1049h~[1;8H")
        image(10, 20, "i=2,q=2")
        send("a=p,i=2,p=1,C=1,q=2")
        terminal.screen.selection = VTSelection(start: .init(row: 1, column: 0), end: .init(row: 2, column: 0), rectangle: false)
        terminal.resize(rows: 5, columns: 6)
        XCTAssertEqual(places, "2.1@0,5")
        XCTAssertEqual(terminal.screen.selection?.start.row, 1)
        feed("~[?1049l")
        XCTAssertEqual(places, "1.1@4,1")
        XCTAssertEqual(terminal.screen.viewportTop, 0)
    }

    func testResizingWithAHistoryThatIsFull() {
        make(history: 2)
        feed("1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8\r\n9")
        image(10, 20)
        send("a=p,i=1,p=1,C=1,q=2")
        terminal.resize(rows: 5, columns: 8)
        XCTAssertEqual(places, "1.1@4,1")
    }

    /// Whatever happens to the screen, the numbers stay right and the images fit.
    func testRandomCommands() {
        var generator = SplitMix64(seed: 1047)
        func n(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &generator) }
        for round in 0..<30 {
            make(history: [0, 3, 100][round % 3])
            terminal.screen.images.limit = 40_000
            for _ in 0..<150 {
                switch n(0...13) {
                case 0, 1: image(n(1...60), n(1...90), "i=\(n(1...5)),q=2,N=\(n(0...1))")
                case 2, 3, 4: send("a=p,i=\(n(1...5)),p=\(n(0...3)),c=\(n(0...4)),r=\(n(0...4)),X=\(n(0...12)),Y=\(n(0...25)),C=\(n(0...1)),q=2")
                case 5: send("a=p,i=\(n(1...5)),p=\(n(0...3)),P=\(n(1...5)),Q=\(n(0...3)),H=\(n(-3...3)),q=2")
                case 6: send("a=d,d=\("aAiIcCpPxXyYzZrRfFqQnN".randomElement(using: &generator)!),i=\(n(1...5)),x=\(n(0...5)),y=\(n(0...5))")
                case 7: feed("~[\(n(1...5));\(n(1...10))H")
                case 8: feed("~[\(n(1...3));\(n(3...5))r~[\(n(1...5))H" + String(repeating: "\n", count: n(1...6)))
                case 9: feed("~[\(n(1...3))\(["S", "T", "L", "M"].randomElement(using: &generator)!)")
                case 10: feed(["~[2J", "~[3J", "~[22J", "~[?1049h", "~[?1049l", "~[?47h", "~[?47l", "~M", "~[?69h~[2;8s", "~[?69l"].randomElement(using: &generator)!)
                case 11: terminal.resize(rows: n(1...7), columns: n(2...14))
                case 12: terminal.screen.scrollbackLimit = n(0...20)
                default: feed(String(repeating: "word ", count: n(1...12)) + "\r\n")
                }
                for store in [store, terminal.screen.inactive.images] {
                    XCTAssertEqual(store.bytes, store.images.values.reduce(0) { $0 + $1.bytes })
                    XCTAssertLessThanOrEqual(store.bytes, store.limit)
                    XCTAssertEqual(store.images.mapValues(\.uses).filter { $0.value > 0 }, Dictionary(grouping: store.placements.keys, by: \.image).mapValues(\.count))
                }
            }
        }
    }
}
