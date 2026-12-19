import AppKit
import CmdsCore

/// Settings › Claude Accounts › Manage…: the user's Claude Code accounts (docs/guide/ai-agents.md "Several Claude
/// accounts"). Lists name, config directory, limit and whether sessions are shared; adds, removes and reorders
/// accounts; shares session transcripts (after asking); switches automatically or not. Everything goes through
/// `AppController` (AppController+Accounts), which saves `claude-accounts.json` in the support directory, so an
/// isolated instance (`CMDS_SUPPORT_DIR`) never changes the accounts of the app in use.
@MainActor
final class ClaudeAccountsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = ClaudeAccountsWindowController()

    private var controller: AppController { AppController.shared }
    private let table = NSTableView()
    private let addRemove = NSSegmentedControl()
    private let upButton = NSButton()
    private let downButton = NSButton()
    private let clearLimitButton = NSButton(title: String(localized: "Clear Limit"), target: nil, action: nil)
    private let openButton = NSButton(title: String(localized: "New Workspace"), target: nil, action: nil)
    private let signInButton = NSButton(title: String(localized: "Sign In"), target: nil, action: nil)
    private let setUpButton = NSButton(title: String(localized: "Set Up for cmds…"), target: nil, action: nil)
    private let shareButton = NSButton(title: String(localized: "Share Sessions…"), target: nil, action: nil)
    private let shareConfigButton = NSButton(title: String(localized: "Share Configuration…"), target: nil, action: nil)
    private let copySettingsButton = NSButton(title: String(localized: "Copy Settings…"), target: nil, action: nil)
    private let autoSwitchCheckbox = NSButton(checkboxWithTitle: String(localized: "Switch automatically when an account hits its limit"),
                                              target: nil, action: nil)
    private let sharingNote = NSTextField(wrappingLabelWithString: "")
    private var list = ClaudeAccountList(accounts: [], autoSwitch: false)
    private var observer: NSObjectProtocol?
    private var refreshTimer: Timer?
    /// From Share Configuration… until its sheet is dismissed or its apply has finished: the button stays off.
    private var sharingConfig = false
    /// Turns the sheet's Share on with the import checkbox when that is all there is to do.
    private var shareCheckboxTarget: CheckboxEnabler?
    /// The Copy Settings sheet while it is shown or its copy runs (the button stays off).
    private var settingsCopy: SettingsCopySheet?
    /// While the window is open: reset times count down and limits expire.
    private static let refreshInterval: TimeInterval = 30

    private enum Column: String, CaseIterable {
        case name, directory, status, usage, sessions

        var title: String {
            switch self {
            case .name: return String(localized: "Name")
            case .directory: return String(localized: "Config Directory")
            case .status: return String(localized: "Status")
            case .usage: return String(localized: "Usage")
            case .sessions: return String(localized: "Sessions")
            }
        }

        var width: CGFloat {
            switch self {
            case .name: return 110
            case .directory: return 200
            case .status: return 170
            case .usage: return 150
            case .sessions: return 110
            }
        }
    }

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 440),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.title = String(localized: "Claude Accounts")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.claudeAccounts")
        window.minSize = NSSize(width: 560, height: 360)
        super.init(window: window)
        window.delegate = self
        buildContent()
        observer = NotificationCenter.default.addObserver(forName: AppController.accountsDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ClaudeAccountsWindowController.shared.refresh() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        refresh()
        if window?.isVisible != true { window?.center() }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { _ in
            MainActor.assumeIsolated { ClaudeAccountsWindowController.shared.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        controller.offerChromeHostRepair(in: window)
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: - Layout

    private func buildContent() {
        let intro = NSTextField(wrappingLabelWithString: String(localized: """
            Each account is a Claude Code config directory (CLAUDE_CONFIG_DIR) that you sign in to yourself once: open \
            a workspace with the account, run claude and type /login. cmds keeps only the names and paths, never \
            credentials. When an account hits its limit, cmds offers to continue the session with the next account.
            """))
        intro.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let terms = NSTextField(wrappingLabelWithString: String(localized: """
            Use only your own accounts. You are responsible for following Anthropic’s terms for each account.
            """))
        terms.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        terms.textColor = .secondaryLabelColor

        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 60
            table.addTableColumn(tableColumn)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityIdentifier("cmds.claudeAccounts.table")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        addRemove.segmentCount = 2
        addRemove.setImage(NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "Add Account")), forSegment: 0)
        addRemove.setImage(NSImage(systemSymbolName: "minus", accessibilityDescription: String(localized: "Remove Account")), forSegment: 1)
        addRemove.trackingMode = .momentary
        addRemove.segmentStyle = .smallSquare
        addRemove.target = self
        addRemove.action = #selector(addRemoveClicked)
        let arrows: [(NSButton, String, String, Selector)] = [
            (upButton, "chevron.up", String(localized: "Move Up"), #selector(moveAccountUp)),
            (downButton, "chevron.down", String(localized: "Move Down"), #selector(moveAccountDown)),
        ]
        for (button, symbol, label, action) in arrows {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.bezelStyle = .smallSquare
            button.toolTip = label
            button.target = self
            button.action = action
        }
        clearLimitButton.target = self
        clearLimitButton.action = #selector(clearLimit)
        clearLimitButton.toolTip = String(localized: "Forget this account’s limit (e.g. when it has reset early)")
        openButton.target = self
        openButton.action = #selector(openWorkspace)
        openButton.toolTip = String(localized: "A new workspace whose shell uses this account (CLAUDE_CONFIG_DIR); run claude there, and /login the first time")
        signInButton.target = self
        signInButton.action = #selector(signIn)
        signInButton.toolTip = String(localized: "A new workspace under this account that runs claude auth login: sign in, or sign in as another Claude account")
        shareButton.target = self
        shareButton.action = #selector(shareSessions)
        shareConfigButton.target = self
        shareConfigButton.action = #selector(shareConfiguration)
        shareConfigButton.toolTip = String(localized: "Give every account the home account’s CLAUDE.md, agents, skills, commands and output styles (shows the plan first)")
        copySettingsButton.target = self
        copySettingsButton.action = #selector(copySettings)
        copySettingsButton.toolTip = String(localized: "Copy settings.json keys you tick from one account to another (nothing is ticked at first)")
        setUpButton.target = self
        setUpButton.action = #selector(setUp)
        setUpButton.toolTip = String(localized: "Add cmds’s status line and hooks to this account’s settings.json (needed for the account button and switching)")
        for button in [clearLimitButton, openButton, signInButton, setUpButton, shareButton, shareConfigButton, copySettingsButton] { button.bezelStyle = .rounded }
        let buttons = NSStackView(views: [addRemove, upButton, downButton, NSView(), signInButton, setUpButton, openButton, clearLimitButton])
        buttons.spacing = 6
        buttons.setHuggingPriority(.defaultLow, for: .horizontal)

        autoSwitchCheckbox.target = self
        autoSwitchCheckbox.action = #selector(autoSwitchToggled)
        let autoNote = NSTextField(wrappingLabelWithString: String(localized: """
            Otherwise cmds asks in the pane and in a notification. Either way it waits until Claude Code is idle at its \
            prompt, quits it and resumes the same session with the next account that has not hit its limit.
            """))
        autoNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        autoNote.textColor = .secondaryLabelColor
        sharingNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        sharingNote.textColor = .secondaryLabelColor
        let shareRow = NSStackView(views: [sharingNote, shareButton, shareConfigButton, copySettingsButton])
        shareRow.alignment = .firstBaseline
        shareRow.spacing = 8
        sharingNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [intro, scroll, buttons, shareRow, autoSwitchCheckbox, autoNote, terms])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            shareRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
        for label in [intro, terms, autoNote] {
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        window?.contentView = content
    }

    // MARK: - State

    private func refresh() {
        let selected = selectedAccount?.name
        list = controller.accountList()
        table.reloadData()
        if let selected, let row = list.accounts.firstIndex(where: { $0.name == selected }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        }
        autoSwitchCheckbox.state = list.autoSwitch ? .on : .off
        let unshared = list.accounts.filter { $0.sessions == .missing || $0.sessions == .separate }
        shareButton.isEnabled = !unshared.isEmpty
        shareConfigButton.isEnabled = list.accounts.count >= 2 && !sharingConfig
        copySettingsButton.isEnabled = list.accounts.count >= 2 && settingsCopy == nil
        if list.accounts.count < 2 {
            sharingNote.stringValue = String(localized: "Add at least two accounts to continue sessions across them.")
        } else if unshared.isEmpty {
            sharingNote.stringValue = String(localized: "Sessions are shared: each account’s projects folder is the first account’s.")
        } else {
            sharingNote.stringValue = String(localized: "To continue a session under another account, its transcripts must be shared (a projects symlink).")
        }
        updateButtons()
    }

    private var selectedAccount: ClaudeAccountStatus? {
        list.accounts.indices.contains(table.selectedRow) ? list.accounts[table.selectedRow] : nil
    }

    private func updateButtons() {
        let row = table.selectedRow
        let hasSelection = list.accounts.indices.contains(row)
        addRemove.setEnabled(hasSelection, forSegment: 1)
        upButton.isEnabled = hasSelection && row > 0
        downButton.isEnabled = hasSelection && row < list.accounts.count - 1
        clearLimitButton.isEnabled = selectedAccount?.limit != nil
        openButton.isEnabled = selectedAccount?.exists ?? false
        signInButton.isEnabled = selectedAccount != nil
        setUpButton.isEnabled = selectedAccount?.needsSetup == true
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { list.accounts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let column = Column(rawValue: id.rawValue),
              list.accounts.indices.contains(row) else { return nil }
        let account = list.accounts[row]
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id)
        guard let field = cell.textField else { return cell }
        field.textColor = .labelColor
        field.toolTip = nil
        switch column {
        case .name:
            field.stringValue = account.name
        case .directory:
            field.stringValue = account.configDir
            field.toolTip = ClaudeAccounts.expandedPath(account.configDir)
            if !account.exists {
                field.textColor = .systemRed
                field.toolTip = String(localized: "This folder does not exist yet: open a workspace with the account and sign in with claude.")
            }
        case .status:
            if let limit = account.limit {
                field.stringValue = String(localized: "Limit — \(AppController.localizedReset(limit))")
                field.textColor = .systemOrange
                field.toolTip = limit.message
                if account.signInFailedAt != nil {
                    field.stringValue += " · " + ClaudeAccountMenu.signInFailedNote
                    field.toolTip = ClaudeAccountMenu.signInFailedHelp
                }
            } else if let note = ClaudeAccountMenu.note(account) {
                // Not signed in, or one Claude account under two names: nothing to switch to.
                field.stringValue = note
                field.textColor = .systemOrange
                field.toolTip = account.needsSetup == true
                    ? String(localized: "This account’s settings.json lacks cmds’s status line or hooks: click Set Up for cmds….")
                    : account.sameSignInAs.map { AccountSwitchProblem.sameSignIn(account: $0).localized }
                        ?? (account.signInFailedAt != nil ? ClaudeAccountMenu.signInFailedHelp : nil)
            } else {
                field.stringValue = String(localized: "Available")
            }
            if !account.panes.isEmpty {
                field.stringValue += " · " + account.panes.joined(separator: " ")
            }
        case .usage:
            // The figures this account's panes reported last (#1095): "5h 40% · 7d 12%".
            if let limits = AppController.shared.claudeLimitsByAccount[account.name]?.active(at: Date()) {
                field.stringValue = AgentFormat.limitsSummary(limits.limits, strings: .localized)
                field.toolTip = AgentFormat.limitLines(limits.limits, now: Date(), strings: .localized).joined(separator: "\n")
                if let top = limits.limits.map(\.usedPercent).max(), top >= 80 { field.textColor = .systemOrange }
            } else {
                field.stringValue = "–"
                field.textColor = .secondaryLabelColor
                field.toolTip = String(localized: "No figures yet: Claude Code reports them through its status line while it runs under this account.")
            }
        case .sessions:
            switch account.sessions {
            case .shared: field.stringValue = String(localized: "Shared")
            case .missing, .separate:
                field.stringValue = String(localized: "Not shared")
                field.textColor = .secondaryLabelColor
            case .elsewhere:
                field.stringValue = String(localized: "Linked elsewhere")
                field.textColor = .systemOrange
                field.toolTip = String(localized: "projects is a link or file pointing elsewhere; cmds leaves it alone.")
            case .noConfigDir:
                field.stringValue = "–"
            }
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingMiddle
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

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    // MARK: - Actions

    @objc private func addRemoveClicked() {
        addRemove.selectedSegment == 0 ? addAccount() : removeAccount()
    }

    private func addAccount() {
        guard let window else { return }
        let nameField = NSTextField(string: "")
        nameField.placeholderString = "work"
        let pathField = NSTextField(string: "")
        pathField.placeholderString = "~/.claude-work"
        let choose = NSButton(title: String(localized: "Choose…"), target: nil, action: nil)
        choose.bezelStyle = .rounded
        let chooser = FolderChooser(field: pathField)
        choose.target = chooser
        choose.action = #selector(FolderChooser.choose)
        let pathRow = NSStackView(views: [pathField, choose])
        pathRow.spacing = 6
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Name:")), nameField],
            [NSTextField(labelWithString: String(localized: "Config directory:")), pathRow],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 380, height: 56)
        nameField.widthAnchor.constraint(equalToConstant: 160).isActive = true
        pathField.widthAnchor.constraint(equalToConstant: 200).isActive = true

        let alert = NSAlert()
        alert.messageText = String(localized: "Add Claude Account")
        alert.informativeText = String(localized: """
            A folder of its own for each account, e.g. ~/.claude-work. Use ~/.claude for the account plain claude uses. \
            cmds does not sign in: open a workspace with the account, run claude and type /login.
            """)
        alert.accessoryView = grid
        alert.addButton(withTitle: String(localized: "Add"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = nameField
        alert.beginSheetModal(for: window) { [weak self] response in
            withExtendedLifetime(chooser) {}
            guard response == .alertFirstButtonReturn, let self else { return }
            do {
                try self.controller.addAccount(name: nameField.stringValue, configDir: pathField.stringValue)
                self.controller.offerChromeHostRepair(in: self.window)
            } catch {
                self.showError(error)
            }
        }
    }

    private func removeAccount() {
        guard let account = selectedAccount, let window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove “\(account.name)” from cmds?")
        alert.informativeText = String(localized: "Its folder \(account.configDir) and everything in it stay as they are. Panes using it keep running.")
        alert.addButton(withTitle: String(localized: "Remove"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do { try self.controller.removeAccount(name: account.name) } catch { self.showError(error) }
        }
    }

    @objc private func moveAccountUp() { move(by: -1) }
    @objc private func moveAccountDown() { move(by: 1) }

    private func move(by offset: Int) {
        guard let account = selectedAccount else { return }
        let target = table.selectedRow + offset
        guard list.accounts.indices.contains(target) else { return }
        do { try controller.moveAccount(name: account.name, to: target) } catch { showError(error) }
        table.selectRowIndexes([target], byExtendingSelection: false)
    }

    @objc private func clearLimit() {
        guard let account = selectedAccount else { return }
        do { try controller.clearAccountLimit(name: account.name) } catch { showError(error) }
    }

    @objc private func openWorkspace() {
        guard let status = selectedAccount, let account = controller.claudeAccounts.account(named: status.name) else { return }
        controller.createWorkspace(title: "Claude: \(account.name)", account: account)
        NSApp.activate()
        controller.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func signIn() {
        guard let account = selectedAccount else { return }
        do {
            try controller.signInToAccount(name: account.name)
            NSApp.activate()
            controller.window?.makeKeyAndOrderFront(nil)
        } catch {
            showError(error)
        }
    }

    @objc private func setUp() {
        guard let account = selectedAccount else { return }
        ClaudeAccountMenu.confirmSetUp(account.name, controller: controller, in: window)
    }

    /// Share Sessions… from the sidebar's account menu: the window, then its confirmation sheet.
    func showAndShareSessions() {
        showWindow(nil)
        shareSessions()
    }

    @objc private func autoSwitchToggled() {
        controller.setAccountAutoSwitch(autoSwitchCheckbox.state == .on)
    }

    /// Asks before linking: lists what each account's projects folder becomes.
    @objc private func shareSessions() {
        guard let window else { return }
        let steps = controller.accountSharingPlan()
        var lines: [String] = []
        for step in steps {
            switch step.action {
            case .none: lines.append(String(localized: "\(step.account): keeps \(step.projectsPath) (the shared folder)"))
            case .createLink: lines.append(String(localized: "\(step.account): projects becomes a link to the shared folder"))
            case .moveAsideAndLink(let backup):
                lines.append(String(localized: "\(step.account): its projects folder is renamed to \(backup) (kept, not deleted), then linked; its sessions are copied into the shared folder"))
            case .skip(let reason): lines.append(String(localized: "\(step.account): left alone (\(reason))"))
            }
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Share sessions between accounts?")
        alert.informativeText = String(localized: """
            Claude Code keeps each session in its config folder’s projects folder. To continue a session under another \
            account, every account’s projects folder becomes a symbolic link to the first account’s. Sessions kept \
            only in a renamed folder are not resumable from there until you move them back yourself.
            """) + "\n\n" + lines.joined(separator: "\n")
        alert.addButton(withTitle: String(localized: "Share"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do { _ = try self.controller.shareAccountSessions() } catch { self.showError(error) }
            self.refresh()
            self.controller.offerChromeHostRepair(in: self.window)
        }
    }

    /// Share Configuration… (#858): works out the plan off the main thread, shows it, and applies it (again worked out
    /// against the disk) only when the person chooses Share. Never deletes; settings are not touched.
    @objc private func shareConfiguration() {
        guard !sharingConfig else { return }
        let accounts: [(name: String, folder: String)] = controller.claudeAccounts.accounts.map { ($0.name, ClaudeAccounts.expandedPath($0.configDir)) }
        sharingConfig = true
        shareConfigButton.isEnabled = false
        // Many files can take a moment: say what is happening instead of a button that just greys out (#919).
        shareConfigButton.title = String(localized: "Looking at Accounts…", comment: "Claude Accounts: Share Configuration… while the plan is worked out (#919)")
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<ConfigSharing.Plan?, Error> in
                Result {
                    guard let home = try ConfigSharing.home(accounts: accounts) else { return nil }
                    return ConfigSharing.plan(accounts: accounts, home: home)
                }
            }.value
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.finishSharingConfig()
                self.showError(ConfigSharing.SharingError(String(localized: "Share Configuration could not look at the account folders: \(String(describing: error))",
                                                                 comment: "Claude Accounts: working out the plan failed (#919)")))
            case .success(nil):
                self.finishSharingConfig()
                self.showError(ConfigSharing.SharingError(String(localized: "No account folder exists yet: sign in first.")))
            case .success(let plan?): self.confirmShareConfiguration(plan, accounts: accounts)
            }
        }
    }

    private func finishSharingConfig() {
        shareConfigButton.title = String(localized: "Share Configuration…")
        sharingConfig = false
        shareCheckboxTarget = nil
        refresh()
    }

    private func confirmShareConfiguration(_ plan: ConfigSharing.Plan, accounts: [(name: String, folder: String)]) {
        shareConfigButton.title = String(localized: "Share Configuration…")
        // Closed while the plan was worked out: no sheet on a window that is not shown.
        guard let window, window.isVisible else { return finishSharingConfig() }
        let (alert, addImport, ownFiles) = Self.shareConfigurationAlert(plan)
        if let share = alert.buttons.first, !share.isEnabled, ownFiles {
            let enabler = CheckboxEnabler(button: share)
            addImport.target = enabler
            addImport.action = #selector(CheckboxEnabler.toggled(_:))
            shareCheckboxTarget = enabler
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else { return self.finishSharingConfig() }
            let withImport = ownFiles && addImport.state == .on
            let home = (name: plan.home, folder: plan.homeFolder)
            // What Share may do: the steps shown, with own CLAUDE.md files changed when the box was ticked.
            let expected = Self.signature(plan.steps.map { step in
                var step = step
                if withImport, step.action == .keep { step.action = .addImportLine }
                return step
            })
            Task { @MainActor [weak self] in
                let outcome = await Task.detached(priority: .userInitiated) { () -> ConfigSharing.Outcome? in
                    let fresh = ConfigSharing.plan(accounts: accounts, home: home, addImport: withImport)
                    // The folders changed since the sheet was shown: nothing is done the person has not seen.
                    guard Self.signature(fresh.steps) == expected else { return nil }
                    return ConfigSharing.apply(fresh)
                }.value
                guard let self else { return }
                self.finishSharingConfig()
                guard let outcome else {
                    return self.showError(ConfigSharing.SharingError(String(localized: "The account folders changed after the plan was shown, so nothing was done. Choose Share Configuration… again to see the new plan.")))
                }
                let done = outcome.done.filter { ![.none, .keep, .skip].contains($0.action) }.map(Self.describe)
                if let failure = outcome.failure {
                    self.showError(ConfigSharing.SharingError(String(localized: "Sharing stopped: \(failure)") + (done.isEmpty ? "" : "\n\n" + String(localized: "Done before it stopped:") + "\n" + done.joined(separator: "\n"))))
                } else if !done.isEmpty {
                    self.showError(ConfigSharing.SharingError(String(localized: "Configuration shared:") + "\n" + done.joined(separator: "\n")))
                }
            }
        }
    }

    /// Copy Settings… (#858): the sheet with two accounts and the differing settings.json keys, none ticked. To is the
    /// selected account (else the first not at ~/.claude), From the account at ~/.claude (else the first other).
    @objc private func copySettings() {
        guard settingsCopy == nil, let window else { return }
        let sheet = makeSettingsCopySheet()
        guard let sheet else { return }
        settingsCopy = sheet
        copySettingsButton.isEnabled = false
        sheet.reload()
        sheet.alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            let keys = sheet.selectedKeys
            guard response == .alertFirstButtonReturn, !keys.isEmpty, let source = sheet.source, let target = sheet.target else {
                return self.finishSettingsCopy()
            }
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try SettingsKeyCopy.copy(keys: keys, source: source.folder, target: target.folder) }
                }.value
                guard let self else { return }
                self.finishSettingsCopy()
                switch result {
                case .failure(let error):
                    self.showError(ConfigSharing.SharingError(String(localized: "Nothing was copied: \(SettingsCopySheet.message(for: error))")))
                case .success(let copied):
                    var text = String(localized: "Copied to “\(target.name)”: \(ListFormatter.localizedString(byJoining: copied.copied))")
                    if let backup = copied.backup { text += "\n" + String(localized: "The previous file was saved as \(backup).") }
                    self.showError(ConfigSharing.SharingError(text))
                }
            }
        }
    }

    private func makeSettingsCopySheet() -> SettingsCopySheet? {
        let accounts: [SettingsCopySheet.Account] = controller.claudeAccounts.accounts.map { ($0.name, ClaudeAccounts.expandedPath($0.configDir)) }
        guard accounts.count >= 2 else { return nil }
        let plain = ClaudeAccounts.expandedPath("~/.claude")
        // The selected row by name (the table's list may lag the accounts by one refresh); else the first that is
        // not the plain ~/.claude account.
        let selected = selectedAccount.flatMap { status in accounts.firstIndex { $0.name == status.name } }
        let to = selected ?? accounts.indices.first { accounts[$0].folder != plain } ?? 1
        let from = accounts.indices.first { $0 != to && accounts[$0].folder == plain } ?? accounts.indices.first { $0 != to } ?? 0
        return SettingsCopySheet(accounts: accounts, from: from, to: to)
    }

    private func finishSettingsCopy() {
        settingsCopy = nil
        refresh()
    }

    /// The steps as account, item and action, to tell whether a new plan does what the sheet showed.
    nonisolated static func signature(_ steps: [ConfigSharing.Step]) -> [String] {
        steps.map { "\($0.account)\u{0}\($0.item)\u{0}\($0.action.rawValue)" }
    }

    /// The confirmation sheet for `plan`, its "add import" checkbox, and whether that is shown (own CLAUDE.md files).
    static func shareConfigurationAlert(_ plan: ConfigSharing.Plan) -> (NSAlert, NSButton, Bool) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Share configuration with “\(plan.home)”?")
        let pending = plan.steps.filter { ![.none, .skip, .keep].contains($0.action) }
        let lines = plan.steps.map(Self.describe)
        alert.informativeText = String(localized: """
            Each account gets the home account’s instructions: its agents, skills, commands and output-styles folders \
            become links to the home’s, and a CLAUDE.md imports the home’s. A folder of its own is renamed with a date \
            and kept, and what the home lacks is copied into the home; files that differ are listed, not copied. Settings, \
            plugins and sign-ins are not touched. Nothing is deleted.
            """) + "\n\n" + (lines.isEmpty ? String(localized: "No other account has these items yet.") : lines.joined(separator: "\n"))
        let addImport = NSButton(checkboxWithTitle: String(localized: "Also put the import at the top of CLAUDE.md files of their own (a copy is saved first)"),
                                 target: nil, action: nil)
        let ownFiles = plan.steps.contains { $0.action == .keep }
        if ownFiles { alert.accessoryView = addImport }
        alert.addButton(withTitle: String(localized: "Share"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        // Only own CLAUDE.md files: Share comes on with the checkbox (`CheckboxEnabler`).
        alert.buttons.first?.isEnabled = !pending.isEmpty
        return (alert, addImport, ownFiles)
    }

    #if DEBUG
    /// Tests only: the window's content and the Share Configuration sheet for the current accounts, drawn off screen.
    func debugSnapshots(dark: Bool) -> (window: Data?, sheet: Data?, copySettings: Data?) {
        refresh()
        var copyPNG: Data?
        if let sheet = makeSettingsCopySheet(), let source = sheet.source, let target = sheet.target {
            sheet.show(Result { try SettingsKeyCopy.differences(source: source.folder, target: target.folder) })
            sheet.alert.layout()
            copyPNG = sheet.alert.window.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
        }
        let windowPNG = window?.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
        let accounts: [(name: String, folder: String)] = controller.claudeAccounts.accounts.map { ($0.name, ClaudeAccounts.expandedPath($0.configDir)) }
        guard let home = (try? ConfigSharing.home(accounts: accounts)) ?? nil else { return (windowPNG, nil, copyPNG) }
        let (alert, _, _) = Self.shareConfigurationAlert(ConfigSharing.plan(accounts: accounts, home: home))
        alert.layout()
        return (windowPNG, alert.window.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }, copyPNG)
    }
    #endif

    /// One line of the plan, for the confirmation sheet.
    private static func describe(_ step: ConfigSharing.Step) -> String {
        let item = "\(step.account) · \(step.item)"
        switch step.action {
        case .none: return String(localized: "\(item): shared already")
        case .link: return String(localized: "\(item): becomes a link to the home’s")
        case .moveAside:
            var line = String(localized: "\(item): renamed to \(step.backup ?? "") (kept), then linked")
            if let copies = step.copies, !copies.isEmpty { line += String(localized: "; \(copies.count) copied into the home") }
            if let conflicts = step.conflicts, !conflicts.isEmpty {
                line += String(localized: "; differ, not copied: \(conflicts.prefix(5).joined(separator: ", "))")
                if conflicts.count > 5 { line += String(localized: " and \(conflicts.count - 5) more") }
            }
            return line
        case .addImportFile: return String(localized: "\(item): a new one that imports the home’s")
        case .addImportLine: return String(localized: "\(item): import put at its top after a copy is saved")
        case .keep: return String(localized: "\(item): its own, left as it is")
        case .skip: return String(localized: "\(item): left alone (\(step.reason ?? ""))")
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Claude Accounts")
        alert.informativeText = (error as? RPCError)?.message ?? "\(error)"
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

/// The Add sheet's Choose… button: picks a folder (hidden ones shown, since config folders start with a dot).
@MainActor
private final class FolderChooser: NSObject {
    let field: NSTextField
    init(field: NSTextField) { self.field = field }

    @objc func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = NSHomeDirectory()
        field.stringValue = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }
}

/// Turns a button on while a checkbox is ticked (the Share Configuration sheet's Share, when the import is all it does).
@MainActor
final class CheckboxEnabler: NSObject {
    private weak var button: NSButton?
    init(button: NSButton) { self.button = button }
    @objc func toggled(_ sender: NSButton) { button?.isEnabled = sender.state == .on }
}
