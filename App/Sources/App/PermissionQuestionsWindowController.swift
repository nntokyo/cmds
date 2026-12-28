import AppKit
import CmdsCore

/// Window › Permission Questions (#1363): which of Claude Code's permission questions came most in the last seven days, and a rule for those
/// that may have one. Only a press here writes to Claude Code's settings; the CLI, the socket and MCP cannot.
@MainActor
final class PermissionQuestionsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = PermissionQuestionsWindowController()
    nonisolated static let store = PermissionQuestionStore(url: CmdsEnv.supportDirectoryURL().appendingPathComponent(PermissionQuestionStore.fileName))

    private let table = NSTableView()
    private let addButton = NSButton(title: String(localized: "Allow in Claude Code…", comment: "Permission Questions (#1363)"), target: nil, action: nil)
    private let copyButton = NSButton(title: String(localized: "Copy Rule", comment: "Permission Questions (#1363)"), target: nil, action: nil)
    private let clearButton = NSButton(title: String(localized: "Clear List", comment: "Permission Questions (#1363)"), target: nil, action: nil)
    private let emptyLabel = NSTextField(labelWithString: String(localized: "No permission question was recorded in the last 7 days.", comment: "Permission Questions (#1363)"))
    private var rows: [PermissionQuestionLog.Row] = []

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.title = String(localized: "Permission Questions", comment: "Window menu and window title (#1363)")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.permissionQuestions")
        window.minSize = NSSize(width: 520, height: 300)
        super.init(window: window)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        reload()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    #if DEBUG
    /// The window's content, not on the screen (tests). The rows come a moment later: ask twice.
    func debugView(select row: Int?) -> NSView? {
        reload()
        if let row, rows.indices.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        return window?.contentView
    }
    #endif

    private func build() {
        guard let content = window?.contentView else { return }
        for (id, title, width) in [("count", String(localized: "Times", comment: "Permission Questions (#1363): column"), 60.0), ("what", String(localized: "Question", comment: "Permission Questions (#1363): column"), 200), ("rule", String(localized: "Possible Rule", comment: "Permission Questions (#1363): column"), 320)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let note = NSTextField(wrappingLabelWithString: String(localized: "What Claude Code asked permission for most in the last 7 days. cmds never answers for you. It keeps only the tool, the program's name and the account's folder, and the command where a rule is possible, on this Mac. Rules are offered only for certain exact commands that read, test or build. Even these can start other programs: the project's files or git's settings name them.", comment: "Permission Questions (#1363)"))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for (button, action) in [(addButton, #selector(addClicked)), (copyButton, #selector(copyClicked)), (clearButton, #selector(clearClicked))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        let buttons = NSStackView(views: [addButton, copyButton, clearButton])
        emptyLabel.textColor = .secondaryLabelColor
        for view in [note, scroll, buttons, emptyLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            note.topAnchor.constraint(equalTo: content.topAnchor, constant: 16), note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), note.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 12), scroll.leadingAnchor.constraint(equalTo: note.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: note.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12), buttons.leadingAnchor.constraint(equalTo: note.leadingAnchor), buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)])
        updateButtons()
    }

    private func reload() {
        Task { @MainActor in
            rows = await Self.store.rows(now: Date())
            table.reloadData()
            emptyLabel.isHidden = !rows.isEmpty
            updateButtons()
        }
    }

    private var selected: PermissionQuestionLog.Row? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    private func updateButtons() {
        addButton.isEnabled = selected?.rule != nil
        copyButton.isEnabled = selected?.rule != nil
        clearButton.isEnabled = !rows.isEmpty
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let entry = rows[row]
        let field: NSTextField
        switch tableColumn?.identifier.rawValue {
        case "count": field = NSTextField(labelWithString: "\(entry.count)")
        case "what": field = NSTextField(labelWithString: entry.about.map { "\(entry.tool): \($0)" } ?? entry.tool)
        default:
            field = NSTextField(labelWithString: entry.rule ?? String(localized: "None: answer it yourself", comment: "Permission Questions (#1363): no rule is offered"))
            if entry.rule == nil { field.textColor = .secondaryLabelColor } else { field.font = .monospacedSystemFont(ofSize: 11, weight: .regular) }
        }
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = field.stringValue
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    @objc private func copyClicked() {
        guard let rule = selected?.rule else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rule, forType: .string)
    }

    @objc private func clearClicked() {
        Self.store.clear()
        reload()
    }

    /// Shows the exact line, where it goes, and what it means, before anything is written.
    @objc private func addClicked() {
        guard let entry = selected, let rule = entry.rule, let window else { return }
        // Claude Code's own folder first, then the other accounts'.
        let home = ("~/.claude" as NSString).expandingTildeInPath
        let accounts = [("Claude Code", home)] + AppController.shared.claudeAccounts.accounts.map { ($0.name, ClaudeAccounts.expandedPath($0.configDir)) }.filter { $0.1 != home }
        let alert = NSAlert()
        alert.messageText = String(localized: "Let Claude Code run this without asking?", comment: "Permission Questions (#1363)")
        alert.informativeText = String(localized: "This line is added to “permissions.allow” in settings.json of the account below:\n\n\(rule)\n\nIt holds for this exact command, in every folder. A copy of the file is kept beside it. To take it back, remove the line or use /permissions in Claude Code.", comment: "Permission Questions (#1363)")
        switch PermissionQuestion.starts(rule: rule) {
        case .gitPrograms:
            alert.alertStyle = .warning
            alert.informativeText += "\n\n" + String(localized: "git may start programs that the git settings of the folder name, also in a folder you got from somebody else.", comment: "Permission Questions (#1363): a rule for a git command")
        case .projectFiles:
            alert.alertStyle = .warning
            alert.informativeText += "\n\n" + String(localized: "This command runs what the project's files say. An agent that may edit those files can then make it do anything, without a question.", comment: "Permission Questions (#1363): a rule for a test or a build")
        case nil: break
        }
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        for (name, folder) in accounts {
            menu.addItem(withTitle: "\(name) — \((folder as NSString).abbreviatingWithTildeInPath)")
            menu.lastItem?.representedObject = folder
        }
        // The account that asked.
        if let folder = entry.folder.map({ ($0 as NSString).standardizingPath }),
           let index = accounts.firstIndex(where: { ($0.1 as NSString).standardizingPath == folder }) { menu.selectItem(at: index) }
        alert.accessoryView = menu
        // Return must not add a rule.
        let add = alert.addButton(withTitle: String(localized: "Add Rule", comment: "Permission Questions (#1363)"))
        add.keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\r"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let folder = menu.selectedItem?.representedObject as? String else { return }
            Task { @MainActor in
                let result = await Task.detached { Result { try SettingsKeyCopy.allow(rule: rule, in: folder) } }.value
                self?.show(result)
            }
        }
    }

    private func show(_ result: Result<Bool, Error>) {
        guard let window else { return }
        let alert = NSAlert()
        switch result {
        case .success(true): alert.messageText = String(localized: "The rule was added.", comment: "Permission Questions (#1363)")
        case .success(false): alert.messageText = String(localized: "The rule was there already.", comment: "Permission Questions (#1363)")
        case .failure(let error):
            alert.alertStyle = .warning
            alert.messageText = String(localized: "The rule was not added.", comment: "Permission Questions (#1363)")
            alert.informativeText = "\(error)"
        }
        alert.beginSheetModal(for: window)
    }
}
