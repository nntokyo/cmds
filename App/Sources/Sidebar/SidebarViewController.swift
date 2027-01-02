import AppKit
import CmdsCore

/// The table of the sidebar: ⌘F while it has the keyboard opens the filter.
private final class SidebarTableView: NSTableView {
    var onFind: (() -> Void)?
    /// Esc with the sidebar focused (leaves the tiled view).
    var onCancel: (() -> Void)?
    /// Row under the last mouse-down: the only row a drag carries.
    private(set) var mouseDownRow = -1
    /// Before the mouse-down is tracked: nothing is selected by it yet.
    var onMouseDown: (() -> Void)?
    /// The mouse-down's tracking ended: `wasClick` = released without starting a drag.
    var onMouseDownEnded: ((_ wasClick: Bool) -> Void)?
    /// A drag left the table or ended (hides the "cannot reorder" hint).
    var onDragExit: (() -> Void)?
    var didBeginDrag = false
    #if DEBUG
    var debugMouseDownReturned: (() -> Void)?
    #endif

    override func mouseDown(with event: NSEvent) {
        mouseDownRow = row(at: convert(event.locationInWindow, from: nil))
        didBeginDrag = false
        onMouseDown?()
        // NSTableView tracks the mouse until it is released or a drag starts.
        super.mouseDown(with: event)
        #if DEBUG
        debugMouseDownReturned?()
        #endif
        onMouseDownEnded?(!didBeginDrag && NSApp.currentEvent?.type == .leftMouseUp)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDragExit?()
    }

    // NSTableView does not implement draggingEnded(_:): no super call (it would throw "unrecognized selector").
    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragExit?()
    }

    override func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { super.cancelOperation(sender) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            onFind?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Group header row ("Group by Project").
private final class GroupHeaderView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarGroupHeader")
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.font = .systemFont(ofSize: SidebarTextSize.size(11), weight: .semibold)
        label.textColor = ChromeColors.text2
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// A named group's header (#525): disclosure, name, member count; collapsed, also how many members need you (orange)
/// and a dot while one works. Drag it to move the whole group; right-click for Rename, Ungroup, Move.
private final class NamedGroupHeaderView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarNamedGroupHeader")
    let disclosure = NSButton()
    let label = NSTextField(labelWithString: "")
    let badges = NSTextField(labelWithString: "")
    var onToggle: (() -> Void)?

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.title = ""
        disclosure.controlSize = .small
        disclosure.target = self
        disclosure.action = #selector(toggled)
        label.lineBreakMode = .byTruncatingTail
        badges.alignment = .right
        badges.setContentCompressionResistancePriority(.required, for: .horizontal)
        disclosure.setContentCompressionResistancePriority(.required, for: .horizontal)
        // A long name is cut, never the triangle or the counts.
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badges.setAccessibilityElement(false)
        for view in [disclosure, label, badges] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            disclosure.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            disclosure.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor, constant: 2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            badges.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            badges.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            badges.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggled() { onToggle?() }

    /// What the header shows (#1170: set again only when it changes).
    private struct Shown: Equatable {
        var name: String
        var collapsed: Bool
        var hidesSelection: Bool
        var shown: Bool
        var count: Int
        var waiting: Int
        var working: Bool
        var scale: CGFloat
    }
    private var applied: Shown?

    /// `shown`: the tiled view shows exactly this group (a click on the header did, #543).
    func configure(name: String, collapsed: Bool, members: [Workspace], selectedID: String?, shown: Bool = false) {
        let hidesSelection = collapsed && members.contains { $0.id == selectedID }
        let waiting = members.filter { AgentActivityStyle.needsUser($0) }.count
        let working = members.contains { AgentActivityStyle.isWorking($0) }
        let shownState = Shown(name: name, collapsed: collapsed, hidesSelection: hidesSelection, shown: shown,
                          count: members.count, waiting: waiting, working: working, scale: SidebarTextSize.scale)
        guard shownState != applied else { return }
        applied = shownState
        disclosure.state = collapsed ? .off : .on
        label.stringValue = name
        label.font = .systemFont(ofSize: SidebarTextSize.size(11), weight: shown ? .bold : .semibold)
        label.textColor = hidesSelection || shown ? ChromeColors.horizon : ChromeColors.text2
        let font = NSFont.systemFont(ofSize: SidebarTextSize.size(10), weight: .medium)
        let text = NSMutableAttributedString()
        if collapsed {
            if waiting > 0 {
                text.append(NSAttributedString(string: "● \(waiting)  ", attributes: [.font: font, .foregroundColor: ChromeColors.needsYou]))
            }
            if working {
                text.append(NSAttributedString(string: "●  ", attributes: [.font: font, .foregroundColor: ChromeColors.horizon]))
            }
        }
        text.append(NSAttributedString(string: "\(members.count)", attributes: [.font: font, .foregroundColor: ChromeColors.text3]))
        badges.attributedStringValue = text
        let state = collapsed ? String(localized: "collapsed", comment: "sidebar group header, accessibility")
            : String(localized: "expanded", comment: "sidebar group header, accessibility")
        var parts = [name, String(localized: "\(members.count) workspaces", comment: "sidebar group header, accessibility"), state]
        if waiting > 0 { parts.append(String(localized: "\(waiting) need input", comment: "sidebar group header, accessibility")) }
        if working { parts.append(String(localized: "an agent is working", comment: "sidebar group header, accessibility")) }
        setAccessibilityLabel(parts.joined(separator: ", "))
        disclosure.setAccessibilityLabel(collapsed ? String(localized: "Expand Group") : String(localized: "Collapse Group"))
    }
}

/// Vertical tabs: one row per workspace. Drag to reorder, double-click to rename, context menu, filter (⌥⌘F),
/// optional grouping by project.
@MainActor
final class SidebarViewController: NSViewController {
    private enum Row: Equatable {
        /// A project header (grouping on): its title and tooltip (the project directory).
        case group(title: String, path: String)
        /// A named group's header (#525).
        case named(String)
        case workspace(String)

        var workspaceID: String? {
            if case .workspace(let id) = self { return id }
            return nil
        }
    }

    private let controller: AppController
    private let tableView = SidebarTableView()
    private let filterField = NSSearchField()
    private let usageFooter = SystemUsageView()
    private let compactFooter = CompactUsageView()
    private let compactButton = NSButton()
    /// Next to New Workspace (full sidebar only): the Recent Agent Sessions menu (File › Recent Agent Sessions).
    private let recentButton = NSButton()
    /// Opens the workspace's folder as a tree (File › Open Folder Tree, ⌃⌘E).
    private let treeButton = NSButton()
    private lazy var recentSessions = RecentAgentSessionsMenu(controller: controller)
    /// Shown while a row is dragged over the sidebar but reordering is off (filter or grouping).
    private let reorderHint = NSTextField(wrappingLabelWithString: "")
    /// A plain click on an unselected row selects on release, so the row can be dragged onto the content area
    /// without switching to it first.
    private var deferredClickRow: Int?
    /// The workspace under a click's first press (nil: a group's header), and when. With short rows (#1365) selecting it moves the rows, and
    /// the second press can hit another.
    private var firstPressed: (id: String?, at: TimeInterval)?
    /// This press is a click's second one, and the rows moved under it: it does nothing by itself.
    private var pressMissed = false
    /// Tests only (`debugClickRow`).
    private var debugPressedLow = NSPoint.zero
    /// The workspace a plain mouse-down was on, unless it was on the screen already. Its id: the rows can change until the release.
    private var pressedHiddenWorkspace: String?
    private var rows: [Row] = []
    /// Last height given to the table per workspace; reloads re-measure and tell the table only about rows that changed.
    private var rowHeights: [String: CGFloat] = [:]
    private var isSyncingSelection = false
    private var lastWidth: CGFloat = 0
    /// Constraints swapped between the full sidebar and the compact rail.
    private var fullConstraints: [NSLayoutConstraint] = []
    private var compactConstraints: [NSLayoutConstraint] = []
    /// Top of the rail's toggle button: below the title bar (the traffic lights are wider than the rail).
    private var compactTopConstraint: NSLayoutConstraint?
    private var filterShownConstraints: [NSLayoutConstraint] = []
    private var filterHiddenConstraints: [NSLayoutConstraint] = []
    /// Directory → project root (git top level), for grouping without touching the disk on every reload.
    private var projectRoots: [String: String] = [:]

