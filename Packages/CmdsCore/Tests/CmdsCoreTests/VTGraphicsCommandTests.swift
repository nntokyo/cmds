@testable import CmdsCore
import XCTest

/// Commands of the Kitty graphics protocol: libghostty's graphics_command.zig tests, and a few more.
final class VTGraphicsCommandTests: XCTestCase {
    private typealias Command = VTGraphicsCommand

    private func command(_ string: String) -> Command? { Command(Array(string.utf8)[...]) }

    private func transmission(_ string: String) -> Command.Transmission? {
        guard case .transmit(let sent)? = command(string)?.action else { return nil }
        return sent
    }

    private func display(_ string: String) -> Command.Display? {
        guard case .display(let display)? = command(string)?.action else { return nil }
        return display
    }

    private func delete(_ string: String) -> Command.Delete? {
        guard case .delete(let delete)? = command(string)?.action else { return nil }
        return delete
    }

    // MARK: Actions

    func testTransmission() {
        XCTAssertEqual(command("f=24,s=10,v=20"), Command(action: .transmit(.init(format: .rgb, width: 10, height: 20))))
        XCTAssertEqual(transmission("a=t,t=f,S=7,O=8,o=z,N=1"),
                       .init(medium: .file, size: 7, offset: 8, isCompressed: true, isTransient: true))
        XCTAssertEqual(transmission("t=t")?.medium, .temporaryFile)
        XCTAssertEqual(transmission("t=s")?.medium, .sharedMemory)
        XCTAssertEqual(transmission("t=d")?.medium, .direct)
        XCTAssertEqual(transmission("N=2")?.isTransient, false)
        XCTAssertEqual(transmission("N=3")?.isTransient, true)
        for (format, expected) in [("", Command.Transmission.Format.rgba), ("f=0", .rgba), ("f=32", .rgba), ("f=24", .rgb),
                                   ("f=100", .png), ("f=16", .unknown), ("f=x", .unknown)] {
            XCTAssertEqual(transmission("a=t,\(format)".trimmingCharacters(in: [","]))?.format, expected, format)
        }
    }

    func testMoreOnlyInTheCommandsThemselves() {
        XCTAssertEqual(transmission("a=t,t=d,m=1")?.hasMore, true)
        XCTAssertEqual(transmission("a=t,m=2")?.hasMore, true)
        XCTAssertEqual(transmission("a=t,m=0")?.hasMore, false)
        for medium in ["f", "t", "s"] { XCTAssertEqual(transmission("a=t,t=\(medium),m=1")?.hasMore, false, medium) }
    }

    func testQuery() {
        XCTAssertEqual(command("i=31,s=1,v=1,a=q,t=d,f=24;QUFBQQ"),
                       { var command = Command(action: .query(.init(format: .rgb, width: 1, height: 1)))
                         (command.imageID, command.payload) = (31, Array("AAAA".utf8))
                         return command }())
    }

    func testDisplay() {
        let all = "a=p,i=31,I=2,p=3,x=4,y=5,w=6,h=7,X=8,Y=9,c=80,r=120,C=1,U=1,z=-1,P=11,Q=12,H=-13,V=-14"
        XCTAssertEqual(display(all), .init(x: 4, y: 5, width: 6, height: 7, offsetX: 8, offsetY: 9, columns: 80, rows: 120,
                                           movesCursor: false, isVirtual: true, parentID: 11, parentPlacementID: 12,
                                           parentColumns: -13, parentRows: -14, z: -1))
        let named = command(all)
        XCTAssertEqual([named?.imageID, named?.imageNumber, named?.placementID], [31, 2, 3])
        XCTAssertEqual(display("a=p"), .init())
        XCTAssertEqual(display("a=p,C=2")?.movesCursor, true)
        XCTAssertEqual(display("a=p,U=2")?.isVirtual, true)
        XCTAssertEqual(display("a=p,U=0")?.isVirtual, false)
        XCTAssertEqual(display("a=p,z=-2000000000")?.z, -2_000_000_000)
        XCTAssertEqual(command("a=T,f=100,c=5;")?.action, .transmitAndDisplay(.init(format: .png), .init(columns: 5)))
    }

