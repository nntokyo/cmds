import AppKit
import CmdsCore

/// Settings › Browser › Saved Passwords… (also the key button's menu, #503): the sites and user names browser panes
/// saved in the Keychain, with Remove. Passwords are never shown here; Keychain Access shows them after asking.
@MainActor
final class BrowserPasswordsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = BrowserPasswordsWindowController()

    private let table = NSTableView()
    private let removeButton = NSButton(title: String(localized: "Remove"), target: nil, action: nil)
    private let emptyLabel = NSTextField(labelWithString: String(localized: "No saved passwords"))
    private var entries: [BrowserPasswordStore.Entry] = []

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.title = String(localized: "Saved Passwords")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.savedPasswords")
        window.minSize = NSSize(width: 380, height: 240)
        super.init(window: window)
        window.delegate = self
        build()
        NotificationCenter.default.addObserver(forName: BrowserPane.passwordsDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BrowserPasswordsWindowController.shared.reload() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        reload()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        for (id, title, width) in [("site", String(localized: "Site"), 220.0), ("user", String(localized: "User Name"), 200.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityIdentifier("savedPasswords.table")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        removeButton.bezelStyle = .rounded
        let note = NSTextField(wrappingLabelWithString: String(localized: "Passwords that browser panes saved in your login Keychain. They are shared by every login profile of this Mac user. Keychain Access shows them as “<site> (cmds)”."))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        emptyLabel.textColor = .secondaryLabelColor
        for view in [scroll, removeButton, note, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            window?.contentView?.addSubview(view)
        }
        guard let content = window?.contentView else { return }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            note.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            note.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            removeButton.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            removeButton.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 8),
            removeButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    func reload() {
        entries = BrowserPasswordStore.all()
        table.reloadData()
        emptyLabel.isHidden = !entries.isEmpty
        updateButtons()
    }

    private func updateButtons() { removeButton.isEnabled = !table.selectedRowIndexes.isEmpty }

    @objc private func removeClicked() {
        let chosen = table.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        guard !chosen.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.messageText = chosen.count == 1
            ? String(localized: "Remove the password for \(chosen[0].site.display)?")
            : String(localized: "Remove \(chosen.count) passwords?")
        alert.informativeText = String(localized: "They are removed from your Keychain.")
        alert.addButton(withTitle: String(localized: "Remove"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                for entry in chosen { BrowserPasswordStore.delete(entry) }
                NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        let text = tableColumn?.identifier.rawValue == "site" ? entry.site.display
            : (entry.username.isEmpty ? String(localized: "(no user name)") : entry.username)
        let field = NSTextField(labelWithString: text)
        field.lineBreakMode = .byTruncatingMiddle
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    #if DEBUG
    /// Tests only: the rows shown.
    var debugRows: [String] { entries.map { "\($0.site.origin) \($0.username)" } }
    #endif
}
