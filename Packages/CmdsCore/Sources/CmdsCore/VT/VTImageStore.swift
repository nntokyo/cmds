import Foundation

/// The images a program sent (Kitty graphics) and where they show, one store for each screen, after libghostty's
/// `ImageStorage` (graphics_storage.zig).
struct VTImageStore: Sendable {
    struct Stored: Sendable {
        /// The first frame of an animation.
        var image: VTImage
        var animation = VTImageAnimation()
        /// The number (`I`) the program gave it; 0: none.
        var number: UInt32 = 0
        /// For a short time only: goes before others.
        var isTransient = false
        /// The program gave it neither an id nor a number: it hears nothing of it.
        var isImplicit = false
        /// Higher for one that came later.
        fileprivate(set) var age = 0
        /// How many placements show it.
        fileprivate(set) var uses = 0
        /// Each frame is as large as the image.
        var bytes: Int { image.pixels.count * animation.count }
        /// The frame that shows.
        var shown: VTImage { frame(animation.playback.current)! }

        /// From 0.
        func frame(_ index: Int) -> VTImage? {
            index == 0 ? image : animation.frames.indices.contains(index - 1) ? animation.frames[index - 1].image : nil
        }

        fileprivate mutating func setFrame(_ index: Int, _ frame: VTImage) {
            if index == 0 { image = frame } else { animation.frames[index - 1].image = frame }
        }
    }

    struct Key: Hashable, Sendable {
        var image: UInt32
        /// The program's id; with `isInternal` one made up here for a placement sent without, which commands cannot name.
        var placement: UInt32
        var isInternal = false

        /// Among those of an image.
        var order: (Int, UInt32) { (isInternal ? 1 : 0, placement) }
    }

    /// An image where it shows.
    struct Placement: Equatable, Sendable {
        enum Place: Equatable, Sendable {
            /// The cell at its top left. While the screen is shown the row is an absolute one (`VTScreen.removedRows`), else one of
            /// the screen's rows.
            case cell(row: Int, column: Int)
            /// Where the program prints placeholders.
            case virtual
            /// So many cells from another placement, with which it goes.
            case relative(Key, rows: Int, columns: Int)
        }
        var place: Place
        /// Pixels from the cell's corner.
        var offsetX = 0, offsetY = 0
        /// The part of the image; a size of 0: to its edge.
        var sourceX = 0, sourceY = 0, sourceWidth = 0, sourceHeight = 0
        /// The cells it fills; 0: as the other one and the image's shape say, or both 0: the image's own size.
        var columns = 0, rows = 0
        var z = 0
    }

    /// The most bytes of images kept, for each screen (`image-storage-limit`). 0: programs are not answered, as if there were
    /// no images here. They count as RGBA, as they are kept; in libghostty RGB counts three bytes.
    var limit = 320_000_000 { didSet { makeRoom(for: 0) } }
    /// The most placements: each is looked at when a scroll region scrolls, and for each frame.
    static let maxPlacements = 16_384
    private(set) var images: [UInt32: Stored] = [:]
    private(set) var placements: [Key: Placement] = [:]
    private(set) var bytes = 0
    /// The image whose data is still coming.
    var loading: Loading?
    private var ages = 0
    private var nextImplicit: UInt32 = .max / 2
    private var nextInternal: UInt32 = 0

    struct Loading: Sendable {
        var loader: VTImageLoader
        /// What the command that began it said; those that go on only bring data.
        var stored: (id: UInt32, number: UInt32, isTransient: Bool, isImplicit: Bool)
        var purpose: Purpose
        var response: VTGraphicsResponse
        var quiet: VTGraphicsCommand.Quiet

        enum Purpose: Sendable {
            case image(VTGraphicsCommand.Display?)
            /// For the image of this age only.
            case frame(VTGraphicsCommand.FrameLoading, age: Int)
        }
    }

    // MARK: Images

    /// The newest image with this number.
    func id(number: UInt32) -> UInt32? {
        number == 0 ? nil : images.filter { $0.value.number == number }.max { $0.value.age < $1.value.age }?.key
    }