    func testDelete() {
        let cases: [(String, Command.Delete.Which)] = [
            ("a", .all), ("i", .id), ("n", .newest), ("c", .atCursor), ("f", .animationFrames(frame: 9)), ("p", .cell(x: 3, y: 4)),
            ("q", .cellAndZ(x: 3, y: 4, z: -5)), ("r", .idRange(first: 3, last: 4)), ("x", .column(3)), ("y", .row(4)), ("z", .z(-5)),
        ]
        for (letter, which) in cases {
            XCTAssertEqual(delete("a=d,d=\(letter),x=3,y=4,z=-5,r=9"), .init(which: which), letter)
            XCTAssertEqual(delete("a=d,d=\(letter.uppercased()),x=3,y=4,z=-5,r=9"), .init(which: which, freesImages: true), letter)
        }
        XCTAssertEqual(delete("a=d"), .init(which: .all))
        XCTAssertEqual(delete("a=d,d=r,x=5"), .init(which: .idRange(first: 5, last: 0)))
        for bad in ["b", "1", "300"] { XCTAssertNil(command("a=d,d=\(bad)"), bad) }
    }

    func testAnimation() {
        XCTAssertEqual(command("a=f,i=1,s=2,v=3,x=4,y=5,c=6,r=7,z=-8,X=1,Y=4278190335")?.action,
                       .loadFrame(.init(transmission: .init(width: 2, height: 3), x: 4, y: 5, base: 6, edited: 7, gap: -8,
                                        overwrites: true, background: 0xFF00_00FF)))
        XCTAssertNil(command("a=f,t=x"))
        guard case .loadFrame(let frame)? = command("a=f,X=2")?.action else { return XCTFail() }
        XCTAssertFalse(frame.overwrites)
        XCTAssertEqual(command("a=a,s=3,r=1,z=-2,c=3,v=4")?.action, .animate(.init(state: .run, frame: 1, gap: -2, current: 3, loops: 4)))
        for (value, state) in [("0", nil), ("1", Command.Animation.State.stop), ("2", .runAndWait), ("4", nil)] {
            XCTAssertEqual(command("a=a,s=\(value)")?.action, .animate(.init(state: state)))
        }
        XCTAssertEqual(command("a=c,c=1,r=2,x=3,y=4,w=5,h=6,X=7,Y=8,C=2")?.action,
                       .compose(.init(destination: 1, source: 2, x: 3, y: 4, width: 5, height: 6, sourceX: 7, sourceY: 8,
                                      overwrites: true)))
        for none in ["a=c", "a=c,C=0"] { XCTAssertEqual(command(none)?.action, .compose(.init())) }
    }

    // MARK: Keys

    func testWhatIsNoCommand() {
        for bad in ["", "a", "a=t,b", "a=z", "a=1", "a=300", "a=p,i=", "a=p,i=1x", "a=p,i=-1", "a=p,i=10000000000", "a=p,i=1,z=-9999999999",
                    "t=x", "o=x", "a=t;!!!!", "a=t;QUFBQ", "a=t;QUFB=", "a=t;QQ==QUFB", "a=t;QQ=", "a=t;QUFB====", "a=t;====", "!=1x",
                    "a=372", "a=d,d=353", "t=356", "o=378", "a=p,z=2147483648", "abcdefghijkl;QUFB", "i=1\u{A0}"] {
            XCTAssertNil(command(bad), bad)
        }
    }

    func testKeysThatAreLeftOut() {
        let expected = Command.Transmission(format: .rgb, width: 10, height: 20)
        XCTAssertEqual(transmission("f=24,s=10,v=20,hello=world"), expected)
        XCTAssertEqual(transmission("hello=world,f=24,s=10,v=20"), expected)
        XCTAssertEqual(transmission("f=24,s=10,v=20,!=1"), expected)
        XCTAssertEqual(transmission("f=24,s=10,v=20,averylongkeyindeed=1"), expected)
        XCTAssertEqual(transmission("f=24,s=10,v=2000000000000000000000000000000000000000"), .init(format: .rgb, width: 10))
        XCTAssertEqual(transmission("s=10,v=200000000000"), .init(width: 10))
        XCTAssertEqual(command("abcdefghijk;QUFB")?.payload, Array("AAA".utf8))
        // The last of the same keys counts.
        XCTAssertEqual(transmission("f=100,f=24,s=10,v=20"), expected)
    }

