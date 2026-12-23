import Foundation

/// Kitty graphics commands carried out on the shown screen, after libghostty's graphics_exec.zig; and what scrolling, erasing and
/// resizing do to the images there.
extension VTScreen {
    /// Carries out a command; what the program is told, nil: nothing.
    mutating func perform(_ command: VTGraphicsCommand) -> VTGraphicsResponse? {
        guard images.limit > 0 else { return nil }
        var quiet = command.quiet
        let named = VTGraphicsResponse(imageID: command.imageID, imageNumber: command.imageNumber, placementID: command.placementID)
        let response: VTGraphicsResponse?
        if command.imageID != 0, command.imageNumber != 0 {
            response = named.failed("EINVAL: image ID and number are mutually exclusive")
        } else {
            switch command.action {
            case .query(let sent): response = query(sent, command, named)
            case .transmit(let sent): response = transmit(sent, nil, command, named, &quiet)
            case .transmitAndDisplay(let sent, let display): response = transmit(sent, display, command, named, &quiet)
            case .display(let display): response = place(display, command.imageID, named)
            case .delete(let delete):
                images.loading = nil
                self.delete(delete, command)
                response = nil
            case .loadFrame, .animate, .compose: response = named.failed("EINVAL: animations are not supported")
            }
        }
        guard let response, quiet != .failures, quiet == .no || !response.isOK else { return nil }
        return response
    }

    /// Whether such an image could be shown: it is read, and forgotten.
    private func query(_ sent: VTGraphicsCommand.Transmission, _ command: VTGraphicsCommand, _ named: VTGraphicsResponse) -> VTGraphicsResponse? {
        guard command.imageID != 0 else { return nil }
        do {
            _ = try VTImageLoader(sent, payload: command.payload).image()
            return named
        } catch { return named.failed(error) }
    }

    // MARK: Sending

    private mutating func transmit(_ sent: VTGraphicsCommand.Transmission, _ display: VTGraphicsCommand.Display?,
                                   _ command: VTGraphicsCommand, _ named: VTGraphicsResponse,
                                   _ quiet: inout VTGraphicsCommand.Quiet) -> VTGraphicsResponse? {
        // Only data in the commands themselves goes on with what came before.
        if sent.medium != .direct { images.loading = nil }
        // Changed in place, so that the data is not copied for each part.
        if images.loading != nil {
            if quiet == .no { quiet = images.loading!.quiet } else { images.loading!.quiet = quiet }
            do { try images.loading!.loader.add(command.payload) } catch {
                let response = images.loading!.response.failed(error)
                // What still comes of it belongs to it; else it would begin another image.
                if !sent.hasMore { images.loading = nil }
                return response
            }
        } else {
            // The old image with the id goes when the new one begins, not when it is there.
            if command.imageID != 0 { remove(image: command.imageID, freesImages: true) }
            do {
                let isImplicit = command.imageID == 0 && command.imageNumber == 0
                let loader = try VTImageLoader(sent, payload: command.payload)
                let id = command.imageID != 0 ? command.imageID : images.newID(isImplicit: isImplicit)
                images.loading = .init(loader: loader, stored: (id, command.imageNumber, sent.isTransient, isImplicit),
                                       display: display, response: named, quiet: quiet)
            } catch { return named.failed(error) }
        }
        guard !sent.hasMore, let loading = images.loading else { return nil }
        images.loading = nil
        var response = loading.response
        let stored = loading.stored
        do {
            let image = try loading.loader.image()
            // What has left the history must not keep its image in place of another.
            if images.bytes + image.pixels.count > images.limit { dropGonePlacements(always: true) }
            guard images.add(.init(image: image, number: stored.number, isTransient: stored.isTransient, isImplicit: stored.isImplicit),
                             id: stored.id) else { return response.failed("ENOMEM: out of memory") }
        } catch { return response.failed(error) }
        response.imageID = stored.id
        if let display = loading.display { response = place(display, stored.id, response) }
        return stored.isImplicit ? nil : response
    }

    // MARK: Placing

