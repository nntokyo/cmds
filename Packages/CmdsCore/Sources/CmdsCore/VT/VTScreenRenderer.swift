#if os(macOS)
import CoreVideo
import Foundation
import IOSurface
import Metal

/// Turns a session's screen into images (#1047 stage 4 step 4). Reading the screen, finding fonts, shaping and
/// encoding happen on a queue of its own, as on libghostty's renderer thread; the caller only shows the surfaces
/// (`CALayer.contents`), so the main thread waits for none of it.
///
/// One frame is made at a time: what is asked for meanwhile becomes one more frame, of the screen as it is then.
public final class VTScreenRenderer: @unchecked Sendable {
    /// Everything but the screen itself. Sizes are in pixels.
    public struct Options: Equatable, Sendable {
        public var width: Int
        public var height: Int
        /// Where the grid starts.
        public var left = 0
        public var top = 0
        /// None, or none that is installed: the built-in font.
        public var fonts: VTFontFamilies
        public var builtInFonts: VTBuiltInFonts?
        /// The cells the view counts with; nil: the font's as it is now. Another font may have the family's name by the
        /// time a terminal draws (one was installed meanwhile): glyphs are shared only by terminals with the same cells.
        public var metrics: VTFontMetrics?
        public var fontPoints: Double
        public var scale: Double
        /// The user's; the program's take their place.
        public var colors: VTColorScheme
        /// The cursor of a program that asked for none (`cursor-style`).
        public var cursorStyle = VTCursorStyle.block
        /// `cursor-opacity`, while it is focused.
        public var cursorAlpha: UInt8 = 255
        public var paddingColor = VTPaddingColor.background
        public var minimumContrast: Float = 1
        public var isFocused = false
        /// A blinking cursor is in its visible half.
        public var isBlinkOn = true
        /// What an input method is composing at the cursor.
        public var composing = ""
        /// The viewport cell whose link is underlined.
        public var pointer: VTSelection.Point?

        public init(width: Int, height: Int, fonts: VTFontFamilies, fontPoints: Double, scale: Double,
                    colors: VTColorScheme) {
            self.width = width
            self.height = height
            self.fonts = fonts
            self.fontPoints = fontPoints
            self.scale = scale
            self.colors = colors
        }
    }

    public struct Image: @unchecked Sendable {
        /// Display P3, as large as the options asked. Give it to a layer or copy it before the next one comes:
        /// it is drawn into again once no process uses it (`isInUse`; a mere reference does not count).
        public let surface: IOSurface
        /// `Options.scale`.
        public let scale: Double
        /// The cursor is shown and blinks: ask for a frame when its half is over.
        public let cursorBlinks: Bool
        /// `Options.pointer`, and whether it is over a link.
        public let pointer: VTSelection.Point?
        public let pointerIsOnLink: Bool
        /// The program may have set it.
        public let background: VTColorScheme.RGB
    }

    /// A font at one size with its glyphs, for every terminal that uses it.
    private final class Fonts {
        let builder: VTRowBuilder
        let renderer: VTMetalRenderer

        init?(_ key: Key, device: MTLDevice) {
            guard let renderer = try? VTMetalRenderer(device: device) else { return nil }
            let resolver = VTFontResolver(families: key.families, points: key.points, scale: key.scale, builtIn: key.builtIn)
            builder = VTRowBuilder(resolver: resolver, metrics: key.metrics
                ?? VTFontMetrics(families: key.families, points: key.points, scale: key.scale, builtIn: key.builtIn))
            self.renderer = renderer
        }

        struct Key: Hashable {
            var families: VTFontFamilies
            var builtIn: VTBuiltInFonts?
            var metrics: VTFontMetrics?
            var points: Double
            var scale: Double
        }
    }

    private struct WeakFonts { weak var fonts: Fonts? }

    /// All terminals draw on this queue: the glyphs are shared, and a frame takes a few milliseconds at most once its
    /// characters' fonts are found. Finding many new ones (a page of rare letters) holds up the others meanwhile.
    private static let queue = DispatchQueue(label: "cmds.vt.renderer", qos: .userInteractive,
                                             autoreleaseFrequency: .workItem)
    // On the queue only.
    nonisolated(unsafe) private static var shared: [Fonts.Key: WeakFonts] = [:]

    private let session: VTSession
    private let commands: MTLCommandQueue
    private let deliver: @MainActor (Image) -> Void

