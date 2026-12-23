import Foundation

/// An image, or a part of one, where it is drawn.
struct VTImageDrawing {
    /// What is drawn over it.
    enum Layer { case belowBackgrounds, belowText, aboveText }

    var id: UInt32
    var image: VTImage
    /// x, y, width and height in pixels, from the grid's top left; it may reach past the grid.
    var place: SIMD4<Float>
    /// The same, in the image.
    var source: SIMD4<Float>
    var z: Int

    var layer: Layer { z < Int(Int32.min / 2) ? .belowBackgrounds : z < 0 ? .belowText : .aboveText }
}

extension VTScreen {
    /// The images in the viewport, those below others first (libghostty `terminal/render.zig`).
    func imageDrawings() -> [VTImageDrawing] {
        guard !images.placements.isEmpty, cellSize.width > 0, cellSize.height > 0 else { return [] }
        let top = viewportTop, cell = cellSize
        var found: [(drawing: VTImageDrawing, key: VTImageStore.Key)] = []

        // Parts of virtual placements, and where on the screen each of those begins.
        var corners: [VTImageStore.Key: (row: Int, column: Int)] = [:]
        var targets: [VTImageStore.Key: VTImageStore.Key?] = [:]
        if images.placements.values.contains(where: { $0.place == .virtual }) {
            for row in 0..<rows {
                for part in VTImagePlaceholder.all(in: screenRow(top + row).cells) {
                    let named = VTImageStore.Key(image: part.image, placement: part.placement)
                    let target = targets[named] ?? images.placeholderTarget(named)
                    targets[named] = .some(target)
                    guard let target, let placement = images.placements[target],
                          let image = images.images[part.image]?.shown else { continue }
                    let corner = corners[target] ?? (row, part.columns.lowerBound)
                    corners[target] = (min(corner.row, row), min(corner.column, part.columns.lowerBound))
                    if let drawing = placement.drawing(of: part, row: row, image, cell) { found.append((drawing, target)) }
                }
            }
        }

        for (key, placement) in images.placements {
            guard let image = images.images[key.image]?.shown else { continue }
            var place = placement.place, down = 0, right = 0
            if case .relative = place {
                guard let root = images.root(of: placement), let parent = images.placements[root.key] else { continue }
                (place, down, right) = (parent.place, root.rows, root.columns)
                if place == .virtual {
                    // Kitty shows it only with cells of its parent.
                    guard let corner = corners[root.key] else { continue }
                    place = .cell(row: removedRows + top + corner.row, column: corner.column)
                }
            }
            guard case .cell(var row, var column) = place else { continue }
            row += down - removedRows - top
            column += right
            let cells = placement.cells(image, cell)
            guard row < rows, row + cells.rows > 0, column < columns, column + cells.columns > 0 else { continue }
            let size = placement.size(image, cell), source = placement.source(image), offset = placement.offset(cell)
            guard size.width > 0, size.height > 0, source.width > 0, source.height > 0 else { continue }
            found.append((VTImageDrawing(
                id: key.image, image: image,
                place: SIMD4(Float(column * cell.width + offset.x), Float(row * cell.height + offset.y),
                             Float(size.width), Float(size.height)),
                source: SIMD4(Float(source.x), Float(source.y), Float(source.width), Float(source.height)), z: placement.z), key))
        }
        // Always in the same order, also where the protocol leaves it open.
        return found.sorted {
            ($0.drawing.z, $0.key.image, $0.key.isInternal ? 1 : 0, $0.key.placement)
                < ($1.drawing.z, $1.key.image, $1.key.isInternal ? 1 : 0, $1.key.placement)
        }.map(\.drawing)
    }
}

private extension VTImageStore {
    /// The placement that placeholders with these ids show.
    func placeholderTarget(_ named: Key) -> Key? {
        if named.placement != 0 { return placements[named] == nil ? nil : named }
        return first(of: named.image, isVirtual: true)
    }
}

private extension VTImageStore.Placement {
    /// The part of the image in these cells: it is as large as fits in the placement's cells without a change of its shape, and in
    /// the middle of them. Nil where there is nothing of it.
    func drawing(of part: VTImagePlaceholder, row: Int, _ image: VTImage, _ cell: CellSize) -> VTImageDrawing? {
        let columns = columns > 0 ? columns : (image.width + cell.width - 1) / cell.width
        let rows = rows > 0 ? rows : (image.height + cell.height - 1) / cell.height
        let whole = SIMD2(Double(columns * cell.width), Double(rows * cell.height)), size = SIMD2(Double(image.width), Double(image.height))
        let scale = min(whole.x / size.x, whole.y / size.y), corner = (whole - size * scale) / 2
        // In pixels of the placement.
        let start = SIMD2(Double(part.partColumn * cell.width), Double(part.partRow * cell.height))
        let end = start + SIMD2(Double(part.columns.count * cell.width), Double(cell.height))
        let from = pointwiseMax(start, corner), to = pointwiseMin(end, corner + size * scale)
        guard from.x < to.x, from.y < to.y else { return nil }
        let at = SIMD2(Double(part.columns.lowerBound * cell.width), Double(row * cell.height)) + from - start
        func rectangle(_ at: SIMD2<Double>, _ size: SIMD2<Double>) -> SIMD4<Float> {
            SIMD4(Float(at.x), Float(at.y), Float(size.x), Float(size.y))
        }
        return VTImageDrawing(id: part.image, image: image, place: rectangle(at, to - from),
                              source: rectangle((from - corner) / scale, (to - from) / scale), z: -1)
    }
}
