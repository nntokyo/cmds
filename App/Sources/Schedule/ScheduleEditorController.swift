import AppKit
import CmdsCore

/// The Schedules window's add / edit sheet: name, trigger (once, weekly, when an account's or Codex's limit resets, once
/// or every time), action (start a workspace, continue a Claude Code or Codex session, type into a pane), if late,
/// notify, the notice before a run, and a repeating schedule's end date (#753). Problems are listed as you type and Save stays
/// disabled until there are none (`ScheduleRunner.problems`, the same rules as the API).
@MainActor
final class ScheduleEditorController: NSWindowController, NSTextFieldDelegate, NSComboBoxDelegate, NSTextViewDelegate {
    var onClose: (() -> Void)?

    private let original: Schedule?
    /// An agent's proposal being reviewed (#551): Save adds it (origin: the agent's pane), Cancel drops it.
    private var proposal: ScheduleProposals.Proposal?
    private let proposalNote = NSTextField(wrappingLabelWithString: "")
    /// A proposal's texts in full (the fields are one line high), read only.
    private let proposalDetails = NSTextView()
    private let proposalDetailsScroll = NSScrollView()
    private var runner: ScheduleRunner { AppController.shared.scheduleRunner }
    private var accounts: [ClaudeAccount] { AppController.shared.claudeAccounts.accounts }

    private let nameField = NSTextField()
    private let triggerPopup = NSPopUpButton()
    private let datePicker = NSDatePicker()
    private var dayBoxes: [(Weekday, NSButton)] = []
    private let timesField = NSTextField()
    private let zoneBox = NSComboBox()
    private let limitAccountPopup = NSPopUpButton()
    private let delayField = NSTextField()
    /// `interval`: minutes between runs.
    private let intervalField = NSTextField()
    private let repeatBox = NSButton(checkboxWithTitle: String(localized: "Every time it resets"), target: nil, action: nil)
    /// A repeating trigger's end date (#750, #753): on = runs through the picker's day, in the rule's zone.
    private let untilBox = NSButton(checkboxWithTitle: String(localized: "Last day to run:", comment: "schedule editor: end date checkbox (#753)"),
                                    target: nil, action: nil)
    /// The last day to run, shown and read as a day in the Mac's zone (the day is then taken in the rule's zone).
    private let untilPicker = NSDatePicker()
    /// The end as loaded, with its day and the zone it was counted in: saved back unchanged unless either changes,
    /// so an end set elsewhere (CLI `--tz`, API, an agent's proposal) is not rounded by opening and saving (#753).
    private var loadedUntil: (until: Date, day: String, zone: TimeZone)?
    /// Days in the picker are Gregorian whatever the user's calendar (Japanese, Buddhist) (#753).
    private static let pickerCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()
    private let actionPopup = NSPopUpButton()
    private let folderField = NSTextField()
    private let startAccountPopup = NSPopUpButton()
    private let titleField = NSTextField()
    /// The sidebar group the started workspace joins (#543): the existing groups to choose from, or a new name.
    private let groupBox = NSComboBox()
    private let commandField = NSTextField()
    private let promptView = NSTextView()
    private let sessionPopup = NSPopUpButton()
    private let continuePromptField = NSTextField()
    private let targetPopup = NSPopUpButton()
    private let targetTitleField = NSTextField()
    private let sendToPopup = NSPopUpButton()
    private let sendTextField = NSTextField()
    private let warnBox = NSButton(checkboxWithTitle: String(localized: "Notify 1 minute before, with Skip"), target: nil,
                                   action: nil)
    private let latePopup = NSPopUpButton()
    private let lateField = NSTextField()
    private let notifyPopup = NSPopUpButton()
    private let problemsLabel = NSTextField(wrappingLabelWithString: "")
    /// `update()` calls so far: the first is the editor's own fill-in; any after it follows an edit.
    private var updates = 0
    /// Something was entered (or it is a copy): the problems are shown.
    private var touched = false
    private let saveButton = NSButton(title: String(localized: "Save"), target: nil, action: nil)
    /// At the limit of schedules on, a new schedule is saved off (#782).
    private var savesOff = false
    private var onceRows: [NSGridRow] = []
    private var weeklyRows: [NSGridRow] = []
    private var limitRows: [NSGridRow] = []
    private var intervalRows: [NSGridRow] = []
    private var untilRow: NSGridRow?
    private var limitAccountRow: NSGridRow?
    private var startRows: [NSGridRow] = []
    private var continueRows: [NSGridRow] = []
    private var sendRows: [NSGridRow] = []
    /// Claude Code and Codex sessions offered in the session popup, by item index.
    private var sessions: [ContinueSession] = []
    /// Targets offered in the target popup, by item index; nil = the workspace title typed next to it.
    private var targets: [PaneTarget?] = []

    private enum TriggerKind: Int { case once, weekly, limit, codexLimit, interval }
    private enum ActionKind: Int { case start, resume, send }