    /// An id for an image sent without one: the lowest free one for an image with a number, else one far from those programs
    /// choose.
    mutating func newID(isImplicit: Bool) -> UInt32 {
        var id = isImplicit ? nextImplicit : 1
        while id == 0 || images[id] != nil { id &+= 1 }
        if isImplicit { nextImplicit = id &+ 1 }
        return id
    }

    /// Keeps an image, in place of one with the same id and its placements. False: there is no room for it, though all others go.
    mutating func add(_ stored: Stored, id: UInt32) -> Bool {
        guard stored.bytes <= limit else { return false }
        remove(images: [id])
        makeRoom(for: stored.bytes)
        ages += 1
        var stored = stored
        (stored.age, stored.uses) = (ages, 0)
        images[id] = stored
        bytes += stored.bytes
        return true
    }

    /// Images go until there is room for `more`: first those that show nowhere, of those the transient ones, of those the oldest.
    private mutating func makeRoom(for more: Int, besides kept: UInt32? = nil) {
        guard bytes + more > limit else { return }
        let order = images.filter { $0.key != kept }.sorted {
            let a = ($0.value.uses > 0 ? 1 : 0, $0.value.isTransient ? 0 : 1, $0.value.age)
            let b = ($1.value.uses > 0 ? 1 : 0, $1.value.isTransient ? 0 : 1, $1.value.age)
            return a < b
        }
        var gone: Set<UInt32> = [], freed = 0
        for (id, stored) in order where bytes - freed + more > limit {
            gone.insert(id)
            freed += stored.bytes
        }
        remove(images: gone)
    }

    /// Removes images with their placements.
    private mutating func remove(images ids: Set<UInt32>) {
        guard ids.contains(where: { images[$0] != nil }) else { return }
        removePlacements { key, _ in ids.contains(key.image) }
        for id in ids { if let old = images.removeValue(forKey: id) { bytes -= old.bytes } }
    }

    // MARK: Animations

    /// Changes an image's animation, not its frames' pixels or number.
    mutating func updateAnimation(_ id: UInt32, _ change: (inout VTImageAnimation) -> Void) {
        guard images[id] != nil else { return }
        change(&images[id]!.animation)
    }

    /// Changes a frame's pixels. When it is the one that shows, its time begins anew.
    mutating func setFrame(_ index: Int, of id: UInt32, _ frame: VTImage) {
        guard images[id]?.frame(index) != nil else { return }
        images[id]!.setFrame(index, frame)
        if images[id]!.animation.playback.current == index { images[id]!.animation.playback.shownAt = nil }
    }

    /// Adds a frame; other images go for it when there is no room. False: there is none.
    mutating func addFrame(_ frame: VTImageAnimation.Frame, to id: UInt32) -> Bool {
        let more = frame.image.pixels.count
        guard let stored = images[id], stored.bytes + more <= limit else { return false }
        makeRoom(for: more, besides: id)
        // It may have been a part of what went.
        guard images[id] != nil else { return false }
        images[id]!.animation.frames.append(frame)
        bytes += more
        return true
    }

    /// Removes a frame, from 1; 0 is the first and one past the end the last. False: it is the only one.
    mutating func removeFrame(_ number: UInt32, of id: UInt32) -> Bool {
        guard var stored = images[id], !stored.animation.frames.isEmpty else { return false }
        let index = min(max(Int(number), 1), stored.animation.count) - 1, before = stored.bytes
        let next = stored.animation.frames.remove(at: max(index - 1, 0))
        if index == 0 { (stored.image, stored.animation.firstGap) = (next.image, next.gap) }
        var playback = stored.animation.playback
        if index < playback.current { playback.current -= 1 } else if index == playback.current {
            (playback.current, playback.shownAt) = (min(index, stored.animation.count - 1), nil)
        }
        stored.animation.playback = playback
        images[id] = stored
        bytes += stored.bytes - before
        return true
    }

    mutating func play(_ steps: [UInt32: VTImageAnimation.Playback]) {
        for (id, playback) in steps { updateAnimation(id) { $0.playback = playback } }
    }

    /// Whether any image plays: only then time matters.
    var plays: Bool { images.values.contains { $0.animation.playback.state != .stopped && !$0.animation.frames.isEmpty } }