    private mutating func place(_ display: VTGraphicsCommand.Display, _ id: UInt32, _ named: VTGraphicsResponse) -> VTGraphicsResponse {
        guard id != 0 || named.imageNumber != 0 else { return named }
        if display.isVirtual, display.parentID != 0 {
            return named.failed("EINVAL: virtual placement cannot refer to a parent")
        }
        guard let id = id != 0 ? id : images.id(number: named.imageNumber), let image = images.images[id]?.image else {
            return named.failed("ENOENT: image not found")
        }
        var response = named
        response.imageID = id
        dropGonePlacements(always: display.parentID != 0)

        var placement = VTImageStore.Placement(place: .virtual)
        if display.parentID != 0 {
            let child = named.placementID != 0 ? VTImageStore.Key(image: id, placement: named.placementID) : nil
            switch images.parent(image: display.parentID, placement: display.parentPlacementID, of: child) {
            case .success(let parent):
                placement.place = .relative(parent, rows: Int(display.parentRows), columns: Int(display.parentColumns))
            case .failure(let error): return response.failed(error.rawValue)
            }
        } else if !display.isVirtual {
            placement.place = .cell(row: removedRows + historyRowCount + cursorRow, column: cursorColumn)
        }
        (placement.offsetX, placement.offsetY) = (Int(display.offsetX), Int(display.offsetY))
        if cellSize.width > 0, cellSize.height > 0 { (placement.offsetX, placement.offsetY) = placement.offset(cellSize) }
        (placement.sourceX, placement.sourceY) = (Int(display.x), Int(display.y))
        (placement.sourceWidth, placement.sourceHeight) = (Int(display.width), Int(display.height))
        (placement.columns, placement.rows, placement.z) = (Int(display.columns), Int(display.rows), Int(display.z))
        images.place(placement, image: id, id: named.placementID)
        if case .cell = placement.place, display.movesCursor { moveCursor(past: placement.cells(image, cellSize)) }
        return response
    }

    /// The cursor goes to the right of the image's last row, or to the next line when that is the end of the screen.
    private mutating func moveCursor(past cells: (rows: Int, columns: Int)) {
        let column = cursorColumn + cells.columns, wraps = column >= columns
        let isInRegion = cursorRow >= scrollTop && cursorRow <= scrollBottom && cursorInsideMargins
        // A program can ask for billions of rows: past the bottom not more than a screen of them.
        let most = (isInRegion ? scrollBottom - cursorRow : 0) + rows
        for _ in 0..<min(max(cells.rows - 1, 0) + (wraps ? 1 : 0), most) { newLine() }
        pendingWrap = false
        cursorColumn = wraps ? 0 : column
    }

    // MARK: Removing

    private mutating func remove(image: UInt32, placement: UInt32 = 0, freesImages: Bool) {
        let isThere = placement == 0 || images.placements[.init(image: image, placement: placement)] != nil
        images.removePlacements(freesImages: freesImages) { key, _ in
            key.image == image && (placement == 0 || key.placement == placement && !key.isInternal)
        }
        // A named placement that is not there frees nothing.
        if freesImages, isThere { images.removeUnused(image) }
    }

    private mutating func delete(_ delete: VTGraphicsCommand.Delete, _ command: VTGraphicsCommand) {
        dropGonePlacements(always: true)
        let frees = delete.freesImages, top = removedRows + historyRowCount, area = areas
        /// Those with a cell of their own whose cells `isMeant` says; a place without a size is on none.
        func remove(z: Int32? = nil, _ isMeant: (_ rows: Range<Int>, _ columns: Range<Int>) -> Bool) {
            images.removePlacements(freesImages: frees) { key, placement in
                guard let area = area(key, placement), z == nil || placement.z == Int(z!) else { return false }
                return isMeant(area.rows, area.columns)
            }
        }
        func remove(row: Int, column: Int, z: Int32? = nil) {
            // Only what is on the screen.
            guard row >= 0, row < rows, column >= 0, column < columns else { return }
            remove(z: z) { $0.contains(top + row) && $1.contains(column) }
        }
        switch delete.which {
        case .all: removeVisibleImages(freesImages: frees)
        case .id: self.remove(image: command.imageID, placement: command.placementID, freesImages: frees)
        case .newest:
            if let id = images.id(number: command.imageNumber) {
                self.remove(image: id, placement: command.placementID, freesImages: frees)
            }
        case .atCursor: remove(row: cursorRow, column: cursorColumn)
        case .cell(let x, let y): remove(row: Int(y) - 1, column: Int(x) - 1)
        case .cellAndZ(let x, let y, let z): remove(row: Int(y) - 1, column: Int(x) - 1, z: z)
        case .column(let x): remove { $1.contains(Int(x) - 1) }
        case .row(let y) where y > 0 && y <= rows: remove { rows, _ in rows.contains(top + Int(y) - 1) }
        case .row: break
        case .z(let z):
            images.removePlacements(freesImages: frees) { _, placement in placement.place != .virtual && placement.z == Int(z) }
        case .idRange(let first, let last):
            guard last > 0, first <= last else { return }
            images.removePlacements(freesImages: frees) { key, _ in (first...last).contains(key.image) }
            if frees { for id in images.images.keys where (first...last).contains(id) { images.removeUnused(id) } }
        case .animationFrames:
            // An image without frames is all there is of it.
            let id = command.imageID != 0 ? command.imageID : images.id(number: command.imageNumber)
            if frees, let id { self.remove(image: id, freesImages: true) }
        }
    }

