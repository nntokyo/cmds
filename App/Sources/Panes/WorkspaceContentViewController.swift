import AppKit
import CmdsCore
import Combine

enum FocusDirection {
    case left, right, up, down
}

/// Root view of the content area: takes workspace drags (sidebar rows, tile headers) for the tiled view and hosts
/// the drop highlight. Flipped, like the drop-zone math (origin top-left).
@MainActor
private final class ContentDropView: NSView {
    var onUpdate: ((NSDraggingInfo) -> NSDragOperation)?
    var onExit: (() -> Void)?
    var onPerform: ((NSDraggingInfo) -> Bool)?
    var onEndLiveResize: (() -> Void)?

    override var isFlipped: Bool { true }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onEndLiveResize?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { onUpdate?(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { onUpdate?(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { onExit?() }
    override func draggingEnded(_ sender: NSDraggingInfo) { onExit?() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { onExit?() }
        return onPerform?(sender) ?? false
    }
}

/// Right-hand side of the window: the selected workspace's split tree, or an empty state.
@MainActor
final class WorkspaceContentViewController: NSViewController {
    private let controller: AppController
    private let host = NSView()
    private lazy var emptyState = EmptyStateView { [weak self] in self?.controller.createWorkspace() }
    private var renderedKey: String?
    private let dropHighlight = TileDropHighlightView()
    /// The grid on screen (tiled view), for the shape of the automatic layout.
    private weak var grid: TileGridView?

    /// Tiles per row of the grid on screen (empty when not tiled or zoomed).
    var tileGridShape: [Int] { grid?.shape ?? [] }

    init(controller: AppController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let view = ContentDropView()
        view.registerForDraggedTypes([.cmdsWorkspace, .cmdsPane])
        view.onUpdate = { [weak self] info in
            // Behind the operations view there is no place to drop (#1488).
            guard let self, coverView == nil else { return [] }
            return dragUpdated(info)
        }
        view.onExit = { [weak self] in
            self?.dropHighlight.show(nil)
            self?.clearTabDropMarks()
        }
        view.onPerform = { [weak self] info in self?.performDrop(info) ?? false }
        view.onEndLiveResize = { [weak self] in self?.sizeOffscreenPanesAfterResize() }
        LayerColors.set(view, background: ChromeColors.window)
        host.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host)
        singleSubagentStrip.translatesAutoresizingMaskIntoConstraints = false
        singleSubagentStrip.isHidden = true
        view.addSubview(singleSubagentStrip)
        singleSubagentStripHeight = singleSubagentStrip.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            host.bottomAnchor.constraint(equalTo: singleSubagentStrip.topAnchor),
            singleSubagentStrip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            singleSubagentStrip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            singleSubagentStrip.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            singleSubagentStripHeight,
        ])
        view.addSubview(dropHighlight)
        self.view = view
        subagentObservers = [
            NotificationCenter.default.publisher(for: PageBehindCover.changed)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.hideCovered() } },
            controller.subagentChanges.sink { [weak self] in self?.updateSubagents() },
            NotificationCenter.default.publisher(for: AppSettings.didChange)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateSubagents() } },
        ]
    }

    // MARK: - Operations view (#1488)

    /// Shown in the place of the panes; nil while the panes show. The panes' views stay in the window, hidden at their
    /// size, so no terminal is resized (its agent's screen would be drawn anew) and none draws meanwhile. Only a
    /// pane whose page must draw is unhidden behind it meanwhile (`PageBehindCover`).
    private(set) var coverView: NSView?

    private func hideCovered() {
        let pages = PageBehindCover.pages.filter { $0.isDescendant(of: host) }
        host.isHidden = coverView != nil && pages.isEmpty
        // The other panes stay hidden: a terminal there would get the mouse's moves and drops. Every pane is set, so that
        // one which left `host` does not stay hidden. `SplitContainerView` gives a hidden pane its size all the same.
        for container in controller.workspaces.flatMap({ $0.panes.values.map(\.container) }) {
            let hidden = coverView != nil && container.isDescendant(of: host) && !pages.contains { $0.isDescendant(of: container) }
            if container.isHidden != hidden { container.isHidden = hidden }
        }
    }

    /// Whether `other` is behind the cover.
    func covers(_ other: NSView) -> Bool {
        guard let coverView, isViewLoaded else { return false }
        return other.isDescendant(of: view) && !other.isDescendant(of: coverView)
    }

    func cover(with cover: NSView?) {
        guard isViewLoaded, cover !== coverView else { return }
        let old = coverView
        coverView = cover
        old?.removeFromSuperview()
        hideCovered()
        guard let cover else { return updateSubagents() }
        singleSubagentStrip.isHidden = true
        cover.translatesAutoresizingMaskIntoConstraints = false
        // The cover takes the size of the panes; its own content must never size the window (and so the terminals).
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            cover.setContentHuggingPriority(.init(1), for: axis)
            cover.setContentCompressionResistancePriority(.init(1), for: axis)
        }
        view.addSubview(cover, positioned: .above, relativeTo: singleSubagentStrip)
        NSLayoutConstraint.activate([
            cover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cover.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // MARK: - Subagents (Settings › Agents › Show subagents)

    /// Under the single workspace (Show subagents: Everywhere).
    private let singleSubagentStrip = SubagentStripView()
    private var singleSubagentStripHeight: NSLayoutConstraint!
    private var subagentObservers: [AnyCancellable] = []

    /// Subagent cards of every tile, or of the single workspace; cheap enough for the 1 s activity ticks.
    func updateSubagents() {
        guard isViewLoaded else { return }
        let display = AppSettings.shared.showSubagents
        let tiling = controller.isTiling && !tileViews.isEmpty
        if tiling {
            for (id, tile) in tileViews {
                tile.updateSubagents(controller.workspace(id: id)?.subagents ?? [], shown: display != .off)
            }
        }
        let single = !tiling && display == .everywhere ? controller.selectedWorkspace?.subagents ?? [] : []
        singleSubagentStrip.isHidden = single.isEmpty || coverView != nil
        singleSubagentStripHeight.constant = single.isEmpty ? 0 : SubagentStripView.height
        singleSubagentStrip.update(single)
        sizeOffscreenPanesSoon()  // a workspace's strip coming or going changes its height when shown
    }

    // MARK: - Dropping workspaces (tiled view by drag)

    /// Tile under the drag, its drop zone and the highlight; nil when the drop would change nothing.
    private func dropTarget(for info: NSDraggingInfo) -> (moving: [String], target: String, zone: TileDropZone, highlight: NSRect)? {
        let moving = info.cmdsWorkspaceIDs
        guard !moving.isEmpty, let arrangement = controller.displayedTileArrangement else { return nil }
        let point = view.convert(info.draggingLocation, from: nil)
        var frames: [String: NSRect] = [:]
        if controller.isTiling {
            for (id, tile) in tileViews where tile.window != nil { frames[id] = tile.convert(tile.bounds, to: view) }
        } else if let id = controller.selectedWorkspaceID, controller.selectedWorkspace?.root != nil {
            frames[id] = host.convert(host.bounds, to: view)
        }
        guard let (target, frame) = frames.first(where: { $0.value.contains(point) }) else { return nil }
        let zone = TileDropZone.zone(at: point, in: frame)
        guard arrangement.dropping(moving, on: target, zone: zone) != nil else { return nil }
        let row = arrangement.position(of: target).map { arrangement.rows[$0.row] } ?? [target]
        let rowFrame = row.compactMap { frames[$0] }.reduce(frame) { $0.union($1) }
        return (moving, target, zone, zone.highlight(tile: frame, row: rowFrame))
    }

    private func dragUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        if let pane = info.cmdsPaneID {
            let point = view.convert(info.draggingLocation, from: nil)
            clearTabDropMarks()
            if let tab = tabDropTarget(moving: pane, at: point) {
                if let bar = tab.bar {
                    bar.showDropMark(at: bar.convert(point, from: view))
                    dropHighlight.show(nil)
                } else {
                    dropHighlight.show(tab.highlight)
                }
                return .move
            }
            let drop = paneDropTarget(moving: pane, info)
            dropHighlight.show(drop?.highlight)
            return drop == nil ? [] : .move
        }
        guard let drop = dropTarget(for: info) else {
            dropHighlight.show(nil)
            return []
        }
        dropHighlight.show(drop.highlight)
        return info.cmdsDropOperation
    }

    private func clearTabDropMarks() {
        for entry in tabBars { entry.bar?.showDropMark(at: nil) }
    }

    private func performDrop(_ info: NSDraggingInfo) -> Bool {
        clearTabDropMarks()
        if let pane = info.cmdsPaneID, let tab = tabDropTarget(moving: pane, at: view.convert(info.draggingLocation, from: nil)) {
            dropHighlight.show(nil)
            let drop = tab.drop
            DispatchQueue.main.async { [weak self] in self?.controller.dropPane(pane, drop) }
            return true
        }
        if let pane = info.cmdsPaneID {
            guard let drop = paneDropTarget(moving: pane, info) else { return false }
            dropHighlight.show(nil)
            // After the drag session, like tile drops: the move rebuilds the views, the dragged grip's included.
            let paneDrop = PaneDrop(on: drop.target, side: drop.side)
            DispatchQueue.main.async { [weak self] in self?.controller.dropPane(pane, paneDrop) }
            return true
        }
        guard let drop = dropTarget(for: info) else { return false }
        dropHighlight.show(nil)
        // After the drag session: the drop rebuilds the tiles, the header that started a tile drag included.
        let (moving, target, zone) = (drop.moving, drop.target, drop.zone)
        DispatchQueue.main.async { [weak self] in
            self?.controller.dropOnTile(moving, target: target, zone: zone)
        }
        return true
    }

    // MARK: - Dropping panes (#218)

    /// The pane under `point` (this view's flipped coordinates) other than the dragged one, the side it would go to
    /// (nil: the centre, a swap) and the highlight. Works across the tiles of the tiled view.
    func paneDropTarget(moving: String, at point: NSPoint) -> (target: String, side: PaneSide?, highlight: NSRect)? {
        for pane in visiblePanes {
            let frame = pane.container.convert(pane.container.bounds, to: view)
            guard frame.contains(point) else { continue }
            guard pane.id != moving else { return nil }
            let side = PaneSide(zone: TileDropZone.zone(at: point, in: frame))
            return (pane.id, side, side?.highlight(in: frame) ?? frame)
        }
        return nil
    }

    /// A drop that makes the dragged pane a tab: on a tab bar (between its tabs), or on the strip along the top of a
    /// pane without tabs (a new group of the two). nil elsewhere.
    func tabDropTarget(moving: String, at point: NSPoint) -> (drop: PaneDrop, highlight: NSRect, bar: TabBarView?)? {
        if let (bar, shownID) = tabBar(at: point) {
            let index = bar.insertionIndex(at: bar.convert(point, from: view))
            return (.tab(target: shownID, index: index), bar.convert(bar.bounds, to: view), bar)
        }
        for pane in visiblePanes {
            let frame = pane.container.convert(pane.container.bounds, to: view)
            guard frame.contains(point), pane.id != moving, frame.height > Self.tabStripHeight * 4,
                  point.y < frame.minY + Self.tabStripHeight,
                  controller.workspace(id: pane.workspaceID)?.root?.leaf(for: pane.id)?.isTabGroup == false else { continue }
            return (.tab(target: pane.id, index: nil),
                    NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: Self.tabStripHeight), nil)
        }
        return nil
    }

    /// The strip along the top of a pane where a dropped pane becomes its tab.
    static let tabStripHeight: CGFloat = 26

    /// `paneDropTarget(moving:at:)` at the mouse of a drag.
    private func paneDropTarget(moving: String, _ info: NSDraggingInfo)
        -> (target: String, side: PaneSide?, highlight: NSRect)? {
        paneDropTarget(moving: moving, at: view.convert(info.draggingLocation, from: nil))
    }

    /// Tiles of the tiled view by workspace id (empty in the single view).
    private var tileViews: [String: WorkspaceTileView] = [:]

    /// Rebuilds the view tree only when the workspace(s), structure or zoom changed; otherwise updates rings.
    func render() {
        defer {
            updateTabBars()
            updateSubagents()
            sizeOffscreenPanesSoon()
        }
        if controller.isTiling {
            renderTiles()
            return
        }
        guard let workspace = controller.selectedWorkspace, let root = workspace.root else {
            if renderedKey != "empty" {
                renderedKey = "empty"
                tileViews = [:]
                install(emptyState)
            }
            return
        }
        let key = "\(workspace.id)|\(workspace.zoomedPaneID ?? "-")|\(root.structureKey)"
        if key != renderedKey {
            renderedKey = key
            tileViews = [:]
            rebuild { self.makeWorkspaceView(workspace, root: root) }
        }
        updateRings(of: workspace, active: true, tiled: false)
    }

    /// Tiled view: one `WorkspaceTileView` per tiled workspace in a `TileGridView`, or the zoomed tile alone.
    /// Pane containers move into the tiles (terminal surfaces keep running; they get the new size on layout).
    private func renderTiles() {
        let tiles = controller.tiledWorkspaces
        let zoomed = controller.tileZoomedWorkspaceID.flatMap(controller.workspace(id:))
        let shown = zoomed.map { [$0] } ?? tiles
        let structure = shown.map { "\($0.id)|\($0.zoomedPaneID ?? "-")|\($0.root?.structureKey ?? "")" }
        let shape = controller.tileArrangement.map { $0.shape.map(String.init).joined(separator: ",") } ?? "auto"
        let key = "tiles|\(zoomed?.id ?? "-")|\(controller.hiddenTileCount)|\(shape)|" + structure.joined(separator: ";")
        if key != renderedKey {
            renderedKey = key
            rebuild {
                var views: [String: WorkspaceTileView] = [:]
                let tiles = shown.compactMap { workspace -> WorkspaceTileView? in
                    guard let root = workspace.root else { return nil }
                    let tile = WorkspaceTileView(workspaceID: workspace.id, content: self.makeWorkspaceView(workspace, root: root))
                    let id = workspace.id
                    tile.onActivate = { [weak self] in self?.activateTile(id) }
                    tile.onToggleZoom = { [weak self] in
                        self?.activateTile(id)
                        self?.controller.toggleTileZoom()
                    }
                    tile.onDraggedOut = { [weak self] in self?.controller.removeFromTiles(id) }
                    views[id] = tile
                    return tile
                }
                self.tileViews = views
                if zoomed != nil, let only = tiles.first {
                    self.grid = nil
                    return only
                }
                let grid = TileGridView(tiles: tiles, hidden: self.controller.hiddenTileCount,
                                    fixedShape: self.controller.tileArrangement?.shape,
                                    loadRatios: { [weak self] ids, shape in self?.controller.tileRatios(for: ids, shape: shape) },
                                    saveRatios: { [weak self] ratios, ids, shape in
                                        self?.controller.setTileRatios(ratios, for: ids, shape: shape)
                                        // The tiles' background tabs (#1175), after the grid's layout.
                                        self?.offscreenSizedInputs = nil
                                        self?.sizeOffscreenPanesSoon()
                                    })
                self.grid = grid
                return grid
            }
        }
        for workspace in shown {
            let active = workspace.id == controller.selectedWorkspaceID
            tileViews[workspace.id]?.update(with: workspace, active: active, zoomed: zoomed != nil)
            updateRings(of: workspace, active: active, tiled: true)
        }
    }

    /// Clicking a tile's header: its focused pane takes the keyboard.
    private func activateTile(_ workspaceID: String) {
        guard let workspace = controller.workspace(id: workspaceID),
              let pane = workspace.focusedPane ?? workspace.orderedPanes.first else { return }
        try? controller.focusPane(id: pane.id)
    }

    /// Replaces the hosted view; keeps the keyboard in the content area when it was there.
    private func rebuild(_ make: () -> NSView) {
        tabBars = []
        let isFirstResponderInside = (view.window?.firstResponder as? NSView)?.isDescendant(of: host) ?? false
        install(make())
        if isFirstResponderInside || view.window?.firstResponder === view.window {
            controller.focusedPane?.focus()
        }
        if TabBarAccessibilityElement.takeVoiceOverAction() {
            // A tab shown, added or closed from VoiceOver: its bar is new, so put VoiceOver on its shown tab (#919).
            view.layoutSubtreeIfNeeded()
            if let window = view.window, let paneID = controller.focusedPane?.id,
               let element = tabBar(forPane: paneID)?.selectedAccessibilityElement {
                NSAccessibility.post(element: window, notification: .layoutChanged, userInfo: [.uiElements: [element]])
            }
        }
    }

    private func makeWorkspaceView(_ workspace: Workspace, root: SplitNode) -> NSView {
        if let zoomed = workspace.zoomedPaneID.flatMap({ workspace.panes[$0] }) { return zoomed.container }
        return makeView(for: root, in: workspace)
    }

    /// Attention rings and the focus outline. In a tile the outline marks the focused pane of the active tile only;
    /// a single-pane tile leaves attention to the tile's own ring.
    private func updateRings(of workspace: Workspace, active: Bool, tiled: Bool) {
        let multiple = workspace.showsSeveralPanes && workspace.zoomedPaneID == nil
        for pane in workspace.panes.values {
            pane.container.attention = pane.attention && (!tiled || multiple)
            pane.container.showsFocus = multiple && active && pane.id == workspace.focusedPaneID
        }
    }

    /// Panes on screen: the selected workspace's, or those of every tile. In this window: the page of a hidden tab an agent
    /// works on is in an off-screen one (`OffscreenRenderHost`), whose coordinates say nothing about a click here (#1273).
    private var visiblePanes: [Pane] {
        let shown = controller.isTiling ? controller.tiledWorkspaces : controller.selectedWorkspace.map { [$0] } ?? []
        guard let window = view.window else { return [] }
        return shown.flatMap { $0.panes.values }.filter { $0.container.window === window }
    }

    /// Pane under a point in window coordinates.
    func paneID(atWindowPoint point: NSPoint) -> String? {
        guard coverView == nil else { return nil }  // a click on the operations view is none on the pane behind it (#1488)
        for pane in visiblePanes {
            if pane.container.convert(pane.container.bounds, to: nil).contains(point) { return pane.id }
        }
        return nil
    }

    /// The split view on screen that draws `node` (keyboard resize, #919).
    func splitView(for node: SplitNode) -> SplitContainerView? {
        func find(_ view: NSView) -> SplitContainerView? {
            if let split = view as? SplitContainerView, split.node === node { return split }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return find(view)
    }

    /// Nearest visible pane in `direction` from the focused pane.
    func neighbor(of paneID: String, direction: FocusDirection) -> String? {
        var frames: [String: NSRect] = [:]
        for pane in visiblePanes {
            frames[pane.id] = pane.container.convert(pane.container.bounds, to: nil)
        }
        guard let current = frames[paneID] else { return nil }
        let tolerance: CGFloat = 4
        // Window coordinates are not flipped: "up" means larger y.
        let candidates = frames.compactMap { id, frame -> (id: String, distance: CGFloat, offset: CGFloat)? in
            guard id != paneID else { return nil }
            let distance: CGFloat
            let overlap: CGFloat
            switch direction {
            case .left:
                guard frame.maxX <= current.minX + tolerance else { return nil }
                distance = current.minX - frame.maxX
                overlap = min(frame.maxY, current.maxY) - max(frame.minY, current.minY)
            case .right:
                guard frame.minX >= current.maxX - tolerance else { return nil }
                distance = frame.minX - current.maxX
                overlap = min(frame.maxY, current.maxY) - max(frame.minY, current.minY)
            case .up:
                guard frame.minY >= current.maxY - tolerance else { return nil }
                distance = frame.minY - current.maxY
                overlap = min(frame.maxX, current.maxX) - max(frame.minX, current.minX)
            case .down:
                guard frame.maxY <= current.minY + tolerance else { return nil }
                distance = current.minY - frame.maxY
                overlap = min(frame.maxX, current.maxX) - max(frame.minX, current.minX)
            }
            guard overlap > 0 else { return nil }
            let offset = direction == .left || direction == .right
                ? abs(frame.midY - current.midY) : abs(frame.midX - current.midX)
            return (id, distance, offset)
        }
        return candidates.min { ($0.distance, $0.offset) < ($1.distance, $1.offset) }?.id
    }

    // MARK: - Panes not on screen (#1175)

    /// The content size the panes off screen were last sized for.
    private var offscreenSizedFor: NSSize = .zero
    /// What the last pass depended on: a pass that would find the same is skipped.
    private var offscreenSizedInputs: OffscreenInputs?
    private var offscreenSizingQueued = false
    /// Restarted by every content size change: a live resize, the sidebar's or the console's animation or the move to
    /// full screen lay out every frame, and each new size would reflow every hidden terminal and signal its program.
    private var offscreenResizeTimer: Timer?
    private static let offscreenResizeDelay: TimeInterval = 0.2

    override func viewDidLayout() {
        super.viewDidLayout()
        if host.bounds.size != offscreenSizedFor { sizeOffscreenPanesAfterResize() }
    }

    /// After a content size change: `sizeOffscreenPanes` once the size has not changed for 0.2 s (and the window's
    /// live resize is over: its end calls this again).
    private func sizeOffscreenPanesAfterResize() {
        offscreenResizeTimer?.invalidate()
        let delay = Self.offscreenResizeDelay
        offscreenResizeTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.offscreenResizeTimer = nil
                guard !self.view.inLiveResize else { return }
                PerfProbe.measure("window.offscreenPaneSizing") { self.sizeOffscreenPanes() }
            }
        }
    }

    /// After a render (a new pane or workspace, a split, a tab or pane moved, another workspace shown):
    /// `sizeOffscreenPanes` once at the next turn, however many renders come in this one. Left to the timer while a
    /// content size change is settling.
    private func sizeOffscreenPanesSoon() {
        guard !offscreenSizingQueued else { return }
        offscreenSizingQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.offscreenSizingQueued = false
                guard self.offscreenResizeTimer == nil, !self.view.inLiveResize else { return }
                PerfProbe.measure("window.offscreenPaneSizing") { self.sizeOffscreenPanes() }
            }
        }
    }

    /// Gives every terminal pane that is in no window the size it will have when shown (`PaneContainerView
    /// .sizeOffscreen`): only the selected workspace (or the tiles) is installed, so a workspace not shown since
    /// launch or creation would keep its panes' init size, and one shown before the size it had then. A pane takes its
    /// place in its workspace's split tree at the content size it will have (`SplitLayout.paneFrames`, the frames the
    /// split and tab views lay out; a tab behind another, its group's place; less the subagent strip when that
    /// workspace shows one, `singleViewHeight`). In the tiled view a tile's background tab takes
    /// the size of its group's shown tab; the panes of tiled workspaces without a tile on screen (the others while one
    /// tile is zoomed, those beyond the grid's limit) and the other panes of a zoomed tile are left as they are: their
    /// size depends on the grid.
    private func sizeOffscreenPanes() {
        // Nothing to do when nothing changed: most passes, so before the layout (#1182).
        guard offscreenInputs() != offscreenSizedInputs else { return }
        // Frames first: the content height after a subagent strip came or went, the tiles' shown panes that a
        // background tab copies (entering the tiled view).
        view.layoutSubtreeIfNeeded()
        let size = host.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        offscreenSizedFor = size
        let tiling = controller.isTiling, scale = view.window?.backingScaleFactor
        let tiled = tiling ? Set(controller.tiledWorkspaces.map(\.id)) : []
        for workspace in controller.workspaces {
            guard let root = workspace.root else { continue }
            if tiled.contains(workspace.id) {
                guard tileViews[workspace.id] != nil else { continue }
                for pane in workspace.panes.values where pane.terminal != nil && pane.container.window == nil {
                    if let front = root.leaf(for: pane.id)?.paneID.flatMap({ workspace.panes[$0] }),
                       front.container.window != nil {
                        pane.container.sizeOffscreen(front.container.bounds.size, scale: scale)
                    }
                }
                continue
            }
            var frames: [String: CGRect]?
            for pane in workspace.panes.values where pane.terminal != nil && pane.container.window == nil {
                if frames == nil {
                    let bounds = CGRect(x: 0, y: 0, width: size.width, height: singleViewHeight(of: workspace))
                    frames = SplitLayout.paneFrames(root, in: bounds, zoomedPaneID: workspace.zoomedPaneID,
                                                    gap: SplitContainerView.gap, tabBarHeight: TabBarView.height)
                }
                if let frame = frames?[pane.id] {
                    pane.container.sizeOffscreen(frame.size, scale: scale)
                }
            }
        }
        // Taken after sizing: the next pass finds the same unless something changed.
        offscreenSizedInputs = offscreenInputs()
    }

    /// The single view's content height when `workspace` is shown: the subagent strip under it (Show subagents:
    /// Everywhere) takes its height from the content, for the selected workspace or any other (`updateSubagents`).
    private func singleViewHeight(of workspace: Workspace) -> CGFloat {
        let withoutStrip = host.bounds.height + singleSubagentStripHeight.constant
        return withoutStrip - (showsSubagentStrip(workspace) ? SubagentStripView.height : 0)
    }

    private func showsSubagentStrip(_ workspace: Workspace) -> Bool {
        AppSettings.shared.showSubagents == .everywhere && workspace.panes.values.contains { !$0.subagents.isEmpty }
    }

    /// Everything the sizes of `sizeOffscreenPanes` follow: the content size, what is shown or tiled, and per
    /// workspace its subagent strip, zoom, tree (tabs and divider ratios included) and the size of every pane and
    /// terminal view. `render` runs on every state change; most change none of these. Made without a layout: what
    /// makes one change a frame (the strips, the views on screen) is in it itself, a divider of the tile grid clears
    /// `offscreenSizedInputs` (#1182).
    private struct OffscreenInputs: Equatable {
        var size: NSSize
        var stripHeight: CGFloat
        /// Per tile: its strip follows `hasSubagents` only at the next render, which may come after a pass.
        var tileStripHeights: [String: CGFloat]
        var showSubagents: SubagentDisplay
        /// What is on screen: the workspace, or the tiles, their grid and the zoomed one.
        var rendered: String?
        var tiled: [String]
        var workspaces: [SplitLayout.Input]
    }

    private func offscreenInputs() -> OffscreenInputs {
        var inputs: [SplitLayout.Input] = []
        inputs.reserveCapacity(offscreenSizedInputs?.workspaces.count ?? 0)
        for workspace in controller.workspaces {
            guard let root = workspace.root else { continue }
            let panes = workspace.panes
            inputs.append(.workspace(id: workspace.id, zoomedPaneID: workspace.zoomedPaneID,
                                     hasSubagents: panes.values.contains { !$0.subagents.isEmpty }))
            SplitLayout.appendInputs(of: root, to: &inputs) { id in
                // Every container (a tile's shown browser that a background terminal tab copies), and the terminal
                // view inside (a new surface after an SSH reconnect).
                guard let pane = panes[id] else { return (.zero, .zero) }
                return (pane.container.frame.size, pane.terminal?.view.frame.size ?? .zero)
            }
        }
        return OffscreenInputs(size: host.bounds.size, stripHeight: singleSubagentStripHeight.constant,
                               tileStripHeights: tileViews.mapValues(\.stripHeight),
                               showSubagents: AppSettings.shared.showSubagents, rendered: renderedKey,
                               tiled: controller.isTiling ? controller.tiledWorkspaces.map(\.id) : [],
                               workspaces: inputs)
    }

    // MARK: - Tab bars

    private struct TabBarEntry {
        let workspaceID: String
        weak var node: SplitNode?
        weak var bar: TabBarView?
    }

    /// The tab bars of the views on screen (made by `makeView`; dropped on every rebuild).
    private var tabBars: [TabBarEntry] = []

    private func updateTabBar(_ bar: TabBarView, node: SplitNode, in workspace: Workspace) {
        let tabs = node.tabs.compactMap { id -> TabItem? in
            guard let pane = workspace.panes[id] else { return nil }
            let title = pane.agentTopic ?? DefaultTitle.localized(pane.title)
            let detail = pane.url ?? pane.preview?.path ?? pane.files?.folder ?? pane.workingDirectory
            return TabItem(paneID: id, title: title, kind: pane.kind, mark: pane.attentionKind.flatMap { StateMark.of(calls: [$0], activity: nil) } ?? pane.check?.mark, icon: pane.browser?.favicon,
                           detail: detail.map { $0.hasPrefix("/") ? ($0 as NSString).abbreviatingWithTildeInPath : $0 })
        }
        let active = workspace.id == controller.selectedWorkspaceID && node.tabs.contains(workspace.focusedPaneID ?? "")
        bar.update(tabs: tabs, selected: node.paneID, active: active)
    }

    /// Titles, attention dots and the active state of every tab bar on screen.
    private func updateTabBars() {
        tabBars.removeAll { $0.bar == nil || $0.node == nil }
        for entry in tabBars {
            guard let bar = entry.bar, let node = entry.node, let workspace = controller.workspace(id: entry.workspaceID)
            else { continue }
            updateTabBar(bar, node: node, in: workspace)
        }
    }

    /// The tab bar of the group holding `paneID`, on screen (tests: `debug.tab_bar`).
    func tabBar(forPane paneID: String) -> TabBarView? {
        tabBars.first { $0.node?.tabs.contains(paneID) == true && $0.bar?.window != nil }?.bar
    }

    /// The tab bar under `point` (this view's flipped coordinates) and the tab group's shown pane.
    private func tabBar(at point: NSPoint) -> (bar: TabBarView, shownID: String)? {
        for entry in tabBars {
            guard let bar = entry.bar, bar.window != nil, let shown = entry.node?.paneID else { continue }
            if bar.convert(bar.bounds, to: view).contains(point) { return (bar, shown) }
        }
        return nil
    }

    private func install(_ content: NSView) {
        host.subviews.forEach { $0.removeFromSuperview() }
        content.translatesAutoresizingMaskIntoConstraints = true
        content.frame = host.bounds
        content.autoresizingMask = [.width, .height]
        host.addSubview(content)
        hideCovered()
    }

    private func makeView(for node: SplitNode, in workspace: Workspace) -> NSView {
        switch node.content {
        case .leaf(let id):
            let shown = workspace.panes[id]?.container ?? NSView()
            guard node.isTabGroup else { return shown }
            let bar = TabBarView()
            let workspaceID = workspace.id
            bar.onSelect = { [weak self] paneID in try? self?.controller.selectTab(paneID: paneID) }
            bar.onClose = { [weak self] paneID in
                guard let self, let pane = self.controller.pane(id: paneID) else { return }
                self.controller.confirmClosing([pane], title: String(localized: "Close “\(pane.title)”?", comment: "Asking before closing a busy pane (#919)"),
                                               window: self.view.window) { [weak self] in try? self?.controller.closePane(id: paneID) }
            }
            bar.onNewTab = { [weak self, weak node] in
                guard let self, let shownID = node?.paneID else { return }
                _ = try? self.controller.newTab(paneID: shownID)
            }
            bar.onDraggedOutOfWindow = { [weak self] paneID in self?.controller.movePaneToNewWorkspaceFromUI(paneID: paneID) }
            bar.onTabCommand = { [weak self] command, paneID in self?.controller.runTabCommand(command, paneID: paneID) }
            tabBars.append(TabBarEntry(workspaceID: workspaceID, node: node, bar: bar))
            updateTabBar(bar, node: node, in: workspace)
            return TabGroupView(shown: shown, bar: bar)
        case .split(let axis, let first, let second):
            let view = SplitContainerView(node: node, axis: axis,
                                          first: makeView(for: first, in: workspace),
                                          second: makeView(for: second, in: workspace))
            let workspaceID = workspace.id
            view.onRatioCommitted = { [weak self] in self?.controller.layoutDidChange(workspaceID: workspaceID) }
            return view
        }
    }
}

private final class EmptyStateView: NSView {
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        let title = NSTextField(labelWithString: String(localized: "No workspaces"))
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = ChromeColors.text2
        let button = NSButton(title: String(localized: "New Workspace  ⌘N"), target: self, action: #selector(create))
        button.bezelStyle = .rounded
        let stack = NSStackView(views: [title, button])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func create() { action() }
}
