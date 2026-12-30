import AppKit
import WebKit
import CmdsCore

// Login profiles (BrowserProfiles.swift, docs/guide/workspaces-and-panes.md "Login profiles").
extension BrowserPane {
    /// Moves the pane to the profile `name` (nil: the shared default data): a new web view on that profile's data
    /// store loads the page again there. Back / forward history is lost, like a suspended tab.
    func setProfile(_ name: String?) {
        guard name != profile else { return }
        let page = pendingURL == nil ? currentURL : nil
        profile = name
        sharedSignIn = nil
        signedOutSite = nil
        replaceWebView(dataStore: BrowserProfiles.store(for: name))
        if let page, Self.isWebPage(page) {
            if page.isFileURL {
                webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
            } else {
                webView.load(URLRequest(url: page))
            }
        } else if pendingURL == nil {
            showStartPage()  // the start page, about:blank, blob: and data: pages
        }
        updateProfileButton()
        stateDidChange()
        onEmulationChange?()  // saved with the session
    }

    /// The pane's profile was renamed (Login Profiles…): same data store, so the page stays as it is.
    func renameProfile(from old: String, to new: String) {
        guard profile == old else { return }
        profile = new
        updateProfileButton()
        stateDidChange()
        onEmulationChange?()  // saved with the session
    }

    func updateProfileButton() {
        profileButton.title = profile.map(Self.profileTitle) ?? ""
        profileButton.imagePosition = profile == nil ? .imageOnly : .imageLeading
        profileButton.isBordered = profile != nil  // a pane in a profile stands out; the shared data is a plain icon
        profileButton.toolTip = BrowserProfile.isTemporary(profile)
            ? String(localized: "Temporary data: its cookies and sign-ins are gone when its last pane closes")
            : profile.map { String(localized: "Login profile: \($0)") }
            ?? String(localized: "Login profile: shared (default)")
        // The icon alone (a narrow pane) must still say which profile it is.
        profileButton.setAccessibilityLabel(profile.map { String(localized: "Login profile: \(Self.profileTitle($0))") }
            ?? String(localized: "Login profile: shared (default)"))
        // At its least width the button's frame stays, so its new look alone may not start a layout pass (#1428).
        profileButton.superview?.needsLayout = true
    }

    /// A profile's name as shown: temporary data has no name of its own.
    static func profileTitle(_ name: String) -> String {
        BrowserProfile.isTemporary(name) ? String(localized: "Temporary", comment: "Browser pane: data that is not kept (#1331)") : name
    }

    @objc func profileButtonClicked(_ sender: NSButton) {
        popUpToolbarMenu(profileMenu(), below: sender)
    }

    /// Shared (default), Temporary, every profile, and New Profile…; the pane's is checked.
    func profileMenu() -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ name: String?) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(profileChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = name
            item.state = name == profile ? .on : .off
            return item
        }
        menu.addItem(item(String(localized: "Shared (Default)"), nil))
        let temporary = BrowserProfile.isTemporary(profile)
        menu.addItem(item(String(localized: "Temporary", comment: "Browser pane: data that is not kept (#1331)"),
                          temporary ? profile : BrowserProfile.newTemporaryName()))
        let own = temporary ? nil : profile
        for name in Set(BrowserProfiles.names + [own].compactMap { $0 }).sorted() { menu.addItem(item(name, name)) }
        menu.addItem(.separator())
        let new = NSMenuItem(title: String(localized: "New Profile…"), action: #selector(newProfileChosen(_:)), keyEquivalent: "")
        new.target = self
        menu.addItem(new)
        let manage = NSMenuItem(title: String(localized: "Manage Login Profiles…"), action: #selector(manageProfilesChosen(_:)),
                                keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        return menu
    }

    @objc private func manageProfilesChosen(_ sender: NSMenuItem) {
        BrowserProfilesWindowController.shared.show()
    }

    @objc private func profileChosen(_ sender: NSMenuItem) {
        setProfile(sender.representedObject as? String)
    }

    @objc private func newProfileChosen(_ sender: NSMenuItem) {
        let alert = NSAlert()
        alert.messageText = String(localized: "New Login Profile")
        alert.informativeText = String(localized: "Pages in a profile keep their own cookies and sign-ins. Panes with the same profile share them.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = String(localized: "Profile name")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Create"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            guard let name = try BrowserProfile.validated(field.stringValue) else { return }
            try BrowserProfile.checkCanBeKept(name)
            setProfile(name)
        } catch {
            let problem = NSAlert()
            problem.messageText = String(localized: "The profile name cannot be used.")
            problem.informativeText = String(localized: "Use at most 64 characters, without control characters.")
            problem.runModal()
        }
    }
}
