import AppKit
import CmdsCore
import LocalAuthentication
import UniformTypeIdentifiers

/// Settings › Browser › Saved Passwords… (also the key button's menu, #503): the password manager of browser panes.
/// Lists the sites and user names saved in the Keychain (search, sort by site, user name or last change), and adds,
/// edits, removes, shows, copies, imports and exports them.
///
/// Security: a password is read only after Touch ID or the Mac's password, every time (Show, Copy, Edit, Export,
/// Import); a shown password is hidden again after `revealSeconds`; a copied one is marked concealed (clipboard
/// managers skip it) and cleared after `clipboardSeconds` unless something else was copied. The window and its sheets
/// are left out of screenshots and screen recordings (`sharingType = .none`), so an agent's screenshot never shows a
/// password. None of this is reachable from the socket API, the CLI or MCP; nothing logs a password. Export writes a
/// plain-text CSV only after a warning, readable by the user alone (0600).
@MainActor
final class BrowserPasswordsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate,
                                              NSSearchFieldDelegate {
    static let shared = BrowserPasswordsWindowController()
    static let revealSeconds: TimeInterval = 30
    static let clipboardSeconds: TimeInterval = 60

    private let table = NSTableView()
    private let search = NSSearchField()
    private let addButton = NSButton(title: String(localized: "Add…", comment: "Saved Passwords"), target: nil, action: nil)
    private let editButton = NSButton(title: String(localized: "Edit…", comment: "Saved Passwords"), target: nil, action: nil)
    private let removeButton = NSButton(title: String(localized: "Remove"), target: nil, action: nil)
    private let showButton = NSButton(title: String(localized: "Show…", comment: "Saved Passwords: show a password"), target: nil, action: nil)
    private let copyButton = NSButton(title: String(localized: "Copy Password", comment: "Saved Passwords"), target: nil, action: nil)
    private let moreButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let emptyLabel = NSTextField(labelWithString: String(localized: "No saved passwords"))
    private var entries: [BrowserPasswordStore.Entry] = []
    private var shown: [BrowserPasswordStore.Entry] = []
    private var clipboardClear: Task<Void, Never>?
    /// The clipboard's change count right after Copy Password (nil: nothing of ours is there).
    private var copiedChangeCount: Int?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.title = String(localized: "Saved Passwords")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.savedPasswords")
        window.minSize = NSSize(width: 560, height: 300)
        window.sharingType = .none
        super.init(window: window)
        window.delegate = self
        build()
        NotificationCenter.default.addObserver(forName: BrowserPane.passwordsDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BrowserPasswordsWindowController.shared.reload() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BrowserPasswordsWindowController.shared.clearCopiedPassword() }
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

    // MARK: - Layout

    private func build() {
        for (id, title, width) in [("site", String(localized: "Site"), 230.0), ("user", String(localized: "User Name"), 220.0),
                                   ("modified", String(localized: "Changed", comment: "Saved Passwords: column, last change"), 130.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id != "modified")
            table.addTableColumn(column)
        }
        table.sortDescriptors = [NSSortDescriptor(key: "site", ascending: true)]
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.doubleAction = #selector(editClicked)
        table.target = self
        table.setAccessibilityIdentifier("savedPasswords.table")
        search.placeholderString = String(localized: "Search sites and user names", comment: "Saved Passwords")
        search.delegate = self
        search.setAccessibilityIdentifier("savedPasswords.search")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        for (button, action) in [(addButton, #selector(addClicked)), (editButton, #selector(editClicked)),
                                 (removeButton, #selector(removeClicked)), (showButton, #selector(showClicked)),
                                 (copyButton, #selector(copyClicked))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        moreButton.addItem(withTitle: String(localized: "Import / Export", comment: "Saved Passwords: menu"))
        moreButton.addItem(withTitle: String(localized: "Import from CSV…", comment: "Saved Passwords"))
        moreButton.lastItem?.target = self
        moreButton.lastItem?.action = #selector(importClicked)
        moreButton.addItem(withTitle: String(localized: "Export to CSV…", comment: "Saved Passwords"))
        moreButton.lastItem?.target = self
        moreButton.lastItem?.action = #selector(exportClicked)
        let buttons = NSStackView(views: [addButton, editButton, removeButton, NSView(), showButton, copyButton, moreButton])
        buttons.orientation = .horizontal
        let note = NSTextField(wrappingLabelWithString: String(localized: "Passwords that browser panes saved in your login Keychain. They are shared by every login profile of this Mac user. Showing, copying, editing or exporting one asks for Touch ID or your password. This window is left out of screenshots. Keychain Access shows them as “<site> (cmds)”."))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        emptyLabel.textColor = .secondaryLabelColor
        guard let content = window?.contentView else { return }
        let stack = NSStackView(views: [search, scroll, buttons, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        content.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        for view in [search, scroll, buttons, note] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }

    // MARK: - Data

    func reload() {
        let selected = Set(selection)
        entries = BrowserPasswordStore.all()
        applyFilter()
        let rows = IndexSet(shown.indices.filter { selected.contains(shown[$0]) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        updateButtons()
    }

    private func applyFilter() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        var list = query.isEmpty ? entries : entries.filter {
            $0.site.display.lowercased().contains(query) || $0.username.lowercased().contains(query)
        }
        let sort = table.sortDescriptors.first
        let ascending = sort?.ascending ?? true
        switch sort?.key {
        case "user": list.sort { ($0.username.lowercased(), $0.site) < ($1.username.lowercased(), $1.site) }
        case "modified": list.sort { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }
        default: list.sort()
        }
        shown = ascending ? list : list.reversed()
        table.reloadData()
        emptyLabel.isHidden = !entries.isEmpty
    }

    private var selection: [BrowserPasswordStore.Entry] {
        table.selectedRowIndexes.compactMap { shown.indices.contains($0) ? shown[$0] : nil }
    }

    private func updateButtons() {
        let count = table.selectedRowIndexes.count
        removeButton.isEnabled = count > 0
        for button in [editButton, showButton, copyButton] { button.isEnabled = count == 1 }
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilter()
        updateButtons()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard shown.indices.contains(row) else { return nil }
        let entry = shown[row]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "site": text = entry.site.display
        case "user": text = entry.username.isEmpty ? String(localized: "(no user name)") : entry.username
        default: text = entry.modified.map { $0.formatted(date: .numeric, time: .shortened) } ?? "—"
        }
        let field = NSTextField(labelWithString: text)
        field.lineBreakMode = .byTruncatingMiddle
        if tableColumn?.identifier.rawValue == "modified" { field.textColor = .secondaryLabelColor }
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        applyFilter()
    }

    // MARK: - Authentication

    /// Touch ID or the Mac's password, every time a password is read (`reason` completes macOS' "cmds is trying to …").
    static func authorize(_ reason: String) async -> Bool {
        let context = LAContext()
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    // MARK: - Actions

    @objc private func addClicked() {
        guard let window else { return }
        PasswordEditSheet(title: String(localized: "Add Password", comment: "Saved Passwords"), record: nil) { record in
            if BrowserPasswordStore.exists(record.site, username: record.username) {
                return String(localized: "A password for this site and user name is already saved. Edit that one instead.", comment: "Saved Passwords")
            }
            guard BrowserPasswordStore.update(BrowserPasswordStore.Entry(site: record.site, username: record.username), to: record) else {
                return String(localized: "The Keychain did not save the password.")
            }
            NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
            return nil
        }.begin(on: window)
    }

    @objc private func editClicked() {
        guard let entry = selection.first, selection.count == 1, let window else { return }
        Task {
            guard await Self.authorize(String(localized: "edit the password for \(entry.site.display)",
                                              comment: "Touch ID prompt; macOS shows it after “cmds is trying to”")),
                  let password = BrowserPasswordStore.password(for: entry.site, username: entry.username) else { return }
            let record = PasswordRecord(site: entry.site, username: entry.username, password: password)
            PasswordEditSheet(title: String(localized: "Edit Password", comment: "Saved Passwords"), record: record) { changed in
                let moved = changed.site != entry.site || changed.username != entry.username
                if moved, BrowserPasswordStore.exists(changed.site, username: changed.username) {
                    return String(localized: "A password for this site and user name is already saved. Edit that one instead.", comment: "Saved Passwords")
                }
                guard BrowserPasswordStore.update(entry, to: changed) else {
                    return String(localized: "The Keychain did not save the password.")
                }
                NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
                return nil
            }.begin(on: window)
        }
    }

    @objc private func removeClicked() {
        let chosen = selection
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

    @objc private func showClicked() {
        guard let entry = selection.first, selection.count == 1, let window else { return }
        Task {
            guard await Self.authorize(String(localized: "show the password for \(entry.site.display)",
                                              comment: "Touch ID prompt; macOS shows it after “cmds is trying to”")),
                  let password = BrowserPasswordStore.password(for: entry.site, username: entry.username) else { return }
            let alert = NSAlert()
            alert.messageText = entry.username.isEmpty ? entry.site.display : "\(entry.username) — \(entry.site.display)"
            let field = NSTextField(labelWithString: password)
            field.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
            field.isSelectable = true
            field.lineBreakMode = .byCharWrapping
            field.preferredMaxLayoutWidth = 320
            field.frame = NSRect(x: 0, y: 0, width: 320, height: 44)
            alert.accessoryView = field
            alert.informativeText = String(localized: "Hidden again in \(Int(Self.revealSeconds)) seconds.", comment: "Saved Passwords: shown password")
            alert.addButton(withTitle: String(localized: "Done"))
            alert.window.sharingType = .none
            alert.beginSheetModal(for: window) { _ in }
            let sheet = alert.window
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.revealSeconds))
                field.stringValue = ""
                if window.attachedSheet === sheet { window.endSheet(sheet) }
            }
        }
    }

    @objc private func copyClicked() {
        guard let entry = selection.first, selection.count == 1 else { return }
        Task {
            guard await Self.authorize(String(localized: "copy the password for \(entry.site.display)",
                                              comment: "Touch ID prompt; macOS shows it after “cmds is trying to”")),
                  let password = BrowserPasswordStore.password(for: entry.site, username: entry.username) else { return }
            copyConcealed(password)
        }
    }

    /// Puts `password` on the clipboard marked concealed and transient (clipboard history apps skip such items) and
    /// clears it after `clipboardSeconds` unless something else was copied since.
    private func copyConcealed(_ password: String) {
        let board = NSPasteboard.general
        // This Mac only: not to the iPhone or iPad by Universal Clipboard, where the clearing below cannot reach.
        board.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(password, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        board.writeObjects([item])
        let count = board.changeCount
        copiedChangeCount = count
        clipboardClear?.cancel()
        clipboardClear = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.clipboardSeconds))
            guard !Task.isCancelled, board.changeCount == count else { return }
            board.clearContents()
            self.copiedChangeCount = nil
        }
    }

    /// Clears a copied password that is still on the clipboard (cmds quits before `clipboardSeconds`).
    func clearCopiedPassword() {
        guard let count = copiedChangeCount, NSPasteboard.general.changeCount == count else { return }
        NSPasteboard.general.clearContents()
        copiedChangeCount = nil
    }

    // MARK: - Import and export

    @objc private func importClicked() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.message = String(localized: "Choose a passwords CSV file exported from Chrome, Safari, Firefox, Edge, Bitwarden or 1Password.", comment: "Saved Passwords: import")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self.importFile(url) }
        }
    }

    /// Reads a regular file of at most `PasswordCSV.maxBytes` (a link or a device is refused).
    nonisolated static func readImportFile(_ url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) <= PasswordCSV.maxBytes else {
            throw PasswordCSV.Problem.notAPasswordFile
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: PasswordCSV.maxBytes + 1) ?? Data()
        guard data.count <= PasswordCSV.maxBytes, let text = String(data: data, encoding: .utf8) else {
            throw PasswordCSV.Problem.notAPasswordFile
        }
        return text
    }

    private func importFile(_ url: URL) {
        guard let window else { return }
        Task {
            // Read and parsed off the main thread: a large file does not stop the app.
            let result = await Task.detached { () -> PasswordCSV.Parsed? in
                try? PasswordCSV.parse(Self.readImportFile(url))
            }.value
            guard let parsed = result else {
                let alert = NSAlert()
                alert.messageText = String(localized: "This file has no passwords cmds can read.", comment: "Saved Passwords: import")
                alert.informativeText = String(localized: "Use a CSV file with url, username and password columns, as browsers export them.", comment: "Saved Passwords: import")
                await alert.beginSheetModal(for: window)
                return
            }
            // Reading the saved passwords to compare them, and possibly replacing them: the owner confirms first.
            guard await Self.authorize(String(localized: "import passwords", comment: "Touch ID prompt; macOS shows it after “cmds is trying to”")) else { return }
            let plan = BrowserPasswordStore.classify(parsed.records)
            var toSave: [PasswordRecord] = []
            // What would be added, by site, before anything is saved: a file made by someone else (a page, an agent)
            // could add accounts of theirs for real sites, which would then be offered for filling.
            if !plan.new.isEmpty {
                let sites = Array(Set(plan.new.map(\.site.display))).sorted()
                let shown = sites.prefix(12).joined(separator: ", ") + (sites.count > 12 ? " …" : "")
                let alert = NSAlert()
                alert.messageText = String(localized: "Add \(plan.new.count) passwords for \(sites.count) sites?", comment: "Saved Passwords: import")
                alert.informativeText = shown + "\n\n" + String(localized: "Import only a file you exported yourself.", comment: "Saved Passwords: import")
                alert.addButton(withTitle: String(localized: "Add", comment: "Saved Passwords: import"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
                toSave = plan.new
            }
            if !plan.changed.isEmpty {
                let alert = NSAlert()
                alert.messageText = String(localized: "\(plan.changed.count) passwords in the file differ from the saved ones.", comment: "Saved Passwords: import")
                alert.informativeText = String(localized: "Replace the saved passwords with the file's, or keep the saved ones?", comment: "Saved Passwords: import")
                alert.addButton(withTitle: String(localized: "Keep Saved", comment: "Saved Passwords: import"))
                alert.addButton(withTitle: String(localized: "Replace", comment: "Saved Passwords: import"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                let response = await alert.beginSheetModal(for: window)
                if response == .alertThirdButtonReturn { return }
                if response == .alertSecondButtonReturn { toSave += plan.changed }
            }
            let saved = BrowserPasswordStore.save(toSave)
            NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
            let done = NSAlert()
            done.messageText = String(localized: "Imported \(saved) passwords.", comment: "Saved Passwords: import")
            var details: [String] = []
            if plan.same > 0 { details.append(String(localized: "\(plan.same) were already saved.", comment: "Saved Passwords: import")) }
            if parsed.skipped > 0 {
                details.append(String(localized: "\(parsed.skipped) rows were skipped (no password, or a site that is not https).", comment: "Saved Passwords: import"))
            }
            if parsed.truncated > 0 {
                details.append(String(localized: "\(parsed.truncated) rows after the first \(PasswordCSV.maxRows) were not read.", comment: "Saved Passwords: import"))
            }
            details.append(String(localized: "The CSV file holds your passwords as plain text. Move it to the Trash when you no longer need it.", comment: "Saved Passwords: import"))
            done.informativeText = details.joined(separator: " ")
            done.addButton(withTitle: String(localized: "Move File to Trash", comment: "Saved Passwords: import"))
            done.addButton(withTitle: String(localized: "Keep File", comment: "Saved Passwords: import"))
            if await done.beginSheetModal(for: window) == .alertFirstButtonReturn {
                try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
        }
    }

    @objc private func exportClicked() {
        guard let window, !entries.isEmpty else { return }
        let warning = NSAlert()
        warning.alertStyle = .warning
        warning.messageText = String(localized: "Export \(entries.count) passwords as plain text?", comment: "Saved Passwords: export")
        warning.informativeText = String(localized: "Anyone or any app that can read the file, agents included, sees every password in it. Keep it out of shared and synced folders, do not open it in a spreadsheet app, and delete it after you import it elsewhere.", comment: "Saved Passwords: export")
        warning.addButton(withTitle: String(localized: "Export…", comment: "Saved Passwords: export"))
        warning.addButton(withTitle: String(localized: "Cancel"))
        warning.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            _ = MainActor.assumeIsolated {
                Task { @MainActor in
                    guard await Self.authorize(String(localized: "export your saved passwords", comment: "Touch ID prompt; macOS shows it after “cmds is trying to”")) else { return }
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.commaSeparatedText]
                    panel.nameFieldStringValue = String(localized: "cmds Passwords.csv", comment: "Saved Passwords: export file name")
                    guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
                    do {
                        _ = try Self.export(to: url)
                    } catch {
                        let alert = NSAlert()
                        alert.messageText = String(localized: "The passwords could not be exported.", comment: "Saved Passwords: export")
                        alert.informativeText = error.localizedDescription
                        await alert.beginSheetModal(for: window)
                    }
                }
            }
        }
    }

    /// Writes every saved password to `url` as Chrome's CSV, readable and writable by the user alone from the first
    /// byte: a new temporary file beside it made with mode 0600 (never following a link), written and synced, then
    /// renamed over `url` (the save panel asked before replacing a file). How many.
    static func export(to url: URL) throws -> Int {
        let records = BrowserPasswordStore.allRecords()
        let data = Data(PasswordCSV.export(records).utf8)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var written = false
        defer {
            if !written { unlink(temporary.path) }
        }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            fchmod(fd, 0o600)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        }
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        written = true
        return records.count
    }

    #if DEBUG
    /// Tests only: the rows shown.
    var debugRows: [String] { shown.map { "\($0.site.origin) \($0.username)" } }

    /// Tests only: searches the list as the search field does.
    func debugSearch(_ text: String) {
        search.stringValue = text
        applyFilter()
    }
    #endif
}

/// Add Password / Edit Password: the site's address, the user name and the password (hidden unless Show is on), with
/// Generate for a strong one. `save` returns a problem to show, or nil when it saved.
@MainActor
final class PasswordEditSheet: NSObject {
    private let panel: NSPanel
    private let siteField = NSTextField()
    private let userField = NSTextField()
    private let secureField = NSSecureTextField()
    private let plainField = NSTextField()
    private let showCheckbox = NSButton(checkboxWithTitle: String(localized: "Show password", comment: "Password editor"), target: nil, action: nil)
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    private let save: (PasswordRecord) -> String?
    private static var open: Set<PasswordEditSheet> = []

    init(title: String, record: PasswordRecord?, save: @escaping (PasswordRecord) -> String?) {
        self.save = save
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240), styleMask: [.titled], backing: .buffered, defer: true)
        panel.sharingType = .none
        super.init()
        panel.title = title
        siteField.placeholderString = "https://example.com"
        siteField.stringValue = record?.site.origin ?? ""
        userField.placeholderString = String(localized: "User name or email", comment: "Password editor")
        userField.stringValue = record?.username ?? ""
        secureField.stringValue = record?.password ?? ""
        plainField.isHidden = true
        plainField.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        showCheckbox.target = self
        showCheckbox.action = #selector(showToggled)
        problemLabel.textColor = .systemRed
        problemLabel.isHidden = true
        let generate = NSButton(title: String(localized: "Generate", comment: "Password editor: make a strong password"), target: self, action: #selector(generateClicked))
        let passwordRow = NSStackView(views: [secureField, plainField, generate])
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Website:", comment: "Password editor")), siteField],
            [NSTextField(labelWithString: String(localized: "User name:", comment: "Password editor")), userField],
            [NSTextField(labelWithString: String(localized: "Password:", comment: "Password editor")), passwordRow],
            [NSGridCell.emptyContentView, showCheckbox],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 300
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: String(localized: "Save"), target: self, action: #selector(saveClicked))
        ok.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, ok])
        let stack = NSStackView(views: [grid, problemLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView?.addSubview(stack)
        if let content = panel.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
                buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
                problemLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }
    }

    func begin(on window: NSWindow) {
        Self.open.insert(self)
        window.beginSheet(panel)
        panel.makeFirstResponder(siteField.stringValue.isEmpty ? siteField : secureField)
    }

    private var password: String { showCheckbox.state == .on ? plainField.stringValue : secureField.stringValue }

    @objc private func showToggled() {
        if showCheckbox.state == .on {
            plainField.stringValue = secureField.stringValue
        } else {
            secureField.stringValue = plainField.stringValue
        }
        plainField.isHidden = showCheckbox.state != .on
        secureField.isHidden = showCheckbox.state == .on
    }

    @objc private func generateClicked() {
        let generated = PasswordGenerator.make()
        secureField.stringValue = generated
        plainField.stringValue = generated
        // Show what was made, so it can be checked before saving.
        showCheckbox.state = .on
        showToggled()
    }

    @objc private func saveClicked() {
        var address = siteField.stringValue.trimmingCharacters(in: .whitespaces)
        if !address.contains("://") { address = "https://" + address }
        guard let site = PasswordSite(url: URL(string: address)) else {
            return show(String(localized: "Use an https address (or http on this Mac's localhost).", comment: "Password editor"))
        }
        let username = userField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !password.isEmpty, CapturedPassword(site: site, username: username, password: password) != nil else {
            return show(String(localized: "Enter a password (at most 4096 characters; user names at most 512).", comment: "Password editor"))
        }
        if let problem = save(PasswordRecord(site: site, username: username, password: password)) { return show(problem) }
        close()
    }

    @objc private func cancelClicked() { close() }

    private func show(_ problem: String) {
        problemLabel.stringValue = problem
        problemLabel.isHidden = false
    }

    private func close() {
        // Nothing of the password stays in the fields.
        secureField.stringValue = ""
        plainField.stringValue = ""
        panel.sheetParent?.endSheet(panel)
        Self.open.remove(self)
    }
}
