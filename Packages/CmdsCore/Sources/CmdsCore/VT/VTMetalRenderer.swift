#if canImport(Metal)
import Foundation
import Metal

/// Draws a terminal's rows with Metal (#1047 stage 4 step 4), as libghostty's `renderer/Metal.zig` does: one pass
/// with the backgrounds, then every glyph, line and the cursor as rectangles from the glyph atlases, and images below, between
/// and above them.
///
/// Used from one thread, the one its glyph cache is used from.
public final class VTMetalRenderer {
    /// What a frame shows. Sizes are in pixels.
    public struct Frame {
        public var columns: Int
        /// From the top; a row with fewer backgrounds than `columns` shows the screen's there.
        public var rows: [VTRowDrawing]
        public var cursor: (row: Int, drawing: VTCursorDrawing)?
        public var background: VTColorScheme.RGB
        /// Where the grid starts, from the target's top left.
        public var left = 0
        public var top = 0
        /// Where the padding has the colours of the cells beside it.
        public var extends: Sides = []
        /// `minimum-contrast`: text, lines and a cursor with less against the background turn black or white. 1: never.
        public var minimumContrast: Float = 1
        /// In the order they are drawn.
        var images: [VTImageDrawing] = []
        /// The terminal's; without it no images are drawn.
        var textures: VTImageTextures?

        public init(columns: Int, rows: [VTRowDrawing], background: VTColorScheme.RGB) {
            self.columns = columns
            self.rows = rows
            self.background = background
        }
    }

