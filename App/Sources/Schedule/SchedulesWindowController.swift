import AppKit
import Combine
import CmdsCore

/// Window › Schedules… (also Settings › Agents): the schedules with when they run next and how the last run ended;
/// add, remove, edit (ScheduleEditorController), turn on and off, Run Now, Cancel Run; the selected schedule's history
/// below. Everything goes through `ScheduleRunner`, which saves `schedules.json` in the support directory.
@MainActor
final class SchedulesWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = SchedulesWindowController()

    private var runner: ScheduleRunner { AppController.shared.scheduleRunner }
    private let table = ScheduleListTable()
    private let historyTable = NSTableView()
    private let addRemove = NSSegmentedControl()
    private let editButton = NSButton(title: String(localized: "Edit…"), target: nil, action: nil)
    private let runButton = NSButton(title: String(localized: "Run Now"), target: nil, action: nil)
    private let cancelButton = NSButton(title: String(localized: "Cancel Run"), target: nil, action: nil)
    private let skipButton = NSButton(title: String(localized: "Skip Next Run"), target: nil, action: nil)
    private let note = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var entries: [ScheduleListEntry] = []
    private let search = NSSearchField()
    private var runs: [ScheduleRun] = []
    private var subscription: AnyCancellable?
    private var refreshTimer: Timer?
    private var editor: ScheduleEditorController?
    /// The proposal to review first when the window next shows (the notification clicked, #551).
    var preferredProposal: String?
    /// While the window is open: relative times and limits change.
    private static let refreshInterval: TimeInterval = 30
    /// Runs listed when no schedule is selected (all schedules, newest first).
    private static let recentRunsLimit = 100

    private enum Column: String, CaseIterable {
        case enabled, name, when, action, next, last

        var title: String {
            switch self {
            case .enabled: return String(localized: "On")
            case .name: return String(localized: "Name")
            case .when: return String(localized: "When")
            case .action: return String(localized: "Action")
            case .next: return String(localized: "Next Run")
            case .last: return String(localized: "Last Result")
            }
        }

        var width: CGFloat {
            switch self {
            case .enabled: return 30
            case .name: return 140
            case .when: return 170
            case .action: return 170
            case .next: return 100
            case .last: return 150
            }
        }
    }

    private enum HistoryColumn: String, CaseIterable {
        case time, cause, result, place

        var title: String {
            switch self {
            case .time: return String(localized: "Started")
            case .cause: return String(localized: "Cause")
            case .result: return String(localized: "Result")
            case .place: return String(localized: "Pane")
            }
        }

        var width: CGFloat {
            switch self {
            case .time: return 110
            case .cause: return 80
            case .result: return 440
            case .place: return 90
            }
        }
    }

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        window.title = String(localized: "Schedules")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.schedules")
        window.minSize = NSSize(width: 640, height: 420)
        super.init(window: window)
        window.delegate = self
        buildContent()
        // Isolated instances keep no frame (#1163).
        let frameName = CmdsEnv.autosaveName(Self.frameName)
        restoredFrame = !frameName.isEmpty && window.setFrameUsingName(frameName)
        window.setFrameAutosaveName(frameName)
    }

    private static let frameName = "cmds.schedules"
    /// Tests: the row the list's menu is for, as a right-click on it.
    var debugMenuRow: Int?
    #if DEBUG
    /// Tests (#1056): the removal question up, the schedules it is about and what answering it does.
    var debugRemoval: (alert: NSAlert, ids: [String], answer: (NSApplication.ModalResponse) -> Void)?
    /// Tests: the last message shown, and whether the window is driven off screen by `debugKey`.
    var debugMessage: String?
    var debugOffscreen = false
    #endif
    private var restoredFrame = false

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func showSchedules(_ sender: Any?) { showWindow(sender) }

    override func showWindow(_ sender: Any?) {
        subscription = runner.changes.receive(on: RunLoop.main).sink { _ in
            MainActor.assumeIsolated { SchedulesWindowController.shared.refresh() }
        }
        refresh()
        // Where it was last (the frame is saved by name); centred only the first time.
        if window?.isVisible != true, let window,
           !restoredFrame || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
            window.center()
        }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { _ in
            MainActor.assumeIsolated { SchedulesWindowController.shared.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        reviewNextProposal()
    }

    func windowWillClose(_ notification: Notification) {
        // Undo of a removal is for while the window is open (#1056): not a surprise the next time it opens.
        window?.undoManager?.removeAllActions(withTarget: self)
        refreshTimer?.invalidate()
        refreshTimer = nil
        subscription = nil
    }

    // MARK: - Layout

    private func buildContent() {
        let intro = NSTextField(wrappingLabelWithString: String(localized: """
            Start a workspace or continue a Claude Code session at a set time, on weekdays, or when an account’s limit \
            resets. Schedules run while cmds runs. Nothing is typed into a busy agent or a pane running another program.
            """))
        intro.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = column == .enabled ? 24 : 60
            // A click on the header sorts by it (#1045); the stored order until then.
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            table.addTableColumn(tableColumn)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        // Several at once (#1045): ⇧/⌘-click, ⌘A; on/off, Run Now, Skip, Cancel Run and Remove act on all of them.
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.target = self
        table.doubleAction = #selector(editSchedule)
        table.setAccessibilityIdentifier("cmds.schedules.table")
        let tableName = CmdsEnv.autosaveName("cmds.schedules.table")
        table.autosaveName = tableName.isEmpty ? nil : tableName
        table.autosaveTableColumns = !tableName.isEmpty  // with no name AppKit would save them as "(null)"
        // Keys in the list (#1045): Return edits, Delete removes, Space turns on or off, ⌘N adds, ⌘D duplicates.
        table.onKey = { [weak self] key in
            guard let self else { return false }
            switch key {
            case .edit: self.editSchedule()
            case .remove: self.removeSchedule()
            case .toggle: self.toggleSelected()
            case .add: self.addSchedule()
            case .duplicate: self.duplicateSchedule()
            }
            return true
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false  // the items' own state, set in menuNeedsUpdate
        table.menu = menu
        // The search field finds by name; letters typed in the list no longer jump (Space toggles there).
        table.allowsTypeSelect = false

        for column in HistoryColumn.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history." + column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 60
            historyTable.addTableColumn(tableColumn)
        }
        historyTable.dataSource = self
        historyTable.delegate = self
        historyTable.usesAlternatingRowBackgroundColors = true
        historyTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        historyTable.setAccessibilityIdentifier("cmds.schedules.history")
        let historyName = CmdsEnv.autosaveName("cmds.schedules.history")
        historyTable.autosaveName = historyName.isEmpty ? nil : historyName
        historyTable.autosaveTableColumns = !historyName.isEmpty

        addRemove.segmentCount = 2
        addRemove.setImage(NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "Add Schedule")), forSegment: 0)
        addRemove.setImage(NSImage(systemSymbolName: "minus", accessibilityDescription: String(localized: "Remove Schedule")), forSegment: 1)
        addRemove.trackingMode = .momentary
        addRemove.segmentStyle = .smallSquare
        addRemove.target = self
        addRemove.action = #selector(addRemoveClicked)
        for (button, action) in [(editButton, #selector(editSchedule)), (runButton, #selector(runNow(_:))), (cancelButton, #selector(cancelRun(_:))),
                                 (skipButton, #selector(skipNext(_:)))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        runButton.toolTip = String(localized: "Run the selected schedule now, also when it is off")
        cancelButton.toolTip = String(localized: "Stop the active run; nothing more is typed")
        skipButton.toolTip = String(localized: "Do not run the selected schedule next time; it goes on after that")
        let buttons = NSStackView(views: [addRemove, NSView(), editButton, skipButton, runButton, cancelButton])
        buttons.spacing = 6
        buttons.setHuggingPriority(.defaultLow, for: .horizontal)

        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .systemOrange
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        let historyLabel = NSTextField(labelWithString: String(localized: "History"))
        historyLabel.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)

        let scroll = Self.scroll(table)
        let historyScroll = Self.scroll(historyTable)
        search.placeholderString = String(localized: "Search schedules", comment: "Schedules window: search field over name, trigger and action (#1045)")
        search.target = self
        search.action = #selector(searchChanged)
        search.sendsSearchStringImmediately = true
        search.setAccessibilityIdentifier("cmds.schedules.search")
        let stack = NSStackView(views: [intro, note, search, scroll, buttons, detail, historyLabel, historyScroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            historyScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            search.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),
            historyScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110),
            historyScroll.heightAnchor.constraint(equalTo: scroll.heightAnchor, multiplier: 0.7),
        ])
        for label in [intro, note, detail] {
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        window?.contentView = content
    }

    private static func scroll(_ table: NSTableView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        return scroll
    }

    // MARK: - State

    func refresh() {
        let selected = Set(selectedEntries.map(\.schedule.id))
        entries = sorted(filtered(runner.list().schedules))
        table.reloadData()
        let rows = IndexSet(entries.indices.filter { selected.contains(entries[$0].schedule.id) })
        if !rows.isEmpty { table.selectRowIndexes(rows, byExtendingSelection: false) }
        if runner.readOnly {
            note.stringValue = runner.readOnlyReason == .newerVersion
                ? String(localized: "The schedules were saved by a newer version of cmds. They are shown, but not run or changed here.")
                : String(localized: "The schedules file could not be read. Nothing is changed until it can be.")
        } else if !runner.movedAside.isEmpty {
            let names = runner.movedAsideNames
            note.stringValue = String(localized: "A damaged schedules file was kept as \(names) in the cmds support folder.")
        } else {
            note.stringValue = ""
        }
        note.isHidden = note.stringValue.isEmpty
        selectionChanged()
    }

    /// The one selected schedule (Edit, Duplicate, the details line); nil with none or several.
    private var selectedEntry: ScheduleListEntry? {
        guard table.selectedRowIndexes.count == 1 else { return nil }
        return entries.indices.contains(table.selectedRow) ? entries[table.selectedRow] : nil
    }

    /// Every selected schedule, in the list's order.
    private var selectedEntries: [ScheduleListEntry] {
        table.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
    }

    /// The search field's words, each in the name, trigger or action (#1045).
    private func filtered(_ all: [ScheduleListEntry]) -> [ScheduleListEntry] {
        let words = search.stringValue.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return all }
        let accounts = AppController.shared.claudeAccounts.accounts
        return all.filter { entry in
            let text = [entry.schedule.name, ScheduleText.trigger(entry.schedule.trigger, accounts: accounts),
                        ScheduleText.action(entry.schedule.action)].joined(separator: " ").lowercased()
            return words.allSatisfy(text.contains)
        }
    }

    /// The header's sort (#1045); the stored order without one.
    private func sorted(_ list: [ScheduleListEntry]) -> [ScheduleListEntry] {
        guard let sort = table.sortDescriptors.first, let key = sort.key, let column = Column(rawValue: key) else { return list }
        let accounts = AppController.shared.claudeAccounts.accounts
        func before(_ a: ScheduleListEntry, _ b: ScheduleListEntry) -> Bool {
            switch column {
            case .enabled: return a.schedule.enabled && !b.schedule.enabled
            case .name: return a.schedule.name.localizedStandardCompare(b.schedule.name) == .orderedAscending
            case .when: return ScheduleText.trigger(a.schedule.trigger, accounts: accounts)
                .localizedStandardCompare(ScheduleText.trigger(b.schedule.trigger, accounts: accounts)) == .orderedAscending
            case .action: return ScheduleText.action(a.schedule.action).localizedStandardCompare(ScheduleText.action(b.schedule.action)) == .orderedAscending
            case .next:
                // Soonest first; off or none left at the end.
                let x = a.schedule.enabled ? a.nextFireAt : nil, y = b.schedule.enabled ? b.nextFireAt : nil
                switch (x, y) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                default: return false
                }
            case .last: return (a.lastRun?.startedAt ?? .distantPast) > (b.lastRun?.startedAt ?? .distantPast)
            }
        }
        // Stable: equal ones keep the stored order.
        let indexed = list.enumerated().sorted { l, r in
            if before(l.element, r.element) { return sort.ascending }
            if before(r.element, l.element) { return !sort.ascending }
            return l.offset < r.offset
        }
        return indexed.map(\.element)
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard tableView === table else { return }
        refresh()
    }

    @objc private func searchChanged() { refresh() }

    private func selectionChanged() {
        let entry = selectedEntry
        let chosen = selectedEntries
        runs = entry.map { runner.runs(scheduleID: $0.schedule.id, limit: ScheduleLimits.maxRunsPerSchedule) } ?? runner.runs(scheduleID: nil, limit: Self.recentRunsLimit)
        historyTable.reloadData()
        let writable = !runner.readOnly
        addRemove.setEnabled(writable, forSegment: 0)
        addRemove.setEnabled(writable && !chosen.isEmpty, forSegment: 1)
        editButton.isEnabled = writable && entry != nil
        runButton.isEnabled = writable && chosen.contains { $0.activeRun == nil }
        cancelButton.isEnabled = chosen.contains { $0.activeRun != nil }
        skipButton.isEnabled = writable && chosen.contains { $0.schedule.enabled && $0.nextFireAt != nil }
        if chosen.count > 1 {
            let on = chosen.filter(\.schedule.enabled).count
            detail.stringValue = String(localized: "\(chosen.count) schedules selected (\(on) on)",
                                        comment: "Schedules window: several selected (#1045); counts")
        } else if let entry {
            var parts = [ScheduleText.origin(entry.schedule.origin)]
            if let until = ScheduleText.until(entry.schedule) { parts.append(until) }
            if let problem = runner.problem(of: entry.schedule) {
                // Turned off because its pane was gone (#770): say so, with since when.
                if let since = runner.turnedOffPaneGoneSince(entry.schedule, problem) {
                    parts.append(ScheduleText.turnedOffPaneGone(since: since))
                } else {
                    parts.append(ScheduleText.problem(problem))
                }
            }
            if let run = entry.activeRun { parts.append(String(localized: "Running: \(ScheduleStrings.state(run.state))")) }
            detail.stringValue = parts.joined(separator: " · ")
        } else {
            detail.stringValue = String(localized: "Recent runs of all schedules:")
        }
    }

    // MARK: - Tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === table ? entries.count : runs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        if tableView === historyTable {
            guard let column = HistoryColumn(rawValue: String(id.rawValue.dropFirst("history.".count))), runs.indices.contains(row) else { return nil }
            return historyCell(column, runs[row])
        }
        guard let column = Column(rawValue: id.rawValue), entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        if column == .enabled {
            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(enabledToggled(_:)))
            checkbox.state = entry.schedule.enabled ? .on : .off
            checkbox.tag = row
            checkbox.isEnabled = !runner.readOnly
            checkbox.setAccessibilityLabel(String(localized: "On"))
            return checkbox
        }
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id)
        guard let field = cell.textField else { return cell }
        field.textColor = .labelColor
        field.toolTip = nil
        let accounts = AppController.shared.claudeAccounts.accounts
        switch column {
        case .enabled:
            break // the checkbox above
        case .name:
            field.stringValue = entry.schedule.name
            field.toolTip = ScheduleText.origin(entry.schedule.origin)
            // Made by a script or an agent: visible at a glance.
            if case .api = entry.schedule.origin { field.stringValue += " · " + String(localized: "CLI", comment: "a schedule made with the command line or socket API") }
        case .when:
            field.stringValue = ScheduleText.trigger(entry.schedule.trigger, accounts: accounts)
            field.toolTip = field.stringValue
        case .action:
            field.stringValue = ScheduleText.action(entry.schedule.action)
            field.toolTip = field.stringValue
        case .next:
            if let run = entry.activeRun {
                field.stringValue = ScheduleStrings.state(run.state)
                field.textColor = .controlAccentColor
            } else if let next = entry.nextFireAt, entry.schedule.enabled {
                field.stringValue = ScheduleStrings.time(next)
            } else {
                // Off, or on with no run left (its end date passed, a one-time run done): said, not a bare dash.
                field.stringValue = entry.schedule.enabled
                    ? String(localized: "None left", comment: "Schedules window: Next Run of a schedule that is on but will not run again")
                    : String(localized: "Off", comment: "Schedules window: Next Run of a schedule that is turned off")
                field.textColor = .secondaryLabelColor
            }
        case .last:
            if let last = entry.lastRun {
                field.stringValue = ScheduleStrings.state(last.state)
                field.toolTip = ScheduleText.outcome(last)
                if last.state.isProblem { field.textColor = .systemOrange }
            } else {
                field.stringValue = "–"
                field.textColor = .secondaryLabelColor
            }
            if let problem = runner.problem(of: entry.schedule), problem.waits {
                field.toolTip = ScheduleText.problem(problem)
            } else if let problem = runner.problem(of: entry.schedule) {
                // A target that cannot be reached now (#717, #736) is a valid schedule that is skipped, not invalid.
                let skipped = problem == .paneGone || problem == .targetAmbiguous
                field.stringValue = skipped ? ScheduleStrings.state(.skipped) : String(localized: "Invalid")
                field.textColor = skipped ? .systemOrange : .systemRed
                field.toolTip = ScheduleText.problem(problem)
            }
        }
        return cell
    }

    private func historyCell(_ column: HistoryColumn, _ run: ScheduleRun) -> NSView {
        let id = NSUserInterfaceItemIdentifier("history." + column.rawValue)
        let cell = (historyTable.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id)
        guard let field = cell.textField else { return cell }
        field.textColor = .labelColor
        switch column {
        case .time:
            field.stringValue = ScheduleStrings.time(run.startedAt)
        case .cause:
            field.stringValue = ScheduleStrings.cause(run.cause)
        case .result:
            let prefix = selectedEntry == nil ? "\(run.scheduleName): " : ""
            field.stringValue = prefix + (run.state.isActive ? ScheduleStrings.state(run.state) : ScheduleText.outcome(run))
            field.textColor = run.state.isProblem ? .systemOrange : .labelColor
        case .place:
            field.stringValue = [run.pane, run.account].compactMap { $0 }.joined(separator: " · ")
        }
        field.toolTip = field.stringValue
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === table else { return }
        selectionChanged()
    }

    // MARK: - Actions

    @objc private func addRemoveClicked() {
        addRemove.selectedSegment == 0 ? addSchedule() : removeSchedule()
    }

    private func addSchedule() { openEditor(nil) }

    @objc private func editSchedule() {
        guard let entry = selectedEntry, !runner.readOnly else { return }
        openEditor(entry.schedule)
    }

    /// Opens the schedule editor with an agent's proposal (#551), or the oldest pending one; nothing while an editor is open.
    func reviewNextProposal(_ id: String? = nil) {
        guard let window, editor == nil, window.attachedSheet == nil, !runner.readOnly else { return }
        let proposals = ScheduleProposals.shared
        let wanted = id ?? preferredProposal
        preferredProposal = nil
        // A clicked notification whose proposal is gone (saved, cancelled, expired) opens no other one in its place.
        if let wanted, proposals.proposal(id: wanted) == nil {
            showMessage(String(localized: "That proposal is no longer waiting: it was saved, cancelled or has expired.", comment: "Schedules window (#551)"))
            return
        }
        guard let proposal = wanted.flatMap(proposals.proposal(id:)) ?? proposals.pending.first else { return }
        let editor = ScheduleEditorController(proposal: proposal)
        self.editor = editor
        // The next proposal opens only when the window is shown again, never right after this one closes (a Return
        // meant for this sheet must not save the next).
        editor.onClose = { [weak self] in self?.editor = nil }
        editor.begin(on: window)
    }

    /// Duplicate (⌘D, the list's menu): the editor filled in with the selected schedule as a new one (#1045).
    @objc private func duplicateSchedule() {
        guard let entry = selectedEntry, !runner.readOnly else { return }
        openEditor(nil, duplicating: entry.schedule)
    }

    /// The schedules an action is for: a menu item's own (`representedObject`), else the selection.
    private func targets(_ sender: Any?) -> [ScheduleListEntry] {
        guard let ids = (sender as? NSMenuItem)?.representedObject as? [String] else { return selectedEntries }
        let all = runner.list().schedules
        return ids.compactMap { id in all.first { $0.schedule.id == id } }
    }

    @objc private func turnOn(_ sender: Any?) { setEnabled(true, targets(sender).map(\.schedule)) }
    @objc private func turnOff(_ sender: Any?) { setEnabled(false, targets(sender).map(\.schedule)) }

    /// Space in the list: the selected schedules on (if any is off) or all off (#1045).
    @objc private func toggleSelected() {
        let chosen = selectedEntries
        guard !runner.readOnly, !chosen.isEmpty else { return }
        setEnabled(chosen.contains { !$0.schedule.enabled }, chosen.map(\.schedule))
    }

    /// Turns `schedules` on or off; those that cannot be (the limit of schedules on, a problem) are named after.
    private func setEnabled(_ on: Bool, _ schedules: [Schedule]) {
        var refused: [String] = []
        for schedule in schedules where schedule.enabled != on {
            var draft = schedule.draft
            draft.enabled = on
            let problems = runner.problems(draft, excluding: schedule.id, full: ScheduleValidation.needsFullCheck(old: schedule.draft, new: draft))
            if !problems.isEmpty {
                refused.append("\(schedule.name): " + problems.map(ScheduleText.problem).joined(separator: " "))
                continue
            }
            do { try runner.update(id: schedule.id) { $0.enabled = on } } catch { refused.append("\(schedule.name): " + ScheduleText.error(error)) }
        }
        refresh()
        if !refused.isEmpty { showMessage(refused.joined(separator: "\n")) }
    }

    @objc private func removeSelected(_ sender: Any?) { removeSchedule(targets(sender)) }
    @objc private func addFromMenu() { addSchedule() }

    private func openEditor(_ schedule: Schedule?, duplicating copy: Schedule? = nil) {
        guard let window else { return }
        // An editor already open: brought to the front instead of a click that does nothing.
        if let editor {
            editor.window?.makeKeyAndOrderFront(nil)
            NSSound.beep()
            return
        }
        // Another sheet (Remove's question) is up: not an editor queued behind it.
        guard window.attachedSheet == nil else { NSSound.beep(); return }
        let editor = copy.map(ScheduleEditorController.init(duplicating:)) ?? ScheduleEditorController(schedule: schedule)
        self.editor = editor
        editor.onClose = { [weak self] in
            self?.editor = nil
            // A proposal's notification clicked while this editor was open (#551).
            if self?.preferredProposal != nil { DispatchQueue.main.async { self?.reviewNextProposal() } }
        }
        editor.begin(on: window)
    }

    private func removeSchedule(_ given: [ScheduleListEntry]? = nil) {
        let chosen = given ?? selectedEntries
        // Not a second question behind one already up (Delete pressed twice).
        guard !chosen.isEmpty, !runner.readOnly, let window, window.attachedSheet == nil, !asking else { return }
        let (alert, removeResponse) = removalAlert(chosen)
        let ids = chosen.map(\.schedule.id)
        asking = true
        let answered: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.asking = false
            #if DEBUG
            self.debugRemoval = nil
            #endif
            if response == removeResponse { self.remove(ids) }
        }
        #if DEBUG
        debugRemoval = (alert, ids, answered)
        #endif
        alert.beginSheetModal(for: window, completionHandler: answered)
    }

    /// The question before `chosen` are removed (#1056). Several at once: named (the first few), Remove marked as
    /// destructive and only clicked (Cancel comes first and takes Esc, and the alert then gives Return to no button);
    /// one: Return removes it, as before. Also the response Remove gives.
    private func removalAlert(_ chosen: [ScheduleListEntry]) -> (NSAlert, NSApplication.ModalResponse) {
        let question = ScheduleRemovalQuestion(names: chosen.map(\.schedule.name), onCount: chosen.filter(\.schedule.enabled).count)
        let alert = NSAlert()
        let running = chosen.contains { $0.activeRun != nil }
        if chosen.count == 1, let entry = chosen.first {
            alert.messageText = String(localized: "Remove “\(entry.schedule.name)”?")
            alert.informativeText = running
                ? String(localized: "Its active run is cancelled. Its history is kept.")
                : String(localized: "Its history is kept.")
        } else {
            alert.messageText = String(localized: "Remove \(chosen.count) schedules?", comment: "Schedules window: removing several (#1045)")
            var lines = question.shownNames.map { "• " + $0 }
            if question.more > 0 {
                lines.append(String(localized: "and \(question.more) more", comment: "Schedules window (#1056): after the names of the schedules to remove, how many are not named"))
            }
            if question.onCount > 0 {
                lines.append(String(localized: "\(question.onCount) of them are on.", comment: "Schedules window (#1056): how many of the schedules to remove are on"))
            }
            lines.append(running
                ? String(localized: "Their active runs are cancelled. Their history is kept.", comment: "Schedules window: removing several (#1045)")
                : String(localized: "Their history is kept.", comment: "Schedules window: removing several (#1045)"))
            lines.append(String(localized: "Edit › Undo puts them back.", comment: "Schedules window (#1056): removed schedules can be put back"))
            alert.informativeText = lines.joined(separator: "\n")
        }
        // The first button is the one Return presses, unless it already has a key: Cancel's is set here (Esc), not
        // left to AppKit's match on its title.
        guard !question.removeIsDefault else {
            alert.addButton(withTitle: String(localized: "Remove"))
            alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
            return (alert, .alertFirstButtonReturn)
        }
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        let remove = alert.addButton(withTitle: String(localized: "Remove"))
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        return (alert, .alertSecondButtonReturn)
    }

    /// Removes the schedules `ids` (those that cannot be, gone meanwhile, are named after) and lets Edit › Undo put
    /// back exactly the ones it took (#1056).
    private func remove(_ ids: [String]) {
        var removed: [(id: String, at: Date, name: String)] = []
        var failed: [String] = []
        let names = Dictionary(runner.list().schedules.map { ($0.schedule.id, $0.schedule.name) }, uniquingKeysWith: { a, _ in a })
        for id in ids {
            do {
                removed.append((id, try runner.remove(id: id, by: .app), names[id] ?? id))
            } catch {
                failed.append("\(names[id] ?? id): " + ScheduleText.error(error))
            }
        }
        refresh()
        if !failed.isEmpty { showMessage(Self.capped(failed)) }
        guard !removed.isEmpty else { return }
        // The window's undo manager: NSWindow answers Edit › Undo wherever the keys are in it. Only the newest removal
        // (the search field's typing, on the same stack, is undone first; undoing only ever puts schedules back).
        // No Redo: ⇧⌘Z must not remove them again without the question.
        guard let removals = window?.undoManager else { return }
        removals.removeAllActions(withTarget: self)
        removals.registerUndo(withTarget: self) { controller in
            controller.putBack(removed)
            controller.window?.undoManager?.removeAllActions(withTarget: controller)
        }
        removals.setActionName(removed.count == 1
            ? String(localized: "Remove Schedule", comment: "Schedules window (#1056): Edit › Undo's action name")
            : String(localized: "Remove Schedules", comment: "Schedules window (#1056): Edit › Undo's action name"))
    }

    /// Undo of a removal: each schedule back from the Recently Deleted entry that removal made, under its own id
    /// (those that cannot be, or are back already, are named after).
    private func putBack(_ removed: [(id: String, at: Date, name: String)]) {
        var failed: [String] = []
        for entry in removed {
            do {
                try runner.restore(id: entry.id, removedAt: entry.at)
            } catch {
                failed.append("\(entry.name): " + ScheduleText.error(error))
            }
        }
        refresh()
        if !failed.isEmpty { showMessage(Self.capped(failed)) }
    }

    /// At most 10 lines in a message, then how many more.
    private static func capped(_ lines: [String]) -> String {
        guard lines.count > 10 else { return lines.joined(separator: "\n") }
        return (lines.prefix(10) + [String(localized: "and \(lines.count - 10) more")]).joined(separator: "\n")
    }

    /// A removal question is up or about to be (#1056).
    private var asking = false

    @objc private func enabledToggled(_ sender: NSButton) {
        guard entries.indices.contains(sender.tag) else { return }
        let schedule = entries[sender.tag].schedule
        let id = schedule.id
        var draft = schedule.draft
        draft.enabled = sender.state == .on
        let problems = runner.problems(draft, excluding: id, full: ScheduleValidation.needsFullCheck(old: schedule.draft, new: draft))
        if !problems.isEmpty {
            showMessage(problems.map(ScheduleText.problem).joined(separator: "\n"))
            return refresh()
        }
        do {
            try runner.update(id: id) { $0.enabled = sender.state == .on }
        } catch {
            showError(error)
            refresh()
        }
    }

    /// Run Now, Skip Next Run, Cancel Run: each selected schedule it applies to (#1045); what failed is named after.
    private func each(_ entries: [ScheduleListEntry], _ action: (ScheduleListEntry) throws -> Void) {
        var failed: [String] = []
        for entry in entries {
            do { try action(entry) } catch { failed.append("\(entry.schedule.name): " + ScheduleText.error(error)) }
        }
        if !failed.isEmpty { showMessage(failed.joined(separator: "\n")) }
    }

    @objc private func runNow(_ sender: Any?) {
        each(targets(sender).filter { $0.activeRun == nil }) { try runner.runNow(id: $0.schedule.id) }
    }

    @objc private func skipNext(_ sender: Any?) {
        each(targets(sender).filter { $0.schedule.enabled && $0.nextFireAt != nil }) { try runner.skip(id: $0.schedule.id) }
    }

    @objc private func cancelRun(_ sender: Any?) {
        each(targets(sender).filter { $0.activeRun != nil }) { entry in
            if let run = entry.activeRun { try runner.cancel(runID: run.id) }
        }
    }

    private func showError(_ error: Error) {
        showMessage(ScheduleText.error(error))
    }

    private func showMessage(_ text: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Schedules")
        alert.informativeText = text
        #if DEBUG
        debugMessage = text
        // Offscreen tests read it instead (a modal alert would stop the app).
        if debugOffscreen { return }
        #endif
        // A closed window takes no sheet (it would stay attached, unseen).
        if let window, window.isVisible, window.attachedSheet == nil { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

// MARK: - The list's menu (#1045)

extension SchedulesWindowController: NSMenuDelegate {
    /// Right-click (or Control-click) on a row: what the buttons do, for that row.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = debugMenuRow ?? table.clickedRow
        // A row outside the selection: that row alone; inside it: all the selected ones (as Finder does).
        if row >= 0, !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        let writable = !runner.readOnly
        let chosen = selectedEntries
        guard row >= 0, !chosen.isEmpty else {
            let add = menu.addItem(withTitle: String(localized: "New Schedule…"), action: #selector(addFromMenu), keyEquivalent: "")
            add.target = self
            add.isEnabled = writable
            return
        }
        // Each item carries the schedules it was made for: a refresh while the menu is open does not retarget it.
        let ids = chosen.map(\.schedule.id)
        func item(_ title: String, _ action: Selector, enabled: Bool) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            item.representedObject = ids
        }
        let single = chosen.count == 1
        item(String(localized: "Edit…"), #selector(editSchedule), enabled: writable && single)
        item(String(localized: "Duplicate…", comment: "Schedules window: list menu item that opens the editor with a copy of the schedule"),
             #selector(duplicateSchedule), enabled: writable && single)
        menu.addItem(.separator())
        item(String(localized: "Run Now"), #selector(runNow(_:)), enabled: writable && chosen.contains { $0.activeRun == nil })
        item(String(localized: "Skip Next Run"), #selector(skipNext(_:)),
             enabled: writable && chosen.contains { $0.schedule.enabled && $0.nextFireAt != nil })
        if chosen.contains(where: { $0.activeRun != nil }) { item(String(localized: "Cancel Run"), #selector(cancelRun(_:)), enabled: true) }
        let anyOff = chosen.contains { !$0.schedule.enabled }
        if anyOff {
            item(String(localized: "Turn On", comment: "Schedules window: list menu item"), #selector(turnOn(_:)), enabled: writable)
        } else {
            item(String(localized: "Turn Off", comment: "Schedules window: list menu item"), #selector(turnOff(_:)), enabled: writable)
        }
        menu.addItem(.separator())
        item(String(localized: "Remove…", comment: "Schedules window: list menu item"), #selector(removeSelected(_:)), enabled: writable)
    }
}

/// The schedules list, with keys for the common actions (#1045).
final class ScheduleListTable: NSTableView {
    enum Key { case edit, remove, toggle, add, duplicate }
    /// True when the key was handled.
    var onKey: ((Key) -> Bool)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        var key: Key?
        if mods.isEmpty, !event.isARepeat {
            switch event.keyCode {
            case 36, 76: key = .edit       // Return, Enter
            case 51, 117: key = .remove    // Delete, Forward Delete
            case 49: key = .toggle         // Space
            default: break
            }
        }
        if let key, selectedRow >= 0, onKey?(key) == true { return }
        super.keyDown(with: event)
    }

    /// ⌘N, ⌘D, ⌘⌫ while the list has the focus: before the menu bar's shortcuts. By key position, so they work
    /// with any keyboard layout.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !event.isARepeat,
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        let key: Key?
        switch event.keyCode {
        case 45: key = .add                                   // N
        case 2: key = selectedRow >= 0 ? .duplicate : nil      // D
        case 51: key = selectedRow >= 0 ? .remove : nil        // ⌫
        default: key = nil
        }
        if let key, onKey?(key) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

#if DEBUG
extension SchedulesWindowController {
    /// Tests (#1045): `key` ("return", "space", "delete", "cmd-n", "cmd-d", "menu", "type-name:TEXT", "close-editor")
    /// pressed in the list with `row` selected, off screen; then what the window shows.
    func debugKey(_ key: String, row: Int?) -> [String: JSONValue] {
        debugOffscreen = true
        refresh()
        // "menu": `row` is the row right-clicked (the selection is the menu's to change).
        if let row, row >= 0, key != "menu" { table.selectRowIndexes([row], byExtendingSelection: false) }
        window?.makeFirstResponder(table)  // as after a click in the list
        var result: [String: JSONValue] = [:]
        if key.hasPrefix("select:") {
            // "select:0,2": those rows; then the rest of the key after "|" (e.g. "select:0,1|space").
            let parts = key.dropFirst("select:".count).split(separator: "|", maxSplits: 1)
            let rows = IndexSet(parts[0].split(separator: ",").compactMap { Int($0) }.filter { entries.indices.contains($0) })
            table.selectRowIndexes(rows, byExtendingSelection: false)
            if parts.count > 1 { return debugKey(String(parts[1]), row: nil) }
        } else if key.hasPrefix("search:") {
            search.stringValue = String(key.dropFirst("search:".count))
            searchChanged()
        } else if key.hasPrefix("sort:") {
            let name = key.dropFirst("sort:".count)
            table.sortDescriptors = name.isEmpty ? [] : [NSSortDescriptor(key: String(name.drop { $0 == "-" }), ascending: !name.hasPrefix("-"))]
        } else if key == "menu" {
            let menu = NSMenu()
            debugMenuRow = row
            menuNeedsUpdate(menu)
            debugMenuRow = nil
            result["menu"] = .array(menu.items.map { .string($0.isSeparatorItem ? "-" : $0.title + ($0.isEnabled ? "" : " (off)")) })
        } else if key.hasPrefix("type-name:") {
            editor?.debugTypeName(String(key.dropFirst("type-name:".count)))
        } else if key == "confirm-remove" || key == "cancel-remove" {
            // A button of the removal question clicked (#1056): the answer its position gives, as a click does.
            if let removal = debugRemoval {
                let title = key == "confirm-remove" ? String(localized: "Remove") : String(localized: "Cancel")
                let index = removal.alert.buttons.firstIndex { $0.title == title } ?? 0
                removal.answer(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index))
            }
        } else if key == "undo" {
            // ⌘Z with the list focused: through the responder chain, as the menu sends it.
            result["undoTitle"] = .string(window?.undoManager?.undoMenuItemTitle ?? "")
            // (The offscreen window is never the key window, so from the list up, not NSApp.sendAction.)
            result["undoSent"] = .bool((window?.firstResponder ?? table).tryToPerform(Selector(("undo:")), with: nil))
        } else if key == "close-editor" {
            if let sheet = editor?.window { window?.endSheet(sheet) }
            editor = nil
        } else {
            let codes: [String: (UInt16, String, NSEvent.ModifierFlags)] = [
                "return": (36, "\r", []), "space": (49, " ", []), "delete": (51, "\u{7f}", []),
                "cmd-n": (45, "n", .command), "cmd-d": (2, "d", .command),
            ]
            guard let (code, chars, mods) = codes[key],
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                                               windowNumber: window?.windowNumber ?? 0, context: nil, characters: chars,
                                               charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
            else { return ["error": .string("unknown key")] }
            if mods.contains(.command) { _ = table.performKeyEquivalent(with: event) } else { table.keyDown(with: event) }
            // A sheet (Remove's question) attaches on the next turns of the run loop.
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        refresh()
        result["schedules"] = .array(entries.map { .string("\($0.schedule.name)=\($0.schedule.enabled ? "on" : "off")") })
        result["next"] = .array(entries.indices.map { row in
            let cell = tableView(table, viewFor: table.tableColumns.first { $0.identifier.rawValue == Column.next.rawValue }, row: row)
            return .string((cell as? NSTableCellView)?.textField?.stringValue ?? "")
        })
        result["selected"] = .array(table.selectedRowIndexes.map { .number(Double($0)) })
        result["message"] = debugMessage.map(JSONValue.string) ?? .null
        debugMessage = nil
        result["detail"] = .string(detail.stringValue)
        result["editor"] = editor.map { .object($0.debugState) } ?? .null
        result["alert"] = .bool(window?.attachedSheet != nil && editor == nil)
        if let alert = debugRemoval?.alert {
            alert.layout()  // as shown: the alert gives the first button Return here
            result["question"] = .object([
                "title": .string(alert.messageText), "text": .string(alert.informativeText),
                "returnPresses": .string(alert.buttons.first { $0.keyEquivalent == "\r" }?.title
                    ?? (alert.window.defaultButtonCell?.controlView as? NSButton)?.title ?? ""),
                "keys": .array(alert.buttons.map { .string($0.title + "=" + $0.keyEquivalent.unicodeScalars.map { String($0.value) }.joined(separator: ",")) }),
                "destructive": .bool(alert.buttons.contains { $0.hasDestructiveAction }),
            ])
        }
        if let alert = window?.attachedSheet, editor == nil { window?.endSheet(alert) }
        return result
    }
}
#endif