    /// Width of the compact rail.
    static let compactWidth: CGFloat = 52
    static let groupDefaultsKey = "SidebarGroupByProject"
    /// The toggle button at the top of the sidebar was clicked (the window controller resizes the split).
    var onToggleCompact: (() -> Void)?
    /// The rows changed without a state change (filter, grouping): "tile all" follows the visible rows.
    /// True when the person's filter text changed them (not when the filter was cleared).
    var onRowsChanged: ((_ filtering: Bool) -> Void)?

    /// Workspace ids in row order (filter and grouping applied): the order of the tiled view.
    var visibleWorkspaceIDs: [String] {
        // Computed now, not from `rows`: a workspace created this moment is not in the table yet.
        computeRows().compactMap(\.workspaceID)
    }

    /// Compact rail: workspace numbers, state dots and status colours; tiny meters in the footer.
    var isCompact = false {
        didSet {
            guard isCompact != oldValue, isViewLoaded else { return }
            applyMode()
        }
    }

    private var filterText = ""
    /// During the reload for a filter text the person changed, which tells `onRowsChanged` itself.
    private var filterJustChanged = false
    private var isFilterShown = false

    /// Rows grouped under their project directory (git top level, else the directory). Saved like the compact state:
    /// isolated test instances neither read nor write it and start grouped only with `CMDS_SIDEBAR_GROUPED=1`.
    private(set) var groupsByProject: Bool = {
        if CmdsEnv.supportDirectoryOverride() != nil {
            return ProcessInfo.processInfo.environment["CMDS_SIDEBAR_GROUPED"] == "1"
        }
        return UserDefaults.standard.bool(forKey: groupDefaultsKey)
    }()

    /// Named groups exist (#525): they take the place of Group by Project, which then makes groups once.
    private var hasNamedGroups: Bool { controller.workspaces.contains { $0.group != nil } }

    /// Group by Project shows: on, and no named groups.
    private var groupsRowsByProject: Bool { groupsByProject && !hasNamedGroups }

    /// Drag-reordering: not while filtered or grouped by project (named groups reorder: `WorkspaceGrouping.drop`).
    private var canReorder: Bool { filterText.isEmpty && (!groupsRowsByProject || isCompact) }

    /// Why rows cannot be dragged to reorder right now (nil = they can).
    private var reorderBlockedReason: String? {
        let filtered = !filterText.isEmpty
        let grouped = groupsRowsByProject && !isCompact
        switch (filtered, grouped) {
        case (true, true): return String(localized: "Clear the filter and turn off Group by Project to reorder workspaces.")
        case (true, false): return String(localized: "Clear the filter to reorder workspaces.")
        case (false, true): return String(localized: "Turn off Group by Project to reorder workspaces.")
        case (false, false): return nil
        }
    }

    private func notePress(on id: String?) {
        pressMissed = false
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown else { return }
        if event.clickCount > 1, let first = firstPressed, event.timestamp - first.at <= NSEvent.doubleClickInterval {
            pressMissed = id != first.id
            firstPressed = (first.id, event.timestamp)
        } else {
            firstPressed = (id, event.timestamp)
        }
    }

    private func goesToPanes(_ row: Row?) -> Bool {
        guard let row else { return false }
        if case .named = row { return true }
        return row.workspaceID != nil
    }

    /// The deferred plain click (see `deferredClickRow`): select the row now unless the mouse-down became a drag.
    private func mouseDownEnded(wasClick: Bool) {
        if pressMissed {
            deferredClickRow = nil
            return
        }
        // Also on the row that is selected already, which changes no selection (#1488).
        defer { if wasClick, goesToPanes(rows[safe: tableView.mouseDownRow]) { controller.setOperationsShown(false) } }
        // A click on a named group's header (not its triangle) shows the group's workspaces side by side (#543).
        if deferredClickRow == nil, wasClick, case .named(let name)? = rows[safe: tableView.mouseDownRow],
           NSApp.currentEvent?.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty ?? true {
            do { try controller.showGroup(name) } catch { report(error) }
            return
        }
        guard let row = deferredClickRow else {
            // Selected by the table itself when the button went up. Not a workspace that was shown already: hardly anything on the
            // screen would change, and the next Return could answer a question (#1355).
            if wasClick, let id = pressedHiddenWorkspace, let workspace = controller.workspace(id: id), isShown(id),
               let asking = controller.paneThatAsks(in: workspace) {
                try? controller.focusPane(id: asking)
            } else if wasClick, controller.isTiling, NSApp.currentEvent?.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty ?? true,
                      let id = rows[safe: tableView.mouseDownRow]?.workspaceID, id != controller.selectedWorkspaceID,
                      controller.tiledWorkspaceIDs.contains(id), let pane = controller.workspace(id: id)?.focusedPane {
                // The row of a tile without the keyboard when it is the only marked row: the selected workspace may have none
                // (`TileSource`), and AppKit reports no change of the selection.
                try? controller.focusPane(id: pane.id)
            }
            return
        }
        deferredClickRow = nil
        guard wasClick, let id = rows[safe: row]?.workspaceID else { return }
        // Chosen before the workspace is shown, which clears the mark of its focused pane.
        let asking = controller.workspace(id: id).flatMap(controller.paneThatAsks)
        if let asking, !controller.isTiling {
            try? controller.focusPane(id: asking)
        } else {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if let asking { try? controller.focusPane(id: asking) }
        }
    }

    private func isShown(_ workspaceID: String) -> Bool {
        controller.isTiling ? controller.tiledWorkspaceIDs.contains(workspaceID) : workspaceID == controller.selectedWorkspaceID
    }