    private let lock = NSLock()
    private var wanted: Options?
    /// Counts `releaseImages`: a frame begun before is not shown any more.
    private var releases = 0
    private var isBusy = false
    /// What the image on the view was made with; nil once `releaseImages` was called.
    private var shownOptions: Options?

    // On the queue only.
    private var fonts: (key: Fonts.Key, fonts: Fonts)?
    /// `image`: which of `imagesMade` is on it.
    private var surfaces: [(surface: IOSurface, texture: MTLTexture, image: Int)] = []
    private var last: IOSurface?
    /// The two images made last, while the terminal stays as it was: a cursor that blinks changes from one to the other.
    private var kept: [Kept] = []
    private struct Kept {
        var options: Options
        var state: VTSession.DrawingState
        var image: Image
        /// Which of `imagesMade` it is.
        var number: Int
    }
    /// The state is looked at again soon, as the last image shows the lock of a password prompt.
    private var watchesPrompt = false
    /// The next frame of an animation, when one is due: the last one asked for.
    private var nextFrame: DispatchWorkItem?
    /// Frames in a row the GPU could not make.
    private var failures = 0
    private let textures = VTImageTextures()
    private var drawn: (colors: VTColorScheme, rows: [VTRowBuilder.Row], drawings: [VTRowDrawing])?

    /// For tests: rows that were not kept, and images that were made.
    private(set) var rowsDrawn = 0
    private(set) var imagesMade = 0
    var textureCount: Int { Self.queue.sync { textures.count } }
    func sharesFonts(with other: VTScreenRenderer) -> Bool {
        Self.queue.sync { fonts != nil && fonts?.fonts === other.fonts?.fonts }
    }

    /// `deliver` gets each image on the main thread. Nil without a GPU.
    public init?(session: VTSession, deliver: @escaping @MainActor (Image) -> Void) {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { return nil }
        self.session = session
        self.commands = commands
        self.deliver = deliver
    }

    /// Asks for an image of the screen. While one is being made only the last request counts.
    public func draw(_ options: Options) {
        let starts = lock.withLock {
            wanted = options
            defer { isBusy = true }
            return !isBusy
        }
        if starts { Self.queue.async { self.drawWanted() } }
    }

    /// An image at once, for a view that shows again and has none left (as cmds does with libghostty, #1171): waits for
    /// it. Nil when nothing can be shown.
    public func image(_ options: Options) -> Image? {
        Self.queue.sync {
            _ = playImages()
            guard let (image, _, buffer) = try? encode(options) else { return nil }
            buffer.commit()
            buffer.waitUntilCompleted()
            return buffer.status == .completed ? image : nil
        }
    }

    /// Lets go of the images and the kept rows of a terminal nobody sees.
    public func releaseImages() {
        lock.withLock {
            (wanted, shownOptions) = (nil, nil)
            releases += 1
        }
        Self.queue.async {
            self.nextFrame?.cancel()
            self.nextFrame = nil
            (self.surfaces, self.last, self.drawn, self.kept) = ([], nil, nil, [])
            self.textures.removeAll()
        }
    }

    private func drawWanted() {
        let (options, releases) = lock.withLock {
            defer { wanted = nil }
            if wanted == nil { isBusy = false }
            return (wanted, self.releases)
        }
        guard let options else { return }
        let due = playImages()
        let current = session.drawingState
        if let same = kept.first(where: { $0.state == current && $0.options == options }) {
            last = same.image.surface
            return show(same, releases, nextFrame: due)
        }
        do {
            guard let (image, state, buffer) = try encode(options) else { return Self.queue.async { self.drawWanted() } }
            let made = Kept(options: options, state: state, image: image, number: imagesMade)
            buffer.addCompletedHandler { buffer in
                guard buffer.status == .completed else { return Self.queue.async { self.drawAgain(options, releases) } }
                self.show(made, releases, nextFrame: due)
            }
            buffer.commit()
        } catch {
            drawAgain(options, releases)
        }
    }