    func testQuiet() {
        for (value, quiet) in [("0", Command.Quiet.no), ("1", .ok), ("2", .failures), ("7", .failures)] {
            XCTAssertEqual(command("a=p,q=\(value)")?.quiet, quiet)
        }
        XCTAssertEqual(command("a=p")?.quiet, .no)
    }

    // MARK: Payload

    func testPayload() {
        XCTAssertEqual(command(";QUFBQQ==")?.payload, Array("AAAA".utf8))
        XCTAssertEqual(command("i=1;QUFB\r\nQUE")?.payload, Array("AAAAA".utf8))
        XCTAssertEqual(command(";QU FB\tQU\u{0C}E")?.payload, Array("AAAAA".utf8))
        XCTAssertEqual(command("i=1;")?.payload, [])
        // Bits left over at the end do not matter.
        XCTAssertEqual(command("i=1;QUF")?.payload, Array("AA".utf8))
        XCTAssertEqual(command("hello=1;QUFB")?.payload, Array("AAA".utf8))
    }

    // MARK: Answers

    func testAnswers() {
        func text(_ response: VTGraphicsResponse) -> String? { response.encoded.map { String(decoding: $0, as: UTF8.self) } }
        XCTAssertNil(text(.init()))
        XCTAssertNil(text(.init(placementID: 1)))
        XCTAssertEqual(text(.init(imageID: 4)), "\u{1B}_Gi=4;OK\u{1B}\\")
        XCTAssertEqual(text(.init(imageNumber: 4)), "\u{1B}_GI=4;OK\u{1B}\\")
        XCTAssertEqual(text(.init(imageID: 12, imageNumber: 4, placementID: 5, frame: 6, message: "EINVAL: no")),
                       "\u{1B}_Gi=12,I=4,p=5,r=6;EINVAL: no\u{1B}\\")
        XCTAssertTrue(VTGraphicsResponse().isOK)
        XCTAssertFalse(VTGraphicsResponse(message: "ENOENT: x").isOK)
    }

    // MARK: From the stream

    private func graphics(_ text: String, _ parser: VTParser = VTParser()) -> [VTAction] {
        var parser = parser
        return parser.actions(Array(text.utf8))
    }

    func testTheParserHandsThemOut() {
        let e = "\u{1B}"
        XCTAssertEqual(graphics("\(e)_Ga=t;QUFB\(e)\\x"), [.graphics(Array("a=t;QUFB".utf8)), .print("x")])
        XCTAssertEqual(graphics("\(e)_G\(e)\\"), [.graphics([])])
        // Other APC, PM and SOS strings, and a command that is cut off.
        XCTAssertEqual(graphics("\(e)_ga=t\(e)\\\(e)_\(e)\\\(e)^Ga=t\(e)\\\(e)XGa=t\(e)\\x"), [.print("x")])
        XCTAssertEqual(graphics("\(e)_Ga=t\u{18}x"), [.execute(0x18), .print("x")])
        XCTAssertEqual(graphics("\(e)_Ga\u{07}\n\u{7F}b\(e)\\"), [.graphics(Array("a\u{07}\n\u{7F}b".utf8))])
        XCTAssertEqual(graphics("\(e)_Ga=t\(e)[mx").first, .graphics(Array("a=t".utf8)))
    }

