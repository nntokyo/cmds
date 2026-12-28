import AppKit
import CmdsCore

/// Settings › Browser › Login Profiles… (also the profile button's menu in a browser pane): the login profiles, the
/// panes using each, New / Rename / Remove, each profile's website data (remove a site's cookies and storage), and the
/// profile each workspace's new browser panes use. Never shows cookie values or other page data, only site names.
@MainActor
final class BrowserProfilesWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = BrowserProfilesWindowController()

    private let profileTable = NSTableView()
    private let workspaceTable = NSTableView()
    private let usersLabel = NSTextField(wrappingLabelWithString: "")
    private let addButton = NSButton(title: String(localized: "New…", comment: "Login Profiles: new profile"), target: nil, action: nil)
    private let renameButton = NSButton(title: String(localized: "Rename…"), target: nil, action: nil)
    private let removeButton = NSButton(title: String(localized: "Remove…", comment: "Login Profiles: delete a profile"), target: nil, action: nil)
    private let dataButton = NSButton(title: String(localized: "Website Data…", comment: "Login Profiles: a profile's cookies and storage per site"), target: nil, action: nil)
    /// nil first: the shared data.
    private var profiles: [String?] = [nil]
    /// The workspace table's rows: a sidebar group (#543), whose choice applies to all its workspaces, then its members.
    private enum Row {
        case group(String, members: [Workspace])
        case workspace(Workspace, grouped: Bool)
    }
    private var rows: [Row] = []
    private var stateObserver: NSObjectProtocol?

    private var controller: AppController { AppController.shared }

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.title = String(localized: "Login Profiles")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.loginProfiles")
        window.minSize = NSSize(width: 520, height: 460)
        super.init(window: window)
        window.delegate = self
        build()
        stateObserver = NotificationCenter.default.addObserver(forName: .cmdsStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard BrowserProfilesWindowController.shared.window?.isVisible == true else { return }
                BrowserProfilesWindowController.shared.reload()
            }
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
        guard let content = window?.contentView else { return }
        func column(_ table: NSTableView, _ id: String, _ title: String, _ width: CGFloat) {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        column(profileTable, "name", String(localized: "Profile"), 220)
        column(profileTable, "use", String(localized: "Used By", comment: "Login Profiles: column"), 320)
        column(workspaceTable, "workspace", String(localized: "Workspace"), 220)
        column(workspaceTable, "choice", String(localized: "New Browser Panes Use", comment: "Login Profiles: column"), 320)
        for table in [profileTable, workspaceTable] {
            table.dataSource = self
            table.delegate = self
            table.usesAlternatingRowBackgroundColors = true
            table.rowHeight = 24
        }
        profileTable.setAccessibilityIdentifier("loginProfiles.profiles")
        workspaceTable.setAccessibilityIdentifier("loginProfiles.workspaces")
        workspaceTable.allowsEmptySelection = true
        let profileScroll = Self.scroll(profileTable)
        let workspaceScroll = Self.scroll(workspaceTable)
        for (button, action) in [(addButton, #selector(addClicked)), (renameButton, #selector(renameClicked)),
                                 (removeButton, #selector(removeClicked)), (dataButton, #selector(dataClicked))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        let buttons = NSStackView(views: [addButton, renameButton, removeButton, NSView(), dataButton])
        buttons.orientation = .horizontal
        usersLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        usersLabel.textColor = .secondaryLabelColor
        usersLabel.setAccessibilityIdentifier("loginProfiles.users")
        let note = NSTextField(wrappingLabelWithString: String(localized: "Each profile keeps its own cookies and sign-ins; panes with the same profile share them. Renaming keeps the sign-ins. Removing a profile deletes its cookies and storage. Saved passwords are shared by every profile.", comment: "Login Profiles"))
        let workspaceHeader = NSTextField(labelWithString: String(localized: "Workspaces", comment: "Login Profiles: section"))
        workspaceHeader.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let workspaceNote = NSTextField(wrappingLabelWithString: String(localized: "Automatic: the profile the workspace's browser panes already use, else its own (Settings › Browser › Separate sign-ins per workspace). Panes already open keep their profile.", comment: "Login Profiles"))
        for label in [note, workspaceNote] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
        }
        let stack = NSStackView(views: [profileScroll, buttons, usersLabel, note, workspaceHeader, workspaceScroll, workspaceNote])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(16, after: note)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            profileScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
            workspaceScroll.heightAnchor.constraint(equalTo: profileScroll.heightAnchor),
        ])
        for view in [profileScroll, buttons, usersLabel, note, workspaceScroll, workspaceNote] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private static func scroll(_ table: NSTableView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return scroll
    }

    // MARK: - Data

    func reload() {
        let selected = selectedProfile
        profiles = [nil] + BrowserProfiles.names.map { Optional($0) }
        let byID = Dictionary(uniqueKeysWithValues: controller.workspaces.map { ($0.id, $0) })
        let entries = WorkspaceGrouping.entries(controller.workspaces.map(\.id), groupOf: controller.groupOf, collapsed: [])
        rows = entries.compactMap { entry in
            switch entry {
            case .header(let name): return .group(name, members: controller.workspaces.filter { $0.group == name })
            case .workspace(let id): return byID[id].map { .workspace($0, grouped: $0.group != nil) }
            }
        }
        profileTable.reloadData()
        workspaceTable.reloadData()
        let row = profiles.firstIndex(where: { $0 == selected ?? nil }) ?? 0
        profileTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        updateSelection()
    }

    /// nil when nothing is selected; `.some(nil)` for the shared data.
    private var selectedProfile: String?? {
        let row = profileTable.selectedRow
        return profiles.indices.contains(row) ? .some(profiles[row]) : nil
    }

    private func updateSelection() {
        let selected = selectedProfile
        let named = (selected ?? nil) != nil
        renameButton.isEnabled = named
        removeButton.isEnabled = named
        dataButton.isEnabled = selected != nil
        guard let profile = selected else {
            usersLabel.stringValue = ""
            return
        }
        let users = controller.browserProfileUsers(profile)
        let lines = users.map { "\($0.workspaceTitle) › \($0.paneTitle)" }
        usersLabel.stringValue = lines.isEmpty
            ? String(localized: "No pane uses this profile.", comment: "Login Profiles")
            : String(localized: "Used by: \(lines.joined(separator: ", "))", comment: "Login Profiles: the panes using the selected profile")
    }

    private static func name(_ profile: String?) -> String {
        profile ?? String(localized: "Shared (Default)")
    }

    private func usage(_ profile: String?) -> String {
        let panes = controller.browserProfileUsers(profile).count
        let chosen = controller.workspacesChoosing(profile).count
        var parts: [String] = []
        if panes > 0 { parts.append(String(localized: "\(panes) panes", comment: "Login Profiles: how many panes use a profile")) }
        if chosen > 0 { parts.append(String(localized: "default of \(chosen) workspaces", comment: "Login Profiles")) }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === profileTable ? profiles.count : rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = tableColumn?.identifier.rawValue
        if tableView === profileTable {
            guard profiles.indices.contains(row) else { return nil }
            let profile = profiles[row]
            let field = NSTextField(labelWithString: id == "name" ? Self.name(profile) : usage(profile))
            field.lineBreakMode = .byTruncatingTail
            if id == "use" { field.textColor = .secondaryLabelColor }
            return field
        }
        guard rows.indices.contains(row) else { return nil }
        let choices: [String??]
        switch rows[row] {
        case .group(let name, let members):
            guard id == "choice" else {
                let field = NSTextField(labelWithString: name)
                field.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
                field.lineBreakMode = .byTruncatingTail
                field.toolTip = String(localized: "A group: its choice applies to all its workspaces", comment: "Login Profiles (#543)")
                return field
            }
            choices = members.map(\.chosenBrowserProfile)
        case .workspace(let workspace, let grouped):
            guard id == "choice" else {
                let field = NSTextField(labelWithString: (grouped ? "    " : "") + DefaultTitle.localized(workspace.title))
                field.lineBreakMode = .byTruncatingTail
                return field
            }
            choices = [workspace.chosenBrowserProfile]
        }
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.controlSize = .small
        popup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        popup.addItem(withTitle: String(localized: "Automatic", comment: "Login Profiles: a workspace's default"))
        popup.lastItem?.representedObject = nil
        popup.addItem(withTitle: String(localized: "Shared (Default)"))
        popup.lastItem?.representedObject = ""
        for name in BrowserProfiles.names {
            popup.addItem(withTitle: name)
            popup.lastItem?.representedObject = name
        }
        // A group whose workspaces differ: "Mixed" until one is chosen for all.
        let common: String??? = choices.dropFirst().allSatisfy { $0 == choices.first } ? choices.first : nil
        switch common {
        case nil:
            popup.addItem(withTitle: String(localized: "Mixed", comment: "Login Profiles: a group's workspaces use different profiles (#543)"))
            popup.lastItem?.isEnabled = false
            popup.lastItem?.representedObject = Self.mixed
            popup.autoenablesItems = false
            popup.selectItem(at: popup.numberOfItems - 1)
        case .some(nil): popup.selectItem(at: 0)
        case .some(.some(nil)): popup.selectItem(at: 1)
        case .some(.some(.some(let name))): popup.selectItem(withTitle: name)
        }
        popup.tag = row
        popup.target = self
        popup.action = #selector(workspaceChoiceChanged(_:))
        popup.setAccessibilityIdentifier("loginProfiles.choice.\(row)")
        return popup
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === profileTable { updateSelection() }
    }

    private static let mixed = "\u{0}mixed"

    @objc private func workspaceChoiceChanged(_ sender: NSPopUpButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let value = sender.selectedItem?.representedObject as? String
        guard value != Self.mixed else { return }
        let choice: String?? = value.map { $0.isEmpty ? .some(nil) : .some($0) } ?? nil
        switch rows[sender.tag] {
        case .group(_, let members):
            for workspace in members { controller.chooseBrowserProfile(choice, forWorkspace: workspace.id) }
        case .workspace(let workspace, _):
            controller.chooseBrowserProfile(choice, forWorkspace: workspace.id)
        }
        reload()
    }

    // MARK: - Actions

    @objc private func addClicked() {
        askName(title: String(localized: "New Login Profile"), button: String(localized: "Create"), initial: "") { [weak self] name in
            guard let self else { return }
            do {
                _ = try self.controller.createBrowserProfile(name)
                self.reload()
                self.select(name)
            } catch {
                self.problem(error)
            }
        }
    }

    @objc private func renameClicked() {
        guard case .some(.some(let old)) = selectedProfile else { return }
        askName(title: String(localized: "Rename “\(old)”", comment: "Login Profiles"), button: String(localized: "Rename"),
                initial: old) { [weak self] new in
            guard let self else { return }
            do {
                _ = try self.controller.renameBrowserProfile(old, to: new)
                self.reload()
                self.select(new)
            } catch {
                self.problem(error)
            }
        }
    }

    @objc private func removeClicked() {
        guard case .some(.some(let name)) = selectedProfile, let window else { return }
        let users = controller.browserProfileUsers(name)
        guard users.isEmpty else {
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(name)” is in use.", comment: "Login Profiles")
            alert.informativeText = String(localized: "Close its panes or move them to another profile first: \(users.map { "\($0.workspaceTitle) › \($0.paneTitle)" }.joined(separator: ", "))")
            alert.beginSheetModal(for: window)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Remove the profile “\(name)”?", comment: "Login Profiles")
        alert.informativeText = removalText(name, sites: String(localized: "Looking for the websites with data in it…", comment: "Login Profiles: before removing one"))
        let remove = alert.addButton(withTitle: String(localized: "Remove"))
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\r"
        var found = false, ended = false
        // The question is there at once; WebKit names the websites a moment later.
        let look = { @MainActor [weak self] in
            guard let store = BrowserProfiles.existingStore(name, storeID: BrowserProfiles.storeID(of: name)) else { return }
            let sites = await BrowserProfiles.sites(in: store).map(\.name)
            guard let self, !Task.isCancelled else { return }
            alert.informativeText = self.removalText(name, sites: Self.sitesText(sites))
            alert.layout()
            found = true
        }
        let looking = Task {
            await look()
            ended = true
        }
        // WebKit has not answered: say so rather than looking on.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, !found else { return }
            alert.informativeText = self.removalText(name, sites: String(localized: "The websites with data in it could not be read.", comment: "Login Profiles: before removing one"))
            alert.layout()
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            looking.cancel()
            guard response == .alertFirstButtonReturn else { return }
            _ = MainActor.assumeIsolated {
                Task { @MainActor in
                    // The search holds the profile's data, and WebKit deletes none in use: it ends first, or gets 5 seconds.
                    for _ in 0..<50 where !ended { try? await Task.sleep(for: .milliseconds(100)) }
                    guard let self else { return }
                    do {
                        _ = try await self.controller.removeBrowserProfile(name)
                    } catch {
                        self.problem(error)
                    }
                    self.reload()
                }
            }
        }
    }

    /// What is lost, that it cannot be undone, and what tells whether the profile is still needed (#1344).
    private func removalText(_ name: String, sites: String) -> String {
        var parts = [String(localized: "Its cookies, storage and sign-ins are deleted. This cannot be undone. Saved passwords stay.", comment: "Login Profiles"), sites]
        let choosing = controller.workspaces.filter { workspace in
            if let used = controller.usedBrowserProfile(of: workspace) { return used == name }
            return AppSettings.shared.workspaceProfiles && workspace.separateSignIns && workspace.browserProfile == name
        }.map { DefaultTitle.localized($0.title) }
        if !choosing.isEmpty {
            parts.append(String(localized: "These workspaces open their new browser panes in it: \(Self.list(choosing)). Afterwards they use Automatic, without these sign-ins.", comment: "Login Profiles: before removing one"))
        }
        return parts.joined(separator: "\n\n")
    }

    private static func sitesText(_ sites: [String]) -> String {
        sites.isEmpty ? String(localized: "No website has data in it.", comment: "Login Profiles: before removing one")
            : String(localized: "Websites with data in it: \(list(sites))", comment: "Login Profiles: before removing one")
    }

    private static func list(_ names: [String], most: Int = 12) -> String {
        let shown = names.prefix(most).joined(separator: ", ")
        return names.count > most ? shown + String(localized: " and \(names.count - most) more") : shown
    }

    @objc private func dataClicked() {
        guard let profile = selectedProfile, let window else { return }
        BrowserSiteDataSheet(profile: profile, storeID: profile.flatMap(BrowserProfiles.storeID(of:)),
                             title: Self.name(profile)).begin(on: window)
    }

    private func select(_ name: String) {
        guard let row = profiles.firstIndex(of: name) else { return }
        profileTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        profileTable.scrollRowToVisible(row)
        updateSelection()
    }

    private func askName(title: String, button: String, initial: String, done: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = String(localized: "Profile name")
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { done(field.stringValue) }
        }
    }

    private func problem(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = String(localized: "The profile could not be changed.", comment: "Login Profiles")
        alert.informativeText = (error as? RPCError)?.message ?? error.localizedDescription
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    #if DEBUG
    /// Tests only: the profile rows ("name: usage") and the selected profile's users line.
    var debugState: JSONValue {
        reload()
        return .object(["profiles": .array(profiles.map { .string("\(Self.name($0)): \(usage($0))") }),
                        "users": .string(usersLabel.stringValue)])
    }
    #endif
}

