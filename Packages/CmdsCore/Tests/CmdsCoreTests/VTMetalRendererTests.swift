import CoreGraphics
import Metal
import XCTest
@testable import CmdsCore

/// Frames drawn into a texture, pixel by pixel.
final class VTMetalRendererTests: XCTestCase {
    private typealias RGB = VTColorScheme.RGB
    private let scheme = VTColorScheme(foreground: RGB(220, 220, 220), background: RGB(20, 24, 30))
    private var glyphs: VTGlyphCache { builder.glyphs }
    private var builder: VTRowBuilder!
    private var renderer: VTMetalRenderer!
    private var queue: MTLCommandQueue!
    private var width: Int { glyphs.metrics.cellWidth }
    private var height: Int { glyphs.metrics.cellHeight }

    override func setUpWithError() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no GPU") }
        try makeBuilder()
        renderer = try VTMetalRenderer(device: device)
        queue = device.makeCommandQueue()
    }

    private func makeBuilder() throws {
        builder = VTRowBuilder(resolver: VTFontResolver(families: VTFontFamilies("Menlo"), points: 13, scale: 2),
                               metrics: VTFontMetrics(families: VTFontFamilies("Menlo"), points: 13, scale: 2))
    }

    private struct Image {
        var width: Int
        var bytes: [UInt8]
        subscript(x: Int, y: Int) -> [Int] { [2, 1, 0].map { Int(bytes[(y * width + x) * 4 + $0]) } }
        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }
    }

    private func row(_ text: String, columns: Int) -> VTRowBuilder.Row {
        var terminal = VTTerminal(rows: 2, columns: columns)
        terminal.feed(Data(text.utf8))
        return .init(cells: terminal.screen.grid[0].cells)
    }

    private func render(_ frame: VTMetalRenderer.Frame) throws -> Image {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: VTMetalRenderer.pixelFormat, width: frame.columns * width + 2 * frame.left,
            height: frame.rows.count * height + 2 * frame.top, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        XCTAssertTrue(renderer.draw(frame, glyphs: glyphs, to: target, in: commands))
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        var bytes = [UInt8](repeating: 0, count: target.width * target.height * 4)
        target.getBytes(&bytes, bytesPerRow: target.width * 4,
                        from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
        return Image(width: target.width, bytes: bytes)
    }

    private func frame(_ texts: [String], columns: Int = 4) -> VTMetalRenderer.Frame {
        .init(columns: columns, rows: texts.map { builder.draw(row($0, columns: columns), colors: scheme) },
              background: scheme.background)
    }

    /// An sRGB colour as macOS turns it into Display P3.
    private func shown(_ color: RGB) throws -> [Double] {
        let components = [color.r, color.g, color.b].map { CGFloat($0) / 255 } + [1]
        let source = try XCTUnwrap(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: components))
        let result = try XCTUnwrap(source.converted(to: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                    intent: .relativeColorimetric, options: nil)?.components)
        return result.prefix(3).map { Double($0) * 255 }
    }

    private func assertPixel(_ pixel: [Int], _ color: [Double], _ note: String = "",
                             accuracy: Double = 1.6, line: UInt = #line) {
        for (a, b) in zip(pixel, color) { XCTAssertEqual(Double(a), b, accuracy: accuracy, note, line: line) }
    }

    /// An image of these colours, pixel after pixel, all with this alpha.
    private func image(_ width: Int, _ height: Int, alpha: UInt8 = 255, _ colors: RGB...) -> VTImage {
        VTImage(width: width, height: height, pixels: (0..<width * height).flatMap { index -> [UInt8] in
            let color = colors[index % colors.count]
            return [color.r, color.g, color.b].map { UInt8((Int($0) * Int(alpha) + 127) / 255) } + [alpha]
        })
    }

    private func drawing(_ image: VTImage, _ x: Int, _ y: Int, _ width: Int, _ height: Int, z: Int = 0,
                         source: SIMD4<Float>? = nil) -> VTImageDrawing {
        VTImageDrawing(id: 1, image: image, place: SIMD4(Float(x), Float(y), Float(width), Float(height)),
                       source: source ?? SIMD4(0, 0, Float(image.width), Float(image.height)), z: z)
    }

    func testImages() throws {
        let red = RGB(200, 30, 40), blue = RGB(20, 60, 210)
        var frame = frame(["", ""])
        (frame.left, frame.top) = (3, 5)
        frame.textures = VTImageTextures()
        // Two pixels, each ten large, a little into the grid.
        frame.images = [drawing(image(2, 1, red, blue), 4, 6, 20, 10)]
        let shown = try render(frame)
        // In the middle of each: between them the colours run into each other.
        assertPixel(shown[3 + 4 + 2, 5 + 6 + 5], try self.shown(red), "red")
        assertPixel(shown[3 + 4 + 17, 5 + 6 + 5], try self.shown(blue), "blue")
        for (x, y) in [(6, 16), (27, 16), (15, 10), (15, 21)] { assertPixel(shown[x, y], try self.shown(scheme.background), "\(x) \(y)") }
        // A part of it; past the grid it goes on in the padding.
        frame.images = [drawing(image(2, 1, red, blue), -3, 0, 6, 6, source: SIMD4(1.5, 0, 0.5, 1))]
        assertPixel(try render(frame)[0, 5], try self.shown(blue), "blue")
        // Half transparent, over the background in the colours of the screen.
        frame.images = [drawing(image(1, 1, alpha: 128, red), 0, 0, 10, 10)]
        let mixed = zip(try self.shown(red), try self.shown(scheme.background)).map { $0 * 128 / 255 + $1 * 127 / 255 }
        assertPixel(try render(frame)[8, 10], mixed, accuracy: 2.5)
        // Rows as well as columns.
        frame.images = [drawing(image(2, 2, red, blue, blue, red), 0, 0, 20, 20)]
        let four = try render(frame)
        for (x, y, color) in [(5, 7, red), (20, 7, blue), (5, 22, blue), (20, 22, red)] {
            assertPixel(four[x, y], try self.shown(color), "\(x) \(y)")
        }
        // No images without a place for their textures.
        frame.textures = nil
        assertPixel(try render(frame)[8, 10], try self.shown(scheme.background))
    }

    func testTheLayersOfImages() throws {
        let red = RGB(200, 30, 40), green = RGB(30, 180, 60)
        // A cell with a background, one without, and a full block.
        var frame = frame(["\u{1B}[48;2;30;180;60m \u{1B}[0m \u{1B}[38;2;30;180;60m\u{2588}"])
        frame.textures = VTImageTextures()
        let image = image(1, 1, red)
        func colors(_ z: Int) throws -> [[Int]] {
            frame.images = [drawing(image, 0, 0, 4 * width, height, z: z)]
            let shown = try render(frame)
            return (0..<4).map { shown[$0 * width + width / 2, height / 2] }
        }
        func check(_ z: Int, _ expected: [RGB], line: UInt = #line) throws {
            for (pixel, color) in zip(try colors(z), expected) { assertPixel(pixel, try shown(color), "\(z)", line: line) }
        }
        try check(Int(Int32.min), [green, red, green, red])
        try check(-1, [red, red, green, red])
        try check(0, [red, red, red, red])
        // One of each at once, the lowest first.
        let blue = RGB(20, 60, 210), low = drawing(image, 0, 0, 4 * width, height, z: Int(Int32.min))
        frame.images = [low, drawing(self.image(1, 1, blue), 0, 0, 2 * width, height, z: -1), drawing(image, 0, 0, width, height, z: 3)]
        let all = try render(frame)
        for (column, color) in [red, blue, green, red].enumerated() {
            assertPixel(all[column * width + width / 2, height / 2], try shown(color), "\(column)")
        }
        // Several of one image, and others between them.
        let other = self.image(1, 1, blue)
        frame.images = [image, image, other, image].enumerated().map { drawing($1, $0 * width, 0, width, height) }
        let row = try render(frame)
        for (column, color) in [red, red, blue, red].enumerated() {
            assertPixel(row[column * width + width / 2, height / 2], try shown(color), "\(column)")
        }
    }

    func testTexturesOfImages() throws {
        let red = RGB(200, 30, 40), images = (0..<3).map { _ in image(4, 4, red) }
        var frame = frame([""]), gone: VTImage? = image(4, 4, red)
        let textures = VTImageTextures(unseenLimit: 2 * 64)
        frame.textures = textures
        func show(_ images: [VTImage]) throws {
            frame.images = images.map { drawing($0, 0, 0, 4, 4) }
            _ = try render(frame)
        }
        try show([images[0]])
        let first = try XCTUnwrap(textures[images[0]])
        try show([images[1]])
        // Kept while it is not shown, and not sent again.
        try show([images[0]])
        XCTAssertTrue(textures[images[0]] === first)
        // Two at most, those shown last.
        try show([images[2]])
        try show([gone!])
        XCTAssertEqual(images.map { textures[$0] != nil }, [true, false, true])
        // One that the terminal has no more goes at once.
        gone = nil
        try show([])
        XCTAssertEqual(textures.count, 2)
        textures.removeAll()
        XCTAssertEqual(textures.count, 0)
    }

    func testImagesPaintOnlySoMuch() throws {
        let red = RGB(200, 30, 40), low = image(1, 1, red), high = image(1, 1, alpha: 0, red)
        var frame = frame(["", ""])
        frame.textures = VTImageTextures()
        func isLowDrawn(below count: Int, height: Int) throws -> Bool {
            frame.images = [drawing(low, 0, 0, 9, 9)] + (0..<count).map { _ in drawing(high, -50, -50, 100 + 4 * width, height) }
            _ = try render(frame)
            return frame.textures?[low] != nil
        }
        let most = Int(VTMetalRenderer.maxImageLayers)
        XCTAssertFalse(try isLowDrawn(below: most, height: 1000))
        // What is outside does not count.
        frame.textures?.removeAll()
        XCTAssertTrue(try isLowDrawn(below: most * 4, height: 50))
    }

    /// Where Metal puts the fields of the structures in VTMetalShaders.
    func testLayoutMatchesTheShaders() {
        typealias Uniforms = VTMetalRenderer.Uniforms
        typealias Instance = VTMetalRenderer.Instance
        XCTAssertEqual([\Uniforms.screenSize, \.cellSize, \.padding, \.gridSize, \.cursorPosition, \.cursorText,
                        \.background, \.minimumContrast, \.cursorCells, \.extends].map { MemoryLayout<Uniforms>.offset(of: $0) },
                       [0, 8, 16, 24, 28, 32, 36, 40, 44, 48])
        XCTAssertEqual([\Instance.position, \.size, \.bearings, \.cell, \.color, \.flags]
            .map { MemoryLayout<Instance>.offset(of: $0) }, [0, 4, 8, 12, 16, 20])
        XCTAssertEqual(MemoryLayout<VTMetalRenderer.Instance>.stride, 24)
        XCTAssertEqual(MemoryLayout<VTMetalRenderer.Uniforms>.stride, 56)
        XCTAssertEqual(MemoryLayout<VTMetalRenderer.ImageInstance>.stride, 32)
    }

    func testBackgroundsAndPadding() throws {
        var frame = frame(["\u{1B}[48;2;255;0;0m \u{1B}[48;2;0;128;255m ", "\u{1B}[3C\u{1B}[42m "])
        (frame.left, frame.top) = (5, 7)
        let image = try render(frame)
        let screen = try shown(scheme.background)
        var colors = Array(repeating: Array(repeating: screen, count: 4), count: 2)
        colors[0][0] = try shown(RGB(255, 0, 0))
        colors[0][1] = try shown(RGB(0, 128, 255))
        colors[1][3] = try shown(scheme.palette[2])
        for y in 0..<2 * height + 14 {
            for x in 0..<4 * width + 10 {
                let inside = x >= 5 && y >= 7 && x < 5 + 4 * width && y < 7 + 2 * height
                let expected = inside ? colors[(y - 7) / height][(x - 5) / width] : screen
                let pixel = image[x, y]
                if zip(pixel, expected).contains(where: { abs(Double($0) - $1) > 1.6 }) || image.alpha(x, y) != 255 {
                    return XCTFail("\(x),\(y): \(pixel), not \(expected)")
                }
            }
        }
    }

    /// `window-padding-color`: the sides that extend show the nearest cell, corners the one in the corner.
    func testPaddingWithTheCellsColours() throws {
        var frame = frame(["\u{1B}[41m  \u{1B}[42m  ", "\u{1B}[43m \u{1B}[m  \u{1B}[44m "])
        (frame.left, frame.top) = (5, 7)
        let screen = try shown(scheme.background), color = try (1...4).map { try shown(scheme.palette[$0]) }
        let right = 4 * width + 9, bottom = 2 * height + 13
        let points = [(0, 0), (right, 0), (0, bottom), (right, bottom), (0, 10), (right, 10), (6, 0), (6, bottom), (6 + width, bottom)]
        func check(_ sides: VTMetalRenderer.Sides, _ expected: [[Double]], line: UInt = #line) throws {
            frame.extends = sides
            let image = try render(frame)
            for ((x, y), color) in zip(points, expected) { assertPixel(image[x, y], color, "\(x),\(y)", line: line) }
        }
        try check([], Array(repeating: screen, count: 9))
        try check([.left, .right, .top, .bottom],
                  [color[0], color[1], color[2], color[3], color[0], color[1], color[0], color[2], screen])
        // A corner needs both of its sides.
        try check([.left, .top], [color[0], screen, screen, screen, color[0], screen, color[0], screen, screen])
        try check([.right, .bottom], [screen, screen, screen, color[3], screen, color[1], screen, color[2], screen])
    }

    /// Every pixel of a letter is its mask between the background and the text colour.
    func testAGlyphIsItsMask() throws {
        var frame = frame([" g"])
        let plain = try render(frame)
        // The padding moves it as it is.
        (frame.left, frame.top) = (3, 7)
        let moved = try render(frame)
        for y in 0..<height {
            for x in 0..<4 * width { XCTAssertEqual(moved[x + 3, y + 7], plain[x, y]) }
        }
        let image = plain
        let glyph = frame.rows[0].glyphs[0].glyph
        let text = try shown(scheme.foreground), screen = try shown(scheme.background)
        var covered = 0
        for y in 0..<height {
            for x in 0..<4 * width {
                let column = x - width - glyph.offsetX, line = y - (height - glyph.offsetY)
                var mask = 0.0
                if (0..<glyph.region.width).contains(column), (0..<glyph.region.height).contains(line) {
                    let at = (glyph.region.y + line) * glyphs.grayscale.size + glyph.region.x + column
                    mask = Double(glyphs.grayscale.data[at]) / 255
                }
                covered += mask > 0 ? 1 : 0
                assertPixel(image[x, y], zip(text, screen).map { $0 * mask + $1 * (1 - mask) }, "\(x),\(y)")
            }
        }
        XCTAssertGreaterThan(covered, 50)
    }

    func testAColourGlyphAndFaintText() throws {
        let image = try render(frame(["😀\u{1B}[2m█"]))
        let screen = try shown(scheme.background)
        // Its yellow, somewhere in the middle.
        let middle = image[width, height / 2]
        XCTAssertGreaterThan(middle[0], 150)
        XCTAssertGreaterThan(middle[0], middle[2] + 60)
        // Its edge as Core Graphics blended it into the atlas.
        let glyph = builder.draw(row("😀", columns: 4), colors: scheme).glyphs[0].glyph, atlas = glyphs.color
        var edge = 0
        for y in 0..<glyph.region.height {
            for x in 0..<glyph.region.width {
                let at = ((glyph.region.y + y) * atlas.size + glyph.region.x + x) * 4
                let alpha = Double(atlas.data[at + 3]) / 255
                edge += alpha > 0.1 && alpha < 0.9 ? 1 : 0
                assertPixel(image[glyph.offsetX + x, height - glyph.offsetY + y],
                            (0..<3).map { Double(atlas.data[at + 2 - $0]) + screen[$0] * (1 - alpha) })
            }
        }
        XCTAssertGreaterThan(edge, 20)
        // At its corner the background.
        assertPixel(image[0, 0], screen)
        // Faint: half of the text's colour.
        let text = try shown(scheme.foreground)
        assertPixel(image[2 * width + width / 2, height / 2], zip(text, screen).map { ($0 * 128 + $1 * 127) / 255 })
    }

    func testCursors() throws {
        let row = row("█水", columns: 4)
        var frame = VTMetalRenderer.Frame(columns: 4, rows: [builder.draw(row, colors: scheme)],
                                          background: scheme.background)
        var colors = scheme
        colors.cursor = .color(RGB(255, 0, 0))
        colors.cursorText = .color(RGB(0, 0, 255))
        func cursor(_ style: VTCursorStyle, _ column: Int) throws -> Image {
            frame.cursor = (0, try XCTUnwrap(builder.cursor(style, at: column, in: row, colors: colors)))
            return try render(frame)
        }
        let red = try shown(RGB(255, 0, 0)), text = try shown(scheme.foreground)
        // The text under a block is over it, in its own colour.
        assertPixel(try cursor(.block, 0)[width / 2, height / 2], try shown(RGB(0, 0, 255)))
        // Over both cells of a wide character, and not beside them.
        let wide = try cursor(.block, 2)
        for x in [width, 3 * width - 1] { assertPixel(wide[x, 0], red) }
        assertPixel(wide[3 * width, 0], try shown(scheme.background))
        assertPixel(wide[width / 2, height / 2], text)
        // A bar is over the text, which keeps its colour; its left half is on the cell before.
        frame.left = 2
        let bar = try cursor(.bar, 1)
        assertPixel(bar[2 + width - 1, height / 2], red)
        assertPixel(bar[2 + width / 2, height / 2], text)
        assertPixel(try cursor(.bar, 0)[1, height / 2], red, "in the padding")
        frame.left = 0
        // The line under both cells of a wide character has the cursor's text colour, that in the row below its own.
        let lined = self.row("\u{1B}[4m水", columns: 4)
        frame.rows = Array(repeating: builder.draw(lined, colors: colors), count: 2)
        frame.left = 0
        frame.cursor = (0, try XCTUnwrap(builder.cursor(.block, at: 0, in: lined, colors: colors)))
        let line = try XCTUnwrap(frame.rows[0].glyphs.first).glyph, two = try render(frame)
        for x in [1, 2 * width - 2] {
            assertPixel(two[x, height - line.offsetY], try shown(RGB(0, 0, 255)))
            assertPixel(two[x, 2 * height - line.offsetY], text)
        }
        frame.rows = [builder.draw(row, colors: scheme)]
        frame.cursor = (0, try XCTUnwrap(builder.cursor(.bar, at: 0, in: row, colors: colors)))
        // Past the rows: not drawn.
        frame.cursor?.row = 1
        assertPixel(try render(frame)[0, height / 2], text)
    }

    func testMinimumContrast() throws {
        let dim = "\u{1B}[38;2;30;34;40m"
        var frame = frame([dim + "▁\u{1B}[4m \u{1B}[0;48;2;255;255;255;38;2;250;250;250;4m "])
        let underline = try XCTUnwrap(frame.rows[0].glyphs.last).glyph
        let y = height - underline.offsetY
        XCTAssertEqual(try render(frame)[width + 2, y], try render(frame)[width + 3, y])
        frame.minimumContrast = 3
        let image = try render(frame)
        assertPixel(image[width + 2, y], [255, 255, 255])
        assertPixel(image[2 * width + 2, y], [0, 0, 0])
        // Faint text counts as dimmer than its colour: this grey has a contrast of 5.5 on black, half of it 3.2.
        frame = self.frame(["\u{1B}[48;2;0;0;0;38;2;130;130;130;4m \u{1B}[2m "])
        frame.minimumContrast = 4.5
        let faint = try render(frame)
        assertPixel(faint[2, y], try shown(RGB(130, 130, 130)))
        assertPixel(faint[width + 2, y], [255, 255, 255])
        // The limit itself: this red has 3.3 on black.
        for (minimum, color) in [(3.2, try shown(RGB(200, 0, 0))), (3.4, [255, 255, 255])] {
            frame = self.frame(["\u{1B}[48;2;0;0;0;38;2;200;0;0;4m "])
            frame.minimumContrast = Float(minimum)
            assertPixel(try render(frame)[2, y], color, "\(minimum)")
        }
        // Box drawing and blocks keep theirs.
        assertPixel(image[2, height - 1], try shown(RGB(30, 34, 40)))
    }

    /// Glyphs found later, and an atlas that grew, reach the texture; the glyphs drawn before stay as they were.
    func testTheAtlasIsUploadedAgain() throws {
        let first = try render(frame(["g"], columns: 80))
        let size = glyphs.grayscale.size
        let many = String(String.UnicodeScalarView((0x4E00..<0x4E00 + 1200).compactMap(Unicode.Scalar.init)))
        var rows = [builder.draw(row("g", columns: 80), colors: scheme)]
        for start in stride(from: 0, to: 1200, by: 40) {
            let text = String(many.dropFirst(start).prefix(40))
            rows.append(builder.draw(row(text, columns: 80), colors: scheme))
        }
        XCTAssertGreaterThan(glyphs.grayscale.size, size)
        let image = try render(.init(columns: 80, rows: rows, background: scheme.background))
        XCTAssertEqual(Array(image.bytes.prefix(first.bytes.count)), first.bytes)
        // The last character's own pixels.
        let last = rows[30].glyphs[39], region = last.glyph.region
        let left = last.column * width + last.glyph.offsetX, top = 31 * height - last.glyph.offsetY
        var difference = 0
        for y in 0..<region.height {
            let line = (region.y + y) * glyphs.grayscale.size + region.x
            for x in 0..<region.width where glyphs.grayscale.data[line + x] == 255 {
                let pixel = image[left + x, top + y]
                difference = max(difference, abs(pixel[0] - pixel[1]))
                XCTAssertGreaterThan(pixel[0], 200)
            }
        }
        XCTAssertLessThan(difference, 4)
        // Another cache starts over.
        try makeBuilder()
        XCTAssertEqual(try render(frame(["g"], columns: 80)).bytes, first.bytes)
    }

    func testARowShorterOrLongerThanTheGrid() throws {
        var frame = frame(["\u{1B}[41mabcdefgh"], columns: 8)
        frame.columns = 4
        frame.rows.append(.init())
        frame.rows.append(builder.draw(row("\u{1B}[41m█", columns: 1), colors: scheme))
        let image = try render(frame)
        assertPixel(image[4 * width - 1, 0], try shown(scheme.palette[1]))
        assertPixel(image[0, height], try shown(scheme.background))
        assertPixel(image[width + 1, 2 * height + 1], try shown(scheme.background))
        frame.rows = []
        frame.columns = 0
        (frame.left, frame.top) = (4, 4)
        assertPixel(try render(frame)[0, 0], try shown(scheme.background))
    }
}