    /// Gives the cells a placement with a cell of its own is on, in absolute rows; nil: none.
    private var areas: (VTImageStore.Key, VTImageStore.Placement) -> (rows: Range<Int>, columns: Range<Int>)? {
        let stored = images.images, cellSize = cellSize, width = columns
        return { key, placement in
            guard case .cell(let row, let column) = placement.place, let image = stored[key.image]?.image else { return nil }
            let cells = placement.cells(image, cellSize)
            guard cells.rows > 0, cells.columns > 0 else { return nil }
            return (row..<row + cells.rows, column..<min(column + cells.columns, max(width, column + 1)))
        }
    }

    /// The images on the screen, not those that are only in the history.
    private mutating func removeVisibleImages(freesImages: Bool) {
        let top = removedRows + historyRowCount, area = areas
        images.removePlacements(freesImages: freesImages) { key, placement in
            guard case .cell(let row, _) = placement.place else { return false }
            return row >= top || area(key, placement).map { $0.rows.upperBound > top } == true
        }
    }

    /// The screen was cleared (ED 2 and 22): the images on it go, and all that show nowhere.
    mutating func clearImages() {
        guard !images.images.isEmpty else { return }
        dropGonePlacements(always: true)
        removeVisibleImages(freesImages: true)
        for id in images.images.keys { images.removeUnused(id) }
    }

    /// The history was erased, and with it the placements that begin there.
    mutating func removePlacementsInHistory() {
        let first = removedRows
        guard !images.placements.isEmpty else { return }
        images.removePlacements { _, placement in if case .cell(let row, _) = placement.place { row < first } else { false } }
    }

    /// Forgets the placements whose last row has left the top of all rows. They do not show, so it is enough to look now and then:
    /// when their number has doubled, or `always` before a command that must not find them.
    private mutating func dropGonePlacements(always: Bool) {
        guard always || images.placements.count >= placementsToCheck else { return }
        let first = removedRows, area = areas
        images.removePlacements { key, placement in
            guard case .cell(let row, _) = placement.place, row < first else { return false }
            return area(key, placement).map { $0.rows.upperBound <= first } ?? true
        }
        placementsToCheck = max(64, images.placements.count * 2)
    }

    // MARK: Scrolling

    /// Before the scroll region's rows move by `delta` (up when negative). Images move with the rows when they are wholly in the
    /// region, and lose what gets past its edge; others stay where they are on the screen. When the whole screen scrolls all go with
    /// their rows, also into the history (Kitty's rules; it leaves them alone when lines are inserted or deleted).
    /// `growth`: by how much the screen's first row moves on in absolute rows.
    mutating func scrollImages(by delta: Int, growth: Int = 0) {
        guard !images.placements.isEmpty, !(fullWidth && scrollTop == 0 && scrollBottom == rows - 1) else { return }
        let top = removedRows + historyRowCount, region = (scrollTop, scrollBottom, leftMargin, rightMargin)
        let stored = images.images, cell = cellSize, columns = columns
        images.movePlacements { key, placement, row, column in
            let y = row - top
            guard y >= 0 else { return placement }
            func at(_ y: Int, _ placement: VTImageStore.Placement) -> VTImageStore.Placement {
                var moved = placement
                moved.place = .cell(row: top + growth + y, column: column)
                return moved
            }
            guard let image = stored[key.image]?.image else { return nil }
            let cells = placement.cells(image, cell), last = min(column + cells.columns, columns) - 1
            guard cells.rows > 0, cells.columns > 0, y >= region.0, y + cells.rows - 1 <= region.1, column >= region.2,
                  last <= region.3 else { return at(y, placement) }
            let above = region.0 - (y + delta), below = y + delta + cells.rows - 1 - region.1
            if above > 0 { return placement.withoutTop(above, of: cells.rows, image, cell).map { at(region.0, $0) } }
            if below > 0 { return placement.withoutBottom(below, of: cells.rows, image, cell).map { at(y + delta, $0) } }
            return at(y + delta, placement)
        }
    }
}

private extension VTGraphicsResponse {
    func failed(_ message: String) -> Self {
        var response = self
        response.message = message
        return response
    }

    func failed(_ error: Error) -> Self { failed((error as? VTImageError)?.rawValue ?? "EINVAL: invalid data") }
}