/// Login Profiles › Website Data…: the sites with cookies or storage in one profile, with Remove (their sign-ins in
/// that profile end). Only site names are shown.
@MainActor
final class BrowserSiteDataSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let profile: String?
    /// The profile's store when the sheet opened: acts only while the name still means it.
    private let storeID: UUID?
    private let panel: NSPanel
    private let table = NSTableView()
    private let search = NSSearchField()
    private let removeButton = NSButton(title: String(localized: "Remove"), target: nil, action: nil)
    private let removeAllButton = NSButton(title: String(localized: "Remove All", comment: "Website Data"), target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var all: [BrowserProfiles.SiteData] = []
    private var shown: [BrowserProfiles.SiteData] = []
    /// Keeps the sheet alive while it is shown.
    private static var open: Set<BrowserSiteDataSheet> = []

    init(profile: String?, storeID: UUID?, title: String) {
        self.profile = profile
        self.storeID = storeID
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420), styleMask: [.titled, .resizable],
                        backing: .buffered, defer: true)
        super.init()
        panel.title = title
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("site"))
        column.title = String(localized: "Website", comment: "Website Data: column")
        column.width = 400
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityIdentifier("websiteData.table")
        search.placeholderString = String(localized: "Search")
        search.delegate = self
        let heading = NSTextField(wrappingLabelWithString: String(localized: "Websites with cookies or storage in “\(title)”. Removing a site's data signs you out of it in this profile.", comment: "Website Data"))
        heading.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        heading.textColor = .secondaryLabelColor
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let done = NSButton(title: String(localized: "Done"), target: self, action: #selector(doneClicked))
        done.keyEquivalent = "\r"
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        removeAllButton.target = self
        removeAllButton.action = #selector(removeAllClicked)
        status.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [removeButton, removeAllButton, status, NSView(), done])
        let stack = NSStackView(views: [heading, search, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView?.addSubview(stack)
        if let content = panel.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            ])
        }
        for view in [heading, search, scroll, buttons] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }

    func begin(on window: NSWindow) {
        Self.open.insert(self)
        window.beginSheet(panel)
        Task { await reload() }
    }

    private func reload() async {
        status.stringValue = String(localized: "Loading…")
        guard let store = BrowserProfiles.existingStore(profile, storeID: storeID) else { return closeChanged() }
        all = await BrowserProfiles.sites(in: store)
        filter()
    }

    private func filter() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        shown = query.isEmpty ? all : all.filter { $0.name.lowercased().contains(query) }
        table.reloadData()
        status.stringValue = String(localized: "\(all.count) websites", comment: "Website Data: count")
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
        removeAllButton.isEnabled = !shown.isEmpty
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard shown.indices.contains(row) else { return nil }
        let field = NSTextField(labelWithString: shown[row].name)
        field.lineBreakMode = .byTruncatingMiddle
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
    }

    @objc private func removeClicked() {
        confirmRemoval(Set(table.selectedRowIndexes.compactMap { shown.indices.contains($0) ? shown[$0].name : nil }))
    }

    @objc private func removeAllClicked() { confirmRemoval(Set(shown.map(\.name))) }

    private func confirmRemoval(_ sites: Set<String>) {
        guard !sites.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = sites.count == 1
            ? String(localized: "Remove the data of \(sites.first!)?", comment: "Website Data")
            : String(localized: "Remove the data of \(sites.count) websites?", comment: "Website Data")
        alert.informativeText = String(localized: "Their cookies and storage in this profile are deleted, and you are signed out of them here.", comment: "Website Data")
        alert.addButton(withTitle: String(localized: "Remove"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            _ = MainActor.assumeIsolated {
                Task { @MainActor in
                    guard let self else { return }
                    guard let store = BrowserProfiles.existingStore(self.profile, storeID: self.storeID) else {
                        return self.closeChanged()
                    }
                    await BrowserProfiles.removeData(of: sites, in: store)
                    await self.reload()
                }
            }
        }
    }

    /// The profile was renamed or removed while the sheet was open: nothing is done to whatever has the name now.
    private func closeChanged() {
        let parent = panel.sheetParent
        doneClicked()
        guard let parent else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "The profile was renamed or removed meanwhile.", comment: "Website Data")
        alert.informativeText = String(localized: "Open Website Data… again from the profile's row.", comment: "Website Data")
        alert.beginSheetModal(for: parent) { _ in }
    }

    @objc private func doneClicked() {
        panel.sheetParent?.endSheet(panel)
        Self.open.remove(self)
    }
}
