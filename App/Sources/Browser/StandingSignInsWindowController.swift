import AppKit
import CmdsCore

/// Settings › Browser › Password Confirmations Without Asking… (#1342): which pages cmds signs in to by itself. Removing needs nothing, resuming needs Touch ID.
@MainActor
final class StandingSignInsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = StandingSignInsWindowController()

    private let table = NSTableView()
    private let resumeButton = NSButton(title: String(localized: "Resume…", comment: "Password Confirmations Without Asking (#1342)"), target: nil, action: nil)
    private let removeButton = NSButton(title: String(localized: "Remove"), target: nil, action: nil)
    private let emptyLabel = NSTextField(labelWithString: "")
    private var entries: [StandingSignIn] = []

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 360), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.title = String(localized: "Password Confirmations Without Asking", comment: "window title (#1342)")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.standingSignIns")
        window.minSize = NSSize(width: 560, height: 260)
        super.init(window: window)
        build()
        NotificationCenter.default.addObserver(forName: StandingSignIns.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StandingSignInsWindowController.shared.reload() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        reload()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        guard let content = window?.contentView else { return }
        for (id, title, width) in [("site", String(localized: "Site"), 170.0), ("user", String(localized: "User Name"), 130), ("where", String(localized: "Workspace and Login Profile", comment: "Password Confirmations Without Asking (#1342): column"), 200),
                                   ("state", String(localized: "Status"), 180)] {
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
        let note = NSTextField(wrappingLabelWithString: String(localized: "When one of these pages asks for your password again, agents of the workspace, and any program that runs as your Mac user and controls cmds, can have it confirmed without asking you. cmds never gives them the password. To add one, open the page in a browser pane while it asks, and choose Confirm Password Without Asking… from the key button. The permission ends when the password saved in cmds changes.", comment: "Password Confirmations Without Asking (#1342)"))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for (button, action) in [(resumeButton, #selector(resumeClicked)), (removeButton, #selector(removeClicked))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        let buttons = NSStackView(views: [resumeButton, removeButton])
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
    }

    func reload() {
        let selected = self.selected?.id
        entries = StandingSignIns.shared.entries.sorted { ($0.site, $0.username) < ($1.site, $1.username) }
        genuine = Dictionary(entries.map { ($0.id, StandingSignIns.isGenuine($0)) }, uniquingKeysWith: { $1 })
        table.reloadData()
        if let row = entries.firstIndex(where: { $0.id == selected }) { table.selectRowIndexes([row], byExtendingSelection: false) }
        emptyLabel.isHidden = !entries.isEmpty
        emptyLabel.stringValue = StandingSignIns.shared.isReadable ? String(localized: "No page is allowed: cmds asks you every time.", comment: "Password Confirmations Without Asking (#1342): the list is empty")
            : String(localized: "The Keychain cannot be read now.", comment: "Password Confirmations Without Asking (#1342): in place of the list")
        updateButtons()
    }

    /// Read once for each `reload`, not for each row that is drawn: it asks the Keychain.
    private var genuine: [UUID: Bool?] = [:]

    private var selected: StandingSignIn? { entries.indices.contains(table.selectedRow) ? entries[table.selectedRow] : nil }

    private func updateButtons() {
        removeButton.isEnabled = selected != nil
        resumeButton.isEnabled = selected.map { StandingSignIns.shared.isStopped($0) != nil && genuine[$0.id] == .some(true) } ?? false
    }

    private func status(_ entry: StandingSignIn) -> String {
        guard genuine[entry.id] != .some(false) else { return String(localized: "Ended: the saved password changed", comment: "Password Confirmations Without Asking (#1342)") }
        switch StandingSignIns.shared.isStopped(entry) {
        case nil:
            if let last = entry.lastUnsure, entry.lastDone.map({ $0 < last }) ?? true {
                return String(localized: "Sent \(last.formatted(date: .abbreviated, time: .shortened)), not checked", comment: "Password Confirmations Without Asking (#1342): whether it got through is not known")
            }
            guard let last = entry.lastDone else { return String(localized: "Not used yet", comment: "Password Confirmations Without Asking (#1342)") }
            return String(localized: "Last used \(last.formatted(date: .abbreviated, time: .shortened))", comment: "Password Confirmations Without Asking (#1342)")
        case .failed: return String(localized: "Stopped: a try did not get through", comment: "Password Confirmations Without Asking (#1342)")
        case .unsure: return String(localized: "Stopped: three times not known whether it got through", comment: "Password Confirmations Without Asking (#1342)")
        case .interrupted: return String(localized: "Stopped: cmds ended during a try", comment: "Password Confirmations Without Asking (#1342)")
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "site": text = entry.site.display
        case "user": text = entry.username.isEmpty ? String(localized: "(no user name)") : entry.username
        case "where":
            let workspaces = entry.workspaces.map { id in AppController.shared.workspaces.first { $0.standingSignInID == id }?.displayTitle ?? String(localized: "(closed workspace)", comment: "Password Confirmations Without Asking (#1342)") }.sorted()
            let outside = entry.outsideTerminals ? [String(localized: "Any program", comment: "Password Confirmations Without Asking (#1342)")] : []
            text = (outside + workspaces + [BrowserProfiles.name(ofStore: entry.profile) ?? String(localized: "(removed profile)", comment: "Password Confirmations Without Asking (#1342)")]).joined(separator: " · ")
        default: text = status(entry)
        }
        let field = NSTextField(labelWithString: text)
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = tableColumn?.identifier.rawValue == "site" ? entry.page.absoluteString : text
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    @objc private func resumeClicked() {
        guard let entry = selected else { return }
        Task {
            guard await BrowserPane.confirmStandingSignIn(entry.site) else { return }
            if !StandingSignIns.shared.resume(entry.id) { NSSound.beep() }
        }
    }

    @objc private func removeClicked() {
        guard let entry = selected else { return }
        if !StandingSignIns.shared.remove(entry.id) { NSSound.beep() }
    }
}
