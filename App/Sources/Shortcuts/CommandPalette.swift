import AppKit
import CmdsCore

/// ⇧⌘P (#173): a panel over the main window that finds workspaces, panes, enabled menu commands, recent agent
/// sessions and listening ports by fuzzy search (`FuzzyMatch`) and runs the chosen one. Keyboard only: type, ↑/↓
/// (⌃P/⌃N), Return runs, Esc (or clicking elsewhere) closes. The items are collected when it opens, while the main
/// window still has the keyboard, so menu commands are enabled as they would be in the menu bar.
@MainActor
final class CommandPalette: NSObject, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// The open palette, if any.
    private(set) static var current: CommandPalette?

    private let controller: AppController
    private weak var parent: NSWindow?
    private let panel: PalettePanel
    private let field = NSTextField()
    private let table = NSTableView()
    private let items: [CommandPaletteItem]
    /// Instead of ranking `items`: the results for each query (Find in All Terminals).
    private let search: ((String) -> [(item: CommandPaletteItem, result: FuzzyMatch.Result)])?
    /// The same, but the results come later (Find in Project).
    private let finder: ProjectFinder?
    private(set) var results: [(item: CommandPaletteItem, result: FuzzyMatch.Result)] = []
    private var closing = false
    /// Rows Page Up / Page Down move.
    private static let pageRows = 8

    /// Opens the palette over `window` (closing one that is open).
    @discardableResult
    static func present(controller: AppController, over window: NSWindow?) -> CommandPalette? {
        current?.close()
        guard let window else { return nil }
        let palette = CommandPalette(controller: controller, parent: window,
                                     items: CommandPaletteItem.collect(controller: controller, window: window))
        current = palette
        palette.show()
        return palette
    }

    /// Pane › Move to Workspace… (#218): the same panel listing the workspaces `paneID` can move to (beside their
    /// focused pane), then New Workspace when the pane is not alone in its own.
    @discardableResult
    static func presentWorkspacePicker(movingPane paneID: String, controller: AppController,
                                       over window: NSWindow?) -> CommandPalette? {
        current?.close()
        guard let window else { return nil }
        let palette = CommandPalette(controller: controller, parent: window,
                                     items: CommandPaletteItem.moveDestinations(for: paneID, controller: controller),
                                     placeholder: String(localized: "Move the pane to workspace…",
                                                         comment: "Placeholder of the Move to Workspace picker (#218)"))
        current = palette
        palette.show()
        return palette
    }

    /// Edit › Find › Find in All Terminals (⇧⌘F, #174 G12): the lines of every terminal's scrollback (the newest
    /// `AllTerminalsSearch.maxLinesPerTerminal`, read now) that contain what is typed, with their workspace and pane.
    /// Return shows the pane and opens its find bar with the text. Only from the menu: nothing else reads other panes.
    @discardableResult
    static func presentTerminalSearch(controller: AppController, over window: NSWindow?, query: String = "") -> CommandPalette? {
        current?.close()
        guard let window else { return nil }
        let palette = CommandPalette(controller: controller, parent: window, items: [],
                                     placeholder: String(localized: "Find in all terminals", comment: "Find in All Terminals placeholder"),
                                     search: terminalSearch(controller: controller))
        current = palette
        palette.show()
        if !query.isEmpty { palette.query = query }
        return palette
    }

    /// Edit › Find › Find in Project (⌥⇧⌘F, #1368): the files of the pane's git repository by name, and their lines. Return shows the file in a preview.
    @discardableResult
    static func presentProjectSearch(controller: AppController, over window: NSWindow?) -> CommandPalette? {
        current?.close()
        guard let window, let pane = controller.focusedPane, let folder = controller.issuesFolder(for: pane) else {
            NSSound.beep()
            return nil
        }
        let name = (folder as NSString).lastPathComponent
        let palette = CommandPalette(controller: controller, parent: window, items: [],
                                     placeholder: String(localized: "Find files and text in the project of “\(name)”", comment: "Find in Project placeholder (#1368); the name of the pane's folder"),
                                     finder: ProjectFinder(folder: folder, pane: pane, controller: controller))
        current = palette
        palette.show()
        return palette
    }

    /// Reads every terminal's scrollback now and answers each query with its hits as palette results.
    static func terminalSearch(controller: AppController) -> (String) -> [(item: CommandPaletteItem, result: FuzzyMatch.Result)] {
        var sources: [(key: String, text: String)] = []
        var places: [String: (pane: Pane, place: String)] = [:]
        for workspace in controller.workspaces {
            for pane in workspace.orderedPanes {
                guard let terminal = pane.terminal else { continue }
                sources.append((pane.id, terminal.scrollbackText(maxLines: AllTerminalsSearch.maxLinesPerTerminal)))
                let paneTitle = pane.agentTopic ?? DefaultTitle.localized(pane.title)
                places[pane.id] = (pane, "\(DefaultTitle.localized(workspace.title)) › \(paneTitle)")
            }
        }
        return { [weak controller] query in
            AllTerminalsSearch.search(sources, query: query).compactMap { hit in
                guard let place = places[hit.key] else { return nil }
                let needle = query.trimmingCharacters(in: .whitespaces)
                let item = CommandPaletteItem(kind: .line, title: hit.line, detail: place.place) {
                    guard let controller, controller.pane(id: hit.key) != nil else { return NSSound.beep() }
                    try? controller.goToPanes { try controller.focusPane(id: hit.key) }
                    place.pane.find.open(needle: needle)
                }
                return (item, FuzzyMatch.Result(score: 0, positions: hit.positions))
            }
        }
    }

    private init(controller: AppController, parent: NSWindow, items: [CommandPaletteItem], placeholder: String? = nil,
                 search: ((String) -> [(item: CommandPaletteItem, result: FuzzyMatch.Result)])? = nil, finder: ProjectFinder? = nil) {
        self.controller = controller
        self.parent = parent
        self.items = items
        self.search = search
        self.finder = finder
        panel = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 400),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        build()
        if let placeholder { field.placeholderString = placeholder }
        finder?.onResults = { [weak self] results, stage in self?.show(results, stage) }
        filter()
    }

    private func build() {
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.delegate = self
        panel.appearance = parent?.appearance

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        LayerColors.set(background, border: .separatorColor)
        panel.contentView = background

        field.placeholderString = String(localized: "Search workspaces, panes, commands, sessions and ports")
        field.font = .systemFont(ofSize: 16)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityIdentifier("command-palette-field")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 36
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.target = self
        table.doubleAction = #selector(tableDoubleClicked)
        table.setAccessibilityIdentifier("command-palette-list")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false

        let separator = NSBox()
        separator.boxType = .separator
        for view in [field, separator, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14),
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 12),
            separator.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            separator.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -6),
        ])
    }

    private func show() {
        guard let parent else { return }
        let frame = parent.frame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 70))
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    /// `refocus`: give the main window the keyboard back (not when another window or app took it).
    func close(refocus: Bool = true) {
        guard !closing else { return }
        closing = true
        if Self.current === self { Self.current = nil }
        finder?.stop()
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if refocus { parent?.makeKeyAndOrderFront(nil) }
    }

    // MARK: Filtering and running

    var query: String {
        get { field.stringValue }
        set {
            field.stringValue = newValue
            filter()
        }
    }

    private func filter() {
        if let finder {
            (awaited, runsNext) = (.only, false)
            return finder.search(field.stringValue)
        }
        results = search?(field.stringValue) ?? FuzzyMatch.rank(items, query: field.stringValue) { $0.candidate }
        table.reloadData()
        if !results.isEmpty { select(row: 0) }
    }

    /// What the finder still owes for the text in the field: everything (`only`), the lines (`whole`) or nothing. Until then the rows are of the text before.
    private var awaited: ProjectFinder.Stage?
    /// Return came before the results of the text: the first one opens when it is there.
    private var runsNext = false

    private func show(_ results: ProjectFinder.Results, _ stage: ProjectFinder.Stage) {
        awaited = stage == .first ? .whole : nil
        let keepsRow = stage == .whole
        defer { if runsNext, !results.isEmpty || awaited == nil { runsNext = false; run() } }
        let row = keepsRow && !self.results.isEmpty ? max(table.selectedRow, 0) : 0
        let scrolled = keepsRow ? table.enclosingScrollView?.contentView.bounds.origin : nil
        self.results = results
        table.reloadData()
        guard !results.isEmpty else { return }
        table.selectRowIndexes(IndexSet(integer: min(row, results.count - 1)), byExtendingSelection: false)
        if let scrolled { table.scroll(scrolled) } else { table.scrollRowToVisible(row) }
    }

    private func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        select(row: min(max(table.selectedRow + delta, 0), results.count - 1))
    }

    private func select(row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    /// Closes the palette, gives the main window the keyboard back, then runs result `index` (the selected one).
    func run(_ index: Int? = nil) {
        if index == nil, awaited == .only || (awaited == .whole && results.isEmpty) { return runsNext = true }
        guard let entry = results[safe: index ?? table.selectedRow], entry.item.kind != .note else { return NSSound.beep() }
        close()
        // After the main window is key again: menu commands without a target go to its first responder.
        DispatchQueue.main.async { MainActor.assumeIsolated {
            entry.item.run()
            // A command says itself whether it goes to the panes (`CommandRouter`); everything else is a place there.
            if entry.item.kind != .command { AppController.shared.setOperationsShown(false) }
        } }
    }

    @objc private func tableDoubleClicked() {
        guard table.clickedRow >= 0 else { return }
        run(table.clickedRow)
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): move(-Self.pageRows)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): move(Self.pageRows)
        case #selector(NSResponder.insertNewline(_:)): run()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    // MARK: NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        close(refocus: false)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = PaletteRowView.identifier
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? PaletteRowView ?? PaletteRowView()
        if let entry = results[safe: row] { view.show(entry.item, positions: entry.result.positions) }
        return view
    }

    // MARK: Debug

    #if DEBUG
    func debugMove(_ rows: Int) { move(rows) }

    /// For `debug.palette`: the results as the list shows them.
    var debugResults: JSONValue {
        .array(results.prefix(100).map { entry in
            .object(["kind": .string(entry.item.kind.rawValue), "title": .string(entry.item.title),
                     "detail": .string(entry.item.detail), "shortcut": .string(entry.item.shortcut),
                     "score": .number(Double(entry.result.score))])
        })
    }

    var debugSelectedRow: Int { table.selectedRow }
    var debugPanel: NSWindow { panel }
    #endif
}