    // MARK: Placements

    mutating func place(_ placement: Placement, image: UInt32, id: UInt32) {
        if placements.count >= Self.maxPlacements { removeFurthestUp() }
        guard images[image] != nil else { return }
        var key = Key(image: image, placement: id)
        if id == 0 {
            key = Key(image: image, placement: nextInternal, isInternal: true)
            nextInternal &+= 1
        }
        if placements.updateValue(placement, forKey: key) == nil { images[image]?.uses += 1 }
    }

    /// Makes room for more placements: a quarter of them goes, those in the highest rows first.
    private mutating func removeFurthestUp() {
        func row(_ placement: Placement) -> Int { if case .cell(let row, _) = placement.place { row } else { .max } }
        let gone = Set(placements.sorted { row($0.value) < row($1.value) }.prefix(Self.maxPlacements / 4).map(\.key))
        removePlacements { key, _ in gone.contains(key) }
    }

    /// Removes the placements `isGone` says, and those placed relative to them. With `freesImages` also the images that then show
    /// nowhere.
    mutating func removePlacements(freesImages: Bool = false, _ isGone: (Key, Placement) -> Bool) {
        var gone = placements.filter(isGone)
        while !gone.isEmpty {
            for key in gone.keys {
                placements[key] = nil
                images[key.image]?.uses -= 1
            }
            if freesImages { for key in gone.keys { removeUnused(key.image) } }
            gone = placements.filter { if case .relative(let parent, _, _) = $0.value.place { placements[parent] == nil } else { false } }
        }
    }

    mutating func removeUnused(_ id: UInt32) {
        guard let stored = images[id], stored.uses == 0 else { return }
        images[id] = nil
        bytes -= stored.bytes
    }

    /// Changes where the placements with a cell of their own are, and what of them shows; nil removes one.
    mutating func movePlacements(_ change: (Key, Placement, _ row: Int, _ column: Int) -> Placement?) {
        var gone: Set<Key> = []
        // In place: a loop over the dictionary itself would copy it at the first change.
        for index in placements.indices {
            let (key, placement) = placements[index]
            guard case .cell(let row, let column) = placement.place else { continue }
            if let changed = change(key, placement, row, column) {
                if changed != placement { placements.values[index] = changed }
            } else { gone.insert(key) }
        }
        if !gone.isEmpty { removePlacements { key, _ in gone.contains(key) } }
    }

    mutating func moveRows(by delta: Int) {
        guard delta != 0, !placements.isEmpty else { return }
        movePlacements { _, placement, row, column in
            var placement = placement
            placement.place = .cell(row: row + delta, column: column)
            return placement
        }
    }

    // MARK: Relative placements

    /// The most placements between one and the cell it depends on.
    static let maxDepth = 8

    /// The placement a new one (`child`, nil when nothing can name it) is to be placed relative to; or why not.
    func parent(image: UInt32, placement: UInt32, of child: Key?) -> Result<Key, ParentError> {
        guard images[image] != nil else { return .failure(.noImage) }
        let parent: Key
        if placement != 0 {
            parent = Key(image: image, placement: placement)
            guard placements[parent] != nil else { return .failure(.noPlacement) }
        } else {
            guard let first = first(of: image) else { return .failure(.noPlacement) }
            parent = first
        }
        if parent == child { return .failure(.itself) }
        var key = parent, depth = 1
        while case .relative(let next, _, _)? = placements[key]?.place {
            if depth >= Self.maxDepth { return .failure(.tooDeep) }
            (key, depth) = (next, depth + 1)
            if key == child { return .failure(.cycle) }
        }
        return .success(parent)
    }

    enum ParentError: String, Error {
        case noImage = "ENOPARENT: parent image not found"
        case noPlacement = "ENOPARENT: parent placement not found"
        case itself = "EINVAL: placement cannot be its own parent"
        case cycle = "ECYCLE: parent chain creates a cycle"
        case tooDeep = "ETOODEEP: parent chain too deep"
    }

    /// Of an image's placements the one meant when none is named: those the program named first, then the lowest id.
    func first(of image: UInt32) -> Key? {
        placements.keys.filter { $0.image == image }.min { $0.order < $1.order }
    }