    init(controller: AppController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: AppSettings.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keepAwakeChanged),
                                               name: KeepAwakeManager.didChange, object: nil)
        // Accounts added, removed, reordered or limited: the account buttons at once, not at the next sample (#296).
        NotificationCenter.default.addObserver(self, selector: #selector(accountsChanged),
                                               name: AppController.accountsDidChange, object: nil)
        // The system colours changed (System Settings): the colours in layers are resolved again.
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
        let column = NSTableColumn(identifier: .init("workspace"))
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.selectionHighlightStyle = .none // `SidebarRowView` draws it
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = rowGap
        tableView.floatsGroupRows = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(renameClicked)
        tableView.registerForDraggedTypes([.cmdsWorkspace, .cmdsPane, .cmdsWorkspaceGroup])
        // ⌥ narrows the mask to copy: keep drags working with it held.
        tableView.setDraggingSourceOperationMask([.move, .copy, .generic], forLocal: true)
        tableView.onMouseDown = { [weak self] in
            guard let self else { return }
            notePress(on: rows[safe: tableView.mouseDownRow]?.workspaceID)
            let plain = NSApp.currentEvent?.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty ?? true
            pressedHiddenWorkspace = plain ? rows[safe: tableView.mouseDownRow]?.workspaceID.flatMap { self.isShown($0) ? nil : $0 } : nil
        }
        tableView.onMouseDownEnded = { [weak self] wasClick in self?.mouseDownEnded(wasClick: wasClick) }
        tableView.onDragExit = { [weak self] in self?.reorderHint.isHidden = true }
        tableView.onFind = { [weak self] in self?.beginFilter() }
        tableView.onCancel = { [weak self] in
            guard let self, self.controller.isTiling else { return NSSound.beep() }
            try? self.controller.setTiling(.off)
        }
        // ⌘-click / ⇧-click select several workspaces: they are shown side by side (tiled view).
        tableView.allowsMultipleSelection = true
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        filterField.placeholderString = String(localized: "Filter Workspaces")
        filterField.controlSize = .small
        filterField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        filterField.sendsSearchStringImmediately = true
        filterField.target = self
        filterField.action = #selector(filterChanged)
        filterField.delegate = self
        filterField.isHidden = true
        filterField.translatesAutoresizingMaskIntoConstraints = false

        let addButton = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "New Workspace"))!,
                                 target: self, action: #selector(addClicked))
        addButton.isBordered = false
        addButton.toolTip = String(localized: "New Workspace (⌘N)")
        addButton.translatesAutoresizingMaskIntoConstraints = false

        recentButton.image = NSImage(systemSymbolName: "clock.arrow.circlepath",
                                     accessibilityDescription: String(localized: "Recent Agent Sessions"))
        recentButton.isBordered = false
        recentButton.target = self
        recentButton.action = #selector(recentClicked)
        recentButton.toolTip = String(localized: "Recent Agent Sessions")
        recentButton.translatesAutoresizingMaskIntoConstraints = false

        treeButton.image = NSImage(systemSymbolName: "list.bullet.indent",
                                   accessibilityDescription: String(localized: "Open Folder Tree"))
        treeButton.isBordered = false
        treeButton.target = self
        treeButton.action = #selector(treeClicked)
        treeButton.toolTip = String(localized: "Open Folder Tree (⌃⌘E)", comment: "sidebar button: the workspace's folder as a tree in a files pane")
        treeButton.setAccessibilityIdentifier("sidebar.folderTree")
        treeButton.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        usageFooter.translatesAutoresizingMaskIntoConstraints = false
        compactFooter.translatesAutoresizingMaskIntoConstraints = false

        compactButton.isBordered = false
        compactButton.imagePosition = .imageOnly
        compactButton.contentTintColor = ChromeColors.text3
        compactButton.target = self
        compactButton.action = #selector(compactClicked)
        compactButton.translatesAutoresizingMaskIntoConstraints = false

        reorderHint.font = .systemFont(ofSize: 11)
        reorderHint.textColor = ChromeColors.text
        reorderHint.alignment = .center
        reorderHint.drawsBackground = true
        // Alpha applied at resolve time, so the hint takes the dark window's colour, not the app's (Light mode).
        reorderHint.backgroundColor = ChromeColors.raised.dynamicAlpha(0.95)
        reorderHint.isBezeled = false
        reorderHint.isHidden = true
        reorderHint.translatesAutoresizingMaskIntoConstraints = false

        let view = SidebarGroundView()
        for subview in [compactButton, filterField, scrollView, separator, usageFooter, compactFooter, addButton,
                        recentButton, treeButton, reorderHint] as [NSView] {
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            compactButton.widthAnchor.constraint(equalToConstant: 20),
            compactButton.heightAnchor.constraint(equalToConstant: 16),
            filterField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            filterField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -4),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            reorderHint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            reorderHint.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            reorderHint.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -8),
            addButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            recentButton.centerYAnchor.constraint(equalTo: addButton.centerYAnchor),
            recentButton.leadingAnchor.constraint(equalTo: addButton.trailingAnchor, constant: 10),
            treeButton.centerYAnchor.constraint(equalTo: addButton.centerYAnchor),
            treeButton.leadingAnchor.constraint(equalTo: recentButton.trailingAnchor, constant: 10),
        ])
        filterShownConstraints = [
            filterField.topAnchor.constraint(equalTo: compactButton.bottomAnchor, constant: 4),
            scrollView.topAnchor.constraint(equalTo: filterField.bottomAnchor, constant: 4),
        ]
        filterHiddenConstraints = [scrollView.topAnchor.constraint(equalTo: compactButton.bottomAnchor, constant: 2)]
        NSLayoutConstraint.activate(filterHiddenConstraints)
        let compactTop = compactButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 30)
        compactTopConstraint = compactTop
        fullConstraints = [
            compactButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 2),
            compactButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            separator.bottomAnchor.constraint(equalTo: usageFooter.topAnchor, constant: -8),
            usageFooter.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            usageFooter.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            usageFooter.bottomAnchor.constraint(equalTo: addButton.topAnchor, constant: -8),
            addButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
        ]
        compactConstraints = [
            compactTop,
            compactButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            separator.bottomAnchor.constraint(equalTo: compactFooter.topAnchor, constant: -8),
            compactFooter.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            compactFooter.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            compactFooter.bottomAnchor.constraint(equalTo: addButton.topAnchor, constant: -8),
            addButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        ]
        self.view = view
        applyMode()
    }

    /// Swaps cells, footer and button placement for the current mode (width is set by the window controller).
    private func applyMode() {
        NSLayoutConstraint.deactivate(isCompact ? fullConstraints : compactConstraints)
        NSLayoutConstraint.activate(isCompact ? compactConstraints : fullConstraints)
        if isCompact, isFilterShown { endFilter() }
        usageFooter.isHidden = isCompact
        recentButton.isHidden = isCompact
        treeButton.isHidden = isCompact
        compactFooter.isHidden = !isCompact
        let symbol = isCompact ? "sidebar.right" : "sidebar.leading"
        compactButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        compactButton.toolTip = isCompact ? String(localized: "Expand Sidebar (⌃⌘S)") : String(localized: "Compact Sidebar (⌃⌘S)")
        compactButton.setAccessibilityLabel(isCompact ? String(localized: "Expand Sidebar") : String(localized: "Compact Sidebar"))
        tableView.intercellSpacing = rowGap
        rows = computeRows()
        rowHeights = [:]
        tableView.reloadData()
        syncSelection(scroll: false)
        footerFilled = false  // the other footer shows now
        updateUsage()
    }

    /// Sidebar text size changed (cmds › Settings…): cells re-set their fonts on reload, heights are re-measured.
    @objc private func settingsChanged() {
        // What the rows and the footer show (Settings › Sidebar): heights change, so reload.
        let items = Set(SidebarItem.allCases.filter { AppSettings.shared.sidebar($0) })
        if isViewLoaded, items != appliedSidebarItems {
            appliedSidebarItems = items
            reload()
        }
        let short = AppSettings.shared.shortSidebarRows
        if isViewLoaded, short != appliedShortRows {
            appliedShortRows = short
            tableView.intercellSpacing = rowGap
            selectedRowShown = nil // every height changes: the selected row stays in view
            reload()
        }
        if isViewLoaded { usageFooter.update(offersShortRows: offersShortRows) }
        // Show Subagents (Settings › Agents): the "Sub n" badges come and go.
        let subagents = AppSettings.shared.showSubagents
        if isViewLoaded, subagents != appliedSubagentDisplay {
            appliedSubagentDisplay = subagents
            if SidebarTextSize.scale == appliedTextScale || appliedTextScale == nil { reload() }
        }
        let scale = SidebarTextSize.scale
        guard isViewLoaded, scale != appliedTextScale else { return }
        appliedTextScale = scale
        usageFooter.applyTextSize()
        compactFooter.applyTextSize()
        rowHeights = [:]
        tableView.reloadData()
        syncSelection(scroll: false)
        updateUsage()
    }

    /// nil until the first settings change (the views were built for the size at launch).
    private var appliedTextScale: CGFloat?
    private var appliedSubagentDisplay = AppSettings.shared.showSubagents
    private var appliedShortRows = AppSettings.shared.shortSidebarRows
    private var rowGap: NSSize { NSSize(width: 0, height: isCompact || AppSettings.shared.shortSidebarRows ? 2 : 4) }

    /// The rows do not fit, and nobody has chosen between short and full ones yet (#1365).
    private var offersShortRows: Bool {
        // The list's own room, not what shows of it: that shrinks while the sidebar is hidden or a scroll bounces.
        guard !AppSettings.shared.hasChosenShortSidebarRows, !isCompact, !rows.isEmpty,
              let room = tableView.enclosingScrollView?.contentSize.height, room > 1 else { return false }
        return tableView.rect(ofRow: rows.count - 1).maxY > room + 1
    }
    private var appliedSidebarItems = Set(SidebarItem.allCases.filter { AppSettings.shared.sidebar($0) })

    @objc private func keepAwakeChanged() {
        guard isViewLoaded else { return }
        // At once, covered or not: "Awake (lid closed OK)" can be the widest thing in the sidebar, so it sets its
        // narrowest width. Shown only when a window covered at launch was first seen, it widened a narrow sidebar
        // then and resized the terminals beside it (#1181).
        let status = KeepAwakeManager.shared.status
        compactFooter.update(keepAwake: status)
        usageFooter.update(keepAwake: status)
        updateUsage()
    }

    @objc private func accountsChanged() {
        guard isViewLoaded else { return }
        updateUsage()
    }

    @objc private func systemColorsChanged() {
        guard isViewLoaded else { return }
        // A row whose model did not change sets nothing again: every row (also one recycled later) re-applies in full
        // once, with the colours resolved into layers (working dot, progress strip). The rail's
        // rows set their dot on every configure.
        WorkspaceCellView.colorGeneration += 1
        reload()
    }

    @objc private func compactClicked() {
        onToggleCompact?()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // The rail starts below the title bar: the traffic lights are wider than the rail and would cover it.
        if let window = view.window {
            let titlebar = max(window.frame.height - window.contentLayoutRect.height, 0)
            let top = (titlebar > 0 ? titlebar : 28) + 2
            if compactTopConstraint?.constant != top { compactTopConstraint?.constant = top }
        }
        // Notification text wraps, so row heights depend on the sidebar width.
        guard view.bounds.width != lastWidth else { return }
        lastWidth = view.bounds.width
        rowHeights = [:]
        tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
    }

    // MARK: - Rows

    private func computeRows() -> [Row] {
        let query = filterText.trimmingCharacters(in: .whitespaces)
        let shown = controller.workspaces.filter { query.isEmpty || Self.matches($0, query) }
        if hasNamedGroups, !isCompact {
            // While filtering, the matching members show under their headers whether collapsed or not.
            let entries = WorkspaceGrouping.entries(shown.map(\.id), groupOf: controller.groupOf,
                                                    collapsed: query.isEmpty ? controller.collapsedGroups : [])
            return entries.map { entry in
                switch entry {
                case .header(let name): return .named(name)
                case .workspace(let id): return .workspace(id)
                }
            }
        }
        guard groupsByProject, !isCompact else { return shown.map { .workspace($0.id) } }
        var order: [String] = []
        var members: [String: [String]] = [:]
        var titles: [String: String] = [:]
        for workspace in shown {
            let (key, title) = project(of: workspace)
            if members[key] == nil {
                order.append(key)
                titles[key] = title
            }
            members[key, default: []].append(workspace.id)
        }
        return order.flatMap { key in
            [Row.group(title: titles[key] ?? key, path: key)] + (members[key] ?? []).map { .workspace($0) }
        }
    }

    /// Group key (project directory, `host:dir` for SSH) and its header title.
    private func project(of workspace: Workspace) -> (key: String, title: String) {
        guard let cwd = workspace.workingDirectory else {
            return ("", String(localized: "Other", comment: "sidebar group of workspaces without a directory"))
        }
        if let host = workspace.remoteHost {
            return ("\(host):\(cwd)", "\(host): \((cwd as NSString).lastPathComponent)")
        }
        let root: String
        if let known = projectRoots[cwd] {
            root = known
        } else {
            root = GitInfo.projectRoot(at: cwd) ?? cwd
            projectRoots[cwd] = root
        }
        let title = root == NSHomeDirectory() ? "~" : (root as NSString).lastPathComponent
        return (root, title)
    }

    private static func matches(_ workspace: Workspace, _ query: String) -> Bool {
        let fields = [workspace.displayTitle, workspace.agentTopic, workspace.workingDirectory?.abbreviatingHome,
                      workspace.gitBranch, workspace.notificationText, workspace.remoteHost,
                      AgentActivityStyle.mark(for: workspace)?.text]
        return fields.contains { $0?.localizedStandardContains(query) == true }
    }

    fileprivate func workspace(atRow row: Int) -> Workspace? {
        rows[safe: row]?.workspaceID.flatMap(controller.workspace(id:))
    }

    private func globalIndex(of workspace: Workspace) -> Int {
        controller.workspaces.firstIndex { $0 === workspace } ?? 0
    }

    /// Brings every row up to date now (settings, filter, grouping, mode; a reader of the rows): seen or not.
    func reload() {
        _ = refreshGate.flush(seen: true)
        refresh(SidebarDirtyRows.everything)
    }

    /// State changes not yet shown (#1170): collected by `noteChange` and applied once per run-loop turn while the
    /// window is seen.
    private var refreshGate = SidebarRefreshGate()

    /// A state change (`AppController.changes`): its rows are brought up to date at the end of this run-loop turn,
    /// together with every other change in it, or when the window is seen again (#1170).
    func noteChange(_ change: StateChange) {
        let id: String? = if case .workspaces = change { nil } else { change.workspaceID }
        guard refreshGate.note(id) else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.runScheduledRefresh() }
        }
    }

    /// Someone may see the rows: the window is on screen and not covered (no window yet: as seen).
    private var isSeen: Bool { view.window?.isSeen ?? true }

    private func runScheduledRefresh() {
        PerfProbe.measure("window.sidebarReload") {
            let newRows = computeRows()
            switch refreshGate.run(seen: isSeen, structural: newRows != rows) {
            case .apply(let dirty): refresh(dirty, newRows: newRows)
            // Covered: the rows wait, but the selection and its scroll position follow at once, as before (cheap).
            case .wait: syncSelection(scroll: true)
            case .idle: break
            }
        }
    }

    /// Brings the rows up to date. A change to which rows there are reloads the table; otherwise every row's model is
    /// compared, also of rows not in `dirty` (a row sets only what changed, `WorkspaceCellView.configure`), and the
    /// usage and agent lines and heights are made again only for `dirty`'s rows and rows whose model changed.
    private func refresh(_ dirty: SidebarDirtyRows, newRows: [Row]? = nil) {
        let newRows = newRows ?? computeRows()
        if newRows != rows {
            let visibleChanged = newRows.compactMap(\.workspaceID) != rows.compactMap(\.workspaceID)
            rows = newRows
            rowHeights = [:]
            tableView.reloadData()
            if visibleChanged, !filterJustChanged, controller.tileMode != .off {
                // After this reload: the controller's change re-enters reload().
                DispatchQueue.main.async { [weak self] in self?.onRowsChanged?(false) }
            }
        } else {
            let settings = WorkspaceCellView.Settings.current
            let width = tableView.bounds.width
            var indexes: [ObjectIdentifier: Int] = [:]
            for (index, workspace) in controller.workspaces.enumerated() {
                indexes[ObjectIdentifier(workspace)] = index
            }
            var changed = IndexSet()
            for (row, item) in rows.enumerated() {
                if case .named(let name) = item {
                    let header = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NamedGroupHeaderView
                    header.map { configureHeader($0, name) }
                    continue
                }
                guard let id = item.workspaceID, let workspace = controller.workspace(id: id) else { continue }
                let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
                let index = indexes[ObjectIdentifier(workspace)] ?? 0
                var isDirty = dirty.contains(id)
                if let cell = cell as? WorkspaceCellView {
                    cell.indent = indent(of: workspace)
                    // A row whose model changed without a change of its own is measured again too.
                    if cell.configure(with: workspace, index: index, settings: settings, usage: isDirty) {
                        isDirty = true
                    }
                } else if let cell = cell as? CompactWorkspaceCellView, isDirty {
                    cell.configure(with: workspace, index: index)
                }
                if isDirty, !isCompact, rowHeights[id] != WorkspaceCellView.height(
                    for: workspace, width: width - indent(of: workspace), settings: settings) {
                    changed.insert(row)
                }
            }
            // Only rows whose height changed are re-measured (no relayout of the whole table per state change).
            if !changed.isEmpty { tableView.noteHeightOfRows(withIndexesChanged: changed) }
        }
        syncSelection(scroll: true)
    }

    private func syncSelection(scroll: Bool) {
        isSyncingSelection = true
        defer { isSyncingSelection = false }
        // Tiled view: every tile's row is selected.
        let ids = controller.isTiling ? controller.tiledWorkspaceIDs : controller.selectedWorkspaceID.map { [$0] } ?? []
        let indexes = IndexSet(ids.compactMap { rows.firstIndex(of: .workspace($0)) })
        guard !indexes.isEmpty else {
            tableView.deselectAll(nil)
            return
        }
        if tableView.selectedRowIndexes != indexes {
            tableView.selectRowIndexes(indexes, byExtendingSelection: false)
        }
        if scroll, let selected = controller.selectedWorkspaceID, let row = rows.firstIndex(of: .workspace(selected)),
           selectedRowShown != selected {
            selectedRowShown = selected
            tableView.scrollRowToVisible(row)
        }
    }

    /// The workspace last scrolled into view (scroll only when the selection moves).
    private var selectedRowShown: String?

    /// New resource-usage sample: refresh the usage line of visible rows and the footer. No reload, no
    /// height changes (the usage line's visibility does not depend on the values), selection untouched. While the window
    /// is covered or off screen the rows wait (`updateRowsIfStale`, when it shows again, #1158).
    func updateUsage() {
        // The footer too (#1170): agent reports refresh it up to 4 times a second.
        if !isSeen {
            rowsStale = true
            footerStale = true
            // Once with the first CPU and memory sample: with a large sidebar text size its figures too can set the
            // narrowest width (#1181).
            if !footerFilled, controller.systemSample != nil { updateFooterUsage() }
            return
        }
        // Seen: also the state changes that waited while it was not, should the occlusion notification have come
        // before the window was visible again.
        applyPendingChanges()
        PerfProbe.measure("usage.sidebarRows") { updateRowUsage() }
        PerfProbe.measure("usage.sidebarFooter") { updateFooterUsage() }
    }

    /// Rows not brought up to date while the window was not seen (`updateUsage`). Samples are kept apart from the
    /// state changes' `refreshGate`: a sample touches every row's usage line and the footer, never a row's model.
    private var rowsStale = false
    /// The footer, likewise.
    private var footerStale = false
    /// The footer in use (full or compact) has shown a CPU and memory sample.
    private var footerFilled = false

    /// The window shows again (`MainWindowController`), or a debug reader is about to read a row: the state changes
    /// and samples that came while it was not seen.
    func updateRowsIfStale() {
        applyPendingChanges()
        if rowsStale { updateRowUsage() }
        if footerStale { updateFooterUsage() }
    }

    private func applyPendingChanges() {
        if case .apply(let dirty) = refreshGate.flush(seen: true) {
            PerfProbe.measure("window.sidebarReload") { refresh(dirty) }
        }
    }

    private func updateRowUsage() {
        rowsStale = false
        for (row, item) in rows.enumerated() {
            guard let id = item.workspaceID, let workspace = controller.workspace(id: id) else { continue }
            let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
            (cell as? WorkspaceCellView)?.updateUsage(with: workspace)
            (cell as? CompactWorkspaceCellView)?.updateUsage(with: workspace)
        }
    }

    private func updateFooterUsage() {
        footerStale = false
        if controller.systemSample != nil { footerFilled = true }
        let limits = AppSettings.shared.sidebar(.footerLimits) ? controller.activeAgentLimits() : []
        usageFooter.setShowsSystem(AppSettings.shared.sidebar(.footerSystem))
        let keepAwake = KeepAwakeManager.shared.status
        compactFooter.update(keepAwake: keepAwake)
        usageFooter.update(keepAwake: keepAwake)
        usageFooter.update(nextSchedule: ScheduleText.nextRunHint(controller.scheduleRunner.schedules))
        usageFooter.update(leftovers: controller.leftoverProcesses())
        usageFooter.update(offersShortRows: offersShortRows)
        if isCompact {
            compactFooter.update(sample: controller.systemSample)
            compactFooter.update(agentLimits: limits)
        } else {
            usageFooter.update(sample: controller.systemSample)
            usageFooter.update(agentLimits: limits)
        }
    }

    // MARK: - Filter

    /// ⌥⌘F / ⌘F in the sidebar: shows the filter field and focuses it (expands the compact rail first).
    func beginFilter() {
        if isCompact { onToggleCompact?() }
        if !isFilterShown {
            isFilterShown = true
            filterField.isHidden = false
            NSLayoutConstraint.deactivate(filterHiddenConstraints)
            NSLayoutConstraint.activate(filterShownConstraints)
        }
        view.window?.makeFirstResponder(filterField)
        filterField.currentEditor()?.selectAll(nil)
    }

    /// Hides the filter (Esc); `clear` also shows all workspaces again.
    func endFilter(clear: Bool = true) {
        guard isFilterShown else { return }
        isFilterShown = false
        filterField.isHidden = true
        NSLayoutConstraint.deactivate(filterShownConstraints)
        NSLayoutConstraint.activate(filterHiddenConstraints)
        if clear, !filterText.isEmpty {
            filterField.stringValue = ""
            filterText = ""
            reload()
        }
        controller.focusedPane?.focus()
    }

    /// The person is typing in the filter field.
    var filterHasKeyboard: Bool {
        filterField.currentEditor().map { $0 === view.window?.firstResponder } ?? false
    }

    @objc private func filterChanged() {
        guard filterField.stringValue != filterText else { return }
        filterText = filterField.stringValue
        filterJustChanged = true
        reload()
        filterJustChanged = false
        guard controller.tileMode != .off else { return }
        // Also when the same rows show: the shown workspace may have lost its row before, by a rename (#1385).
        let filtering = !filterText.trimmingCharacters(in: .whitespaces).isEmpty
        DispatchQueue.main.async { [weak self] in self?.onRowsChanged?(filtering) }
    }

    #if DEBUG
    /// `debug.sidebar_filter`: the text as typed into the field, without showing it or moving the keyboard there; typed
    /// into its editor when it has the keyboard.
    func debugFilter(_ text: String) {
        if filterHasKeyboard, let editor = filterField.currentEditor() as? NSTextView {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
        } else {
            filterField.stringValue = text
        }
        filterChanged()
    }

    /// `debug.sidebar_filter` with `key`: `begin` (⌥⌘F), `return` or `escape` in the field.
    func debugFilterKey(_ key: String) {
        switch key {
        case "begin": beginFilter()
        case "return": openFirstMatch()
        case "escape": endFilter()
        default: break
        }
    }
    #endif

    /// Return in the filter: go to the first match.
    private func openFirstMatch() {
        guard let id = rows.lazy.compactMap(\.workspaceID).first else { NSSound.beep(); return }
        try? controller.goToPanes { try controller.selectWorkspace(id: id) }
        controller.focusedPane?.focus()
    }

    func setGroupsByProject(_ on: Bool) {
        guard on != groupsByProject else { return }
        groupsByProject = on
        if CmdsEnv.supportDirectoryOverride() == nil { UserDefaults.standard.set(on, forKey: Self.groupDefaultsKey) }
        projectRoots = [:]
        reload()
    }

    // MARK: - Actions

    @objc private func addClicked() {
        controller.createWorkspace()
        controller.setOperationsShown(false)
    }

    @objc private func treeClicked() {
        do { try controller.openFolderTreePane() } catch { NSSound.beep() }
    }

    @objc private func recentClicked() {
        let menu = recentSessions.makeMenu()
        let below = recentButton.isFlipped ? recentButton.bounds.height + 4 : -4
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: below), in: recentButton)
    }

    @objc private func renameClicked() {
        guard let id = firstPressed?.id else { return }
        promptRename(workspaceID: id)
    }

    @objc private func closeClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        confirmClose(workspaceID: id)
    }

    @objc private func showChangesClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        controller.goToPanes { ShowChangesAction.run(workspaceID: id, controller: controller, window: view.window) }
    }

    @objc private func newWorktreeClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let workspace = controller.workspace(id: id) else { return }
        controller.setOperationsShown(false)
        WorktreeSheet.present(in: view.window, controller: controller, directory: workspace.localWorkingDirectory)
    }

    @objc private func clearNotificationClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        try? controller.clearNotification(workspaceID: id)
    }

    @objc private func groupClicked(_ sender: NSMenuItem) {
        setGroupsByProject(!groupsByProject)
    }

    @objc private func filterClicked(_ sender: NSMenuItem) {
        beginFilter()
    }

    @objc private func renameMenuClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        promptRename(workspaceID: id)
    }

    /// The row's × and the context menu: asks first while an agent is still around in the workspace, and offers to
    /// remove a worktree cmds created for it (WorktreeCloseAlert).
    #if DEBUG
    /// For `debug.offscreen_snapshot` `sidebar`: the table of rows as drawn now, after a reload of every row
    /// (`asIs`: as the state changes left them, with only what waits for the window to be seen applied, #1170).
    func debugRowsSnapshot(dark: Bool, asIs: Bool = false) -> Data? {
        if asIs { updateRowsIfStale() } else { reload() }
        tableView.layoutSubtreeIfNeeded()
        let saved = (tableView.appearance, view.window?.appearance)
        defer { tableView.appearance = saved.0; view.window?.appearance = saved.1 }
        return OffscreenSnapshot.png(of: tableView, dark: dark)
    }

    /// For `debug.sidebar_row`: the workspace row's branch line, tooltips and picture.
    func debugRow(workspaceID: String) -> (branch: String?, branchToolTip: String?, agentToolTip: String?, notification: String?, png: Data?)? {
        updateRowsIfStale()
        guard let row = rows.firstIndex(where: { $0.workspaceID == workspaceID }),
              let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? WorkspaceCellView else { return nil }
        return cell.debugRow()
    }

    /// For `debug.sidebar_row` `press: row`: a plain click on the row, by the table's own way (#1355). The events go to the table only: the
    /// window and the app stay where they are.
    /// The table stops following the mouse at once when no real button is down: the release is then taken from the queue here.
    /// `again`: a click's second press, where the lower end of the row pressed before was then (#1365).
    func debugClickRow(workspaceID: String, again: Bool = false) -> Bool {
        updateRowsIfStale()
        guard let first = rows.firstIndex(where: { $0.workspaceID == workspaceID }), let window = tableView.window else { return false }
        let box = tableView.rect(ofRow: first)
        if !again { debugPressedLow = NSPoint(x: box.minX + 40, y: box.maxY - 4) }
        let row = again ? tableView.row(at: debugPressedLow) : first
        guard row >= 0 else { return false }
        let location = tableView.convert(again ? debugPressedLow : NSPoint(x: box.minX + 40, y: box.minY + 8), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: again ? 2 : 1, pressure: 1) else { return false }
            NSApp.postEvent(event, atStart: false)
        }
        // Taken from the queue, so that it is the app's current event, as with the mouse.
        guard let down = NSApp.nextEvent(matching: .leftMouseDown, until: Date().addingTimeInterval(1), inMode: .eventTracking, dequeue: true) else { return false }
        tableView.debugMouseDownReturned = { [weak self] in
            guard let self else { return }
            // Without a real button held down NSTableView returns before it asks which rows to select: asked here, as it does for the mouse.
            if deferredClickRow == nil, !self.tableView.selectedRowIndexes.contains(row) {
                let picked = self.tableView(self.tableView, selectionIndexesForProposedSelection: IndexSet(integer: row))
                if picked != tableView.selectedRowIndexes { tableView.selectRowIndexes(picked, byExtendingSelection: false) }
            }
            _ = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .eventTracking, dequeue: true)
        }
        defer { tableView.debugMouseDownReturned = nil }
        tableView.mouseDown(with: down)
        return true
    }

    /// For `debug.sidebar_row`: whether the last press was a second one on a moved row, and the workspace a double click renames.
    var debugLastPress: (missed: Bool, workspaceID: String?) { (pressMissed, firstPressed?.id) }

    /// For `debug.sidebar_row` `press`: the number of changes or the pull request of the row.
    func debugPress(_ badge: String, workspaceID: String) -> Bool {
        updateRowsIfStale()
        guard let row = rows.firstIndex(where: { $0.workspaceID == workspaceID }),
              let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? WorkspaceCellView else { return false }
        return cell.debugPress(badge)
    }

    /// For `debug.sidebar_port`: clicks port `index` in the workspace's row (expanded sidebar). Returns the port opened.
    func debugClickPort(workspaceID: String, index: Int) -> Int? {
        updateRowsIfStale()
        guard let row = rows.firstIndex(where: { $0.workspaceID == workspaceID }),
              let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? WorkspaceCellView else { return nil }
        return cell.debugPortsLabel?.debugClick(index: index)
    }

    /// For `debug.sidebar_account` (#284): the row's account button title (nil while hidden; the compact row's account
    /// in the compact sidebar, #296), the menu's items (indented ones prefixed with two spaces), and with `choose` the
    /// account picked for `pane` (default: the row's) as a click on its item would, without the alert (its text is
    /// returned); with `cancel` Cancel Switch for that pane. The title and items are read after either.
    func debugAccount(workspaceID: String, paneID: String?, choose: String?, cancel: Bool)
        -> (button: String?, compact: Bool, items: [String], problem: String?)? {
        updateRowsIfStale()
        guard let workspace = controller.workspace(id: workspaceID),
              let row = rows.firstIndex(where: { $0.workspaceID == workspaceID }) else { return nil }
        let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
        let panes = ClaudeAccountMenu.panes(of: workspace, controller: controller)
        var problem: String?
        if choose != nil || cancel {
            guard let pane = paneID.map({ id in panes.first { $0.id == id } }) ?? panes.first else {
                return (nil, isCompact, [], "no Claude pane to switch")
            }
            if cancel { ClaudeAccountMenu.cancel(pane, controller: controller) }
            if let choose { problem = ClaudeAccountMenu.request(choose, pane: pane, controller: controller) }
        }
        let title: String?
        if let cell = cell as? WorkspaceCellView {
            cell.updateUsage(with: workspace)
            title = cell.debugAccountTitle
        } else if let cell = cell as? CompactWorkspaceCellView {
            cell.updateUsage(with: workspace)
            title = cell.debugAccountTitle
        } else {
            return nil
        }
        let items = ClaudeAccountMenu.menu(for: workspace, controller: controller, in: nil)?.items.map { item in
            item.isSeparatorItem ? "-" : String(repeating: "  ", count: item.indentationLevel) + (item.state == .on ? "✓ " : "") + item.title
        } ?? []
        return (title, isCompact, items, problem)
    }
    #endif

    func confirmClose(workspaceID id: String) {
        guard let workspace = controller.workspace(id: id) else { return }
        if let record = controller.worktreeToRemove(onClosing: workspace) {
            // A question is up already: that one answers first (as `confirmClosing` does).
            if view.window?.attachedSheet != nil { return NSSound.beep() }
            WorktreeCloseAlert.present(workspace: workspace, record: record, in: view.window, controller: controller)
            return
        }
        // Asks when an agent, another program or an SSH session still runs in one of its panes (#919).
        controller.confirmClosing(workspace.orderedPanes, title: String(localized: "Close “\(workspace.displayTitle)”?"),
                                  window: view.window) { [weak self] in try? self?.controller.closeWorkspace(id: id) }
    }

    /// `confirmClose` asks in a sheet before closing the workspace (its worktree, or something still running there);
    /// false: it closes at once.
    func closeAsks(_ workspace: Workspace) -> Bool {
        controller.worktreeToRemove(onClosing: workspace) != nil
            || (AppController.confirmsClosingBusyPanes && workspace.orderedPanes.contains(where: \.closingEndsWork))
    }

    /// Group members are indented under their header (named groups only, full sidebar).
    private func indent(of workspace: Workspace) -> CGFloat {
        workspace.group != nil && !isCompact && hasNamedGroups ? WorkspaceCellView.groupIndent : 0
    }

    private func configureHeader(_ header: NamedGroupHeaderView, _ name: String) {
        let members = controller.workspaces.filter { $0.group == name }
        // While filtering every matching member shows: the header reads open and cannot be collapsed.
        let filtering = !filterText.trimmingCharacters(in: .whitespaces).isEmpty
        header.configure(name: name, collapsed: !filtering && controller.collapsedGroups.contains(name), members: members,
                         selectedID: controller.selectedWorkspaceID, shown: controller.shownGroup == name)
        header.toolTip = String(localized: "Click to show the group's workspaces side by side",
                                comment: "sidebar group header tooltip (#543)")
        header.disclosure.isEnabled = !filtering
        header.onToggle = { [weak self] in
            guard let self else { return }
            try? self.controller.setGroup(name, collapsed: !self.controller.collapsedGroups.contains(name))
        }
    }

    /// The workspaces a group command acts on: the selected rows when the clicked one is among them, else that one.
    private func targetWorkspaceIDs(clicked id: String) -> [String] {
        let selected = tableView.selectedRowIndexes.compactMap { rows[safe: $0]?.workspaceID }
        return selected.contains(id) ? selected : [id]
    }

    /// Asks for a group name (New Group…, Rename Group…); `done` gets it when confirmed.
    func promptGroupName(title: String, button: String, initial: String = "", done: @escaping (String) -> Void) {
        guard let window = view.window else { return }
        // A question is up already (from the dashboard, say): that one answers first; no second sheet queued under it.
        if window.attachedSheet != nil { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        field.placeholderString = String(localized: "Group name", comment: "sidebar: New Group / Rename Group field")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                self?.controller.focusedPane?.focus()
                // After this sheet is gone: `done` may show an error sheet, which then keeps the keyboard.
                if response == .alertFirstButtonReturn { DispatchQueue.main.async { done(field.stringValue) } }
            }
        }
    }

    private func report(_ error: Error) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Couldn’t Change the Group")
        alert.informativeText = (error as? RPCError)?.message ?? error.localizedDescription
        alert.beginSheetModal(for: window) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.focusedPane?.focus() }
        }
    }

    /// New Group… / New Group from Selection: the workspaces given (else the selection) in a new group.
    func promptNewGroup(for ids: [String]? = nil) {
        let tiled = controller.isTiling ? controller.tiledWorkspaceIDs : []
        let ids = ids ?? (tiled.isEmpty ? controller.selectedWorkspaceID.map { [$0] } ?? [] : tiled)
        guard !ids.isEmpty else { return NSSound.beep() }
        promptGroupName(title: String(localized: "New Group"), button: String(localized: "Create")) { [weak self] name in
            do { try self?.controller.setGroup(name, for: ids) } catch { self?.report(error) }
        }
    }

    @objc private func newGroupClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        promptNewGroup(for: targetWorkspaceIDs(clicked: id))
    }

    @objc private func moveToGroupClicked(_ sender: NSMenuItem) {
        guard let (id, group) = sender.representedObject as? (String, String) else { return }
        do { try controller.setGroup(group, for: targetWorkspaceIDs(clicked: id)) } catch { report(error) }
    }

    @objc private func removeFromGroupClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        try? controller.setGroup(nil, for: targetWorkspaceIDs(clicked: id))
    }

    @objc private func moveUpClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if (try? controller.stepWorkspace(id: id, by: -1)) != true { NSSound.beep() }
    }

    @objc private func moveDownClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if (try? controller.stepWorkspace(id: id, by: 1)) != true { NSSound.beep() }
    }

    @objc private func renameGroupClicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        promptGroupName(title: String(localized: "Rename Group"), button: String(localized: "Rename"), initial: name) { [weak self] new in
            do { try self?.controller.renameGroup(name, to: new) } catch { self?.report(error) }
        }
    }

    @objc private func showGroupClicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        do { try controller.goToPanes { try controller.showGroup(name) } } catch { report(error) }
    }

    @objc private func toggleGroupClicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        try? controller.setGroup(name, collapsed: !controller.collapsedGroups.contains(name))
    }

    @objc private func ungroupClicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        try? controller.removeGroup(name)
    }

    @objc private func moveGroupUpClicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if (try? controller.stepGroup(name, by: -1)) != true { NSSound.beep() }
    }

    @objc private func moveGroupDownClicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if (try? controller.stepGroup(name, by: 1)) != true { NSSound.beep() }
    }

    @objc private func makeGroupsFromProjectsClicked(_ sender: Any?) { makeGroupsFromProjects() }

    /// View › Make Groups from Projects: named groups from the projects Group by Project shows (two or more
    /// workspaces each; "Other" is left out).
    func makeGroupsFromProjects() {
        projectRoots = [:]
        let made = controller.makeGroupsFromProjects { [weak self] workspace in
            guard let self, workspace.workingDirectory != nil else { return nil }
            let project = self.project(of: workspace)
            return (project.key, project.title)
        }
        if made == 0 { NSSound.beep() }
    }

    /// Shows a rename sheet for the workspace (default: the selected one); a beep while another question is up.
    func promptRename(workspaceID: String? = nil) {
        guard let window = view.window,
              let workspace = (workspaceID ?? controller.selectedWorkspaceID).flatMap(controller.workspace(id:)) else { return }
        if window.attachedSheet != nil { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = String(localized: "Rename Workspace")
        alert.informativeText = String(localized: "Leave empty to use the directory name.")
        alert.addButton(withTitle: String(localized: "Rename"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = workspace.customTitle ?? workspace.title
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let id = workspace.id
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { try? self?.controller.renameWorkspace(id: id, title: field.stringValue) }
                self?.controller.focusedPane?.focus()
            }
        }
    }
}