    /// Delivers an image, new or kept, and keeps it; unless `releaseImages` came meanwhile.
    /// `nextFrame`: when an animation goes on.
    private func show(_ shown: Kept, _ releases: Int, nextFrame: DispatchTime?) {
        DispatchQueue.main.async {
            // Shown before the next frame starts, so frames are not made faster than they are taken.
            if self.lock.withLock({ self.releases == releases }) { MainActor.assumeIsolated { self.deliver(shown.image) } }
            Self.queue.async {
                self.failures = 0
                // Another image may be on the surface by now.
                if self.surfaces.contains(where: { $0.surface === shown.image.surface && $0.image == shown.number }) {
                    self.kept.removeAll { $0.state != shown.state || $0.image.surface === shown.image.surface }
                    self.kept = self.kept.suffix(1) + [shown]
                }
                let isShown = self.lock.withLock {
                    guard self.releases == releases else { return false }
                    self.shownOptions = shown.options
                    return true
                }
                if isShown {
                    if shown.state.readsPassword { self.watchPrompt() }
                    self.play(at: nextFrame)
                }
                self.drawWanted()
            }
        }
    }

    /// Lets the animations on the screen go on; when the next one does, but not more than 120 times a second. nil: none plays.
    private func playImages() -> DispatchTime? {
        let now = DispatchTime.now()
        return session.playImages(at: now.uptimeNanoseconds / 1_000_000).map { now + .milliseconds(Int(clamping: max($0, 8))) }
    }

    /// Asks for the image on the view again, unless another is being made (which then has its own options) or the view has let go of
    /// it. False: one is being made.
    private func drawShown() -> Bool {
        let (isBusy, starts) = lock.withLock {
            guard !self.isBusy, let shownOptions else { return (self.isBusy, false) }
            (wanted, self.isBusy) = (shownOptions, true)
            return (false, true)
        }
        if starts { drawWanted() }
        return !isBusy
    }

    /// Asks for an image when an animation goes on; at once when that has passed, as making this one took longer. Only the last
    /// request counts, and none is left once the images are released.
    private func play(at time: DispatchTime?) {
        nextFrame?.cancel()
        nextFrame = nil
        guard let time else { return }
        // An image being made asks for the next one itself.
        let next = DispatchWorkItem { [weak self] in _ = self?.drawShown() }
        nextFrame = next
        Self.queue.asyncAfter(deadline: time, execute: next)
    }

