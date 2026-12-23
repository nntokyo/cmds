#if os(macOS)
import IOSurface
import Metal
import XCTest
@testable import CmdsCore

@MainActor
final class VTScreenRendererTests: XCTestCase {
    private var session: VTSession!
    private var renderer: VTScreenRenderer!
    private var options: VTScreenRenderer.Options!
    private var images: [VTScreenRenderer.Image] = []
    private let metrics = VTFontMetrics(families: VTFontFamilies("Menlo"), points: 13, scale: 2)

    override func setUp() async throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "no GPU")
        // Never started: the tests feed the terminal themselves.
        let pty = try VTPTY(executable: "/bin/cat", arguments: ["cat"], environment: [], workingDirectory: nil,
                            size: VTPTYSize(rows: 4, columns: 10))
        session = VTSession(pty: pty, rows: 4, columns: 10)
        renderer = try XCTUnwrap(newRenderer())
        options = .init(width: 10 * metrics.cellWidth, height: 4 * metrics.cellHeight, fonts: VTFontFamilies("Menlo"),
                        fontPoints: 13, scale: 2,
                        colors: VTColorScheme(foreground: .init(220, 220, 220), background: .init(20, 24, 30)))
        options.isFocused = true
    }

    override func tearDown() async throws {
        session?.close()
        (session, renderer, images) = (nil, nil, [])
    }

    private func newRenderer() -> VTScreenRenderer? {
        VTScreenRenderer(session: session) { [weak self] in self?.images.append($0) }
    }

    private func feed(_ text: String) { session.updateTerminal { _ = $0.feed(Data(text.utf8)) } }

    private func wait(for count: Int, line: UInt = #line) async throws {
        for _ in 0..<1000 where images.count < count { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(images.count, count, line: line)
    }

    /// The next image of the screen.
    @discardableResult
    private func draw(_ renderer: VTScreenRenderer? = nil, line: UInt = #line) async throws -> [UInt8] {
        let count = images.count
        (renderer ?? self.renderer).draw(options)
        try await wait(for: count + 1, line: line)
        return bytes(try XCTUnwrap(images.last).surface)
    }

    private func bytes(_ surface: IOSurface) -> [UInt8] {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return (0..<surface.height).flatMap { y in
            UnsafeRawBufferPointer(start: surface.baseAddress + y * surface.bytesPerRow, count: surface.width * 4)
        }
    }

    func testTheScreenIsDrawn() async throws {
        let blank = try await draw()
        XCTAssertEqual(images[0].surface.width, options.width)
        feed("hello")
        let hello = try await draw()
        XCTAssertNotEqual(blank, hello)
        let again = try await draw()
        XCTAssertEqual(again, hello)
        feed("!")
        try await draw()
        XCTAssertFalse(images[2].surface === images[3].surface, "the one shown is not drawn into")
    }

    func testAnImageOfTheProgram() async throws {
        session.updateTerminal { $0.resize(rows: 4, columns: 10, cellSize: (metrics.cellWidth, metrics.cellHeight)) }
        let blank = try await draw()
        let pixel = Data([200, 30, 40]).base64EncodedString()
        feed("\u{1B}_Ga=T,i=1,f=24,s=1,v=1,c=3,r=2,C=1,q=2;\(pixel)\u{1B}\\")
        let shown = try await draw()
        func differs(_ column: Int, _ row: Int) -> Bool {
            let at = ((row * metrics.cellHeight + metrics.cellHeight / 2) * options.width + column * metrics.cellWidth + metrics.cellWidth / 2) * 4
            return blank[at..<at + 4] != shown[at..<at + 4]
        }
        XCTAssertEqual((0..<4).map { differs($0, 1) }, [true, true, true, false])
        XCTAssertFalse(differs(1, 2))
        feed("\u{1B}_Ga=d\u{1B}\\")
        let gone = try await draw()
        XCTAssertEqual(gone, blank)
        feed("\u{1B}_Ga=T,i=1,f=24,s=1,v=1,C=1,q=2;\(pixel)\u{1B}\\")
        try await draw()
        XCTAssertEqual(renderer.textureCount, 1)
        renderer.releaseImages()
        XCTAssertEqual(renderer.textureCount, 0)
    }

    /// Frames come by themselves as long as somebody can see them, and as long as the program said.
    func testAnAnimationPlaysAndEnds() async throws {
        session.updateTerminal { $0.resize(rows: 4, columns: 10, cellSize: (metrics.cellWidth, metrics.cellHeight)) }
        func send(_ keys: String, _ pixel: [UInt8] = []) { feed("\u{1B}_G\(keys),q=2;\(Data(pixel).base64EncodedString())\u{1B}\\") }
        send("a=T,i=1,s=1,v=1,c=3,r=2,C=1", [255, 0, 0, 255])
        send("a=f,i=1,s=1,v=1,z=20", [0, 0, 255, 255])
        let first = try await draw()
        // Two loops: four frames, then the last one stays; one more look finds that.
        send("a=a,i=1,r=1,z=20,s=3,v=3")
        renderer.draw(options)
        try await wait(atLeast: 6)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(images.count, 6)
        XCTAssertEqual(bytes(images[5].surface), bytes(images[4].surface))
        XCTAssertNotEqual(first, bytes(images[4].surface))
        // For ever, but not once the images are released.
        send("a=a,i=1,s=3,v=1")
        renderer.draw(options)
        try await wait(atLeast: images.count + 5)
        let count = images.count
        renderer.releaseImages()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(images.count, count)
        // Nor once it is off the screen.
        renderer.draw(options)
        try await wait(atLeast: images.count + 2)
        let before = images.count
        send("a=d")
        try await Task.sleep(nanoseconds: 300_000_000)
        // One being made, and the look that finds nothing.
        XCTAssertLessThanOrEqual(images.count, before + 2)
    }

    /// Asking for the same image again, which was kept, does not stop an animation; time alone changes no image.
    func testAnAnimationPlaysOnAfterAKeptImage() async throws {
        session.updateTerminal { $0.resize(rows: 4, columns: 10, cellSize: (metrics.cellWidth, metrics.cellHeight)) }
        func send(_ keys: String, _ pixel: [UInt8] = []) { feed("\u{1B}_G\(keys),q=2;\(Data(pixel).base64EncodedString())\u{1B}\\") }
        send("a=T,i=1,s=1,v=1,c=3,r=2,C=1", [255, 0, 0, 255])
        send("a=f,i=1,s=1,v=1,z=300", [0, 0, 255, 255])
        send("a=a,i=1,r=1,z=300,s=3")
        XCTAssertEqual(session.playImages(at: 0), 300)
        let state = session.drawingState
        XCTAssertEqual(session.playImages(at: 1), 299)
        XCTAssertEqual(session.drawingState, state)
        feed("\u{1B}[?2026h")
        XCTAssertNil(session.playImages(at: 2))
        feed("\u{1B}[?2026l")
        renderer.draw(options)
        try await wait(atLeast: 1)
        renderer.draw(options)
        try await wait(atLeast: 4)
    }

    private func wait(atLeast count: Int, line: UInt = #line) async throws {
        for _ in 0..<1000 where images.count < count { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertGreaterThanOrEqual(images.count, count, line: line)
    }

    /// A blinking cursor changes between two images that are made once; whatever changes the screen makes new ones.
    func testABlinkingCursorDrawsNothingNew() async throws {
        feed("text\u{1B}[1 q")
        func blink(_ on: Bool) async throws -> [UInt8] {
            options.isBlinkOn = on
            return try await draw()
        }
        let on = try await blink(true), off = try await blink(false)
        XCTAssertNotEqual(on, off)
        XCTAssertEqual(renderer.imagesMade, 2)
        for _ in 0..<3 {
            let on2 = try await blink(true), off2 = try await blink(false)
            XCTAssertEqual(on2, on)
            XCTAssertEqual(off2, off)
        }
        XCTAssertEqual(renderer.imagesMade, 2, "the six halves since were the two images again")
        // Everything a frame shows ends it: output, a search, the selection, the size, the options.
        let searched = expectation(description: "searched")
        searched.assertForOverFulfill = false
        session.onSearchUpdate = { total, _ in if total == 1 { searched.fulfill() } }
        session.search("ex")
        await fulfillment(of: [searched], timeout: 10)
        let hits = try await blink(false)
        XCTAssertNotEqual(hits, off)
        session.endSearch()
        let ended = try await blink(false)
        XCTAssertEqual(ended, off)
        let changes: [() -> Void] = [
            { self.feed("x") },
            { self.session.selection = VTSelection(start: .init(row: 0, column: 0), end: .init(row: 0, column: 1)) },
            { self.session.resize(rows: 3, columns: 9) },
            { self.options.colors.background = .init(1, 2, 3) },
        ]
        for change in changes {
            change()
            let made = renderer.imagesMade
            defer { XCTAssertEqual(renderer.imagesMade, made + 2) }
            for isOn in [true, false, true] {
                let kept = try await blink(isOn), fresh = try await draw(try XCTUnwrap(newRenderer()))
                XCTAssertEqual(kept, fresh)
            }
        }
    }

    /// Colours the program sets look as the same ones of the user, also in rows drawn before; reset, all is as it was.
    func testTheProgramsColours() async throws {
        feed("a\u{1B}[31mb\u{1B}[44mc\r\n")
        let before = try await draw()
        feed("\u{1B}]10;#102030;#405060;#708090\u{07}\u{1B}]4;1;#a0b0c0;4;#d0e0f0\u{07}")
        let program = try await draw()
        XCTAssertEqual(images.last?.background, .init(0x40, 0x50, 0x60))
        feed("\u{1B}]104\u{07}\u{1B}]110\u{07}\u{1B}]111\u{07}\u{1B}]112\u{07}")
        let after = try await draw()
        XCTAssertEqual(after, before)
        XCTAssertNotEqual(program, before)
        options.colors.foreground = .init(0x10, 0x20, 0x30)
        options.colors.background = .init(0x40, 0x50, 0x60)
        options.colors.cursor = .color(.init(0x70, 0x80, 0x90))
        options.colors.palette[1] = .init(0xA0, 0xB0, 0xC0)
        options.colors.palette[4] = .init(0xD0, 0xE0, 0xF0)
        let user = try await draw()
        XCTAssertEqual(program, user)
    }

    /// An image drawn over before it was delivered is not kept for what it was.
    func testAnImageDrawnOverIsNotKept() async throws {
        feed("text\u{1B}[1 q")
        renderer.draw(options)
        options.isBlinkOn = false
        // The main thread is busy here: the first image waits to be delivered.
        for _ in 0..<3 { XCTAssertNotNil(renderer.image(options)) }
        try await wait(for: 1)
        for isOn in [true, false, true] {
            options.isBlinkOn = isOn
            let shown = try await draw(), fresh = try await draw(try XCTUnwrap(newRenderer()))
            XCTAssertEqual(shown, fresh)
        }
    }

    /// A terminal nobody sees any more keeps no image, not even of the frame that was on its way.
    func testNoImageComesAfterTheRelease() async throws {
        feed("text")
        renderer.draw(options)
        renderer.draw(options)
        renderer.releaseImages()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(images.count, 0)
        try await draw()
    }

    /// Padding larger than the view: nothing of the grid shows.
    func testAGridOutsideTheImage() async throws {
        feed("text \u{1B}[44mblue\u{1B}[0m \u{1B}[4munder\u{1B}[0m \u{1F600}")
        (options.left, options.top) = (200_000, 200_000)
        renderer.draw(options)
        try await wait(for: 1)
        let surface = images[0].surface
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let bytes = surface.baseAddress.assumingMemoryBound(to: UInt32.self)
        let last = (surface.height - 1) * surface.bytesPerRow / 4 + surface.width - 1
        XCTAssertEqual(bytes[0], bytes[last])
        XCTAssertEqual(bytes[0], bytes[surface.width / 2])
    }

    /// Rows kept from the frame before look as if drawn anew, whatever happened to them.
    func testKeptRowsAreTheRightOnes() async throws {
        let steps = ["one\r\ntwo\r\nthree\r\nfour", "\r\nfive", "\r\n\r\n", "\u{1B}[2;2H\u{1B}[41mx", "\u{1B}[L",
                     "\u{1B}[2J", "same\r\nsame\r\nsame", "\u{1B}[H\u{1B}[M",
                     "\u{1B}[H\u{795E}", "\r\u{FA19}"]
        for step in steps {
            feed(step)
            let kept = try await draw()
            let fresh = try await draw(try XCTUnwrap(newRenderer()))
            XCTAssertEqual(kept, fresh, step.debugDescription)
        }
        options.colors.foreground = .init(1, 200, 3)
        let kept = try await draw(), fresh = try await draw(try XCTUnwrap(newRenderer()))
        XCTAssertEqual(kept, fresh, "other colours")
    }

    func testOnlyTheLastRequestCountsWhileOneIsMade() async throws {
        for _ in 0..<50 { renderer.draw(options) }
        feed("last")
        renderer.draw(options)
        // One frame, or two when the first had started before the last request.
        let now = try image()
        for _ in 0..<1000 where images.last.map({ bytes($0.surface) }) != now {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(images.last.map { bytes($0.surface) }, now)
        XCTAssertLessThanOrEqual(images.count, 2)
    }

    func testNothingIsShownWhileTheProgramHoldsTheScreen() async throws {
        let before = try await draw()
        feed("\u{1B}[?2026hhalf")
        renderer.draw(options)
        XCTAssertNil(renderer.image(options)) // after the request before it
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(images.count, 1)
        feed(" done\u{1B}[?2026l")
        let after = try await draw()
        XCTAssertNotEqual(before, after)
    }

    func testTheCursor() async throws {
        let on = try await draw()
        XCTAssertTrue(images[0].cursorBlinks)
        options.isBlinkOn = false
        let off = try await draw()
        XCTAssertNotEqual(on, off)
        feed("\u{1B}[2 q")
        let steady = try await draw()
        XCTAssertFalse(images[2].cursorBlinks)
        XCTAssertEqual(steady, on)
        options.isFocused = false
        let outline = try await draw()
        XCTAssertNotEqual(outline, on)
        XCTAssertNotEqual(outline, off)
        options.composing = "に"
        let composing = try await draw()
        XCTAssertNotEqual(composing, outline)
        options.isFocused = true
        let composingFocused = try await draw()
        XCTAssertEqual(composingFocused, composing, "no cursor besides the composed text")
        XCTAssertTrue(session.withTerminal { $0.screen.text }.allSatisfy(\.isWhitespace), "the screen keeps its cells")
    }

    /// While the program reads a line it does not show, the cursor is a lock.
    func testTheCursorOfAPasswordPrompt() async throws {
        options.builtInFonts = .inRepository
        func setEcho(_ on: Bool) {
            var attributes = termios()
            XCTAssertEqual(tcgetattr(session.pty.masterFD, &attributes), 0)
            if on { attributes.c_lflag |= tcflag_t(ECHO) } else { attributes.c_lflag &= ~tcflag_t(ECHO) }
            XCTAssertEqual(tcsetattr(session.pty.masterFD, TCSANOW, &attributes), 0)
        }
        setEcho(true)
        let block = try await draw()
        setEcho(false)
        let lock = try await draw()
        XCTAssertNotEqual(lock, block)
        options.isBlinkOn = false
        options.isFocused = false
        feed("\u{1B}[?25l")
        let always = try await draw()
        XCTAssertEqual(always, lock, "not focused, hidden and blinking too")
        // It goes without a word of the program.
        let count = images.count
        setEcho(true)
        try await wait(for: count + 1)
        let hidden = bytes(try XCTUnwrap(images.last).surface)
        XCTAssertNotEqual(hidden, lock)
        XCTAssertNotEqual(hidden, block)
    }

    func testTheLinkUnderThePointer() async throws {
        feed("\u{1B}]8;;https://example.com\u{7}link\u{1B}]8;;\u{7} text")
        let plain = try await draw()
        options.pointer = .init(row: 0, column: 1)
        let link = try await draw()
        XCTAssertNotEqual(plain, link)
        XCTAssertTrue(images[1].pointerIsOnLink)
        options.pointer = .init(row: 0, column: 6)
        let beside = try await draw()
        XCTAssertEqual(beside, plain)
        XCTAssertFalse(images[2].pointerIsOnLink)
        options.pointer = .init(row: 90, column: 6)
        try await draw()
    }

    func testTheSelectionAndSearchHits() async throws {
        feed("one two\r\ntwo")
        let plain = try await draw()
        session.updateTerminal {
            $0.screen.selection = VTSelection(start: .init(row: 0, column: 4), end: .init(row: 1, column: 0))
        }
        let selected = try await draw()
        XCTAssertNotEqual(selected, plain)
        session.updateTerminal { $0.screen.selection = nil }
        let cleared = try await draw()
        XCTAssertEqual(cleared, plain)
        let found = expectation(description: "found")
        found.assertForOverFulfill = false
        session.onSearchUpdate = { total, _ in if total == 2 { found.fulfill() } }
        session.search("two")
        await fulfillment(of: [found], timeout: 5)
        // Drawn as the same cells with the hit's colours written out.
        let hits = try await draw()
        let selectedHit = expectation(description: "selected")
        selectedHit.assertForOverFulfill = false
        session.onSearchUpdate = { _, selected in if selected != nil { selectedHit.fulfill() } }
        session.navigateSearch(next: true)
        await fulfillment(of: [selectedHit], timeout: 5)
        let withSelected = try await draw()
        XCTAssertNotEqual(withSelected, hits)
        session.endSearch()
        feed("\u{1B}[H\u{1B}[2J\u{1B}[mone \u{1B}[38;2;0;0;0;48;2;255;224;130mtwo\r\ntwo\u{1B}[m")
        let written = try await draw()
        XCTAssertEqual(hits, written)
    }

    func testTheBuiltInFont() async throws {
        feed("text \u{F07B} \u{1B}[1mbold")
        let menlo = try await draw()
        options.fonts = VTFontFamilies()
        options.builtInFonts = .inRepository
        let builtIn = try await draw()
        XCTAssertNotEqual(menlo, builtIn)
        options.metrics = VTFontMetrics(families: VTFontFamilies(nil), points: 13, scale: 2, builtIn: .inRepository)
        XCTAssertEqual(try image(), builtIn, "in its own cells")
    }

    /// The image of a new renderer, which kept nothing.
    private func fresh() throws -> [UInt8] {
        bytes(try XCTUnwrap(try XCTUnwrap(newRenderer()).image(options)).surface)
    }

    private func image() throws -> [UInt8] { bytes(try XCTUnwrap(renderer.image(options)).surface) }

    func testUnchangedRowsAreNotDrawnAgain() throws {
        feed("one\r\ntwo\r\nthree\r\nfour")
        func drawn(_ text: String) throws -> Int {
            feed(text)
            let before = renderer.rowsDrawn
            _ = try image()
            return renderer.rowsDrawn - before
        }
        XCTAssertEqual(try drawn(""), 4)
        XCTAssertEqual(try drawn(""), 0)
        XCTAssertEqual(try drawn("x"), 1)
        XCTAssertEqual(try drawn("\r\nfive"), 2, "the new row and the one the cursor left")
    }

    func testAnotherFontKeepsNothing() throws {
        feed("text \u{6F22} \u{1F600}")
        _ = try image()
        options.fontPoints = 9 // glyphs lie elsewhere in its atlas
        XCTAssertEqual(try image(), try fresh())
        options.scale = 1
        XCTAssertEqual(try image(), try fresh())
    }

    func testTerminalsWithTheSameFontShareIt() throws {
        feed("text")
        let other = try XCTUnwrap(newRenderer())
        _ = try image()
        _ = other.image(options)
        XCTAssertTrue(renderer.sharesFonts(with: other))
        options.fontPoints = 14
        _ = other.image(options)
        XCTAssertFalse(renderer.sharesFonts(with: other))
        // The view of the other counted with a font that had the family's name before.
        options.fontPoints = 13
        options.metrics = VTFontMetrics(families: VTFontFamilies("Monaco"), points: 13, scale: 2)
        let image = try XCTUnwrap(other.image(options))
        XCTAssertFalse(renderer.sharesFonts(with: other))
        XCTAssertNotEqual(bytes(image.surface), try defaultCells(), "its own cells")
    }

    private func defaultCells() throws -> [UInt8] {
        options.metrics = nil
        return try image()
    }

    func testScrolledBack() throws {
        feed("1\r\n2 two\r\n3\r\n4\r\n5\r\n6")
        let bottom = try image()
        XCTAssertTrue(session.scrollViewport(.top))
        let top = try image()
        XCTAssertNotEqual(top, bottom)
        XCTAssertEqual(top, try fresh())
        // The same rows on a screen without history; the cursor is not in the viewport.
        feed("\u{1B}c1\r\n2 two\r\n3\r\n4\u{1B}[?25l")
        XCTAssertEqual(try image(), top)
    }

    func testTheOptionsReachTheFrame() throws {
        feed("\u{1B}[38;2;30;30;30mtext")
        var images = [try image()]
        func changes(_ what: String) throws {
            let new = try image()
            XCTAssertFalse(images.contains(new), what)
            images.append(new)
        }
        options.left = 3
        try changes("left")
        options.top = 5
        try changes("top")
        options.minimumContrast = 4
        try changes("contrast")
        options.cursorAlpha = 100
        try changes("cursor opacity")
        options.cursorStyle = .bar
        try changes("cursor style")
        // Not focused, the outline is opaque.
        options.isFocused = false
        try changes("focus")
        options.cursorAlpha = 255
        XCTAssertEqual(try image(), images.last)
        let surface = try XCTUnwrap(renderer.image(options)).surface
        XCTAssertNotNil(IOSurfaceCopyValue(unsafeBitCast(surface, to: IOSurfaceRef.self), kIOSurfaceColorSpace))
    }

    /// `window-padding-color`: beside the grid always, above and below it only where the row there allows it.
    func testPaddingColours() throws {
        let (left, top) = (6, 6)
        (options.left, options.top) = (left, top)
        options.width += 2 * left
        options.height += 2 * top
        /// Whether the padding has another colour than the terminal's: left of, above and below the grid.
        func sides(_ color: VTPaddingColor, _ text: String) throws -> [Bool] {
            feed("\u{1B}[0m\u{1B}[H\u{1B}[2J\u{1B}[?25l")
            options.paddingColor = .background
            let plain = try image()
            feed(text)
            options.paddingColor = color
            let shown = try image()
            return [(0, options.height / 2), (options.width / 2, 0), (options.width / 2, options.height - 1)].map { x, y in
                let at = (y * options.width + x) * 4
                return shown[at..<at + 4] != plain[at..<at + 4]
            }
        }
        let all = "\u{1B}[41m\u{1B}[2J"
        XCTAssertEqual(try sides(.background, all), [false, false, false])
        XCTAssertEqual(try sides(.extend, all), [true, true, true])
        // One cell of the first row with the terminal's background, by default or as the same colour.
        XCTAssertEqual(try sides(.extend, all + "\u{1B}[H\u{1B}[m "), [true, false, true])
        XCTAssertEqual(try sides(.extend, all + "\u{1B}[4;1H\u{1B}[48;2;20;24;30m "), [true, true, false])
        XCTAssertEqual(try sides(.always, all + "\u{1B}[H\u{1B}[m "), [true, true, true])
        // Text being composed is not the row's.
        options.composing = "あ"
        XCTAssertEqual(try sides(.extend, all + "\u{1B}[4;1H"), [true, true, true])
        options.composing = ""
        // A prompt, and a Powerline shape.
        XCTAssertEqual(try sides(.extend, all + "\u{1B}[H\u{1B}]133;A\u{07}"), [true, false, true])
        feed("\u{1B}c")
        XCTAssertEqual(try sides(.extend, all + "\u{1B}[4;3H\u{E0B0}"), [true, true, false])
    }

    func testAnImageInUseIsNotDrawnInto() throws {
        feed("first")
        let first = try XCTUnwrap(renderer.image(options)).surface, content = bytes(first)
        first.incrementUseCount()
        defer { first.decrementUseCount() }
        for i in 0..<3 {
            feed("\r\(i)")
            XCTAssertFalse(try XCTUnwrap(renderer.image(options)).surface === first)
        }
        XCTAssertEqual(bytes(first), content)
    }

    func testReverseVideo() async throws {
        feed("text")
        options.isBlinkOn = false
        let plain = try await draw()
        let colors = options.colors
        (options.colors.foreground, options.colors.background) = (colors.background, colors.foreground)
        let swapped = try await draw()
        XCTAssertNotEqual(plain, swapped)
        feed("\u{1B}[?5h")
        let reversed = try await draw()
        XCTAssertEqual(reversed, plain)
    }

    func testAnImageAtOnce() async throws {
        feed("text")
        let drawn = try await draw()
        renderer.releaseImages()
        let image = try XCTUnwrap(renderer.image(options))
        XCTAssertEqual(bytes(image.surface), drawn)
        XCTAssertEqual(image.scale, 2)
        feed("\u{1B}[?2026h")
        XCTAssertNil(renderer.image(options))
    }

    func testSizes() async throws {
        options.width = 0
        renderer.draw(options)
        options.width = 333
        try await draw()
        XCTAssertEqual(images[0].surface.width, 333)
        options.fontPoints = 20
        try await draw()
        options.height = 1
        try await draw()
        XCTAssertEqual(images.last?.surface.height, 1)
    }
}
#endif