    /// For every image with virtual placements the one meant when none is named.
    func firstVirtual() -> [UInt32: Key] {
        var first: [UInt32: Key] = [:]
        for (key, placement) in placements where placement.place == .virtual {
            if let other = first[key.image], other.order < key.order { continue }
            first[key.image] = key
        }
        return first
    }

    /// The placement a relative one depends on in the end, and how far it is from it; nil: the chain has become too long.
    func root(of placement: Placement) -> (key: Key, rows: Int, columns: Int)? {
        guard case .relative(var key, var rows, var columns) = placement.place else { return nil }
        for _ in 0..<Self.maxDepth {
            guard let parent = placements[key] else { return nil }
            guard case .relative(let next, let down, let right) = parent.place else { return (key, rows, columns) }
            (key, rows, columns) = (next, rows + down, columns + right)
        }
        return nil
    }
}

// MARK: - Sizes

extension VTImageStore.Placement {
    typealias CellSize = (width: Int, height: Int)

    /// The part of the image that shows.
    func source(_ image: VTImage) -> (x: Int, y: Int, width: Int, height: Int) {
        let x = min(sourceX, image.width), y = min(sourceY, image.height)
        return (x, y, min(sourceWidth > 0 ? sourceWidth : image.width, image.width - x),
                min(sourceHeight > 0 ? sourceHeight : image.height, image.height - y))
    }

    /// Never past the first cell.
    func offset(_ cell: CellSize) -> (x: Int, y: Int) { (min(offsetX, max(cell.width - 1, 0)), min(offsetY, max(cell.height - 1, 0))) }

    /// How large it shows, in pixels.
    func size(_ image: VTImage, _ cell: CellSize) -> (width: Int, height: Int) {
        let source = source(image), offset = offset(cell)
        let width = max(cell.width * columns - offset.x, 0), height = max(cell.height * rows - offset.y, 0)
        func scaled(_ value: Int, _ by: Int, _ of: Int) -> Int { of == 0 ? 0 : (value * by + of / 2) / of }
        switch (columns > 0, rows > 0) {
        case (false, false): return (source.width, source.height)
        case (true, true): return (width, height)
        case (true, false): return (width, scaled(width, source.height, source.width))
        case (false, true): return (scaled(height, source.width, source.height), height)
        }
    }

    /// The cells it is on; 0 when the size of a cell is not known.
    func cells(_ image: VTImage, _ cell: CellSize) -> (rows: Int, columns: Int) {
        if columns > 0, rows > 0 { return (rows, columns) }
        guard cell.width > 0, cell.height > 0 else { return (0, 0) }
        let size = size(image, cell), offset = offset(cell)
        return ((size.height + offset.y + cell.height - 1) / cell.height, (size.width + offset.x + cell.width - 1) / cell.width)
    }

    /// Without `count` of its `span` rows at the top; nil: nothing of it is left.
    func withoutTop(_ count: Int, of span: Int, _ image: VTImage, _ cell: CellSize) -> Self? {
        let source = source(image)
        // Without a number of rows it shows from the cell's height on, in pixels of the image.
        let cut = rows > 0 ? source.height * count / span
            : cell.height * count * source.height / max(size(image, cell).height, 1)
        guard count < span, cut < source.height else { return nil }
        var rest = self
        (rest.sourceX, rest.sourceY, rest.sourceWidth, rest.sourceHeight) = (source.x, source.y + cut, source.width, source.height - cut)
        if rows > 0 { rest.rows -= count }
        return rest
    }

    func withoutBottom(_ count: Int, of span: Int, _ image: VTImage, _ cell: CellSize) -> Self? {
        let source = source(image)
        let left = rows > 0 ? source.height - source.height * count / span
            : min(source.height, (cell.height * (span - count) - offset(cell).y) * source.height / max(size(image, cell).height, 1))
        guard count < span, left > 0 else { return nil }
        var rest = self
        (rest.sourceX, rest.sourceY, rest.sourceWidth, rest.sourceHeight) = (source.x, source.y, source.width, left)
        if rows > 0 { rest.rows -= count }
        return rest
    }
}