    /// A program shows its keys again without a word, and may stay silent: the lock must not stay (`termio/Exec.zig`
    /// asks as often, all the time).
    private func watchPrompt() {
        guard !watchesPrompt else { return }
        watchesPrompt = true
        Self.queue.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self] in
            guard let self else { return }
            watchesPrompt = false
            guard lock.withLock({ self.shownOptions != nil }) else { return }
            // An image being made may have read the state before it changed.
            if session.drawingState.readsPassword || !drawShown() { watchPrompt() }
        }
    }

    /// A frame failed (`Failure`): a quiet terminal would keep the old image, so it is made again, a few times.
    private func drawAgain(_ options: Options, _ releases: Int) {
        failures += 1
        guard failures <= 5 else {
            failures = 0
            return drawWanted()
        }
        Self.queue.asyncAfter(deadline: .now() + .milliseconds(100)) {
            self.lock.withLock { if self.releases == releases { self.wanted = self.wanted ?? options } }
            self.drawWanted()
        }
    }

    /// The GPU has no memory left or gave an error.
    private struct Failure: Error {}

    /// Nil when there is nothing to show: the program holds the screen, or there are no shaders.
    private func encode(_ options: Options) throws -> (Image, VTSession.DrawingState, MTLCommandBuffer)? {
        let key = Fonts.Key(families: options.fonts, builtIn: options.builtInFonts, metrics: options.metrics,
                            points: options.fontPoints, scale: options.scale)
        guard options.width > 0, options.height > 0, let fonts = fonts(key),
              let screen = session.screenContents(pointer: options.pointer, composing: options.composing)
        else { return nil }
        guard let target = target(width: options.width, height: options.height),
              let buffer = commands.makeCommandBuffer() else { throw Failure() }

        var colors = options.colors.with(screen.programColors)
        if screen.reverseColors { swap(&colors.foreground, &colors.background) }
        var frame = VTMetalRenderer.Frame(columns: screen.columns, rows: drawings(screen.rows, colors, fonts),
                                          background: colors.background)
        (frame.left, frame.top, frame.minimumContrast) = (options.left, options.top, options.minimumContrast)
        (frame.images, frame.textures) = (screen.images, textures)
        frame.extends = Self.extends(options.paddingColor, screen.rows, colors)
        // While text is composed it stands in for the cursor.
        if let cursor = screen.cursor, options.composing.isEmpty,
           let style = VTCursorStyle(shape: screen.cursorShape, standard: options.cursorStyle,
                                     isVisible: screen.cursorVisible, isBlinking: screen.cursorBlinking,
                                     isFocused: options.isFocused, isBlinkOn: options.isBlinkOn,
                                     readsPassword: screen.state.readsPassword),
           var drawing = fonts.builder.cursor(style, at: cursor.column, in: screen.rows[cursor.row], colors: colors) {
            if options.isFocused { drawing.glyph.alpha = options.cursorAlpha }
            frame.cursor = (cursor.row, drawing)
        }
        guard fonts.renderer.draw(frame, glyphs: fonts.builder.glyphs, to: target.texture, in: buffer) else {
            throw Failure()
        }
        last = target.surface
        imagesMade += 1
        if let place = surfaces.firstIndex(where: { $0.surface === target.surface }) { surfaces[place].image = imagesMade }
        return (Image(surface: target.surface, scale: options.scale,
                      cursorBlinks: screen.cursor != nil && screen.cursorVisible && screen.cursorBlinking
                          && options.isFocused && options.composing.isEmpty,
                      pointer: options.pointer, pointerIsOnLink: screen.rows.contains { $0.link != nil },
                      background: colors.background), screen.state, buffer)
    }

    /// Beside the grid always, above and below it unless the row there speaks against it (`rebuildCells`).
    private static func extends(_ color: VTPaddingColor, _ rows: [VTRowBuilder.Row],
                                _ colors: VTColorScheme) -> VTMetalRenderer.Sides {
        guard color != .background, let first = rows.first, let last = rows.last else { return [] }
        var sides: VTMetalRenderer.Sides = [.left, .right, .top, .bottom]
        if color == .extend {
            if !VTRowBuilder.extends(first, colors) { sides.remove(.top) }
            if rows.count > 1, !VTRowBuilder.extends(last, colors) { sides.remove(.bottom) }
        }
        return sides
    }

    private func fonts(_ key: Fonts.Key) -> Fonts? {
        if let fonts, fonts.key == key { return fonts.fonts }
        drawn = nil
        fonts = nil
        Self.shared = Self.shared.filter { $0.value.fonts != nil }
        guard let found = Self.shared[key]?.fonts ?? Fonts(key, device: commands.device) else { return nil }
        Self.shared[key] = WeakFonts(fonts: found)
        fonts = (key, found)
        return found
    }

    /// Only rows that changed are drawn again; when the screen scrolled, they are found where they were.
    private func drawings(_ rows: [VTRowBuilder.Row], _ colors: VTColorScheme, _ fonts: Fonts) -> [VTRowDrawing] {
        let old = drawn?.colors == colors ? drawn : nil
        let shift = old.flatMap { old in
            rows.first.flatMap { first in old.rows.firstIndex(of: first) }
        } ?? 0
        let drawings = rows.enumerated().map { index, row -> VTRowDrawing in
            if let old {
                for place in [index + shift, index] where place < old.rows.count && old.rows[place] == row {
                    return old.drawings[place]
                }
            }
            rowsDrawn += 1
            return fonts.builder.draw(row, colors: colors)
        }
        drawn = (colors, rows, drawings)
        return drawings
    }

    /// A surface nothing shows any more, or a new one.
    private func target(width: Int, height: Int) -> (surface: IOSurface, texture: MTLTexture)? {
        surfaces.removeAll { $0.surface.width != width || $0.surface.height != height }
        kept.removeAll { $0.image.surface.width != width || $0.image.surface.height != height }
        if let free = surfaces.first(where: { $0.surface !== last && !$0.surface.isInUse }) {
            kept.removeAll { $0.image.surface === free.surface }
            return (free.surface, free.texture)
        }
        // The screen keeps at most two; more in use means someone holds on to them.
        if surfaces.count >= 4 {
            let gone = surfaces.removeFirst()
            kept.removeAll { $0.image.surface === gone.surface }
        }
        let device = commands.device
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: VTMetalRenderer.pixelFormat, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard width <= 16384, height <= 16384,
              let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4,
                                                   .pixelFormat: kCVPixelFormatType_32BGRA]),
              let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else { return nil }
        if let space = CGColorSpace(name: CGColorSpace.displayP3)?.copyPropertyList() {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space)
        }
        surfaces.append((surface, texture, 0))
        return (surface, texture)
    }
}
#endif