extension SidebarViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if case .group(let title, let path)? = rows[safe: row] {
            let header = tableView.makeView(withIdentifier: GroupHeaderView.identifier, owner: nil) as? GroupHeaderView
                ?? GroupHeaderView()
            header.label.stringValue = title
            header.toolTip = path.isEmpty ? nil : path
            return header
        }
        if case .named(let name)? = rows[safe: row] {
            let header = tableView.makeView(withIdentifier: NamedGroupHeaderView.identifier, owner: nil) as? NamedGroupHeaderView
                ?? NamedGroupHeaderView()
            configureHeader(header, name)
            return header
        }
        guard let workspace = workspace(atRow: row) else { return nil }
        if isCompact {
            let cell = tableView.makeView(withIdentifier: CompactWorkspaceCellView.identifier, owner: nil)
                as? CompactWorkspaceCellView ?? CompactWorkspaceCellView()
            cell.configure(with: workspace, index: globalIndex(of: workspace))
            return cell
        }
        let cell = tableView.makeView(withIdentifier: WorkspaceCellView.identifier, owner: nil) as? WorkspaceCellView
            ?? WorkspaceCellView()
        cell.onClose = { [weak self] id in self?.confirmClose(workspaceID: id) }
        cell.onShowUncommitted = { [weak self] id in
            guard let self else { return }
            ShowChangesAction.run(workspaceID: id, scope: .uncommitted, controller: self.controller, window: self.view.window)
        }
        cell.onOpenPullRequest = { [weak self] id in
            // Only https (`PullRequestSummary.page`), in the default browser, where people are signed in to GitHub.
            guard let page = self?.controller.workspace(id: id)?.pullRequest?.page else { return }
            NSWorkspace.shared.open(page)
        }
        cell.onOpenPort = { [weak self] id, port in self?.controller.goToPanes { self?.controller.openPort(port, workspaceID: id) } }
        cell.indent = indent(of: workspace)
        cell.configure(with: workspace, index: globalIndex(of: workspace))
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if case .group? = rows[safe: row] { return nil } // takes no drop
        if let view = tableView.makeView(withIdentifier: SidebarRowView.identifier, owner: nil) as? SidebarRowView { return view }
        let view = SidebarRowView()
        view.identifier = SidebarRowView.identifier
        return view
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        switch rows[safe: row] {
        case .group?, .named?: return true
        default: return false
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows[safe: row]?.workspaceID != nil
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .group? = rows[safe: row] { return (20 * SidebarTextSize.scale).rounded() }
        if case .named? = rows[safe: row] { return (22 * SidebarTextSize.scale).rounded() }
        if isCompact { return CompactWorkspaceCellView.height }
        guard let workspace = workspace(atRow: row) else { return 40 }
        let height = WorkspaceCellView.height(for: workspace, width: tableView.bounds.width - indent(of: workspace))
        rowHeights[workspace.id] = height
        return height
    }

    /// A plain click on a tile's row while tiled keeps the tiles and gives that tile the keyboard (Esc in the
    /// sidebar or ⌃⌘T shows one workspace again).
    func tableView(_ tableView: NSTableView,
                   selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        // A tile's row that is marked already is asked about at the release.
        if !isSyncingSelection, pressMissed, let type = NSApp.currentEvent?.type, [.leftMouseDown, .leftMouseUp].contains(type) { return tableView.selectedRowIndexes }
        // A plain mouse-down on another row: wait for the release (it may start a drag onto the content area).
        if !isSyncingSelection, proposed.count == 1, let row = proposed.first, rows[safe: row]?.workspaceID != nil,
           !tableView.selectedRowIndexes.contains(row), let event = NSApp.currentEvent, event.type == .leftMouseDown,
           event.modifierFlags.intersection([.command, .shift]).isEmpty {
            deferredClickRow = row
            return tableView.selectedRowIndexes
        }
        guard !isSyncingSelection, controller.isTiling, proposed.count == 1, let row = proposed.first,
              let id = rows[safe: row]?.workspaceID, controller.tiledWorkspaceIDs.contains(id),
              let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type),
              event.modifierFlags.intersection([.command, .shift]).isEmpty else { return proposed }
        DispatchQueue.main.async { [weak self] in
            guard let self, let workspace = self.controller.workspace(id: id),
                  let pane = workspace.focusedPane?.id else { return }
            try? self.controller.focusPane(id: pane)
        }
        return tableView.selectedRowIndexes
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSelection else { return }
        let ids = tableView.selectedRowIndexes.compactMap { rows[safe: $0]?.workspaceID }
        guard !ids.isEmpty else { return }
        defer { controller.setOperationsShown(false) }
        if ids.count >= 2 {
            // The clicked row gets the keyboard when it was just added; else the active tile keeps it.
            let clicked = rows[safe: tableView.clickedRow]?.workspaceID
            let active = clicked.flatMap { ids.contains($0) ? $0 : nil }
            try? controller.setTiling(.selected(ids), active: active)
        } else if controller.isTiling {
            try? controller.setTiling(.off, active: ids[0])
        } else {
            try? controller.selectWorkspace(id: ids[0])
        }
    }

    /// Drags carry the row under the mouse only (in the tiled view every tile's row is selected). Rows can always
    /// be dragged onto the content area; reordering within the sidebar needs `canReorder`.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row == self.tableView.mouseDownRow else { return nil }
        if case .named(let name)? = rows[safe: row] {
            // A header moves its whole group (only within the sidebar).
            let item = NSPasteboardItem()
            item.setString(name, forType: .cmdsWorkspaceGroup)
            return item
        }
        guard let id = rows[safe: row]?.workspaceID else { return nil }
        let item = NSPasteboardItem()
        item.setString(id, forType: .cmdsWorkspace)
        return item
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        self.tableView.didBeginDrag = true
        deferredClickRow = nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if let pane = info.cmdsPaneID {
            // A pane dropped on a workspace row moves into that workspace (#218): always "on" the row under the mouse.
            let under = tableView.row(at: tableView.convert(info.draggingLocation, from: nil))
            guard let target = paneDropWorkspace(pane, row: dropOperation == .on ? row : under) else { return [] }
            tableView.setDropRow(target.row, dropOperation: .on)
            return .move
        }
        let draggedGroup = info.cmdsWorkspaceGroup
        guard !info.cmdsWorkspaceIDs.isEmpty || draggedGroup != nil else { return [] }
        if info.isCmdsTileDrag {
            // A tile header dropped on the sidebar leaves the tiled view.
            guard controller.isTiling else { return [] }
            tableView.setDropRow(-1, dropOperation: .on)
            return info.cmdsDropOperation
        }
        guard info.draggingSource as? NSTableView === tableView else { return [] }
        guard canReorder else {
            if let reason = reorderBlockedReason, reorderHint.stringValue != reason { reorderHint.stringValue = reason }
            reorderHint.isHidden = false
            return []
        }
        reorderHint.isHidden = true
        // On a named group's header: a workspace joins the group; anything else drops between rows.
        let onHeader: Bool = { if case .named? = rows[safe: row] { return true } else { return false } }()
        // Below the last row (row -1): the end.
        let target = row < 0 ? rows.count : row
        if dropOperation == .on, !(onHeader && draggedGroup == nil) || row < 0 { tableView.setDropRow(target, dropOperation: .above) }
        return info.cmdsDropOperation
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        reorderHint.isHidden = true
        if let pane = info.cmdsPaneID {
            guard let target = paneDropWorkspace(pane, row: row) else { return false }
            DispatchQueue.main.async { [weak self] in self?.controller.dropPane(pane, .workspace(target.workspaceID)) }
            return true
        }
        if let group = info.cmdsWorkspaceGroup {
            guard canReorder, !isCompact else { return false }
            let members = controller.workspaces.filter { $0.group == group }.map(\.id)
            controller.dropWorkspaces(members, on: .gap(row), keepGroups: true)
            return true
        }
        let ids = info.cmdsWorkspaceIDs
        if info.isCmdsTileDrag {
            guard let id = ids.first else { return false }
            DispatchQueue.main.async { [weak self] in self?.controller.removeFromTiles(id) }
            return true
        }
        guard canReorder else { return false }
        if hasNamedGroups, !isCompact {
            // Rows are headers and the shown members (`WorkspaceGrouping.entries`).
            if dropOperation == .on, case .named(let name)? = rows[safe: row] {
                controller.dropWorkspaces(ids, on: .header(name), keepGroups: false)
            } else {
                controller.dropWorkspaces(ids, on: .gap(row), keepGroups: false)
            }
            return true
        }
        // Rows map 1:1 to workspaces here (`canReorder`): the drop row is a gap index into the workspace order.
        guard let order = ReorderMath.reorder(controller.workspaces.map(\.id), moving: ids, toGap: row)
        else { return false }
        for (index, id) in order.enumerated() where ids.contains(id) {
            try? controller.moveWorkspace(id: id, to: index)
        }
        return true
    }
}