/// Borderless, but takes the keyboard.
private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// One result: title (matched characters bold) over its detail, kind and shortcut on the right.
private final class PaletteRowView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("CommandPaletteRow")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let kind = NSTextField(labelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")
    private static let titleFont = NSFont.systemFont(ofSize: 13)
    private static let matchedFont = NSFont.boldSystemFont(ofSize: 13)

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        title.font = Self.titleFont
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        kind.font = .systemFont(ofSize: 11)
        kind.textColor = .tertiaryLabelColor
        shortcut.font = .systemFont(ofSize: 12)
        shortcut.textColor = .secondaryLabelColor
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        let right = NSStackView(views: [shortcut, kind])
        right.orientation = .horizontal
        right.spacing = 8
        for view in [icon, text, right] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for label in [title, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        right.setContentCompressionResistancePriority(.required, for: .horizontal)
        right.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 8),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ item: CommandPaletteItem, positions: [Int]) {
        icon.image = NSImage(systemSymbolName: item.kind.symbol, accessibilityDescription: nil)
        title.attributedStringValue = Self.highlighted(item.title, positions: positions)
        detail.stringValue = item.detail
        detail.isHidden = item.detail.isEmpty
        kind.stringValue = item.kind.label
        shortcut.stringValue = item.shortcut
    }

    /// `title` with the characters at `positions` (`FuzzyMatch.Result.positions`: `Character` offsets) in bold.
    private static func highlighted(_ title: String, positions: [Int]) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: title, attributes: [.font: titleFont])
        let characters = Array(title)
        var offset = 0
        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(characters.count)
        for character in characters {
            utf16Offsets.append(offset)
            offset += character.utf16.count
        }
        for position in positions where position < characters.count {
            let range = NSRange(location: utf16Offsets[position], length: characters[position].utf16.count)
            attributed.addAttributes([.font: matchedFont], range: range)
        }
        return attributed
    }
}