    /// The terminal takes them a run at a time: in pieces cut anywhere what follows is text again.
    func testInPieces() {
        let bytes = Array("a\u{1B}_Gi=1,a=q;\(String(repeating: "QUFB", count: 50))\u{1B}\\b\u{1B}_X\u{1B}\\c".utf8)
        for cut in 0...bytes.count {
            var terminal = VTTerminal(rows: 2, columns: 10)
            _ = terminal.feed(bytes[..<cut])
            _ = terminal.feed(bytes[cut...])
            XCTAssertEqual(terminal.screen.text.prefix(4), "abc\n", "\(cut)")
        }
    }

    func testARunIsTakenAtOnce() {
        func take(_ text: String, after start: String) -> (Int, [VTAction]) {
            var parser = VTParser()
            _ = parser.actions(Array(start.utf8))
            let end = Array(text.utf8).withUnsafeBufferPointer { parser.takeGraphics($0, from: 1) }
            return (end, parser.actions(Array("\u{1B}\\".utf8)))
        }
        for stop in ["\u{1B}", "\u{18}", "\u{1A}", ""] {
            let (end, actions) = take("-12\n3" + stop + "4", after: "\u{1B}_Ga")
            XCTAssertEqual(end, stop.isEmpty ? 6 : 5)
            XCTAssertEqual(actions, [.graphics(Array(("a12\n3" + (stop.isEmpty ? "4" : "")).utf8))])
        }
        // Not elsewhere: text, another string, after the escape that may end it.
        for start in ["", "\u{1B}_", "\u{1B}_X", "\u{1B}]0;", "\u{1B}_Ga\u{1B}"] { XCTAssertEqual(take("-123", after: start).0, 1, start) }
    }

    func testATooLongOneIsDropped() {
        XCTAssertEqual(VTParser().graphicsLimit, 65 << 20)
        func actions(_ first: Int, _ run: Int, _ last: Int) -> [VTAction] {
            func text(_ count: Int) -> [UInt8] { [UInt8](repeating: 0x41, count: count) }
            var parser = VTParser()
            parser.graphicsLimit = 10
            let before = parser.actions(Array("\u{1B}_G".utf8) + text(first))
            text(run).withUnsafeBufferPointer { XCTAssertEqual(parser.takeGraphics($0, from: 0), first > 10 ? 0 : run) }
            return before + parser.actions(text(last) + Array("\u{1B}\\x".utf8))
        }
        let whole = [VTAction.graphics([UInt8](repeating: 0x41, count: 10)), .print("x")]
        for (first, run, last) in [(10, 0, 0), (0, 10, 0), (0, 0, 10), (3, 4, 3)] { XCTAssertEqual(actions(first, run, last), whole) }
        for (first, run, last) in [(11, 0, 0), (0, 11, 0), (0, 10, 1), (11, 5, 5), (5, 6, 5)] {
            XCTAssertEqual(actions(first, run, last), [.print("x")])
        }
    }

    /// However many pieces an image comes in, what is there of it is not copied with each, and its memory goes afterwards.
    func testMemory() {
        let piece = [UInt8](repeating: 0x41, count: 1024), most = VTParser.maxStringLength
        var terminal = VTTerminal(rows: 2, columns: 10), moves = 0, last: UInt = 0
        _ = terminal.feed(Array("\u{1B}_G".utf8))
        for _ in 0..<2048 {
            _ = terminal.feed(piece)
            let address = terminal.parser.stringBuffer.address
            if address != last { (moves, last) = (moves + 1, address) }
        }
        XCTAssertLessThan(moves, 100)
        XCTAssertGreaterThan(terminal.parser.stringBuffer.capacity, most)
        _ = terminal.feed(Array("\u{1B}\\".utf8))
        XCTAssertLessThanOrEqual(terminal.parser.stringBuffer.capacity, most)

        var parser = VTParser()
        parser.graphicsLimit = 2 * most
        _ = parser.actions(Array("\u{1B}_G".utf8))
        let all = [UInt8](repeating: 0x41, count: 2 * most)
        all.withUnsafeBufferPointer { XCTAssertEqual(parser.takeGraphics($0, from: 0), all.count) }
        XCTAssertEqual(parser.actions([0x41]), [])
        XCTAssertLessThanOrEqual(parser.stringBuffer.capacity, most)
    }
}