extension SidebarViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ action: Selector, _ id: String?) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            return item
        }
        // With named groups, Group by Project would be a second grouping: it makes named groups instead.
        let group = hasNamedGroups
            ? item(String(localized: "Make Groups from Projects"), #selector(makeGroupsFromProjectsClicked(_:)), nil)
            : item(String(localized: "Group by Project"), #selector(groupClicked(_:)), nil)
        group.state = groupsRowsByProject ? .on : .off
        let filter = item(String(localized: "Filter Workspaces…"), #selector(filterClicked(_:)), nil)
        if case .named(let name)? = rows[safe: tableView.clickedRow] {
            let collapsed = controller.collapsedGroups.contains(name)
            menu.items = [
                item(String(localized: "Show Group", comment: "sidebar group header menu: its workspaces side by side"),
                     #selector(showGroupClicked(_:)), name),
                item(collapsed ? String(localized: "Expand Group") : String(localized: "Collapse Group"), #selector(toggleGroupClicked(_:)), name),
                item(String(localized: "Rename Group…"), #selector(renameGroupClicked(_:)), name),
                .separator(),
                item(String(localized: "Move Group Up"), #selector(moveGroupUpClicked(_:)), name),
                item(String(localized: "Move Group Down"), #selector(moveGroupDownClicked(_:)), name),
                .separator(),
                item(String(localized: "Ungroup"), #selector(ungroupClicked(_:)), name),
            ]
            return
        }
        guard let workspace = workspace(atRow: tableView.clickedRow) else {
            menu.items = [filter, group]
            return
        }
        let id = workspace.id
        var items = [item(String(localized: "Rename…"), #selector(renameMenuClicked(_:)), id)]
        // Groups and order (#525).
        let moveTo = NSMenuItem(title: String(localized: "Move to Group", comment: "sidebar context menu: submenu"),
                                action: nil, keyEquivalent: "")
        let groupsMenu = NSMenu()
        for existing in controller.workspaceGroups.map(\.name) {
            let entry = NSMenuItem(title: existing, action: #selector(moveToGroupClicked(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = (id, existing)
            entry.state = workspace.group == existing ? .on : .off
            groupsMenu.addItem(entry)
        }
        if !groupsMenu.items.isEmpty { groupsMenu.addItem(.separator()) }
        groupsMenu.addItem(item(String(localized: "New Group…"), #selector(newGroupClicked(_:)), id))
        if workspace.group != nil {
            groupsMenu.addItem(item(String(localized: "Remove from Group"), #selector(removeFromGroupClicked(_:)), id))
        }
        moveTo.submenu = groupsMenu
        items += [moveTo, item(String(localized: "Move Up", comment: "sidebar context menu: workspace order"), #selector(moveUpClicked(_:)), id),
                  item(String(localized: "Move Down", comment: "sidebar context menu: workspace order"), #selector(moveDownClicked(_:)), id)]
        if workspace.notificationText != nil || workspace.attention {
            items.append(item(String(localized: "Clear Notification"), #selector(clearNotificationClicked(_:)), id))
        }
        // A local git repository (the branch comes from reading .git, no git process).
        if !workspace.isRemote, workspace.gitBranch != nil {
            items += [.separator(), item(String(localized: "Show Changes"), #selector(showChangesClicked(_:)), id),
                      item(String(localized: "New Worktree Workspace…"), #selector(newWorktreeClicked(_:)), id)]
        }
        // The Claude account of its agents' sessions, to continue them with another (#284, every pane: #296).
        if let submenu = ClaudeAccountMenu.menu(for: workspace, controller: controller, in: view.window) {
            let account = NSMenuItem(title: String(localized: "Claude Account", comment: "sidebar context menu: submenu"),
                                     action: nil, keyEquivalent: "")
            account.submenu = submenu
            items += [.separator(), account]
        }
        items += [.separator(), filter, group, .separator(),
                  item(String(localized: "Close Workspace"), #selector(closeClicked(_:)), id)]
        menu.items = items
    }
}

extension SidebarViewController: NSSearchFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === filterField else { return false }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            endFilter()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            openFirstMatch()
            return true
        case #selector(NSResponder.moveDown(_:)):
            view.window?.makeFirstResponder(tableView)
            return true
        default:
            return false
        }
    }
}

// MARK: - Dropping panes on rows (#218)

extension SidebarViewController {
    /// The row's workspace when `paneID` may be dropped on it (a workspace row that is not the pane's own).
    fileprivate func paneDropWorkspace(_ paneID: String, row: Int) -> (row: Int, workspaceID: String)? {
        guard row >= 0, let workspace = workspace(atRow: row), workspace.id != controller.workspaceID(forPane: paneID) else {
            return nil
        }
        return (row, workspace.id)
    }

    #if DEBUG
    /// Tests only (`debug.pane_drag` target `row`): the drop the table would take for a pane over the row showing
    /// `workspaceID`, performed like a real one. False when the row would refuse it.
    func debugDropPane(_ paneID: String, onWorkspace workspaceID: String) -> Bool {
        guard let row = (0..<tableView.numberOfRows).first(where: { self.workspace(atRow: $0)?.id == workspaceID }),
              let target = paneDropWorkspace(paneID, row: row) else { return false }
        controller.dropPane(paneID, .workspace(target.workspaceID))
        return true
    }
    #endif
}