    public struct Sides: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        // As in VTMetalShaders.
        public static let left = Sides(rawValue: 1), right = Sides(rawValue: 2)
        public static let top = Sides(rawValue: 4), bottom = Sides(rawValue: 8)
        /// No sides, only sent with them: which half of the backgrounds is drawn, with images between the two.
        static let onlyScreen = Sides(rawValue: 16), onlyCells = Sides(rawValue: 32)
    }

    /// The target's format; its colour space is Display P3 (`CGColorSpace.displayP3`).
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm

    // Both laid out as in VTMetalShaders.
    struct Uniforms {
        var screenSize, cellSize, padding: SIMD2<Float>
        var gridSize, cursorPosition: SIMD2<UInt16>
        var cursorText, background: SIMD4<UInt8>
        var minimumContrast: Float
        /// 0 without a block cursor.
        var cursorCells: UInt32
        var extends: UInt32
    }

    struct Instance {
        static let colorAtlas: UInt32 = 1, keepsColor: UInt32 = 2, isCursor: UInt32 = 4
        var position, size: SIMD2<UInt16>
        var bearings: SIMD2<Int16>
        var cell: SIMD2<UInt16>
        var color: SIMD4<UInt8>
        var flags: UInt32

        init(_ glyph: VTRowDrawing.Glyph, row: Int, isCursor: Bool = false) {
            let region = glyph.glyph.region
            position = SIMD2(UInt16(clamping: region.x), UInt16(clamping: region.y))
            size = SIMD2(UInt16(clamping: region.width), UInt16(clamping: region.height))
            bearings = SIMD2(Int16(clamping: glyph.glyph.offsetX), Int16(clamping: glyph.glyph.offsetY))
            cell = SIMD2(UInt16(clamping: glyph.column), UInt16(clamping: row))
            color = VTMetalRenderer.pack(glyph.color, glyph.alpha)
            flags = (glyph.glyph.isColor ? Self.colorAtlas : 0) | (glyph.keepsColor ? Self.keepsColor : 0)
                | (isCursor ? Self.isCursor : 0)
        }
    }

    struct ImageInstance {
        /// x, y, width and height.
        var place, source: SIMD4<Float>
    }

    /// How many times images may paint the whole target in a frame.
    static let maxImageLayers: Float = 64

    /// Buffers of frames the GPU is done with, for the next ones.
    private final class Pool: @unchecked Sendable {
        private let lock = NSLock()
        private var free: [MTLBuffer] = []

        func take(_ device: MTLDevice, bytes: Int) -> MTLBuffer? {
            lock.lock()
            let found = free.firstIndex { $0.length >= bytes }.map { free.remove(at: $0) }
            // Too small for the grid now: replaced by a larger one.
            if found == nil, !free.isEmpty { free.removeFirst() }
            lock.unlock()
            return found ?? device.makeBuffer(length: max(bytes + bytes / 2, 4096), options: .storageModeShared)
        }

        func give(_ buffers: [MTLBuffer]) {
            lock.lock()
            // Those of three frames.
            free = Array((free + buffers).suffix(9))
            lock.unlock()
        }
    }

    /// An atlas on the GPU, and the state of the atlas it shows.
    private struct AtlasTexture {
        var texture: MTLTexture?
        var resized = 0
        /// How many of the atlas's `written` it has.
        var written = 0
    }

    public let device: MTLDevice
    private let pipelines: Pipelines
    private let pool = Pool()
    private var grayscale = AtlasTexture()
    private var color = AtlasTexture()
    private weak var uploaded: VTGlyphCache?
    private var instances: [Instance] = []
    private var backgrounds: [SIMD4<UInt8>] = []

    private struct Pipelines {
        let background: MTLRenderPipelineState
        /// The cells' backgrounds over images.
        let cells: MTLRenderPipelineState
        let glyph: MTLRenderPipelineState
        let image: MTLRenderPipelineState
    }

    private static let compiling = NSLock()
    /// By the device's `registryID`; under `compiling`.
    nonisolated(unsafe) private static var compiled: [UInt64: Pipelines] = [:]

    /// The first one for a device compiles the shaders: half a second the first time on a Mac (the system keeps the
    /// result), so make it on another thread before the first frame is due.
    public init(device: MTLDevice) throws {
        self.device = device
        pipelines = try Self.compiling.withLock {
            if let made = Self.compiled[device.registryID] { return made }
            let made = try Self.compile(for: device)
            Self.compiled[device.registryID] = made
            return made
        }
    }

    private static func compile(for device: MTLDevice) throws -> Pipelines {
        let library = try device.makeLibrary(source: VTMetalShaders.source, options: nil)
        func pipeline(_ vertex: String, _ fragment: String, blends: Bool) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = Self.pixelFormat
            // Colours are premultiplied.
            target.isBlendingEnabled = blends
            target.sourceRGBBlendFactor = .one
            target.sourceAlphaBlendFactor = .one
            target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        return Pipelines(background: try pipeline("screen_vertex", "background_fragment", blends: false),
                         cells: try pipeline("screen_vertex", "background_fragment", blends: true),
                         glyph: try pipeline("glyph_vertex", "glyph_fragment", blends: true),
                         image: try pipeline("image_vertex", "image_fragment", blends: true))
    }

    /// Adds `frame` to `commands`, over all of `target` (a render target in `pixelFormat`). The rows must come from
    /// the builder of `glyphs`. False when the GPU has no memory for it: nothing was added, and the screen still
    /// has to be drawn.
    public func draw(_ frame: Frame, glyphs: VTGlyphCache, to target: MTLTexture,
                     in commands: MTLCommandBuffer) -> Bool {
        if uploaded !== glyphs {
            (grayscale, color, uploaded) = (AtlasTexture(), AtlasTexture(), glyphs)
        }
        guard upload(glyphs.grayscale, to: &grayscale), upload(glyphs.color, to: &color) else { return false }

        let columns = min(max(frame.columns, 0), Int(UInt16.max))
        backgrounds.removeAll(keepingCapacity: true)
        instances.removeAll(keepingCapacity: true)
        let cursor = frame.cursor.flatMap { frame.rows.indices.contains($0.row) ? $0 : nil }
        // A block is under the text, the other cursors over it.
        let block = cursor?.drawing.text
        if let cursor, block != nil { add(cursor.drawing.glyph, row: cursor.row, columns, isCursor: true) }
        for (index, row) in frame.rows.enumerated() {
            for background in row.backgrounds.prefix(columns) {
                backgrounds.append(Self.pack(background.color, background.alpha))
            }
            backgrounds.append(contentsOf: repeatElement(.zero, count: (index + 1) * columns - backgrounds.count))
            for glyph in row.glyphs { add(glyph, row: index, columns) }
        }
        if let cursor, block == nil { add(cursor.drawing.glyph, row: cursor.row, columns, isCursor: true) }

        // What a frame may paint has a limit, as all terminals wait for it: images below so many others are left out, and so is one
        // the GPU has no memory for.
        let width = Float(target.width), height = Float(target.height)
        var room = width * height * Self.maxImageLayers
        let shown = Array(frame.images.reversed().prefix { image in
            let (x, y) = (image.place.x + Float(frame.left), image.place.y + Float(frame.top))
            room -= max(min(x + image.place.z, width) - max(x, 0), 0) * max(min(y + image.place.w, height) - max(y, 0), 0)
            return room >= 0
        }.reversed())
        frame.textures?.prepare(shown.map(\.image), device)
        let images = shown.filter { frame.textures?[$0.image] != nil }
        let places = images.map { ImageInstance(place: $0.place, source: $0.source) }

        guard let cells = buffer(backgrounds), let rectangles = buffer(instances), let imagePlaces = buffer(places) else { return false }
        let buffers = [cells, rectangles, imagePlaces]
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            pool.give(buffers)
            return false
        }
        var uniforms = Uniforms(
            screenSize: SIMD2(Float(target.width), Float(target.height)),
            cellSize: SIMD2(Float(glyphs.metrics.cellWidth), Float(glyphs.metrics.cellHeight)),
            padding: SIMD2(Float(frame.left), Float(frame.top)),
            gridSize: SIMD2(UInt16(clamping: columns), UInt16(clamping: frame.rows.count)),
            cursorPosition: SIMD2(UInt16(clamping: block?.columns.lowerBound ?? 0), UInt16(clamping: cursor?.row ?? 0)),
            cursorText: Self.pack(block?.color ?? frame.background, 255),
            background: Self.pack(frame.background, 255),
            minimumContrast: frame.minimumContrast,
            cursorCells: block.map { UInt32(clamping: $0.columns.upperBound &- $0.columns.lowerBound &+ 1) } ?? 0,
            extends: frame.extends.rawValue)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBuffer(cells, offset: 0, index: 2)
        func drawBackground(_ pipeline: MTLRenderPipelineState, _ part: Sides) {
            uniforms.extends = frame.extends.union(part).rawValue
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        /// Those of a layer; the ones of one image after another at once.
        func drawImages(_ layer: VTImageDrawing.Layer) {
            guard var next = images.firstIndex(where: { $0.layer == layer }) else { return }
            encoder.setRenderPipelineState(pipelines.image)
            while next < images.count, images[next].layer == layer {
                let first = next, image = images[next].image
                while next < images.count, images[next].layer == layer, images[next].image === image { next += 1 }
                encoder.setVertexBuffer(imagePlaces, offset: first * MemoryLayout<ImageInstance>.stride, index: 0)
                encoder.setFragmentTexture(frame.textures?[image], index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: next - first)
            }
        }
        if images.first?.layer == .belowBackgrounds {
            drawBackground(pipelines.background, .onlyScreen)
            drawImages(.belowBackgrounds)
            drawBackground(pipelines.cells, .onlyCells)
        } else {
            drawBackground(pipelines.background, [])
        }
        drawImages(.belowText)
        if !instances.isEmpty {
            encoder.setRenderPipelineState(pipelines.glyph)
            encoder.setVertexBuffer(rectangles, offset: 0, index: 0)
            encoder.setVertexBuffer(cells, offset: 0, index: 2)
            encoder.setFragmentTexture(grayscale.texture, index: 0)
            encoder.setFragmentTexture(color.texture, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: instances.count)
        }
        drawImages(.aboveText)
        encoder.endEncoding()
        commands.addCompletedHandler { [pool] _ in pool.give(buffers) }
        return true
    }

    /// A glyph past the last column belongs to cells the grid no longer has.
    private func add(_ glyph: VTRowDrawing.Glyph, row: Int, _ columns: Int, isCursor: Bool = false) {
        guard glyph.column >= 0, glyph.column < columns, !glyph.glyph.isEmpty else { return }
        instances.append(Instance(glyph, row: row, isCursor: isCursor))
    }

    private func buffer<T>(_ values: [T]) -> MTLBuffer? {
        let bytes = values.count * MemoryLayout<T>.stride
        guard let buffer = pool.take(device, bytes: bytes) else { return nil }
        values.withUnsafeBytes {
            if let base = $0.baseAddress { buffer.contents().copyMemory(from: base, byteCount: bytes) }
        }
        return buffer
    }

    /// Sends the glyphs that are new. A frame the GPU still draws may use the same texture: no glyph it shows is
    /// written again. A grown atlas gets a new texture.
    private func upload(_ atlas: VTGlyphAtlas, to shown: inout AtlasTexture) -> Bool {
        let depth = atlas.format.depth
        func send(_ region: VTGlyphAtlas.Region, to texture: MTLTexture) {
            atlas.data.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(region.x, region.y, region.width, region.height), mipmapLevel: 0,
                                withBytes: $0.baseAddress! + (region.y * atlas.size + region.x) * depth,
                                bytesPerRow: atlas.size * depth)
            }
        }
        if let texture = shown.texture, shown.resized == atlas.resized, shown.written <= atlas.written.count {
            for region in atlas.written[shown.written...] { send(region, to: texture) }
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: atlas.format == .grayscale ? .r8Unorm : .bgra8Unorm,
                width: atlas.size, height: atlas.size, mipmapped: false)
            descriptor.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: descriptor) else { return false }
            send(.init(x: 0, y: 0, width: atlas.size, height: atlas.size), to: texture)
            shown = AtlasTexture(texture: texture, resized: atlas.resized)
        }
        shown.written = atlas.written.count
        return true
    }

    private static func pack(_ color: VTColorScheme.RGB, _ alpha: UInt8) -> SIMD4<UInt8> {
        SIMD4(color.r, color.g, color.b, alpha)
    }
}
#endif
