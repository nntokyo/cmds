import AppKit
import CmdsCore
import LocalAuthentication

/// The tabs of Settings.
enum SettingsTab: String {
    case general, browser, sidebar, agents, skills, menuBar, assistant, updates
}

/// cmds › Settings… (⌘,): terminal font and size, preview zoom, the names folder trees hide and the memory warning
/// (General); the browser panes' zoom, tabs, sign-ins per workspace and bookmarks bar (Browser); sidebar text size and
/// rows; subagent cards, Claude accounts and schedules (their own windows); the skills agents get (Skills); the menu bar item; the assistant; automatic
/// updates. Every control applies immediately (`AppSettings`, `Updater`); there is no OK button. Every tab scrolls when
/// its rows are taller than the screen allows.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private let settings = AppSettings.shared
    private let fontPopup = NSPopUpButton()
    private let customSizeCheckbox = NSButton(checkboxWithTitle: String(localized: "Custom size:"), target: nil, action: nil)
    private let sizeField = NSTextField()
    private let sizeStepper = NSStepper()
    private let sizeUnit = NSTextField(labelWithString: String(localized: "pt", comment: "font size unit (points)"))
    private let sidebarControl = NSSegmentedControl()
    private let appearanceControl = NSSegmentedControl()
    private let browserZoomPopup = NSPopUpButton()
    private let previewZoomPopup = NSPopUpButton()
    private let editorPopup = NSPopUpButton()
    private let subagentsPopup = NSPopUpButton()
    /// Settings › Agents › Orchestration: the context threshold (#865).
    private let contextPopup = NSPopUpButton()
    private let autoCompactCheckbox = NSButton(checkboxWithTitle: String(localized: "Compact automatically", comment: "Settings › Agents › Orchestration (#865)"), target: nil, action: nil)
    /// Settings › Agents: browser_snapshot's pictures as captured (#1434).
    private let fullSnapshotsCheckbox = NSButton(checkboxWithTitle: String(localized: "Full-resolution screenshots for agents", comment: "Settings › Agents (#1434)"), target: nil, action: nil)
    private let teamAnswerCheckbox = NSButton(checkboxWithTitle: String(localized: "Let a managing agent answer agents’ questions", comment: "Settings › Agents › Orchestration (#838)"), target: nil, action: nil)
    /// Settings › Agents: checkpoints at each Claude Code prompt (#1096).
    private let checkpointsCheckbox = NSButton(checkboxWithTitle: String(localized: "Checkpoint the project at each prompt", comment: "Settings › Agents (#1096)"), target: nil, action: nil)
    private let operationsCheckbox = NSButton(checkboxWithTitle: String(localized: "Operations mode", comment: "Settings › Agents › Orchestration (#1488)"), target: nil, action: nil)
    private let recoveryCheckbox = NSButton(checkboxWithTitle: String(localized: "Carry on after API and network errors", comment: "Settings › Agents › Orchestration (#904)"), target: nil, action: nil)
    private let menuBarCheckbox = NSButton(checkboxWithTitle: String(localized: "Show in menu bar"), target: nil, action: nil)
    private let inspectableCheckbox = NSButton(checkboxWithTitle: String(localized: "Allow Safari's Web Inspector"), target: nil, action: nil)
    private let mcpCheckbox = NSButton(checkboxWithTitle: String(localized: "Register cmds’ MCP server with your agents", comment: "Settings › Agents"), target: nil, action: nil)
    private let treeExcludedField = NSTextField()
    /// Settings › Agents: the Ollama server the dashboard reads (#1121).
    private let localModelServerField = NSTextField()
    private let offerPasswordsCheckbox = NSButton(checkboxWithTitle: String(localized: "Offer to save passwords", comment: "Settings › Browser › Passwords"), target: nil, action: nil)
    private let passwordAuthCheckbox = NSButton(checkboxWithTitle: String(localized: "Ask for Touch ID or your password before filling", comment: "Settings › Browser › Passwords"), target: nil, action: nil)
    private let savedPasswordsButton = NSButton(title: String(localized: "Saved Passwords…"), target: nil, action: nil)
    private let standingSignInsButton = NSButton(title: String(localized: "Password Confirmations Without Asking…", comment: "Settings › Browser › Passwords (#1342)"), target: nil, action: nil)
    private let loginProfilesButton = NSButton(title: String(localized: "Login Profiles…", comment: "Settings › Browser › Sign-ins: opens the profile manager"), target: nil, action: nil)
    private let confirmCloseCheckbox = NSButton(checkboxWithTitle: String(localized: "Ask before closing panes that are still running something", comment: "Settings › General › Terminal (#919)"), target: nil, action: nil)
    private let deviceEnergySaverCheckbox = NSButton(checkboxWithTitle: String(localized: "Energy saver for simulators and emulators", comment: "Settings › General › Devices (#1097)"), target: nil, action: nil)
    private let limitWarningCheckbox = NSButton(checkboxWithTitle: String(localized: "Warn before an account reaches its limit", comment: "Settings › Agents (#1434)"), target: nil, action: nil)
    private let memoryWarningCheckbox = NSButton(checkboxWithTitle: String(localized: "Warn when memory is short"), target: nil, action: nil)
    private let browserTabsCheckbox = NSButton(checkboxWithTitle: String(localized: "Open new pages in tabs", comment: "Settings › Browser"), target: nil, action: nil)
    private let workspaceProfilesCheckbox = NSButton(checkboxWithTitle: String(localized: "Separate sign-ins per workspace", comment: "Settings › Browser: each workspace's own login profile"), target: nil, action: nil)
    private let chromeBookmarksCheckbox = NSButton(checkboxWithTitle: String(localized: "Show a bookmarks bar", comment: "Settings › Browser"), target: nil, action: nil)
    private let bookmarkSourcePopup = NSPopUpButton()
    private let chromeProfilePopup = NSPopUpButton()
    private let suspendTabsPopup = NSPopUpButton()
    private let keepSignInsPopup = NSPopUpButton()
    private let longCommandPopup = NSPopUpButton()
    /// Why Chrome's bookmarks cannot be shown (empty when they can), and the button to Privacy & Security.
    private let chromeProblemNote = SettingsWindowController.note("")
    private let chromeAccessButton = NSButton(title: String(localized: "Open Privacy Settings…", comment: "Settings › Browser › Bookmarks without access"), target: nil, action: nil)
    private var chromeObserver: NSObjectProtocol?
    /// Shown only while macOS does not show cmds's notifications (#919).
    private let notificationsOffNote = SettingsWindowController.note(String(localized: "Notifications from cmds are turned off in System Settings, so finished commands, agents' messages, schedules and memory warnings show no banner on this Mac: only in the cmds window (and on a connected iPhone).", comment: "Settings › General › Terminal (#919)"))
    private let notificationsButton = NSButton(title: String(localized: "Open Notification Settings…", comment: "Settings › General › Terminal (#919)"), target: nil, action: nil)
    private var notificationsObserver: NSObjectProtocol?
    /// Settings › Sidebar: what the rows and the footer show (#107).
    private let shortRowsCheckbox = NSButton(checkboxWithTitle: String(localized: "Short rows", comment: "Settings › Sidebar (#1365)"), target: nil, action: nil)
    private let sidebarItemCheckboxes = SettingsWindowController.checkboxes(for: SidebarItem.self)
    /// Settings › Menu Bar: one checkbox per part of the item (#105).
    private let menuBarOptionCheckboxes = SettingsWindowController.checkboxes(for: MenuBarOption.self)
    private let checkUpdatesCheckbox = NSButton(checkboxWithTitle: String(localized: "Check for updates automatically"), target: nil, action: nil)
    private let installUpdatesCheckbox = NSButton(checkboxWithTitle: String(localized: "Download and install updates automatically"), target: nil, action: nil)
    private let updatesNote = SettingsWindowController.note("")
    private let accountsButton = NSButton(title: String(localized: "Manage…"), target: nil, action: nil)
    /// Settings › Agents › Antigravity limits (#290).
    private let agySetupButton = NSButton(title: String(localized: "Set Up…", comment: "Settings › Agents › Antigravity limits"), target: nil, action: nil)
    private let agyNote = SettingsWindowController.note("")
    /// Settings › Agents › Schedules (#498).
    private let teamTextCheckbox = NSButton(checkboxWithTitle: String(localized: "Show agents the panes’ last lines", comment: "Settings › Agents › Orchestration (#839): the team board's pane text for MCP team_status"), target: nil, action: nil)
    private let scheduleAwakeCheckbox = NSButton(checkboxWithTitle: String(localized: "Keep the Mac awake for scheduled runs", comment: "Settings › Agents › Schedules"), target: nil, action: nil)
    private let loginItemCheckbox = NSButton(checkboxWithTitle: String(localized: "Open cmds at login", comment: "Settings › Agents"), target: nil, action: nil)
    private let loginItemNote = SettingsWindowController.note("")
    private let wakeCheckbox = NSButton(checkboxWithTitle: String(localized: "Wake the Mac for scheduled runs", comment: "Settings › Agents › Schedules (#498)"), target: nil, action: nil)
    private let wakeNote = SettingsWindowController.note("")
    private let wakeSettingsButton = NSButton(title: String(localized: "Open Login Items & Extensions…", comment: "Settings › Agents › Wake the Mac for scheduled runs: opens System Settings"), target: nil, action: nil)
    private var wakeObserver: NSObjectProtocol?
    private let schedulesButton = NSButton(title: String(localized: "Open…"), target: nil, action: nil)
    private var observer: NSObjectProtocol?
    private var assistantObserver: NSObjectProtocol?
    private var tabController: NSTabViewController?
    /// Each tab's content size, set on the window when the tab is selected (`applySelectedSize`). Not the pages'
    /// `preferredContentSize`: NSTabViewController turns that into constraints on the selected page that hold the
    /// window's size, and AppKit then offers no resizable edges at all (0.62.0, #600).
    private var wantedSizes: [ObjectIdentifier: NSSize] = [:]
    /// True while `applySelectedSize` resizes the window: AppKit reports an animated resize as a live resize, which
    /// must not count as the person's chosen size (a tab switch would otherwise fix every tab at that tab's size).
    private var sizingFromCode = false
    private var skillCheckboxes: [NSButton] = []
    /// Settings › Assistant (#243), shown on macOS 26 and later.
    let assistantPane = AssistantSettingsPane()
    /// The scrolled tabs (their rows and the width they need), sized to the screen when the window opens (#264).
    private var scrollPages: [ScrollPage] = []
    /// A scrolled tab and its two sets of height constraints: `fit` (as tall as its rows up to `scrollHeight`, so a row
    /// that comes or goes resizes the window, #264) while the person has not resized Settings, `chosen` (at least
    /// `minimumScrollHeight`, the window's size wins) once they have (#597).
    private struct ScrollPage {
        let page: NSViewController
        let rows: NSView
        let width: CGFloat
        let limit: NSLayoutConstraint
        let fit: [NSLayoutConstraint]
        let chosen: [NSLayoutConstraint]
    }
    /// The window can be resized (#597): the content size the person chose, kept for every tab and across launches.
    private static let sizeKey = "SettingsWindowContentSize"
    /// A scrolled tab is at most this tall (the content, without the title bar and toolbar), so Settings fits a 13"
    /// display with room to spare (#264).
    private static let scrollHeight: CGFloat = 540
    /// On a small screen: the title bar and toolbar taken as at least this tall, this much room left below the
    /// window, and never less than `minimumScrollHeight` of rows (#264).
    private static let minimumChrome: CGFloat = 80
    private static let screenMargin: CGFloat = 40
    private static let minimumScrollHeight: CGFloat = 200

    private static let zoomLevels: [Double] = PageZoomSteps.steps

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.title = String(localized: "Settings")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.settings")
        // Resizable (#597), but like System Settings no full screen: a tab switch resizes the window.
        window.collectionBehavior.insert(.fullScreenNone)
        super.init(window: window)
        window.delegate = self
        buildContent()
        observer = NotificationCenter.default.addObserver(forName: AppSettings.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SettingsWindowController.shared.refresh() }
        }
        wakeObserver = NotificationCenter.default.addObserver(forName: WakeHelper.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SettingsWindowController.shared.refreshWake() }
        }
        // The assistant's problem row comes and goes while Settings is open (the microphone refused after turning
        // it on here).
        if #available(macOS 26.0, *) {
            assistantObserver = NotificationCenter.default.addObserver(forName: AssistantController.didChange, object: nil,
                                                                       queue: .main) { _ in
                MainActor.assumeIsolated {
                    SettingsWindowController.shared.assistantPane.refreshProblem()
                    SettingsWindowController.shared.rowsChanged()
                }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func showSettings(_ sender: Any?) {
        refresh()
        fitScrollHeight()
        if window?.isVisible != true { window?.center() }
        showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }

    // MARK: - Layout

    private func buildContent() {
        fontPopup.target = self
        fontPopup.action = #selector(fontChanged)
        fillFontPopup()

        customSizeCheckbox.target = self
        customSizeCheckbox.action = #selector(customSizeToggled)
        let formatter = NumberFormatter()
        formatter.minimum = NSNumber(value: AppSettings.fontSizeRange.lowerBound)
        formatter.maximum = NSNumber(value: AppSettings.fontSizeRange.upperBound)
        formatter.maximumFractionDigits = 1
        sizeField.formatter = formatter
        sizeField.alignment = .right
        sizeField.target = self
        sizeField.action = #selector(sizeFieldChanged)
        sizeField.widthAnchor.constraint(equalToConstant: 48).isActive = true
        sizeField.setAccessibilityLabel(String(localized: "Font size"))
        sizeStepper.minValue = AppSettings.fontSizeRange.lowerBound
        sizeStepper.maxValue = AppSettings.fontSizeRange.upperBound
        sizeStepper.increment = 1
        sizeStepper.valueWraps = false
        sizeStepper.target = self
        sizeStepper.action = #selector(stepperChanged)
        let sizeRow = NSStackView(views: [customSizeCheckbox, sizeField, sizeStepper, sizeUnit])
        sizeRow.spacing = 6

        appearanceControl.segmentCount = WindowAppearance.allCases.count
        for (index, appearance) in WindowAppearance.allCases.enumerated() {
            appearanceControl.setLabel(appearance.title, forSegment: index)
        }
        appearanceControl.trackingMode = .selectOne
        appearanceControl.target = self
        appearanceControl.action = #selector(appearanceChanged)
        appearanceControl.setAccessibilityLabel(String(localized: "Main window", comment: "Settings › General (#1106): its look, light or dark"))

        sidebarControl.segmentCount = SidebarTextSize.allCases.count
        for (index, size) in SidebarTextSize.allCases.enumerated() {
            sidebarControl.setLabel(size.title, forSegment: index)
        }
        sidebarControl.trackingMode = .selectOne
        sidebarControl.target = self
        sidebarControl.action = #selector(sidebarChanged)
        sidebarControl.setAccessibilityLabel(String(localized: "Sidebar text size"))

        for popup in [browserZoomPopup, previewZoomPopup] {
            for zoom in Self.zoomLevels {
                popup.addItem(withTitle: Self.percent(zoom))
                popup.lastItem?.representedObject = zoom
            }
            popup.target = self
        }
        browserZoomPopup.action = #selector(browserZoomChanged)
        previewZoomPopup.action = #selector(previewZoomChanged)
        editorPopup.target = self
        editorPopup.action = #selector(editorChanged)

        for display in SubagentDisplay.allCases {
            subagentsPopup.addItem(withTitle: display.title)
            subagentsPopup.lastItem?.representedObject = display.rawValue
        }
        subagentsPopup.target = self
        subagentsPopup.action = #selector(subagentsChanged)

        accountsButton.bezelStyle = .rounded
        accountsButton.target = self
        accountsButton.action = #selector(manageAccounts)
        agySetupButton.bezelStyle = .rounded
        agySetupButton.target = self
        agySetupButton.action = #selector(setUpAntigravity)
        schedulesButton.bezelStyle = .rounded
        schedulesButton.target = self
        schedulesButton.action = #selector(openSchedules)
        scheduleAwakeCheckbox.target = self
        scheduleAwakeCheckbox.action = #selector(scheduleAwakeToggled)
        loginItemCheckbox.target = self
        loginItemCheckbox.action = #selector(loginItemToggled)
        wakeCheckbox.target = self
        wakeCheckbox.action = #selector(wakeToggled)
        wakeSettingsButton.bezelStyle = .rounded
        wakeSettingsButton.target = self
        wakeSettingsButton.action = #selector(openWakeSettings)

        menuBarCheckbox.target = self
        menuBarCheckbox.action = #selector(menuBarToggled)
        inspectableCheckbox.target = self
        inspectableCheckbox.action = #selector(inspectableToggled)
        mcpCheckbox.target = self
        mcpCheckbox.action = #selector(mcpToggled)
        for percent in stride(from: ContextWatch.percentRange.lowerBound, through: ContextWatch.percentRange.upperBound, by: 5) {
            contextPopup.addItem(withTitle: String(format: String(localized: "%lld%%", comment: "Settings › Agents › Orchestration: a context threshold, e.g. 80%"), percent))
            contextPopup.lastItem?.tag = percent
        }
        contextPopup.target = self
        contextPopup.action = #selector(contextThresholdChanged)
        autoCompactCheckbox.target = self
        autoCompactCheckbox.action = #selector(autoCompactToggled)
        limitWarningCheckbox.target = self
        limitWarningCheckbox.action = #selector(limitWarningToggled)
        fullSnapshotsCheckbox.target = self
        fullSnapshotsCheckbox.action = #selector(fullSnapshotsToggled)
        teamAnswerCheckbox.target = self
        teamAnswerCheckbox.action = #selector(teamAnswerToggled)
        operationsCheckbox.target = self
        operationsCheckbox.action = #selector(operationsToggled)
        recoveryCheckbox.target = self
        recoveryCheckbox.action = #selector(recoveryToggled)
        checkpointsCheckbox.target = self
        checkpointsCheckbox.action = #selector(checkpointsToggled)
        teamTextCheckbox.target = self
        teamTextCheckbox.action = #selector(teamTextToggled)
        memoryWarningCheckbox.target = self
        deviceEnergySaverCheckbox.target = self
        deviceEnergySaverCheckbox.action = #selector(deviceEnergySaverToggled)
        confirmCloseCheckbox.target = self
        confirmCloseCheckbox.action = #selector(confirmCloseToggled)
        memoryWarningCheckbox.action = #selector(memoryWarningToggled)
        offerPasswordsCheckbox.target = self
        offerPasswordsCheckbox.action = #selector(offerPasswordsToggled)
        passwordAuthCheckbox.target = self
        passwordAuthCheckbox.action = #selector(passwordAuthToggled)
        standingSignInsButton.bezelStyle = .rounded
        standingSignInsButton.target = self
        standingSignInsButton.action = #selector(showStandingSignIns)
        savedPasswordsButton.bezelStyle = .rounded
        savedPasswordsButton.target = self
        savedPasswordsButton.action = #selector(showSavedPasswords)
        loginProfilesButton.bezelStyle = .rounded
        loginProfilesButton.target = self
        loginProfilesButton.action = #selector(showLoginProfiles)
        localModelServerField.placeholderString = Self.modelServerPlaceholder
        localModelServerField.target = self
        localModelServerField.action = #selector(localModelServerChanged)
        (localModelServerField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
        localModelServerField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        localModelServerField.setAccessibilityLabel(String(localized: "Local model server", comment: "Settings › Agents › Local models (#1121): VoiceOver of the server field"))
        treeExcludedField.placeholderString = "node_modules, _backup*, *.log"
        treeExcludedField.target = self
        treeExcludedField.action = #selector(treeExcludedChanged)
        (treeExcludedField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
        treeExcludedField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        treeExcludedField.setAccessibilityLabel(String(localized: "Hide in folder trees", comment: "Settings › General › Files"))
        browserTabsCheckbox.target = self
        browserTabsCheckbox.action = #selector(browserTabsToggled)
        workspaceProfilesCheckbox.target = self
        workspaceProfilesCheckbox.action = #selector(workspaceProfilesToggled)
        // Also as a note under the checkbox: what it does to sign-ins must be readable without hovering.
        let workspaceProfilesText = String(localized: "Browser panes in a workspace created from now on use its own login profile, so one workspace's sign-ins (X, Amazon…) are never another's. Existing workspaces keep the sign-ins they use.")
        workspaceProfilesCheckbox.toolTip = workspaceProfilesText
        let workspaceProfilesNote = Self.note(workspaceProfilesText)
        chromeBookmarksCheckbox.target = self
        chromeBookmarksCheckbox.action = #selector(chromeBookmarksToggled)
        chromeProfilePopup.target = self
        chromeProfilePopup.action = #selector(chromeProfileChanged)
        bookmarkSourcePopup.target = self
        bookmarkSourcePopup.action = #selector(bookmarkSourceChanged)
        for minutes in TabSuspension.choices {
            suspendTabsPopup.addItem(withTitle: minutes == 0 ? String(localized: "Never", comment: "Settings › Browser › Suspend background tabs")
                : String(localized: "After \(minutes) minutes", comment: "Settings › Browser › Suspend background tabs"))
            suspendTabsPopup.lastItem?.representedObject = minutes
        }
        for choice in [SessionCookies.Choice.afterUpdates, .always, .never] {
            keepSignInsPopup.addItem(withTitle: Self.keepSignInsTitle(choice))
            keepSignInsPopup.lastItem?.representedObject = choice.rawValue
        }
        keepSignInsPopup.target = self
        keepSignInsPopup.action = #selector(keepSignInsChanged)
        suspendTabsPopup.target = self
        suspendTabsPopup.action = #selector(suspendTabsChanged)
        for seconds in LongCommand.choices {
            longCommandPopup.addItem(withTitle: Self.longCommandTitle(seconds))
            longCommandPopup.lastItem?.representedObject = seconds
        }
        longCommandPopup.target = self
        longCommandPopup.action = #selector(longCommandChanged)
        chromeAccessButton.bezelStyle = .rounded
        chromeAccessButton.target = self
        chromeAccessButton.action = #selector(openFullDiskAccess)
        notificationsButton.bezelStyle = .rounded
        notificationsButton.target = self
        notificationsButton.action = #selector(openNotificationSettings)
        notificationsObserver = NotificationCenter.default.addObserver(forName: NotificationPermission.didChange, object: nil,
                                                                       queue: .main) { _ in
            MainActor.assumeIsolated { SettingsWindowController.shared.refreshNotifications() }
        }
        chromeObserver = NotificationCenter.default.addObserver(forName: ChromeBookmarkStore.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SettingsWindowController.shared.refreshChromeProblem() }
        }
        for checkbox in Array(menuBarOptionCheckboxes.values) + Array(sidebarItemCheckboxes.values) {
            checkbox.target = self
            checkbox.action = #selector(optionToggled(_:))
        }
        let option = { (option: MenuBarOption) -> NSView in self.menuBarOptionCheckboxes[option]! }
        let sidebarRows = { (items: [SidebarItem], label: String) -> [[NSView]] in
            items.enumerated().map { index, item in
                [index == 0 ? Self.label(label) : NSGridCell.emptyContentView, self.sidebarItemCheckboxes[item]!]
            }
        }
        shortRowsCheckbox.target = self
        shortRowsCheckbox.action = #selector(shortRowsToggled)
        checkUpdatesCheckbox.target = self
        checkUpdatesCheckbox.action = #selector(checkUpdatesToggled)
        installUpdatesCheckbox.target = self
        installUpdatesCheckbox.action = #selector(installUpdatesToggled)

        // One tab per area, as in other Mac apps' Settings: the window stays short enough for small screens and each
        // setting is where its name says (#107).
        let general: [[NSView]] = [
            [Self.label(String(localized: "Main window:", comment: "Settings › General (#1106): its look, light or dark")), appearanceControl],
            [NSGridCell.emptyContentView, Self.note(String(localized: "The sidebar, the panes' frames, files and chats. A terminal's colors come from your Ghostty config; web pages and other windows follow the system.", comment: "Settings › General (#1106)"))],
            [Self.header(String(localized: "Terminal")), NSGridCell.emptyContentView],
            [Self.label(String(localized: "Font:")), fontPopup],
            [Self.label(String(localized: "Size:")), sizeRow],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Layered over your Ghostty config. View › Bigger / Smaller / Actual Size (⌘+ / ⌘− / ⌘0) change only the focused pane."))],
            [Self.label(String(localized: "Notify when a command finishes:", comment: "Settings › General › Terminal")), longCommandPopup],
            [NSGridCell.emptyContentView, Self.note(String(localized: "When a command that ran at least that long ends in a pane you are not looking at (a build, tests, a deploy): the pane's ring, the sidebar and, with cmds in the background, a notification; failures say so. Needs the shell integration (on by default for zsh, bash and fish). Not in panes where a coding agent runs: its hooks notify.", comment: "Settings › General › Terminal"))],
            [NSGridCell.emptyContentView, notificationsOffNote],
            [NSGridCell.emptyContentView, notificationsButton],
            [NSGridCell.emptyContentView, confirmCloseCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "⌘W, ⌘⇧W, a tab's × and the sidebar ask first when an agent, another program or an SSH session runs there. Agents and scripts closing panes are never asked.", comment: "Settings › General › Terminal (#919)"))],
            [Self.header(String(localized: "Preview")), NSGridCell.emptyContentView],
            [Self.label(String(localized: "Preview zoom:")), previewZoomPopup],
            [Self.label(String(localized: "Open texts in:", comment: "Settings › General: the editor a preview's Open button uses")), editorPopup],
            [Self.header(String(localized: "Files", comment: "Settings › General: section (files panes)")), NSGridCell.emptyContentView],
            [Self.label(String(localized: "Hide in folder trees:", comment: "Settings › General › Files")), treeExcludedField],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Names the folder tree of files panes leaves out, like hidden files (Show Hidden Files shows them): separated by commas; * and ? are wildcards, e.g. node_modules, _backup*.", comment: "Settings › General › Files"))],
            [Self.header(String(localized: "Memory")), NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, memoryWarningCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "A notification when memory pressure stays at warning or worse for a minute (at most every 30 minutes), with the swap in use and the heaviest process started from a cmds terminal."))],
            [NSGridCell.emptyContentView, deviceEnergySaverCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Android emulators cmds starts get 2 GB of memory, two cores and no audio or cameras, and the simulators and emulators cmds started shut down after 20 minutes with no device command and no live view. Devices you started yourself are never touched.", comment: "Settings › General › Memory (#1097)"))],
        ]
        // Everything about browser panes in one tab (it had outgrown General): pages, sign-ins, the bookmarks bar.
        let browser: [[NSView]] = [
            [Self.header(String(localized: "Pages", comment: "Settings › Browser: section")), NSGridCell.emptyContentView],
            [Self.label(String(localized: "Browser page zoom:")), browserZoomPopup],
            [NSGridCell.emptyContentView, browserTabsCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Links that open a new window, `cmds browser open` and agents' browser_open add a tab to the workspace's browser instead of a split. ⌘T opens a tab beside any pane.", comment: "Settings › Browser"))],
            [Self.label(String(localized: "Suspend background tabs:", comment: "Settings › Browser")), suspendTabsPopup],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Browser tabs not shown or used for that long are unloaded to save memory and load again when shown. Never pages with unsaved input or playing media.", comment: "Settings › Browser"))],
            [NSGridCell.emptyContentView, inspectableCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Inspect browser panes with Safari › Develop (turn on Show features for web developers in Safari's Advanced settings)."))],
            [Self.header(String(localized: "Sign-ins", comment: "Settings › Browser: section (login profiles)")), NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, workspaceProfilesCheckbox],
            [NSGridCell.emptyContentView, workspaceProfilesNote],
            [NSGridCell.emptyContentView, loginProfilesButton],
            [Self.label(String(localized: "Keep short sign-ins:", comment: "Settings › Browser › Sign-ins (#1314)")), keepSignInsPopup],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Some sites sign you out whenever the browser quits. cmds can carry these sign-ins over a restart, encrypted and for one use. Doing so whenever cmds quits is less safe: whoever opens cmds within 3 days, an agent too, is still signed in. A sign-in is kept for 7 days at most, counted anew when the site renews it. One you signed out of does not come back, and after a crash you sign in again.", comment: "Settings › Browser › Sign-ins (#1314)"))],
            [Self.header(String(localized: "Passwords", comment: "Settings › Browser: section")), NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, offerPasswordsCheckbox],
            [NSGridCell.emptyContentView, passwordAuthCheckbox],
            [NSGridCell.emptyContentView, savedPasswordsButton],
            [NSGridCell.emptyContentView, standingSignInsButton],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Passwords you submit in browser panes are kept in your login Keychain, for https sites (and this Mac's localhost), and filled with the key button in the address bar. Never offered or filled while an agent works in the pane; agents cannot read them. Shared by every login profile.", comment: "Settings › Browser › Passwords"))],
            [Self.header(String(localized: "Bookmarks", comment: "Settings › Browser: section")), NSGridCell.emptyContentView],
            [NSGridCell.emptyContentView, chromeBookmarksCheckbox],
            [Self.label(String(localized: "Bookmarks from:", comment: "Settings › Browser")), bookmarkSourcePopup],
            [Self.label(String(localized: "Profile:", comment: "Settings › Browser › Bookmarks")), chromeProfilePopup],
            [NSGridCell.emptyContentView, Self.note(String(localized: "A bar of your browser's bookmarks under the address bar (read only; ⌘-click opens a new tab). Its sign-ins and passwords are not shared.", comment: "Settings › Browser"))],
            [NSGridCell.emptyContentView, chromeProblemNote],
            [NSGridCell.emptyContentView, chromeAccessButton],
        ]
        let sidebar: [[NSView]] = [[Self.label(String(localized: "Text size:")), sidebarControl],
                                   [Self.label(String(localized: "Workspaces:", comment: "Settings › Sidebar (#1365)")), shortRowsCheckbox],
                                   [NSGridCell.emptyContentView, Self.note(String(localized: "Name, state and branch only. The selected workspace keeps its full row; point at another one to see the rest. Short rows never leave out a question, a failure, a lost connection or files changed in two worktrees, unless you turned that part off below.", comment: "Settings › Sidebar (#1365)"))]]
            + sidebarRows(SidebarItem.rowItems, String(localized: "Show in each workspace:", comment: "Settings › Sidebar"))
            + sidebarRows(SidebarItem.footerItems, String(localized: "Footer:", comment: "Settings › Sidebar"))
            + [[NSGridCell.emptyContentView, Self.note(String(localized: "The workspace name always shows, and so do the agent's state and task in full rows. A short row with a branch shows the state as a mark only, and none for a stopped agent."))]]
        let agents: [[NSView]] = [
            [Self.label(String(localized: "Show subagents:")), subagentsPopup],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Claude Code subagents as cards under each workspace, with their current action. Needs the SubagentStart / SubagentStop hooks."))],
            [Self.label(String(localized: "MCP server:", comment: "Settings › Agents")), mcpCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Adds `cmds mcp` to Claude Code (also each Claude account), Codex and the Antigravity CLI when missing, so agents in cmds terminals get browser panes, previews and terminal panes as tools. Once per agent: one you removed is not added again.", comment: "Settings › Agents"))],
            [NSGridCell.emptyContentView, fullSnapshotsCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "cmds sends agents a browser pane’s screenshot at one pixel per CSS pixel: at 100% zoom, up to four times less of their context. On: as captured, up to twice as sharp. An agent can also ask for full resolution itself.", comment: "Settings › Agents (#1434)"))],
            [Self.label(String(localized: "Orchestration:", comment: "Settings › Agents (#839)")), teamTextCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "The team board (`cmds team`, the MCP tool team_status) shows every agent pane’s state to an agent that coordinates the others. With this on, team_status also shows it the first line of each pane’s last reply and error lines: text from other panes, which may include what you would not share. This chooses what agents are shown; it is not a lock (any program you run can read panes with `cmds read`). Only you answer permission prompts.", comment: "Settings › Agents › Orchestration (#839)"))],
            [Self.label(String(localized: "Context warning at:", comment: "Settings › Agents › Orchestration (#865)")), contextPopup],
            [NSGridCell.emptyContentView, Self.note(String(localized: "An agent whose context reaches this is marked on the team board (`cmds team`) and, with the stall notice on, its pane is told once, so it can be compacted at its next break and its task restated.", comment: "Settings › Agents › Orchestration (#865)"))],
            [NSGridCell.emptyContentView, autoCompactCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "You normally do not need this: Claude Code compacts by itself, by default at about 367,000 tokens on its current models with a 1M context, and so does Codex at its model’s default threshold. On, cmds can compact earlier, while the agent is idle.", comment: "Settings › Agents › Orchestration, under Compact automatically (#1211)"))],
            [NSGridCell.emptyContentView, docLinks],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Claude Code and Codex agents over the threshold get /compact typed in once they have been idle 5 minutes with an empty input box, nothing queued and no typing in their pane: never while they work or ask, never in the stall notice’s pane, at most once in 2 hours each, and no more after 3 that did not bring the context down. With the stall notice on, its pane is told to restate the agent’s task afterwards.", comment: "Settings › Agents › Orchestration (#865)"))],
            [NSGridCell.emptyContentView, operationsCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Adds the switch “Development | Operations” to the window. Operations shows which agents are at work and which have stopped, over the panes; what runs in them goes on.", comment: "Settings › Agents › Orchestration (#1488)"))],
            [NSGridCell.emptyContentView, recoveryCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "A Claude Code agent stopped on an API or network error for 3 minutes gets “Please carry on from where you stopped.” typed in, once per error, at most 3 times an hour and 6 times in a row (until 30 minutes without an error, or you type): only at an empty input box, never over a prompt or while you type. Sign-in errors and limits are left to you and to account switching.", comment: "Settings › Agents › Orchestration (#904)"))],
            [NSGridCell.emptyContentView, teamAnswerCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "An agent in a cmds pane may answer a Claude Code question shown in another pane with `cmds team answer`: one question with one choice, checked on screen again before Return. Permission prompts are never answered. Off: only you answer questions. It applies to every cmds pane, and agents often ask a question to confirm an action with you: turn it on only when you trust every agent in your panes to answer for you.", comment: "Settings › Agents › Orchestration (#838)"))],
            [Self.label(String(localized: "Checkpoints:", comment: "Settings › Agents (#1096)")), checkpointsCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "When you send a prompt to Claude Code in a git project, cmds saves the project’s files (not ignored ones) in the repository without touching your commits, branches or staged changes. Pane › Restore Checkpoint… brings them back; new files go to the Trash.", comment: "Settings › Agents (#1096)"))],
            [Self.label(String(localized: "Local models:", comment: "Settings › Agents › Local models (#1121)")), localModelServerField],
            [NSGridCell.emptyContentView, Self.note(String(localized: "The Ollama server the dashboard shows: its version, the models in memory (with Unload) and the installed ones. A host, host:port or URL; empty: OLLAMA_HOST, else this Mac. cmds only reads its lists and frees a model when you press Unload.", comment: "Settings › Agents › Local models (#1121)"))],
            [Self.label(String(localized: "Claude accounts:")), accountsButton],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Several of your own Claude Code accounts: when one hits its limit, continue the session with the next."))],
            [Self.label(String(localized: "Account limits:", comment: "Settings › Agents (#1434)")), limitWarningCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "A notification at 80% of an agent’s 5-hour or 7-day limit, and at 60% of the 7-day limit when it would run out before it resets. Once each.", comment: "Settings › Agents (#1434)"))],
            [Self.label(String(localized: "Antigravity limits:", comment: "Settings › Agents")), agySetupButton],
            [NSGridCell.emptyContentView, agyNote],
            [Self.label(String(localized: "Schedules:")), schedulesButton],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Start a workspace or continue a Claude Code session at a set time, on weekdays, or when an account’s limit resets (also Window › Schedules…)."))],
            [NSGridCell.emptyContentView, scheduleAwakeCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "When cmds › Prevent Idle Sleep is off, the Mac does not go to sleep when idle from 10 minutes before a scheduled run until the run ends. A Mac that is already asleep is not woken unless Wake the Mac for scheduled runs is on: the run is caught up or noted as missed when it wakes.", comment: "Settings › Agents › Schedules"))],
            [NSGridCell.emptyContentView, wakeCheckbox],
            [NSGridCell.emptyContentView, wakeNote],
            [NSGridCell.emptyContentView, wakeSettingsButton],
            [Self.label(String(localized: "After a restart:", comment: "Settings › Agents › Open cmds at login")), loginItemCheckbox],
            [NSGridCell.emptyContentView, loginItemNote],
        ]
        let menuBar: [[NSView]] = [
            [NSGridCell.emptyContentView, menuBarCheckbox],
            [NSGridCell.emptyContentView, Self.note(String(localized: "An orange badge counts the workspaces where an agent waits for your answer (Needs Input in the sidebar). Choose what else the icon and its menu show."))],
            [Self.label(String(localized: "Icon:", comment: "Settings › Menu Bar")), option(.workingBadge)],
            [NSGridCell.emptyContentView, option(.warningDot)],
            [NSGridCell.emptyContentView, option(.animation)],
            [NSGridCell.emptyContentView, Self.note(String(localized: "The arc around the blue number turns only while the menu is open; with the menu closed it stands still.", comment: "Settings › Menu Bar › Icon, under Animate while agents work (#1236)"))],
            [Self.label(String(localized: "Menu:", comment: "Settings › Menu Bar")), option(.systemRings)],
            [NSGridCell.emptyContentView, option(.limitRings)],
            [NSGridCell.emptyContentView, option(.contextRings)],
            [NSGridCell.emptyContentView, option(.workspaces)],
            [NSGridCell.emptyContentView, option(.replyPanel)],
            [NSGridCell.emptyContentView, Self.note(String(localized: "Choosing a workspace opens a panel under the icon to answer its agent without switching to cmds; hold ⌥ to open it in cmds instead."))],
        ]
        let skills = skillRows()
        let updates: [[NSView]] = [
            [NSGridCell.emptyContentView, checkUpdatesCheckbox],
            [NSGridCell.emptyContentView, installUpdatesCheckbox],
            [NSGridCell.emptyContentView, updatesNote],
        ]
        fontPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        var assistantTab: [(SettingsTab, String, String, [[NSView]], [Int])] = []
        if #available(macOS 26.0, *) {
            let assistant = assistantPane.rows(label: Self.label, note: Self.note, header: Self.header)
            assistantTab = [(.assistant, String(localized: "Assistant", comment: "Settings tab"), "waveform.circle",
                             assistant.rows, assistant.headers)]
        }

        let tabs = SettingsTabViewController()
        tabs.tabStyle = .toolbar
        tabs.didSelect = { [weak self] in self?.applySelectedSize(animate: true) }
        for (tab, title, symbol, rows, headers) in [
            (SettingsTab.general, String(localized: "General", comment: "Settings tab"), "gearshape", general, []),
            (.browser, String(localized: "Browser", comment: "Settings tab"), "globe", browser, []),
            (.sidebar, String(localized: "Sidebar"), "sidebar.left", sidebar, []),
            (.agents, String(localized: "Agents"), "sparkles", agents, []),
            (.skills, String(localized: "Skills", comment: "Settings tab"), "books.vertical", skills, []),
            (.menuBar, String(localized: "Menu Bar"), "menubar.rectangle", menuBar, []),
        ] + assistantTab + [
            (.updates, String(localized: "Updates"), "arrow.triangle.2.circlepath", updates, []),
        ] as [(SettingsTab, String, String, [[NSView]], [Int])] {
            // Every tab scrolls when it is longer than the screen allows (#264): rows are added over time, and a tab
            // that could not scroll put its last rows out of reach.
            let item = NSTabViewItem(viewController: page(rows, headers: headers))
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            item.identifier = tab.rawValue
            tabs.addTabViewItem(item)
        }
        tabController = tabs
        window?.contentViewController = tabs
        window?.toolbarStyle = .preference
    }

    /// One Settings tab: a grid of label / control rows; rows that start with a `header` (and the rows in `headers`)
    /// have a bold title across both columns. The tab is at most `scrollHeight` tall (less on a small screen) and
    /// scrolls the rest; it is as tall as its rows when they fit, so a row that comes or goes (the assistant's
    /// problem, the bookmarks' note) still resizes the window, until the person resizes Settings (#597).
    private func page(_ rows: [[NSView]], headers given: [Int]) -> NSViewController {
        let headers = Set(given).union(rows.indices.filter { rows[$0].first?.identifier == Self.headerIdentifier }).sorted()
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        for row in headers {
            grid.row(at: row).mergeCells(in: NSRange(location: 0, length: 2))
            grid.row(at: row).topPadding = row == 0 ? 0 : 10
            grid.cell(atColumnIndex: 0, rowIndex: row).xPlacement = .leading
        }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = FlippedView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            // Centred: a window made wider (#597) leaves equal room on both sides instead of stretching the labels'
            // column.
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 24),
            grid.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            { let hug = grid.widthAnchor.constraint(equalToConstant: 0); hug.priority = .fittingSizeCompression; return hug }(),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 520),
        ])
        let controller = NSViewController()
        scrolled(content, in: controller)
        return controller
    }

    /// `controller`'s view: `content` (its rows, top first) in a scroll view at most `scrollHeight` tall, as tall as the
    /// rows when they fit (#264).
    private func scrolled(_ content: NSView, in controller: NSViewController) {
        let fitting = content.fittingSize
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = content
        content.translatesAutoresizingMaskIntoConstraints = false
        let clip = scroll.contentView
        // Wide enough for the rows next to a legacy (always shown) scroller too.
        let width = NSScrollView.frameSize(forContentSize: fitting, horizontalScrollerClass: nil,
                                           verticalScrollerClass: NSScroller.self, borderType: .noBorder,
                                           controlSize: .regular, scrollerStyle: NSScroller.preferredScrollerStyle).width
        // The window is resizable (#597), at least as wide as the rows. Until the person resizes it, the tab is as tall
        // as its rows up to the limit. Both below the window's wish to keep its size (500): any height constraint above
        // it fixes the window's height, and AppKit then offers no top or bottom edge (#600). The window is sized to the
        // rows from here instead (`applySelectedSize`, also when a row comes or goes: `rowsChanged`). The limit beats
        // following the rows, so a tab taller than the limit scrolls.
        let limit = scroll.heightAnchor.constraint(lessThanOrEqualToConstant: Self.scrollHeight)
        limit.priority = NSLayoutConstraint.Priority(499)
        let follow = scroll.heightAnchor.constraint(equalTo: content.heightAnchor)
        follow.priority = NSLayoutConstraint.Priority(498)
        let minimum = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumScrollHeight)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: clip.topAnchor),
            content.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            content.widthAnchor.constraint(equalTo: clip.widthAnchor),
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: width),
        ])
        let page = ScrollPage(page: controller, rows: content, width: width, limit: limit, fit: [limit, follow],
                              chosen: [minimum])
        NSLayoutConstraint.activate(Self.chosenSize == nil ? page.fit : page.chosen)
        scrollPages.append(page)
        controller.view = scroll
        wantedSizes[ObjectIdentifier(controller)] = NSSize(width: width, height: min(fitting.height, Self.scrollHeight))
    }

    /// Keeps a scrolled tab, and so the window, on the screen Settings opens on: its title bar, toolbar and a margin
    /// fit above the limit (#264).
    private func fitScrollHeight() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let chrome = window.frame.height - window.contentLayoutRect.height
        let height = max(min(Self.scrollHeight, screen.visibleFrame.height - max(chrome, Self.minimumChrome) - Self.screenMargin),
                         Self.minimumScrollHeight)
        // A chosen size may be as large as the screen (no margin: a window dragged to the screen's edges stays so).
        let screenWidth = screen.visibleFrame.width
        let screenHeight = max(screen.visibleFrame.height - max(chrome, Self.minimumChrome), Self.minimumScrollHeight)
        let chosen = Self.chosenSize
        for page in scrollPages {
            if let chosen {
                NSLayoutConstraint.deactivate(page.fit)
                NSLayoutConstraint.activate(page.chosen)
                // The size the person chose, kept on every tab, within the screen and never narrower than the rows.
                wantedSizes[ObjectIdentifier(page.page)] = NSSize(
                    width: min(max(chosen.width, page.width), max(screenWidth, page.width)),
                    height: min(max(chosen.height, Self.minimumScrollHeight), screenHeight))
            } else {
                page.limit.constant = height
                // Measured now, not when the tab was built: rows hidden since (the bookmarks' problem note) take no room.
                wantedSizes[ObjectIdentifier(page.page)] = NSSize(width: page.width,
                                                                  height: min(page.rows.fittingSize.height, height))
            }
        }
        applySelectedSize(animate: false)
    }

    /// A row came or went on a tab (a problem note, a button): until the person resizes, the window follows the
    /// shown tab's rows. Other tabs are measured again when selected.
    func rowsChanged() {
        guard Self.chosenSize == nil else { return }
        applySelectedSize(animate: true)
    }

    /// The selected tab's size on the window, its top left corner kept in place.
    private func applySelectedSize(animate: Bool) {
        guard let window, let page = tabController?.tabView.selectedTabViewItem?.viewController,
              var size = wantedSizes[ObjectIdentifier(page)] else { return }
        // Until the person resizes, measured again: a row may have come or gone while the tab was not shown.
        if Self.chosenSize == nil, let scrollPage = scrollPages.first(where: { $0.page === page }) {
            size.height = min(scrollPage.rows.fittingSize.height, scrollPage.limit.constant)
            wantedSizes[ObjectIdentifier(page)] = size
        }
        let current = window.frame
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        guard frame.size != current.size else { return }
        frame.origin = NSPoint(x: current.minX, y: current.maxY - frame.height)
        // A window that grows is moved, as far as needed, to stay on its screen: low on the screen, a taller tab would
        // put its lower rows and its bottom edge out of reach (#603). Only the growth is undone: a window the person
        // left partly off the screen moves by no more than it grew. Not while a mouse button is down: the person is
        // dragging the window (onto another screen, `windowDidChangeScreen`) and a move would fight the drag.
        if NSEvent.pressedMouseButtons == 0, let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            if frame.height > current.height, frame.minY < visible.minY {
                // Up until the bottom is where it was or on the screen; never the top above the screen's top.
                frame.origin.y = min(max(frame.minY, min(current.minY, visible.minY)),
                                     max(visible.maxY - frame.height, frame.minY))
            }
            if frame.width > current.width, frame.maxX > visible.maxX {
                // Left until the right edge is where it was or on the screen; never the left past the screen's left.
                frame.origin.x = max(min(frame.minX, max(visible.maxX, current.maxX) - frame.width),
                                     min(visible.minX, frame.minX))
            }
        }
        sizingFromCode = true
        defer { sizingFromCode = false }
        window.setFrame(frame, display: true, animate: animate && window.isVisible)
    }

    /// The content size the person chose by resizing Settings, nil until they do (#597).
    private static var chosenSize: NSSize? {
        guard let text = AppSettings.shared.defaults.string(forKey: sizeKey) else { return nil }
        let size = NSSizeFromString(text)
        return size.width > 0 && size.height > 0 ? size : nil
    }

    /// The person starts resizing: the rows no longer set the height (their `fit` constraints would hold the window).
    func windowWillStartLiveResize(_ notification: Notification) {
        guard !sizingFromCode else { return }
        useChosenConstraints()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard !sizingFromCode else { return }
        rememberChosenSize()
    }

    private func useChosenConstraints() {
        for page in scrollPages {
            NSLayoutConstraint.deactivate(page.fit)
            NSLayoutConstraint.activate(page.chosen)
        }
    }

    /// Zoom (the green button with ⌥, a double-click on the title bar) is a resize the person chose too.
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        useChosenConstraints()
        DispatchQueue.main.async { [weak self] in self?.rememberChosenSize() }
        return true
    }

    /// Moved to another screen: the chosen size is fitted to that screen at the next tab switch.
    func windowDidChangeScreen(_ notification: Notification) {
        fitScrollHeight()
    }

    /// The window's content size now (read as is: laying out first would put back the tab's wanted size).
    private func rememberChosenSize() {
        guard let size = window?.contentView?.frame.size, size.width > 0, size.height > 0 else { return }
        AppSettings.shared.defaults.set(NSStringFromSize(size), forKey: Self.sizeKey)
        fitScrollHeight()
    }

    #if DEBUG
    /// Tests only (`debug.settings_resize`, #597): resizes the window without showing it, as a person's drag would
    /// end (`size`: the content size; nil keeps the current one), then selects every tab and returns each tab's content
    /// size and whether its rows scroll. Nothing appears on the screen.
    func debugResize(to size: NSSize?) -> [(tab: String, size: NSSize, scrolls: Bool, ambiguous: Bool)] {
        refresh()
        fitScrollHeight()
        if let size, let window {
            useChosenConstraints()
            window.setContentSize(size)
            rememberChosenSize()
        }
        guard let tabs = tabController else { return [] }
        let selected = tabs.selectedTabViewItemIndex
        defer { tabs.selectedTabViewItemIndex = selected }
        return tabs.tabViewItems.indices.map { index in
            tabs.selectedTabViewItemIndex = index
            window?.contentView?.layoutSubtreeIfNeeded()
            let content = window?.contentView?.frame.size ?? .zero
            var scrolls = false
            var ambiguous = false
            if let scroll = tabs.tabViewItems[index].view as? NSScrollView, let document = scroll.documentView {
                scrolls = document.frame.height > scroll.contentView.bounds.height + 0.5
                ambiguous = document.hasAmbiguousLayout || document.subviews.contains { $0.hasAmbiguousLayout }
            }
            return ((tabs.tabViewItems[index].identifier as? String) ?? "", content, scrolls, ambiguous)
        }
    }
    #endif

    #if DEBUG
    /// Tests only (`debug.show_settings {scroll}`): scrolls the shown tab, when it scrolls, to its top or bottom.
    /// `fraction`: 0 the top, 1 the bottom (`scroll` "bottom", or a number in between).
    func debugScroll(fraction: Double) {
        guard let scroll = tabController?.tabView.selectedTabViewItem?.view as? NSScrollView,
              let document = scroll.documentView else { return }
        scroll.layoutSubtreeIfNeeded()
        let y = max(document.bounds.height - scroll.contentView.bounds.height, 0) * min(max(fraction, 0), 1)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Tests only (`debug.show_settings {snapshot}`): the shown tab drawn off screen, as a base64 PNG (no toolbar).
    func debugSnapshot() -> String? {
        guard let view = window?.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])?.base64EncodedString()
    }
    #endif

    #if DEBUG
    /// Tests only (`debug.offscreen_snapshot`): a tab drawn off screen without showing Settings (nothing on the screen
    /// changes, unlike `debug.show_settings`).
    func debugOffscreenSnapshot(tab: SettingsTab, dark: Bool = false) -> Data? {
        refresh()
        guard let tabs = tabController,
              let index = tabs.tabViewItems.firstIndex(where: { ($0.identifier as? String) == tab.rawValue }) else { return nil }
        tabs.selectedTabViewItemIndex = index
        fitScrollHeight()
        guard let view = tabs.tabView.selectedTabViewItem?.view else { return nil }
        // A scrolled tab: its whole document, not just the visible part.
        let content = (view as? NSScrollView)?.documentView ?? view
        // The snapshot sets an appearance on the window and the view: put back what they had.
        let (windowAppearance, contentAppearance) = (window?.appearance, content.appearance)
        defer {
            window?.appearance = windowAppearance
            content.appearance = contentAppearance
        }
        return OffscreenSnapshot.png(of: content, dark: dark)
    }
    #endif

    /// Opens Settings on a tab (the menu bar item's "Menu Bar Settings…").
    func show(tab: SettingsTab) {
        showSettings(nil)
        guard let tabs = tabController,
              let index = tabs.tabViewItems.firstIndex(where: { ($0.identifier as? String) == tab.rawValue }) else { return }
        tabs.selectedTabViewItemIndex = index
    }

    private static let headerIdentifier = NSUserInterfaceItemIdentifier("cmds.settings.header")

    private static func header(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        label.identifier = headerIdentifier
        return label
    }

    private static func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    /// The agents' own pages about compaction, under Compact automatically.
    private lazy var docLinks: NSStackView = {
        let claude = Self.linkButton(String(localized: "Claude Code’s guide", comment: "Settings › Agents › Orchestration: opens Claude Code's page about automatic compaction"), target: self, action: #selector(openClaudeCompaction))
        let codex = Self.linkButton(String(localized: "Codex’s settings", comment: "Settings › Agents › Orchestration: opens Codex's configuration reference"), target: self, action: #selector(openCodexConfiguration))
        let stack = NSStackView(views: [claude, codex])
        stack.spacing = 12
        return stack
    }()

    private static func linkButton(_ title: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.setAccessibilityRole(.link)
        return button
    }

    @objc private func openClaudeCompaction() { Self.openPage("https://code.claude.com/docs/en/model-config#default-auto-compact-thresholds") }
    @objc private func openCodexConfiguration() { Self.openPage("https://developers.openai.com/codex/config-reference") }

    private static func openPage(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private static func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = 300
        return label
    }

    private static func percent(_ zoom: Double) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: zoom), number: .percent)
    }

    /// "Ghostty default", then the installed monospaced families (plus a saved family that is not installed), titled
    /// by their localized names (`displayName(ofFamily:)`); each item stores the family name.
    private func fillFontPopup() {
        fontPopup.removeAllItems()
        fontPopup.addItem(withTitle: String(localized: "Ghostty Default"))
        fontPopup.lastItem?.representedObject = nil
        fontPopup.menu?.addItem(.separator())
        var families = Set<String>()
        for name in NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? [] {
            if let family = NSFont(name: name, size: 12)?.familyName, !family.hasPrefix(".") { families.insert(family) }
        }
        if let saved = settings.terminalFontFamily { families.insert(saved) }
        let titled = families.map { (family: $0, title: Self.displayName(ofFamily: $0)) }
        for (family, title) in titled.sorted(by: { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) {
            // Not `addItem(withTitle:)`: it drops an item with the same title, and two families may share one.
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = family
            fontPopup.menu?.addItem(item)
        }
    }

    /// A family's name as Font Book shows it. Some older Japanese fonts (e.g. ＤＦ平成ゴシック体W3) store their family
    /// name in a legacy encoding that `NSFont.familyName` decodes as Mac Roman ("ÇcÇeïΩê¨ÉSÉVÉbÉNëÃW3"); their
    /// localized name is right. The setting keeps the family name, which CoreText (and so Ghostty) finds either way.
    private static func displayName(ofFamily family: String) -> String {
        let name = NSFontManager.shared.localizedName(forFamily: family, face: nil)
        return name.isEmpty ? family : name
    }

    // MARK: - State

    /// Shows the stored values (also after changes made elsewhere, e.g. `defaults write`).
    private func refresh() {
        refreshAntigravity()
        refreshLoginItem()
        refreshWake()
        for checkbox in skillCheckboxes {
            guard let skill = checkbox.identifier.flatMap({ SkillCatalog.skill(named: $0.rawValue) }) else { continue }
            checkbox.state = SkillSettings.isEnabled(skill) ? .on : .off
        }
        if let family = settings.terminalFontFamily {
            if fontPopup.indexOfItem(withRepresentedObject: family) < 0 { fillFontPopup() }
            fontPopup.selectItem(at: fontPopup.indexOfItem(withRepresentedObject: family))
        } else {
            fontPopup.selectItem(at: 0)
        }
        let custom = settings.terminalFontSize
        let size = custom ?? GhosttyRuntime.shared.defaultFontSize
        customSizeCheckbox.state = custom == nil ? .off : .on
        sizeField.doubleValue = size
        sizeStepper.doubleValue = size
        for control in [sizeField, sizeStepper] as [NSControl] { control.isEnabled = custom != nil }
        sizeField.toolTip = custom == nil
            ? String(localized: "Size from your Ghostty config: \(AppSettings.format(size)) pt") : nil
        appearanceControl.selectedSegment = WindowAppearance.allCases.firstIndex(of: settings.windowAppearance) ?? 2
        sidebarControl.selectedSegment = SidebarTextSize.allCases.firstIndex(of: settings.sidebarTextSize) ?? 1
        select(settings.browserZoom, in: browserZoomPopup)
        select(settings.previewZoom, in: previewZoomPopup)
        editorPopup.removeAllItems()
        editorPopup.addItem(withTitle: String(localized: "Default App", comment: "Settings › General › Open texts in"))
        for editor in TextEditors.installed {
            editorPopup.addItem(withTitle: editor.app.name)
            editorPopup.lastItem?.representedObject = editor.app.id
        }
        editorPopup.selectItem(at: max(0, editorPopup.indexOfItem(withRepresentedObject: settings.textEditor)))
        subagentsPopup.selectItem(at: subagentsPopup.indexOfItem(withRepresentedObject: settings.showSubagents.rawValue))
        menuBarCheckbox.state = settings.showInMenuBar ? .on : .off
        inspectableCheckbox.state = settings.browserInspectable ? .on : .off
        memoryWarningCheckbox.state = settings.memoryWarning ? .on : .off
        deviceEnergySaverCheckbox.state = settings.deviceEnergySaver ? .on : .off
        confirmCloseCheckbox.state = AppController.confirmsClosingBusyPanes ? .on : .off
        offerPasswordsCheckbox.state = settings.offerToSavePasswords ? .on : .off
        scheduleAwakeCheckbox.state = settings.scheduleKeepAwake ? .on : .off
        passwordAuthCheckbox.state = settings.passwordFillNeedsAuthentication ? .on : .off
        // Not while it is being typed in (another setting's change refreshes the window too).
        if treeExcludedField.currentEditor() == nil { treeExcludedField.stringValue = settings.treeExcludedText }
        if localModelServerField.currentEditor() == nil { localModelServerField.stringValue = settings.localModelServer }
        browserTabsCheckbox.state = settings.browserOpensTabs ? .on : .off
        workspaceProfilesCheckbox.state = settings.workspaceProfiles ? .on : .off
        // A value set with `defaults` that is not a choice: shown as itself, not as "Never".
        let minutes = settings.suspendTabsMinutes
        if suspendTabsPopup.indexOfItem(withRepresentedObject: minutes) < 0 {
            suspendTabsPopup.addItem(withTitle: String(localized: "After \(minutes) minutes", comment: "Settings › Browser › Suspend background tabs"))
            suspendTabsPopup.lastItem?.representedObject = minutes
        }
        suspendTabsPopup.selectItem(at: max(0, suspendTabsPopup.indexOfItem(withRepresentedObject: minutes)))
        keepSignInsPopup.isEnabled = SessionCookies.shared.isAvailable
        keepSignInsPopup.selectItem(at: keepSignInsPopup.indexOfItem(withRepresentedObject: (SessionCookies.shared.choice ?? .never).rawValue))
        let seconds = settings.longCommandSeconds
        if longCommandPopup.indexOfItem(withRepresentedObject: seconds) < 0 {
            longCommandPopup.addItem(withTitle: Self.longCommandTitle(seconds))
            longCommandPopup.lastItem?.representedObject = seconds
        }
        longCommandPopup.selectItem(at: max(0, longCommandPopup.indexOfItem(withRepresentedObject: seconds)))
        chromeBookmarksCheckbox.state = settings.chromeBookmarks ? .on : .off
        fillChromeProfiles()
        refreshChromeProblem()
        refreshNotifications()
        mcpCheckbox.state = MCPAutoRegistration.isEnabled ? .on : .off
        teamTextCheckbox.state = TeamBoardSource.paneTextForAgents ? .on : .off
        contextPopup.selectItem(withTag: Int((Double(TeamBoardSource.contextThreshold) / 5).rounded()) * 5)
        autoCompactCheckbox.state = ContextWatchRunner.enabled ? .on : .off
        operationsCheckbox.state = AppController.operationsEnabled ? .on : .off
        recoveryCheckbox.state = RecoveryRunner.enabled ? .on : .off
        checkpointsCheckbox.state = AppSettings.shared.agentCheckpoints ? .on : .off
        limitWarningCheckbox.state = settings.limitWarning ? .on : .off
        fullSnapshotsCheckbox.state = AppController.fullResolutionSnapshots ? .on : .off
        teamAnswerCheckbox.state = AppController.teamAnswerEnabled ? .on : .off
        shortRowsCheckbox.state = settings.shortSidebarRows ? .on : .off
        for (item, checkbox) in sidebarItemCheckboxes { checkbox.state = settings.sidebar(item) ? .on : .off }
        for (option, checkbox) in menuBarOptionCheckboxes {
            checkbox.state = settings.menuBar(option) ? .on : .off
            checkbox.isEnabled = settings.showInMenuBar
                && (option != .animation || settings.menuBar(.workingBadge))  // the arc circles the working badge
                && (option != .replyPanel || settings.menuBar(.workspaces))  // replies to the workspaces listed
        }
        assistantPane.refresh()
        refreshUpdates()
    }

    /// Also when the window becomes key: Sparkle's own update alert changes the same switches.
    private func refreshUpdates() {
        let updater = Updater.shared
        let available = updater.updater != nil
        let checks = updater.checksAutomatically
        let installs = updater.installsAutomatically
        checkUpdatesCheckbox.state = checks ? .on : .off
        installUpdatesCheckbox.state = installs ? .on : .off
        checkUpdatesCheckbox.isEnabled = available
        installUpdatesCheckbox.isEnabled = available && checks
        switch updater.status {
        case .running:
            updatesNote.stringValue = !checks
                ? String(localized: "cmds does not look for updates by itself. cmds › Check for Updates… looks now.")
                : installs
                ? String(localized: "Checks cmds.n-n.tokyo once a day. A downloaded update is installed when cmds quits; cmds › Check for Updates… installs it now.")
                : String(localized: "Checks cmds.n-n.tokyo once a day and asks before downloading an update.")
        case .starting:
            updatesNote.stringValue = ""
        case .notThisBuild:
            updatesNote.stringValue = String(localized: "Automatic updates work in the release downloaded from cmds.n-n.tokyo, not in this build or instance.")
        case .failed(let message):
            updatesNote.stringValue = String(localized: "Automatic updates are not available: \(message)")
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshUpdates()
        NotificationPermission.shared.refresh()
    }

    private func select(_ zoom: Double, in popup: NSPopUpButton) {
        let nearest = Self.zoomLevels.min { abs($0 - zoom) < abs($1 - zoom) } ?? 1
        popup.selectItem(at: Self.zoomLevels.firstIndex(of: nearest) ?? 0)
    }

    // MARK: - Actions

    @objc private func fontChanged() {
        settings.terminalFontFamily = fontPopup.selectedItem?.representedObject as? String
    }

    @objc private func customSizeToggled() {
        settings.terminalFontSize = customSizeCheckbox.state == .on ? sizeField.doubleValue : nil
        refresh()
    }

    @objc private func sizeFieldChanged() {
        guard customSizeCheckbox.state == .on, sizeField.doubleValue > 0 else { return }
        settings.terminalFontSize = sizeField.doubleValue
        sizeStepper.doubleValue = sizeField.doubleValue
    }

    @objc private func stepperChanged() {
        sizeField.doubleValue = sizeStepper.doubleValue
        settings.terminalFontSize = sizeStepper.doubleValue
    }

    @objc private func appearanceChanged() {
        let cases = WindowAppearance.allCases
        guard cases.indices.contains(appearanceControl.selectedSegment) else { return }
        settings.windowAppearance = cases[appearanceControl.selectedSegment]
    }

    @objc private func sidebarChanged() {
        let cases = SidebarTextSize.allCases
        guard cases.indices.contains(sidebarControl.selectedSegment) else { return }
        settings.sidebarTextSize = cases[sidebarControl.selectedSegment]
    }

    @objc private func browserZoomChanged() {
        settings.browserZoom = browserZoomPopup.selectedItem?.representedObject as? Double ?? 1
    }

    @objc private func subagentsChanged() {
        let raw = subagentsPopup.selectedItem?.representedObject as? String
        settings.showSubagents = raw.flatMap(SubagentDisplay.init(rawValue:)) ?? .tiled
    }

    @objc private func inspectableToggled() {
        settings.browserInspectable = inspectableCheckbox.state == .on
    }

    @objc private func contextThresholdChanged() {
        guard let percent = contextPopup.selectedItem?.tag else { return }
        AppSettings.shared.defaults.set(percent, forKey: ContextWatch.percentKey)
    }

    @objc private func autoCompactToggled() {
        AppSettings.shared.defaults.set(autoCompactCheckbox.state == .on, forKey: ContextWatch.autoCompactKey)
    }

    @objc private func fullSnapshotsToggled() {
        AppSettings.shared.defaults.set(fullSnapshotsCheckbox.state == .on, forKey: AppController.fullResolutionSnapshotsKey)
    }

    @objc private func teamAnswerToggled() {
        AppSettings.shared.defaults.set(teamAnswerCheckbox.state == .on, forKey: AppController.teamAnswerKey)
    }

    @objc private func checkpointsToggled() {
        AppSettings.shared.agentCheckpoints = checkpointsCheckbox.state == .on
    }

    @objc private func operationsToggled() {
        let defaults = AppSettings.shared.defaults
        AppController.shared.setOperationsEnabled(operationsCheckbox.state == .on)
        guard operationsCheckbox.state == .on, !defaults.bool(forKey: OperationsList.introShownKey), let window else { return }
        defaults.set(true, forKey: OperationsList.introShownKey)
        introduceOperations(in: window)
    }

    /// Once, when operations mode is turned on for the first time: the two settings that let agents go on without a
    /// person. Shown as they are; only what the person changes here changes.
    private func introduceOperations(in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Agents that go on without you", comment: "Sheet at the first turn-on of operations mode (#1488)")
        alert.informativeText = String(localized: "Two settings help while you are away. Later you find them in Settings › Agents and in View › Resume Agent Sessions on Launch.", comment: "Sheet at the first turn-on of operations mode (#1488)")
        let carryOn = NSButton(checkboxWithTitle: recoveryCheckbox.title, target: nil, action: nil)
        carryOn.state = RecoveryRunner.enabled ? .on : .off
        let label = NSTextField(labelWithString: String(localized: "Resume agents on launch:", comment: "Sheet at the first turn-on of operations mode (#1488)"))
        let resume = NSPopUpButton()
        let modes: [(String, AgentResumeMode)] = [(String(localized: "Ask"), .ask), (String(localized: "Always"), .always), (String(localized: "Never"), .never)]
        for (title, mode) in modes {
            resume.addItem(withTitle: title)
            resume.lastItem?.representedObject = mode.rawValue
        }
        resume.selectItem(at: modes.firstIndex { $0.1 == AgentResumeSettings.mode } ?? 0)
        resume.setAccessibilityLabel(label.stringValue)
        let row = NSStackView(views: [label, resume])
        let stack = NSStackView(views: [carryOn, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack
        let before = (carryOn.state, resume.indexOfSelectedItem)
        alert.addButton(withTitle: String(localized: "Done"))
        alert.beginSheetModal(for: window) { [weak self] _ in
            guard let self else { return }
            if carryOn.state != before.0, (carryOn.state == .on) != RecoveryRunner.enabled {
                recoveryCheckbox.state = carryOn.state
                recoveryToggled()
            }
            if resume.indexOfSelectedItem != before.1, let mode = modes[safe: resume.indexOfSelectedItem]?.1, mode != AgentResumeSettings.mode { AgentResumeSettings.mode = mode }
        }
    }

    @objc private func recoveryToggled() {
        AppSettings.shared.defaults.set(recoveryCheckbox.state == .on, forKey: Recovery.enabledKey)
        // Off: lines still waiting are taken back now, not at the runner's next minute.
        AppController.shared.recovery.check()
    }

    @objc private func teamTextToggled() {
        AppSettings.shared.defaults.set(teamTextCheckbox.state == .on, forKey: TeamBoardSource.paneTextForAgentsKey)
    }

    @objc private func mcpToggled() {
        MCPAutoRegistration.isEnabled = mcpCheckbox.state == .on
        // Turned on: register now, also where it was done before and since removed (the user asks for it).
        if MCPAutoRegistration.isEnabled {
            MCPAutoRegistration.run(accounts: AppController.shared.claudeAccounts.accounts, force: true) { added, failed in
                guard !added.isEmpty || !failed.isEmpty else { return }
                let alert = NSAlert()
                alert.messageText = String(localized: "MCP server", comment: "Settings › Agents")
                var lines: [String] = []
                if !added.isEmpty { lines.append(String(localized: "Registered with \(added.joined(separator: ", ")).", comment: "Settings › Agents › MCP server")) }
                if !failed.isEmpty { lines.append(String(localized: "Could not register with \(failed.joined(separator: ", ")); see Console for the reason.", comment: "Settings › Agents › MCP server")) }
                alert.informativeText = lines.joined(separator: "\n")
                alert.ask()
            }
        }
    }

    @objc private func scheduleAwakeToggled() { settings.scheduleKeepAwake = scheduleAwakeCheckbox.state == .on }
    @objc private func offerPasswordsToggled() { settings.offerToSavePasswords = offerPasswordsCheckbox.state == .on }
    @objc private func passwordAuthToggled() {
        settings.passwordFillNeedsAuthentication = passwordAuthCheckbox.state == .on
    }
    @objc private func showSavedPasswords() { BrowserPasswordsWindowController.shared.show() }
    @objc private func showStandingSignIns() { StandingSignInsWindowController.shared.show() }
    @objc private func showLoginProfiles() { BrowserProfilesWindowController.shared.show() }

    /// What an empty field means: `OLLAMA_HOST` as cmds was started with, else this Mac's server.
    private static var modelServerPlaceholder: String {
        let text = OllamaEndpoint.resolve(setting: nil).url.absoluteString
        return text.hasPrefix("http://") ? String(text.dropFirst("http://".count)) : text
    }

    @objc private func localModelServerChanged() {
        let text = localModelServerField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Not a server address: said at once, and the setting kept as it was.
        // Refused too: a user name or password (cmds sends none, and it would be kept in plain text), and Ollama's
        // cloud service (not a model server of yours).
        let afterScheme = text.range(of: "://").map { String(text[$0.upperBound...]) } ?? text
        let authority = afterScheme.prefix { !"/?#".contains($0) }
        if !text.isEmpty, authority.contains("@") || OllamaEndpoint.parse(text).map({ $0.isOllamaCloud }) ?? true {
            NSSound.beep()
            localModelServerField.stringValue = settings.localModelServer
            return
        }
        if text != settings.localModelServer { settings.localModelServer = text }
    }

    @objc private func treeExcludedChanged() {
        let text = treeExcludedField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if text != settings.treeExcludedText { settings.treeExcludedText = text }
    }

    @objc private func confirmCloseToggled() {
        AppSettings.shared.defaults.set(confirmCloseCheckbox.state == .on, forKey: AppController.confirmClosingBusyPanesKey)
    }

    @objc private func deviceEnergySaverToggled() {
        settings.deviceEnergySaver = deviceEnergySaverCheckbox.state == .on
    }

    @objc private func limitWarningToggled() {
        settings.limitWarning = limitWarningCheckbox.state == .on
    }

    @objc private func memoryWarningToggled() {
        settings.memoryWarning = memoryWarningCheckbox.state == .on
    }

    @objc private func browserTabsToggled() {
        settings.browserOpensTabs = browserTabsCheckbox.state == .on
    }

    @objc private func workspaceProfilesToggled() {
        settings.workspaceProfiles = workspaceProfilesCheckbox.state == .on
    }

    @objc private func longCommandChanged() {
        settings.longCommandSeconds = longCommandPopup.selectedItem?.representedObject as? Int ?? LongCommand.defaultSeconds
    }

    private static func longCommandTitle(_ seconds: Int) -> String {
        guard seconds > 0 else { return String(localized: "Never", comment: "Settings › General › Notify when a command finishes") }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute, .second]
        let span = formatter.string(from: TimeInterval(seconds)) ?? "\(seconds) s"
        return String(localized: "After \(span) or more", comment: "Settings › General › Notify when a command finishes; argument like 30 seconds")
    }

    private static func keepSignInsTitle(_ choice: SessionCookies.Choice) -> String {
        switch choice {
        case .afterUpdates: String(localized: "After an update of cmds", comment: "Settings › Browser › Keep short sign-ins")
        case .always: String(localized: "Whenever cmds quits or the Mac restarts", comment: "Settings › Browser › Keep short sign-ins")
        case .never: String(localized: "Never", comment: "Settings › Browser › Keep short sign-ins")
        }
    }

    /// The weaker choice needs the person: Touch ID or the Mac's password.
    @objc private func keepSignInsChanged() {
        guard let new = (keepSignInsPopup.selectedItem?.representedObject as? String).flatMap(SessionCookies.Choice.init),
              new != SessionCookies.shared.choice else { return }
        keepSignInsPopup.isEnabled = false
        Task { @MainActor in
            let reason = String(localized: "keep browser sign-ins whenever cmds quits",
                                comment: "Touch ID prompt; macOS shows it after “cmds is trying to”")
            var allowed = true
            if new == .always {
                allowed = (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
            }
            if allowed, !(await SessionCookies.shared.choose(new)) { NSSound.beep() }
            refresh()
        }
    }

    @objc private func suspendTabsChanged() {
        settings.suspendTabsMinutes = suspendTabsPopup.selectedItem?.representedObject as? Int ?? TabSuspension.defaultMinutes
    }

    @objc private func bookmarkSourceChanged() {
        guard let raw = bookmarkSourcePopup.selectedItem?.representedObject as? String,
              let source = BookmarkSource(rawValue: raw), source != settings.bookmarkSource else { return }
        settings.chromeProfile = nil  // another browser's profiles
        settings.bookmarkSource = source
    }

    /// The browsers found on this Mac (and the chosen one).
    private func fillBookmarkSources() {
        bookmarkSourcePopup.removeAllItems()
        let chosen = settings.bookmarkSource
        for source in BookmarkSource.allCases
        where source == chosen || FileManager.default.fileExists(atPath: ChromeBookmarkStore.sourceFolder(source).path) {
            bookmarkSourcePopup.addItem(withTitle: source.name)
            bookmarkSourcePopup.lastItem?.representedObject = source.rawValue
        }
        bookmarkSourcePopup.selectItem(at: max(0, bookmarkSourcePopup.indexOfItem(withRepresentedObject: chosen.rawValue)))
        bookmarkSourcePopup.isEnabled = settings.chromeBookmarks
    }

    @objc private func chromeBookmarksToggled() {
        settings.chromeBookmarks = chromeBookmarksCheckbox.state == .on
    }

    @objc private func chromeProfileChanged() {
        settings.chromeProfile = chromeProfilePopup.selectedItem?.representedObject as? String
    }

    /// The note and button under "Notify when a command finishes", only while macOS hides cmds's notifications.
    private func refreshNotifications() {
        let hidden = !NotificationPermission.shared.alertsOff
        for view in [notificationsOffNote as NSView, notificationsButton] {
            view.isHidden = hidden
            (view.superview as? NSGridView)?.cell(for: view)?.row?.isHidden = hidden
        }
        rowsChanged()
    }

    @objc private func openNotificationSettings() { NotificationPermission.openSettings() }

    /// The note under the profile: why no bookmarks show; the button only when macOS refused access.
    private func refreshChromeProblem() {
        let problem = settings.chromeBookmarks ? ChromeBookmarkStore.shared.problem : nil
        let browser = settings.bookmarkSource.name
        switch problem {
        case .noAccess:
            chromeProblemNote.stringValue = String(localized: "macOS keeps other apps from reading \(browser)'s data. To show its bookmarks, turn on cmds in Privacy & Security › Full Disk Access, then come back to cmds. That access is for the whole app, including the programs you run in its terminals.", comment: "Settings › Browser › Bookmarks")
        case .notFound:
            chromeProblemNote.stringValue = String(localized: "No bookmarks of \(browser) found (for this profile).", comment: "Settings › Browser › Bookmarks")
        case .unreadable:
            chromeProblemNote.stringValue = String(localized: "\(browser)'s bookmarks file could not be read.", comment: "Settings › Browser › Bookmarks")
        case .encrypted:
            chromeProblemNote.stringValue = String(localized: "\(browser) keeps this profile's bookmarks encrypted, so cmds cannot read them. Choose another profile, or export them from the browser.", comment: "Settings › Browser › Bookmarks")
        case .partlyEncrypted:
            chromeProblemNote.stringValue = String(localized: "The bookmarks saved in your account are kept encrypted by \(browser) and are not shown; those on this Mac are.", comment: "Settings › Browser › Bookmarks")
        case nil:
            chromeProblemNote.stringValue = ""
        }
        // The grid's rows, so hidden rows take no room.
        for (view, hidden) in [(chromeProblemNote as NSView, problem == nil), (chromeAccessButton, problem != .noAccess)] {
            view.isHidden = hidden
            (view.superview as? NSGridView)?.cell(for: view)?.row?.isHidden = hidden
        }
        rowsChanged()
    }

    @objc private func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// "Last used" and Chrome's profiles; disabled without Chrome or with the bar off.
    private func fillChromeProfiles() {
        fillBookmarkSources()
        let (profiles, lastUsed) = ChromeBookmarkStore.profiles(settings.bookmarkSource)
        chromeProfilePopup.removeAllItems()
        let lastName = profiles.first { $0.directory == lastUsed }?.name
        chromeProfilePopup.addItem(withTitle: lastName.map { String(localized: "Last used (\($0))", comment: "Settings › Browser › Bookmarks profile") }
            ?? String(localized: "Last used", comment: "Settings › Browser › Bookmarks profile"))
        for profile in profiles {
            chromeProfilePopup.addItem(withTitle: profile.name == profile.directory ? profile.name : "\(profile.name) (\(profile.directory))")
            chromeProfilePopup.lastItem?.representedObject = profile.directory
        }
        let chosen = settings.chromeProfile
        if let chosen, !profiles.contains(where: { $0.directory == chosen }) {
            chromeProfilePopup.addItem(withTitle: chosen)
            chromeProfilePopup.lastItem?.representedObject = chosen
        }
        let index = chosen.map { chromeProfilePopup.indexOfItem(withRepresentedObject: $0) } ?? 0
        chromeProfilePopup.selectItem(at: max(index, 0))
        chromeProfilePopup.isEnabled = settings.chromeBookmarks && !profiles.isEmpty
    }

    private func refreshLoginItem() {
        let state = LoginItem.state
        loginItemCheckbox.state = state.status == .on || state.status == .needsApproval ? .on : .off
        loginItemCheckbox.isEnabled = state.status != .unavailable
        switch state.status {
        case .needsApproval:
            loginItemNote.stringValue = String(localized: "macOS has it switched off: turn cmds on in System Settings › General › Login Items.", comment: "Settings › Agents › Open cmds at login")
        case .unavailable:
            loginItemNote.stringValue = String(localized: "Move cmds to the Applications folder to use this.", comment: "Settings › Agents › Open cmds at login")
        case .on, .off:
            loginItemNote.stringValue = String(localized: "When the Mac restarts, cmds opens by itself. With View › Resume Agent Sessions on Launch › Always, the agents continue and schedules run without anyone opening cmds.", comment: "Settings › Agents › Open cmds at login")
        }
    }

    /// Wake the Mac for scheduled runs (#498): the helper's state from macOS, and what to do next.
    private func refreshWake() {
        let helper = WakeHelper.shared
        let status = helper.status
        wakeCheckbox.state = status == .on || status == .needsApproval ? .on : .off
        wakeSettingsButton.isHidden = status != .needsApproval
        // The whole grid row, or its spacing stays as a gap.
        if let grid = wakeSettingsButton.superview as? NSGridView {
            grid.cell(for: wakeSettingsButton)?.row?.isHidden = status != .needsApproval
        }
        rowsChanged()
        var text: String
        switch status {
        case .needsApproval:
            wakeCheckbox.isEnabled = true
            text = String(localized: "Allow “cmds” in System Settings › General › Login Items & Extensions (macOS asks for an administrator password once). Until then, nothing is woken.", comment: "Settings › Agents › Wake the Mac for scheduled runs")
        case .unavailable(let reason):
            wakeCheckbox.isEnabled = false
            text = reason == LoginItemPolicy.notInApplications
                ? String(localized: "Move cmds to the Applications folder to use this.", comment: "Settings › Agents › Open cmds at login")
                : reason
        case .on, .off:
            wakeCheckbox.isEnabled = true
            text = String(localized: "Wakes a sleeping Mac 2 minutes before each scheduled run, through a helper that can only schedule wakes. Needs your approval once in System Settings. With the lid closed, a Mac on battery may go back to sleep at once.", comment: "Settings › Agents › Wake the Mac for scheduled runs")
        }
        if status == .on, let problem = helper.problem { text += "\n" + problem }
        wakeNote.stringValue = text
    }

    @objc private func wakeToggled() {
        do {
            try WakeHelper.shared.set(wakeCheckbox.state == .on)
            // The runner sends the wake times once the helper is allowed.
            NotificationCenter.default.post(name: AppSettings.didChange, object: nil)
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Could not change Wake the Mac for scheduled runs", comment: "Settings › Agents")
            alert.informativeText = (error as? RPCError)?.message ?? error.localizedDescription
            if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
        refreshWake()
    }

    @objc private func openWakeSettings() { WakeHelper.shared.openSystemSettings() }

    @objc private func loginItemToggled() {
        do {
            try LoginItem.set(loginItemCheckbox.state == .on)
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Could not change Open cmds at login", comment: "Settings › Agents")
            alert.informativeText = (error as? RPCError)?.message ?? error.localizedDescription
            if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
        refreshLoginItem()
    }

    @objc private func shortRowsToggled() { settings.shortSidebarRows = shortRowsCheckbox.state == .on }

    @objc private func menuBarToggled() {
        settings.showInMenuBar = menuBarCheckbox.state == .on
    }

    /// A Settings › Sidebar or Settings › Menu Bar checkbox: its identifier is the option's defaults key.
    @objc private func optionToggled(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        let on = sender.state == .on
        if let item = SidebarItem(rawValue: key) { settings.set(item, on: on) }
        if let option = MenuBarOption(rawValue: key) { settings.set(option, on: on) }
    }

    /// Settings › Skills: one checkbox per skill of the catalog, recommended ones first (`SkillSettings`).
    private func skillRows() -> [[NSView]] {
        // The introduction spans both columns (merged like a header), so the checkboxes start at the left.
        let intro = Self.note(String(localized: "Guides cmds’ MCP server gives agents (Claude Code, Codex, …) in cmds terminals: how to check pages, run servers and tests, show results and sign in safely with cmds’ panes. The recommended ones are on from the start. Agents started after a change list the skills that are on; cmds gives agents no way to turn skills on.", comment: "Settings › Skills"))
        intro.identifier = Self.headerIdentifier
        intro.preferredMaxLayoutWidth = 470
        var rows: [[NSView]] = [[intro, NSGridCell.emptyContentView]]
        for recommended in [true, false] {
            rows.append([Self.header(recommended ? String(localized: "Recommended", comment: "Settings › Skills")
                                                 : String(localized: "More skills", comment: "Settings › Skills")), NSGridCell.emptyContentView])
            for skill in SkillCatalog.all where skill.recommended == recommended {
                let checkbox = NSButton(checkboxWithTitle: SkillSettings.title(skill), target: self, action: #selector(skillToggled))
                checkbox.identifier = NSUserInterfaceItemIdentifier(skill.name)
                checkbox.state = SkillSettings.isEnabled(skill) ? .on : .off
                skillCheckboxes.append(checkbox)
                rows.append([NSGridCell.emptyContentView, checkbox])
                let note = Self.note(SkillSettings.summary(skill))
                note.preferredMaxLayoutWidth = 440
                rows.append([NSGridCell.emptyContentView, note])
            }
        }
        return rows
    }

    @objc private func skillToggled(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue else { return }
        SkillSettings.set(name, enabled: sender.state == .on)
    }

    /// One checkbox per option, titled and identified by it.
    private static func checkboxes<Option: OnByDefaultOption>(for _: Option.Type) -> [Option: NSButton] {
        Dictionary(uniqueKeysWithValues: Option.allCases.map { option in
            let checkbox = NSButton(checkboxWithTitle: option.title, target: nil, action: nil)
            checkbox.identifier = NSUserInterfaceItemIdentifier(option.rawValue)
            return (option, checkbox)
        })
    }

    @objc private func setUpAntigravity() {
        AntigravitySetup.setUp(in: window) { [weak self] in self?.refreshAntigravity() }
    }

    /// The Antigravity row: its note and whether Set Up is still needed (the file can change outside cmds).
    private func refreshAntigravity() {
        let state = AntigravitySetup.state
        agyNote.stringValue = AntigravitySetup.note(for: state)
        let done = state == .setUp
        if done {
            agySetupButton.title = String(localized: "Set Up", comment: "Settings › Agents › Antigravity limits: done")
        } else if case .needsUpdate = state {
            agySetupButton.title = String(localized: "Update", comment: "Settings › Agents › Antigravity limits: rewrites cmds' status line with this app's full path (#305)")
        } else {
            agySetupButton.title = String(localized: "Set Up…", comment: "Settings › Agents › Antigravity limits")
        }
        agySetupButton.isEnabled = !done
    }

    @objc private func manageAccounts() {
        ClaudeAccountsWindowController.shared.showWindow(nil)
    }

    @objc private func openSchedules() {
        SchedulesWindowController.shared.showWindow(nil)
    }

    @objc private func checkUpdatesToggled() {
        Updater.shared.checksAutomatically = checkUpdatesCheckbox.state == .on
        refreshUpdates()
    }

    @objc private func installUpdatesToggled() {
        Updater.shared.installsAutomatically = installUpdatesCheckbox.state == .on
        refreshUpdates()
    }

    @objc private func previewZoomChanged() {
        settings.previewZoom = previewZoomPopup.selectedItem?.representedObject as? Double ?? 1
    }

    @objc private func editorChanged() {
        settings.textEditor = editorPopup.selectedItem?.representedObject as? String
    }
}

/// A scrolled Settings tab's rows, top first.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Settings' tabs: tells the window controller about a tab switch, so it sizes the window itself (#600).
private final class SettingsTabViewController: NSTabViewController {
    var didSelect: (() -> Void)?

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        didSelect?()
    }
}