    init(schedule: Schedule?) {
        original = schedule
        // Resizable (#1045): a long prompt or a narrow screen.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: true)
        window.contentMinSize = NSSize(width: 520, height: 400)
        window.identifier = NSUserInterfaceItemIdentifier("cmds.scheduleEditor")
        super.init(window: window)
        buildContent()
        load(schedule)
        update()
    }

    /// A new schedule filled in from `schedule` (Duplicate in the Schedules window, #1045), named "… copy".
    convenience init(duplicating schedule: Schedule) {
        self.init(schedule: nil)
        var draft = schedule.draft
        let base = draft.name.trimmingCharacters(in: .whitespaces)
        let named = { (name: String) in String(localized: "\(name) copy", comment: "schedule editor: the name of a duplicated schedule; %@ is the original's") }
        // Shortened so the copy's name stays within the limit.
        let room = ScheduleLimits.maxNameLength - (named("").count)
        draft.name = named(String(base.prefix(max(0, room))))
        load(draft: draft)
        touched = true
        update()
    }

    /// The editor filled in with an agent's proposal (#551), with a note saying so.
    convenience init(proposal: ScheduleProposals.Proposal) {
        self.init(schedule: nil)
        self.proposal = proposal
        window?.title = String(localized: "Schedule Proposed by an Agent", comment: "schedule editor title (#551)")
        proposalNote.stringValue = String(localized: "An agent in \(proposal.workspace) proposes this schedule. Nothing is added until you check it and click Save; Cancel drops it.",
                                          comment: "schedule editor: note above a proposal (#551)")
        proposalNote.isHidden = false
        proposalDetails.string = ScheduleProposals.details(proposal.draft)
        proposalDetailsScroll.isHidden = false
        // Save is no default button here: a Return meant for something else must not add an agent's schedule.
        saveButton.keyEquivalent = ""
        load(draft: proposal.draft)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    /// Tests only (`debug.offscreen_snapshot`): the editor for `schedule` drawn off screen as a PNG; the window is never
    /// shown, so nothing on the screen changes.
    static func debugSnapshot(proposal: ScheduleProposals.Proposal, dark: Bool) -> Data? {
        let editor = ScheduleEditorController(proposal: proposal)
        return editor.window?.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
    }

    /// Tests (#1045): the name, and whether the problems are shown.
    var debugState: [String: JSONValue] {
        ["name": .string(nameField.stringValue), "problemsShown": .bool(!problemsLabel.isHidden),
         "problems": .string(problemsLabel.stringValue), "resizable": .bool(window?.styleMask.contains(.resizable) == true)]
    }

    /// Tests (#1045): types `text` into the name field as an edit does.
    func debugTypeName(_ text: String) {
        nameField.stringValue = text
        update()
    }

    static func debugSnapshot(of schedule: Schedule?, dark: Bool = false) -> Data? {
        let editor = ScheduleEditorController(schedule: schedule)
        return editor.window?.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
    }
    #endif

    func begin(on parent: NSWindow) {
        guard let window else { return }
        parent.beginSheet(window)
        window.makeFirstResponder(nameField)
    }

    // MARK: - Layout

    private func buildContent() {
        triggerPopup.addItems(withTitles: [String(localized: "Once"), String(localized: "Weekly"),
                                           String(localized: "When an account’s limit resets"),
                                           String(localized: "When Codex’s limit resets"),
                                           String(localized: "Repeatedly", comment: "schedule editor trigger: every N minutes")])
        datePicker.datePickerElements = [.yearMonthDay, .hourMinute]
        datePicker.datePickerStyle = .textFieldAndStepper
        datePicker.dateValue = Date().addingTimeInterval(3600)
        let symbols = DateFormatter().shortWeekdaySymbols ?? []
        let days = NSStackView()
        days.spacing = 4
        for day in Weekday.allCases {
            let box = NSButton(checkboxWithTitle: symbols[safe: day.calendarWeekday - 1] ?? day.rawValue, target: self,
                               action: #selector(changed))
            dayBoxes.append((day, box))
            days.addArrangedSubview(box)
        }
        timesField.placeholderString = "09:00, 13:30"
        zoneBox.addItems(withObjectValues: TimeZone.knownTimeZoneIdentifiers.sorted())
        zoneBox.placeholderString = String(localized: "This Mac’s time zone")
        zoneBox.completes = true
        delayField.placeholderString = "1"
        repeatBox.target = self
        repeatBox.action = #selector(changed)
        let delayRow = NSStackView(views: [delayField, NSTextField(labelWithString: String(localized: "minutes after the reset")),
                                           repeatBox])
        delayRow.spacing = 6
        intervalField.placeholderString = "30"
        let intervalRow = NSStackView(views: [intervalField, NSTextField(labelWithString: String(localized: "minutes (5 to 10080)", comment: "schedule editor: interval unit"))])
        intervalRow.spacing = 6
        untilBox.target = self
        untilBox.action = #selector(changed)
        untilPicker.datePickerElements = [.yearMonthDay]
        untilPicker.calendar = Self.pickerCalendar
        untilPicker.timeZone = .current
        untilPicker.datePickerStyle = .textFieldAndStepper
        untilPicker.dateValue = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        untilPicker.target = self
        untilPicker.action = #selector(changed)
        let untilStack = NSStackView(views: [untilBox, untilPicker])
        untilStack.spacing = 6

        actionPopup.addItems(withTitles: [String(localized: "Start a workspace"), String(localized: "Continue an agent session"),
                                          String(localized: "Type into a pane")])
        targetTitleField.placeholderString = String(localized: "Workspace title")
        let targetRow = NSStackView(views: [targetPopup, targetTitleField])
        targetRow.spacing = 6
        sendToPopup.addItems(withTitles: [String(localized: "Agent prompt (Claude Code or Codex, when idle)"),
                                          String(localized: "Shell command (at an empty prompt)")])
        warnBox.target = self
        warnBox.action = #selector(changed)
        folderField.placeholderString = "~/src/app"
        let choose = NSButton(title: String(localized: "Choose…"), target: self, action: #selector(chooseFolder))
        choose.bezelStyle = .rounded
        let folderRow = NSStackView(views: [folderField, choose])
        folderRow.spacing = 6
        titleField.placeholderString = String(localized: "The schedule’s name")
        groupBox.placeholderString = String(localized: "None", comment: "schedule editor: no sidebar group (#543)")
        groupBox.addItems(withObjectValues: AppController.shared.workspaceGroups.map(\.name))
        groupBox.completes = true
        groupBox.delegate = self
        commandField.placeholderString = "claude"
        promptView.isRichText = false
        promptView.font = .systemFont(ofSize: NSFont.systemFontSize)
        promptView.isAutomaticQuoteSubstitutionEnabled = false
        promptView.isAutomaticDashSubstitutionEnabled = false
        promptView.delegate = self
        let promptScroll = NSScrollView()
        promptScroll.documentView = promptView
        promptScroll.hasVerticalScroller = true
        promptScroll.borderType = .bezelBorder
        promptView.autoresizingMask = [.width, .height]
        promptView.minSize = NSSize(width: 0, height: 60)
        promptView.isVerticallyResizable = true
        // At least 4 lines; grows with the sheet (#1045).
        promptScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        let promptHeight = promptScroll.heightAnchor.constraint(equalToConstant: 64)
        promptHeight.priority = .init(1)  // below every control's hugging: the extra height goes here
        promptHeight.isActive = true
        promptScroll.setContentHuggingPriority(.init(1), for: .vertical)
        continuePromptField.placeholderString = ContinueSession.defaultPrompt

        latePopup.addItems(withTitles: [String(localized: "Skip the run"), String(localized: "Run if at most this late:"),
                                        String(localized: "Run when the Mac is back, until the next time",
                                               comment: "schedule editor: late policy untilNextRun")])
        let lateRow = NSStackView(views: [latePopup, lateField, NSTextField(labelWithString: String(localized: "minutes"))])
        lateRow.spacing = 6
        notifyPopup.addItems(withTitles: [String(localized: "When a run fails, is skipped or missed"), String(localized: "Always"),
                                          String(localized: "Never")])

        for popup in [triggerPopup, limitAccountPopup, actionPopup, startAccountPopup, sessionPopup, targetPopup, sendToPopup,
                      latePopup, notifyPopup] {
            popup.target = self
            popup.action = #selector(changed)
        }
        datePicker.target = self
        datePicker.action = #selector(changed)
        for field in [nameField, timesField, delayField, folderField, titleField, commandField, continuePromptField, lateField,
                      targetTitleField, sendTextField, intervalField] {
            field.delegate = self
        }
        zoneBox.target = self
        zoneBox.action = #selector(changed)
        zoneBox.delegate = self
        for field in [delayField, lateField, intervalField] { field.widthAnchor.constraint(equalToConstant: 60).isActive = true }
        for field in [nameField, timesField, folderField, titleField, groupBox, commandField, continuePromptField, sendTextField] {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        }
        targetTitleField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        zoneBox.widthAnchor.constraint(equalToConstant: 220).isActive = true

        // The grid's rows by section; the trigger and action sections are shown or hidden as a whole (`update`).
        let nameSection = [[Self.label(String(localized: "Name:")), nameField]]
        let triggerSection = [[Self.label(String(localized: "When:")), triggerPopup]]
        let onceSection = [[Self.label(String(localized: "Date and time:")), datePicker]]
        let weeklySection = [
            [Self.label(String(localized: "Days:")), days],
            [Self.label(String(localized: "Times:")), timesField],
            [Self.label(String(localized: "Time zone:")), zoneBox],
        ]
        let limitSection = [
            [Self.label(String(localized: "Account:")), limitAccountPopup],
            [Self.label(String(localized: "Delay:")), delayRow],
        ]
        let intervalSection = [[Self.label(String(localized: "Every:", comment: "schedule editor: interval")), intervalRow]]
        let untilSection = [[Self.label(String(localized: "Ends:", comment: "schedule editor: end date row (#753)")), untilStack]]
        let actionSection = [[Self.label(String(localized: "Action:")), actionPopup]]
        let startSection = [
            [Self.label(String(localized: "Folder:")), folderRow],
            [Self.label(String(localized: "Account:")), startAccountPopup],
            [Self.label(String(localized: "Title:")), titleField],
            [Self.label(String(localized: "Group:", comment: "schedule editor: the sidebar group of the started workspace (#543)")), groupBox],
            [Self.label(String(localized: "Command:")), commandField],
            [Self.label(String(localized: "First prompt:")), promptScroll],
        ]
        let resumeSection = [
            [Self.label(String(localized: "Session:")), sessionPopup],
            [Self.label(String(localized: "Prompt:")), continuePromptField],
        ]
        let sendSection = [
            [Self.label(String(localized: "Pane:")), targetRow],
            [Self.label(String(localized: "Type as:")), sendToPopup],
            [Self.label(String(localized: "Text:")), sendTextField],
        ]
        let lateSection = [
            [Self.label(String(localized: "If late:")), lateRow],
            [Self.label(String(localized: "Notify:")), notifyPopup],
            [NSView(), warnBox],
        ]
        var views: [[NSView]] = []
        /// Adds a section's rows; returns their indices in the grid.
        func add(_ section: [[NSView]]) -> Range<Int> {
            defer { views += section }
            return views.count..<views.count + section.count
        }
        _ = add(nameSection)
        let triggerIndex = add(triggerSection).lowerBound
        let onceIndices = add(onceSection), weeklyIndices = add(weeklySection), limitIndices = add(limitSection)
        let intervalIndices = add(intervalSection)
        let untilIndex = add(untilSection).lowerBound
        let actionIndex = add(actionSection).lowerBound
        let startIndices = add(startSection), resumeIndices = add(resumeSection), sendIndices = add(sendSection)
        let lateIndex = add(lateSection).lowerBound
        let grid = NSGridView(views: views)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        onceRows = onceIndices.map(grid.row(at:))
        weeklyRows = weeklyIndices.map(grid.row(at:))
        limitRows = limitIndices.map(grid.row(at:))
        intervalRows = intervalIndices.map(grid.row(at:))
        untilRow = grid.row(at: untilIndex)
        limitAccountRow = grid.row(at: limitIndices.lowerBound)
        sendRows = sendIndices.map(grid.row(at:))
        startRows = startIndices.map(grid.row(at:))
        continueRows = resumeIndices.map(grid.row(at:))
        grid.row(at: triggerIndex).topPadding = 6
        grid.row(at: actionIndex).topPadding = 10
        grid.row(at: lateIndex).topPadding = 10

        let commandNote = Self.note(String(localized: """
            The command is typed at the new workspace’s shell prompt. The first prompt needs a command that starts \
            Claude Code; it is pasted once Claude Code is idle.
            """))
        let sendNote = Self.note(String(localized: """
            The pane keeps a tag, so the schedule finds it after cmds restarts. A shell command is typed only at an \
            empty prompt, a prompt only into an idle agent that asks nothing; otherwise the run is skipped.
            """))
        self.sendNote = sendNote
        problemsLabel.textColor = .systemRed
        problemsLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(save)
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [NSView(), cancel, saveButton])
        buttons.spacing = 8

        proposalNote.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        proposalNote.textColor = .systemOrange
        proposalNote.isHidden = true
        proposalDetails.isEditable = false
        proposalDetails.isRichText = false
        proposalDetails.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        proposalDetails.textColor = .labelColor
        proposalDetails.autoresizingMask = [.width]
        proposalDetails.isVerticallyResizable = true
        proposalDetailsScroll.documentView = proposalDetails
        proposalDetailsScroll.hasVerticalScroller = true
        proposalDetailsScroll.borderType = .bezelBorder
        proposalDetailsScroll.heightAnchor.constraint(equalToConstant: 110).isActive = true
        proposalDetailsScroll.isHidden = true
        let stack = NSStackView(views: [proposalNote, proposalDetailsScroll, grid, commandNote, sendNote, problemsLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            problemsLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            proposalNote.widthAnchor.constraint(equalTo: stack.widthAnchor),
            proposalDetailsScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            commandNote.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sendNote.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        self.commandNote = commandNote
        window?.contentView = content
    }

    private var commandNote: NSTextField?
    private var sendNote: NSTextField?

    private static func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }

    private static func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }

    // MARK: - Loading

    private func load(_ schedule: Schedule?) {
        window?.title = schedule == nil ? String(localized: "New Schedule") : String(localized: "Edit Schedule")
        load(draft: schedule?.draft)
    }

    private func load(draft: ScheduleDraft?) {
        nameField.stringValue = draft?.name ?? ""
        limitAccountPopup.removeAllItems()
        for account in accounts { limitAccountPopup.addItem(withTitle: account.name) }
        startAccountPopup.removeAllItems()
        startAccountPopup.addItems(withTitles: [String(localized: "None (the shell’s own)"),
                                                String(localized: "Auto (the first without a limit)")])
        for account in accounts { startAccountPopup.addItem(withTitle: account.name) }
        fillSessions(including: draft.flatMap { if case .continueSession(let session) = $0.action { return session }; return nil })
        fillTargets(including: draft.flatMap { if case .sendText(let send) = $0.action { return send.target }; return nil })
        warnBox.state = draft?.warn ?? true ? .on : .off
        lateField.stringValue = ""
        loadTrigger(draft?.trigger)
        loadUntil(draft?.until, trigger: draft?.trigger)
        loadAction(draft?.action)
        switch draft?.late {
        case .skip?:
            latePopup.selectItem(at: 0)
        case .runIfWithin(let seconds)?:
            latePopup.selectItem(at: 1)
            lateField.stringValue = ScheduleLatePolicy.minutesText(seconds)
        case .untilNextRun?:
            latePopup.selectItem(at: 2)
        case nil:
            latePopup.selectItem(at: 1)
        }
        notifyPopup.selectItem(at: ScheduleNotify.allCases.firstIndex(of: draft?.notify ?? .failures) ?? 0)
        if continuePromptField.stringValue.isEmpty { continuePromptField.stringValue = ContinueSession.defaultPrompt }
    }

    private func loadTrigger(_ trigger: ScheduleTrigger?) {
        delayField.stringValue = "1"
        switch trigger {
        case .once(let at)?:
            triggerPopup.selectItem(at: TriggerKind.once.rawValue)
            datePicker.dateValue = at
        case .weekly(let rule)?:
            triggerPopup.selectItem(at: TriggerKind.weekly.rawValue)
            for (day, box) in dayBoxes { box.state = rule.weekdays.contains(day) ? .on : .off }
            timesField.stringValue = rule.times.map(\.text).joined(separator: ", ")
            zoneBox.stringValue = rule.timeZone ?? ""
        case .limitReset(let account, let delay, let repeats)?:
            triggerPopup.selectItem(at: TriggerKind.limit.rawValue)
            if limitAccountPopup.item(withTitle: account) == nil { limitAccountPopup.addItem(withTitle: account) }
            limitAccountPopup.selectItem(withTitle: account)
            delayField.stringValue = ScheduleLatePolicy.minutesText(delay)
            repeatBox.state = repeats ? .on : .off
        case .codexLimitReset(let delay, let repeats)?:
            triggerPopup.selectItem(at: TriggerKind.codexLimit.rawValue)
            delayField.stringValue = ScheduleLatePolicy.minutesText(delay)
            repeatBox.state = repeats ? .on : .off
        case .interval(let every, _)?:
            triggerPopup.selectItem(at: TriggerKind.interval.rawValue)
            intervalField.stringValue = ScheduleLatePolicy.minutesText(every)
        case nil:
            triggerPopup.selectItem(at: TriggerKind.once.rawValue)
            for (day, box) in dayBoxes { box.state = Weekday.workdays.contains(day) ? .on : .off }
            timesField.stringValue = "09:00"
        }
    }

    /// The end date as its last day, counted in the rule's zone and shown as that day in the picker (the Mac's zone).
    private func loadUntil(_ until: Date?, trigger: ScheduleTrigger?) {
        loadedUntil = nil
        guard let until, let trigger, !trigger.isOneShot else {
            untilBox.state = .off
            return
        }
        untilBox.state = .on
        let zone = ScheduleCalendar.zone(of: trigger)
        let day = ScheduleCalendar.lastDay(until: until, timeZone: zone)
        loadedUntil = (until, day, zone)
        // Noon of that day here: the picker shows the same day whatever the hour.
        if let start = ScheduleCalendar.until(lastDay: day, timeZone: .current) {
            untilPicker.dateValue = start.addingTimeInterval(-12 * 3600)
        }
    }

    /// The end for the picker's day in `trigger`'s zone; nil when the box is off or the trigger fires once.
    private func enteredUntil(for trigger: ScheduleTrigger) -> Date? {
        guard untilBox.state == .on, !trigger.isOneShot else { return nil }
        let parts = Self.pickerCalendar.dateComponents([.year, .month, .day], from: untilPicker.dateValue)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let zone = ScheduleCalendar.zone(of: trigger)
        if let loaded = loadedUntil, loaded.day == day, loaded.zone == zone { return loaded.until }
        return ScheduleCalendar.until(lastDay: day, timeZone: zone)
    }

    private func loadAction(_ action: ScheduleAction?) {
        switch action {
        case .startWorkspace(let start)?:
            actionPopup.selectItem(at: ActionKind.start.rawValue)
            folderField.stringValue = start.cwd
            titleField.stringValue = start.title ?? ""
            groupBox.stringValue = start.group ?? ""
            commandField.stringValue = start.command ?? ""
            promptView.string = start.prompt ?? ""
            switch start.account {
            case nil: startAccountPopup.selectItem(at: 0)
            case let name? where name.lowercased() == ClaudeAccounts.automatic: startAccountPopup.selectItem(at: 1)
            case let name?:
                if startAccountPopup.item(withTitle: name) == nil { startAccountPopup.addItem(withTitle: name) }
                startAccountPopup.selectItem(withTitle: name)
            }
        case .continueSession(let session)?:
            actionPopup.selectItem(at: ActionKind.resume.rawValue)
            continuePromptField.stringValue = session.prompt
        case .sendText(let send)?:
            actionPopup.selectItem(at: ActionKind.send.rawValue)
            sendToPopup.selectItem(at: send.to == .agent ? 0 : 1)
            sendTextField.stringValue = send.text
        case nil:
            actionPopup.selectItem(at: ActionKind.start.rawValue)
            continuePromptField.stringValue = ContinueSession.defaultPrompt
        }
    }

    /// The Claude Code and Codex sessions cmds remembers (local panes), plus the one being edited.
    private func fillSessions(including current: ContinueSession?) {
        sessionPopup.removeAllItems()
        sessions = []
        let list = (try? AppController.shared.agentSessionList(paneID: nil))?.sessions ?? []
        // One item per session and pane: with the same session in two panes, the chosen pane is the run's target.
        for entry in list where [.claude, .codex].contains(entry.session.agent) && entry.session.host == nil {
            guard !sessions.contains(where: { $0.sessionID == entry.session.sessionID && $0.pane == entry.pane }) else { continue }
            sessions.append(ContinueSession(agent: entry.session.agent, sessionID: entry.session.sessionID,
                                            cwd: entry.session.cwd, pane: entry.pane))
            sessionPopup.addItem(withTitle: "\(AppController.localizedSummary(entry.session)) — \(entry.pane)")
        }
        if let current, !sessions.contains(where: { $0.sessionID == current.sessionID }) {
            sessions.insert(current, at: 0)
            sessionPopup.insertItem(withTitle: String(localized: "Session \(String(current.sessionID.prefix(8)))"), at: 0)
        }
        if sessions.isEmpty {
            sessionPopup.addItem(withTitle: String(localized: "No agent session is known"))
            sessionPopup.isEnabled = false
        } else {
            sessionPopup.isEnabled = true
            // The edited schedule's pane is stored by its tag; the items name panes by id.
            let controller = AppController.shared
            let index = current.flatMap { session in
                sessions.firstIndex { item in
                    item.sessionID == session.sessionID && session.paneTag != nil
                        && item.pane.flatMap(controller.pane(id:))?.scheduleTag == session.paneTag
                } ?? sessions.firstIndex { $0.sessionID == session.sessionID }
            } ?? 0
            sessionPopup.selectItem(at: index)
        }
    }

    /// The local terminal panes (`Workspace — pane`), the edited target if no pane has it now, and "Workspace titled".
    private func fillTargets(including current: PaneTarget?) {
        targetPopup.removeAllItems()
        targets = []
        let controller = AppController.shared
        var selected: Int?
        for workspace in controller.workspaces {
            for pane in workspace.orderedPanes where AppController.isScheduleTarget(pane) {
                if case .tag(let tag) = current, pane.scheduleTag == tag { selected = targets.count }
                if case .pane(let id) = current, pane.id == id { selected = targets.count }
                targets.append(pane.scheduleTag.map(PaneTarget.tag) ?? .pane(pane.id))
                let paneTitle = pane.title.isEmpty ? ((pane.workingDirectory ?? "") as NSString).lastPathComponent : pane.title
                // The group first (#543): the popup lists them in sidebar order, so a group's panes read together.
                let place = workspace.group.map { "\($0) › \(workspace.displayTitle)" } ?? workspace.displayTitle
                targetPopup.addItem(withTitle: "\(place) — \(paneTitle) (\(pane.id))")
            }
        }
        if case .tag = current, selected == nil {
            selected = targets.count
            targets.append(current)
            targetPopup.addItem(withTitle: String(localized: "A closed pane"))
        }
        targets.append(nil)
        targetPopup.addItem(withTitle: String(localized: "The only pane of the workspace titled:"))
        if case .workspace(let title) = current {
            selected = targets.count - 1
            targetTitleField.stringValue = title
        }
        targetPopup.selectItem(at: selected ?? 0)
    }

    // MARK: - Draft and validation

    private var triggerKind: TriggerKind { TriggerKind(rawValue: triggerPopup.indexOfSelectedItem) ?? .once }
    private var actionKind: ActionKind { ActionKind(rawValue: actionPopup.indexOfSelectedItem) ?? .start }

    /// The schedule as entered, and problems found while reading the fields (unparsable times or numbers).
    private func draft() -> (ScheduleDraft?, [ScheduleProblem]) {
        var problems: [ScheduleProblem] = []
        guard let trigger = enteredTrigger(&problems), let action = enteredAction(&problems) else { return (nil, problems) }
        let late: ScheduleLatePolicy
        if latePopup.indexOfSelectedItem == 0 {
            late = .skip
        } else if latePopup.indexOfSelectedItem == 2 {
            late = .untilNextRun
        } else if let parsed = ScheduleLatePolicy.fromMinutes(lateField.stringValue, trigger: trigger) {
            late = parsed
        } else {
            problems.append(.lateNotANumber)
            late = .defaultPolicy(for: trigger)
        }
        let notify = ScheduleNotify.allCases[safe: notifyPopup.indexOfSelectedItem] ?? .failures
        let draft = ScheduleDraft(name: nameField.stringValue.trimmingCharacters(in: .whitespaces),
                                  enabled: original?.enabled ?? true, trigger: trigger, action: action, late: late, notify: notify,
                                  warn: warnBox.state == .on,
                                  // The end date (#753): none for a trigger that fires once.
                                  until: enteredUntil(for: trigger))
        // An agent's proposal (#551): what the editor does not show is kept as proposed (on or off, the session's
        // account).
        if let proposal {
            var kept = draft
            kept.enabled = proposal.draft.enabled
            if case .continueSession(var session) = kept.action, case .continueSession(let proposed) = proposal.draft.action,
               session.sessionID == proposed.sessionID, session.account == nil {
                session.account = proposed.account
                kept.action = .continueSession(session)
            }
            return (kept, problems)
        }
        return (draft, problems)
    }

    /// The trigger as entered; nil (with a problem) when it cannot be made.
    private func enteredTrigger(_ problems: inout [ScheduleProblem]) -> ScheduleTrigger? {
        switch triggerKind {
        case .once:
            return .once(at: datePicker.dateValue)
        case .weekly:
            let parts = timesField.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let times = parts.compactMap(TimeOfDay.init)
            if times.count != parts.count { problems.append(.timesCount) }
            let zone = zoneBox.stringValue.trimmingCharacters(in: .whitespaces)
            return .weekly(WeeklyRule(weekdays: Set(dayBoxes.filter { $0.1.state == .on }.map(\.0)), times: times,
                                      timeZone: zone.isEmpty ? nil : zone))
        case .limit, .codexLimit:
            let minutes = Double(delayField.stringValue.trimmingCharacters(in: .whitespaces)) ?? -1
            if minutes < 0 { problems.append(.delayOutOfRange) }
            let repeats = repeatBox.state == .on
            if triggerKind == .codexLimit { return .codexLimitReset(delay: max(0, minutes) * 60, repeats: repeats) }
            guard let account = limitAccountPopup.titleOfSelectedItem else {
                problems.append(.noAccounts)
                return nil
            }
            return .limitReset(account: account, delay: max(0, minutes) * 60, repeats: repeats)
        case .interval:
            guard let minutes = Double(intervalField.stringValue.trimmingCharacters(in: .whitespaces)), minutes.isFinite else {
                problems.append(.intervalOutOfRange)
                return nil
            }
            let every = minutes * 60
            // The same interval keeps its times; a new one counts from midnight (or now).
            if case .interval(let old, let from)? = original?.trigger, old == every { return .interval(every: every, from: from) }
            return .interval(every: every, from: ScheduleCalendar.intervalStart(every: every, now: Date()))
        }
    }

    /// The action as entered; nil (with a problem) when it cannot be made.
    private func enteredAction(_ problems: inout [ScheduleProblem]) -> ScheduleAction? {
        switch actionKind {
        case .start:
            let account: String?
            switch startAccountPopup.indexOfSelectedItem {
            case 0, -1: account = nil
            case 1: account = ClaudeAccounts.automatic
            default: account = startAccountPopup.titleOfSelectedItem
            }
            return .startWorkspace(StartWorkspace(cwd: folderField.stringValue.trimmingCharacters(in: .whitespaces),
                                                  title: Self.nonEmpty(titleField.stringValue), account: account,
                                                  command: Self.nonEmpty(commandField.stringValue),
                                                  prompt: Self.nonEmpty(promptView.string),
                                                  group: Self.nonEmpty(groupBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))))
        case .resume:
            guard sessionPopup.isEnabled, var session = sessions[safe: sessionPopup.indexOfSelectedItem] else {
                problems.append(.sessionIDInvalid)
                return nil
            }
            session.prompt = continuePromptField.stringValue
            return .continueSession(session)
        case .send:
            let index = targetPopup.indexOfSelectedItem
            guard index >= 0, index < targets.count else {
                problems.append(.targetInvalid)
                return nil
            }
            let target = targets[index] ?? .workspace(title: targetTitleField.stringValue.trimmingCharacters(in: .whitespaces))
            return .sendText(SendText(target: target, text: sendTextField.stringValue,
                                      to: sendToPopup.indexOfSelectedItem == 1 ? .shell : .agent))
        }
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : text
    }

    /// Shows the rows of the chosen trigger and action, and lists the problems.
    private func update() {
        onceRows.forEach { $0.isHidden = triggerKind != .once }
        weeklyRows.forEach { $0.isHidden = triggerKind != .weekly }
        limitRows.forEach { $0.isHidden = triggerKind != .limit && triggerKind != .codexLimit }
        intervalRows.forEach { $0.isHidden = triggerKind != .interval }
        // One-shot triggers (once, a limit reset without "Every time") have no end date.
        let repeating = switch triggerKind {
        case .once: false
        case .weekly, .interval: true
        case .limit, .codexLimit: repeatBox.state == .on
        }
        untilRow?.isHidden = !repeating
        untilPicker.isEnabled = untilBox.state == .on
        limitAccountRow?.isHidden = triggerKind != .limit
        startRows.forEach { $0.isHidden = actionKind != .start }
        continueRows.forEach { $0.isHidden = actionKind != .resume }
        sendRows.forEach { $0.isHidden = actionKind != .send }
        commandNote?.isHidden = actionKind != .start
        sendNote?.isHidden = actionKind != .send
        targetTitleField.isHidden = targets[safe: targetPopup.indexOfSelectedItem] != .some(nil)
        promptView.isEditable = !commandField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        promptView.textColor = promptView.isEditable ? .labelColor : .disabledControlTextColor
        lateField.isEnabled = latePopup.indexOfSelectedItem == 1
        let (draft, parseProblems) = draft()
        // An interval under an hour gets no notice (ScheduleNotice): the box would promise one.
        if case .interval(let every, _)? = draft?.trigger {
            warnBox.isEnabled = every >= ScheduleNotice.minIntervalWithNotice
        } else {
            warnBox.isEnabled = true
        }
        if lateField.isEnabled, lateField.stringValue.isEmpty, let draft,
           case .runIfWithin(let seconds) = ScheduleLatePolicy.defaultPolicy(for: draft.trigger) {
            lateField.placeholderString = ScheduleLatePolicy.minutesText(seconds)
        }
        var problems = parseProblems
        if let draft {
            // The runner's rule, so what is shown here is what Save checks.
            let full = ScheduleValidation.needsFullCheck(old: original?.draft, new: draft)
            problems += runner.problems(draft, excluding: original?.id, full: full)
        }
        // A new schedule (or an agent's proposal) with only the limit of schedules on against it is saved off: it
        // does not count then, and is turned on once another is off (#782).
        savesOff = original == nil && draft?.enabled == true && !problems.isEmpty && problems.allSatisfy { $0 == .tooManySchedules }
        var seen: [String] = []
        let texts = savesOff ? [ScheduleText.savedOffAtLimit] : problems.map(ScheduleText.problem)
        for text in texts where !seen.contains(text) { seen.append(text) }
        problemsLabel.stringValue = seen.joined(separator: "\n")
        // A new, empty schedule: what is missing is said once something has been entered (#1045), not in red at once.
        if updates > 0 { touched = true }
        updates += 1
        problemsLabel.isHidden = seen.isEmpty || !(touched || original != nil || proposal != nil || savesOff)
        saveButton.title = savesOff
            ? String(localized: "Save Off", comment: "schedule editor: Save when the schedule is saved turned off (#782)")
            : String(localized: "Save")
        saveButton.isEnabled = (seen.isEmpty || savesOff) && !runner.readOnly
    }

    // MARK: - Actions

    @objc private func changed() { update() }
    func controlTextDidChange(_ obj: Notification) { update() }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.update() }
    }
    func textDidChange(_ notification: Notification) { update() }

    @objc private func chooseFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: (folderField.stringValue.isEmpty ? NSHomeDirectory()
                                                   : (folderField.stringValue as NSString).expandingTildeInPath))
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            let home = NSHomeDirectory()
            self.folderField.stringValue = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
            self.update()
        }
    }

    @objc private func save() {
        update()
        guard saveButton.isEnabled, case (var draft?, _) = draft() else { return }
        if savesOff { draft.enabled = false }
        do {
            if let original {
                try runner.update(id: original.id) { $0 = draft }
            } else if let proposal {
                try ScheduleProposals.shared.accept(proposal, draft: draft, runner: runner)
            } else {
                try runner.add(draft, origin: .app)
            }
            close()
        } catch {
            problemsLabel.stringValue = ScheduleText.error(error)
            problemsLabel.isHidden = false
        }
    }

    @objc private func cancel() {
        if let proposal { ScheduleProposals.shared.finish(proposal.id) }
        close()
    }

    override func close() {
        guard let window else { return }
        window.sheetParent?.endSheet(window)
        window.orderOut(nil)
        onClose?()
        onClose = nil
    }
}
