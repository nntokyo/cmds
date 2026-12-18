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
        restoredFrame = window.setFrameUsingName(Self.frameName)
        window.setFrameAutosaveName(Self.frameName)
    }

    private static let frameName = "cmds.schedules"
    /// Tests: the row the list's menu is for, as a right-click on it.
    var debugMenuRow: Int?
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
        if window?.isVisible != true, !restoredFrame { window?.center() }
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
            table.addTableColumn(tableColumn)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.target = self
        table.doubleAction = #selector(editSchedule)
        table.setAccessibilityIdentifier("cmds.schedules.table")
        table.autosaveName = "cmds.schedules.table"
        table.autosaveTableColumns = true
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
        table.menu = menu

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
        historyTable.autosaveName = "cmds.schedules.history"
        historyTable.autosaveTableColumns = true

        addRemove.segmentCount = 2
        addRemove.setImage(NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "Add Schedule")), forSegment: 0)
        addRemove.setImage(NSImage(systemSymbolName: "minus", accessibilityDescription: String(localized: "Remove Schedule")), forSegment: 1)
        addRemove.trackingMode = .momentary
        addRemove.segmentStyle = .smallSquare
        addRemove.target = self
        addRemove.action = #selector(addRemoveClicked)
        for (button, action) in [(editButton, #selector(editSchedule)), (runButton, #selector(runNow)), (cancelButton, #selector(cancelRun)),
                                 (skipButton, #selector(skipNext))] {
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
        let stack = NSStackView(views: [intro, note, scroll, buttons, detail, historyLabel, historyScroll])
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
        let selected = selectedEntry?.schedule.id
        entries = runner.list().schedules
        table.reloadData()
        if let selected, let row = entries.firstIndex(where: { $0.schedule.id == selected }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        }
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

    private var selectedEntry: ScheduleListEntry? {
        entries.indices.contains(table.selectedRow) ? entries[table.selectedRow] : nil
    }

    private func selectionChanged() {
        let entry = selectedEntry
        runs = entry.map { runner.runs(scheduleID: $0.schedule.id, limit: ScheduleLimits.maxRunsPerSchedule) } ?? runner.runs(scheduleID: nil, limit: Self.recentRunsLimit)
        historyTable.reloadData()
        let writable = !runner.readOnly
        addRemove.setEnabled(writable, forSegment: 0)
        addRemove.setEnabled(writable && entry != nil, forSegment: 1)
        editButton.isEnabled = writable && entry != nil
        runButton.isEnabled = writable && entry != nil && entry?.activeRun == nil
        cancelButton.isEnabled = entry?.activeRun != nil
        skipButton.isEnabled = writable && entry?.schedule.enabled == true && entry?.nextFireAt != nil
        if let entry {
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
        guard let window, editor == nil, !runner.readOnly else { return }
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

    /// Space in the list: the selected schedule on or off, as its checkbox.
    @objc private func toggleSelected() {
        // The On column wherever it was dragged to (the columns' order is kept).
        let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier(Column.enabled.rawValue))
        guard !runner.readOnly, table.selectedRow >= 0, column >= 0,
              let checkbox = table.view(atColumn: column, row: table.selectedRow, makeIfNecessary: true) as? NSButton else { return }
        checkbox.state = checkbox.state == .on ? .off : .on
        enabledToggled(checkbox)
    }

    @objc private func removeSelected() { removeSchedule() }
    @objc private func addFromMenu() { addSchedule() }

    private func openEditor(_ schedule: Schedule?, duplicating copy: Schedule? = nil) {
        guard let window else { return }
        // An editor already open: brought to the front instead of a click that does nothing.
        if let editor {
            editor.window?.makeKeyAndOrderFront(nil)
            NSSound.beep()
            return
        }
        let editor = copy.map(ScheduleEditorController.init(duplicating:)) ?? ScheduleEditorController(schedule: schedule)
        self.editor = editor
        editor.onClose = { [weak self] in
            self?.editor = nil
            // A proposal's notification clicked while this editor was open (#551).
            if self?.preferredProposal != nil { DispatchQueue.main.async { self?.reviewNextProposal() } }
        }
        editor.begin(on: window)
    }

    private func removeSchedule() {
        guard let entry = selectedEntry, let window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove “\(entry.schedule.name)”?")
        alert.informativeText = entry.activeRun != nil
            ? String(localized: "Its active run is cancelled. Its history is kept.")
            : String(localized: "Its history is kept.")
        alert.addButton(withTitle: String(localized: "Remove"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do { try self.runner.remove(id: entry.schedule.id, by: .app) } catch { self.showError(error) }
        }
    }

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

    @objc private func runNow() {
        guard let entry = selectedEntry else { return }
        do { try runner.runNow(id: entry.schedule.id) } catch { showError(error) }
    }

    @objc private func skipNext() {
        guard let entry = selectedEntry else { return }
        do { try runner.skip(id: entry.schedule.id) } catch { showError(error) }
    }

    @objc private func cancelRun() {
        guard let run = selectedEntry?.activeRun else { return }
        do { try runner.cancel(runID: run.id) } catch { showError(error) }
    }

    private func showError(_ error: Error) {
        showMessage(ScheduleText.error(error))
    }

    private func showMessage(_ text: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Schedules")
        alert.informativeText = text
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

// MARK: - The list's menu (#1045)

extension SchedulesWindowController: NSMenuDelegate {
    /// Right-click (or Control-click) on a row: what the buttons do, for that row.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = debugMenuRow ?? table.clickedRow
        if row >= 0, row != table.selectedRow { table.selectRowIndexes([row], byExtendingSelection: false) }
        let writable = !runner.readOnly
        guard row >= 0, let entry = selectedEntry else {
            let add = menu.addItem(withTitle: String(localized: "New Schedule…"), action: #selector(addFromMenu), keyEquivalent: "")
            add.target = self
            add.isEnabled = writable
            return
        }
        func item(_ title: String, _ action: Selector, enabled: Bool) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
        }
        item(String(localized: "Edit…"), #selector(editSchedule), enabled: writable)
        item(String(localized: "Duplicate…", comment: "Schedules window: list menu item that opens the editor with a copy of the schedule"),
             #selector(duplicateSchedule), enabled: writable)
        menu.addItem(.separator())
        item(String(localized: "Run Now"), #selector(runNow), enabled: writable && entry.activeRun == nil)
        item(String(localized: "Skip Next Run"), #selector(skipNext), enabled: writable && entry.schedule.enabled && entry.nextFireAt != nil)
        if entry.activeRun != nil { item(String(localized: "Cancel Run"), #selector(cancelRun), enabled: true) }
        item(entry.schedule.enabled ? String(localized: "Turn Off", comment: "Schedules window: list menu item")
                                    : String(localized: "Turn On", comment: "Schedules window: list menu item"),
             #selector(toggleSelected), enabled: writable)
        menu.addItem(.separator())
        item(String(localized: "Remove…", comment: "Schedules window: list menu item"), #selector(removeSelected), enabled: writable)
    }
}

/// The schedules list, with keys for the common actions (#1045).
final class ScheduleListTable: NSTableView {
    enum Key { case edit, remove, toggle, add, duplicate }
    /// True when the key was handled.
    var onKey: ((Key) -> Bool)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        var key: Key?
        if mods == .command, chars == "n" { key = .add }
        else if mods == .command, chars == "d" { key = .duplicate }
        else if mods.isEmpty || mods == .command {
            switch event.keyCode {
            case 36, 76: if mods.isEmpty { key = .edit }          // Return, Enter
            case 51, 117: key = .remove                            // Delete, Forward Delete (also ⌘⌫)
            case 49: if mods.isEmpty { key = .toggle }             // Space
            default: break
            }
        }
        if let key, (key == .add || selectedRow >= 0), onKey?(key) == true { return }
        super.keyDown(with: event)
    }
}

#if DEBUG
extension SchedulesWindowController {
    /// Tests (#1045): `key` ("return", "space", "delete", "cmd-n", "cmd-d", "menu", "type-name:TEXT", "close-editor")
    /// pressed in the list with `row` selected, off screen; then what the window shows.
    func debugKey(_ key: String, row: Int?) -> [String: JSONValue] {
        refresh()
        if let row { table.selectRowIndexes([row], byExtendingSelection: false) }
        var result: [String: JSONValue] = [:]
        if key == "menu" {
            let menu = NSMenu()
            debugMenuRow = row
            menuNeedsUpdate(menu)
            debugMenuRow = nil
            result["menu"] = .array(menu.items.map { .string($0.isSeparatorItem ? "-" : $0.title + ($0.isEnabled ? "" : " (off)")) })
        } else if key.hasPrefix("type-name:") {
            editor?.debugTypeName(String(key.dropFirst("type-name:".count)))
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
            table.keyDown(with: event)
            // A sheet (Remove's question) attaches on the next turns of the run loop.
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        refresh()
        result["schedules"] = .array(entries.map { .string("\($0.schedule.name)=\($0.schedule.enabled ? "on" : "off")") })
        result["next"] = .array(entries.indices.map { row in
            let cell = tableView(table, viewFor: table.tableColumns.first { $0.identifier.rawValue == Column.next.rawValue }, row: row)
            return .string((cell as? NSTableCellView)?.textField?.stringValue ?? "")
        })
        result["editor"] = editor.map { .object($0.debugState) } ?? .null
        result["alert"] = .bool(window?.attachedSheet != nil && editor == nil)
        if let alert = window?.attachedSheet, editor == nil { window?.endSheet(alert) }
        return result
    }
}
#endif
