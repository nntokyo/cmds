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
    private let metrics = VTFontMetrics(family: "Menlo", points: 13, scale: 2)

    override func setUp() async throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "no GPU")
        // Never started: the tests feed the terminal themselves.
        let pty = try VTPTY(executable: "/bin/cat", arguments: ["cat"], environment: [], workingDirectory: nil,
                            size: VTPTYSize(rows: 4, columns: 10))
        session = VTSession(pty: pty, rows: 4, columns: 10)
        renderer = try XCTUnwrap(newRenderer())
        options = .init(width: 10 * metrics.cellWidth, height: 4 * metrics.cellHeight, fontFamily: "Menlo",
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
        XCTAssertFalse(images[1].surface === images[2].surface, "the one shown is not drawn into")
    }

    /// Rows kept from the frame before look as if drawn anew, whatever happened to them.
    func testKeptRowsAreTheRightOnes() async throws {
        let steps = ["one\r\ntwo\r\nthree\r\nfour", "\r\nfive", "\r\n\r\n", "\u{1B}[2;2H\u{1B}[41mx", "\u{1B}[L",
                     "\u{1B}[2J", "same\r\nsame\r\nsame", "\u{1B}[H\u{1B}[M"]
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
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertLessThanOrEqual(images.count, 2)
        let shown = bytes(try XCTUnwrap(images.last).surface)
        let now = try await draw()
        XCTAssertEqual(shown, now)
    }

    func testNothingIsShownWhileTheProgramHoldsTheScreen() async throws {
        let before = try await draw()
        feed("\u{1B}[?2026hhalf")
        renderer.draw(options)
        try await Task.sleep(nanoseconds: 200_000_000)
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
        XCTAssertTrue(session.withTerminal { $0.screen.text }.allSatisfy(\.isWhitespace), "the screen keeps its cells")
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
        session.endSearch()
        feed("\u{1B}[H\u{1B}[2J\u{1B}[mone \u{1B}[38;2;0;0;0;48;2;255;224;130mtwo\r\ntwo\u{1B}[m")
        let written = try await draw()
        XCTAssertEqual(hits, written)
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
