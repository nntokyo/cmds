import Foundation
import CmdsCore

// Login profiles of browser panes (BrowserProfiles.swift, docs/guide/workspaces-and-panes.md "Login profiles").
extension AppController {
    /// `browser.profile`: the profile of a browser pane, or of the pages a terminal pane opens; with `change`, set first
    /// (`.some(nil)`: the shared data). A browser pane moved to another profile loads its page again there.
    /// `openedBy` (`cmds mcp`): only that terminal pane itself or a pane opened from it.
    func browserProfile(paneID: String?, change: String??, openedBy: String?) throws -> BrowserProfileState {
        let pane = try resolvePane(paneID)
        if let openedBy, pane.id != openedBy, pane.openedBy != openedBy {
            throw RPCError.invalidParams("pane \(pane.id) is neither pane \(openedBy) nor opened from it")
        }
        guard pane.browser != nil || (pane.kind == .terminal && pane.ssh == nil) else {
            throw RPCError.invalidParams("pane \(pane.id) is neither a browser nor a local terminal")
        }
        if let change {
            if BrowserProfiles.isRemoving(change) { throw RPCError.invalidParams("profile \"\(change ?? "")\" is being removed") }
            if let browser = pane.browser {
                try browser.checkNoSignInRuns()
                browser.setProfile(change)
            } else {
                pane.browserProfileChosen = true
                if pane.browserProfile != change {
                    pane.browserProfile = change
                    scheduleSave()
                }
            }
            if let change { _ = BrowserProfiles.store(for: change) }  // listed from now on
            emit(.workspace(id: pane.workspaceID))
        }
        let profile = pane.profileForOpenedPages
        // As `openBrowser` decides it.
        let automatic = pane.browser == nil && profile == nil && !pane.browserProfileChosen
        return BrowserProfileState(pane: pane.id, profile: profile, profiles: BrowserProfiles.names,
                                   automatic: automatic ? true : nil)
    }

    /// The login profile for a browser pane nobody chose one for: the one the workspace already uses, so a new pane is
    /// signed in like the others: its browser panes' (the most recently focused one), else the profile a terminal of
    /// it was set to (`browser_profile`, `cmds browser profile`); only when there is neither, the workspace's own
    /// (`workspaceBrowserProfile`). Before, the workspace's own was made beside a profile its panes used, and a page
    /// opened from the menu came up signed out.
    /// A profile chosen for the workspace in Settings › Browser › Login Profiles… comes first. Temporary data is never
    /// passed on this way: a page the user opens beside an agent's check keeps its sign-ins.
    func defaultBrowserProfile(for workspaceID: String) -> String? {
        if let used = workspace(id: workspaceID).flatMap(usedBrowserProfile(of:)) { return used }
        return workspaceBrowserProfile(for: workspaceID)
    }

    /// The part of it that names nothing new. Nil: neither chosen nor used by a pane.
    func usedBrowserProfile(of workspace: Workspace) -> String?? {
        if let chosen = workspace.chosenBrowserProfile { return .some(chosen) }
        let panes = workspace.orderedPanes.sorted { $0.focusedAt > $1.focusedAt }
        if let browser = panes.lazy.compactMap(\.browser).first(where: { !BrowserProfile.isTemporary($0.profile) }) {
            return .some(browser.profile)
        }
        if let profile = panes.lazy.filter({ $0.kind == .terminal }).compactMap(\.browserProfile)
            .first(where: { !BrowserProfile.isTemporary($0) }) {
            return .some(profile)
        }
        return nil
    }

    /// The workspace's own login profile for a browser pane nobody chose one for (`WorkspaceProfile`); nil with
    /// Settings › Browser › Separate sign-ins per workspace off (the shared data). Named once, from the
    /// project folder, and kept with the workspace.
    /// `explicitly`: the user switched (Use This Workspace's Profile): from then on also a workspace from before uses it.
    func workspaceBrowserProfile(for workspaceID: String, explicitly: Bool = false) -> String? {
        guard AppSettings.shared.workspaceProfiles, let workspace = workspace(id: workspaceID) else { return nil }
        if explicitly, !workspace.separateSignIns {
            workspace.separateSignIns = true
            scheduleSave()
        }
        guard workspace.separateSignIns else { return nil }
        if let name = workspace.browserProfile { return name }
        let folder = workspace.localWorkingDirectory.map { GitInfo.projectRoot(at: $0) ?? $0 }
        let name = WorkspaceProfile.name(folder: folder, title: DefaultTitle.localized(workspace.title))
        workspace.browserProfile = name
        _ = BrowserProfiles.store(for: name)  // listed from now on
        scheduleSave()
        return name
    }

    /// `browser.profile_remove`: deletes a profile's cookies and storage; refused while a pane uses it.
    func removeBrowserProfile(_ raw: String) async throws -> [String] {
        guard let name = try BrowserProfile.validated(raw) else { throw RPCError.invalidParams("missing param: profile") }
        func users() -> [String] { workspaces.flatMap(\.orderedPanes).filter { $0.profileForOpenedPages == name }.map(\.id) }
        let using = users()
        guard using.isEmpty else {
            throw RPCError.invalidParams("profile \"\(name)\" is used by \(using.joined(separator: ", ")); move or close them first")
        }
        // Its permissions to confirm the password without asking go first (#1342): a new profile with this name would have them again.
        if let store = BrowserProfiles.storeID(of: name), !StandingSignIns.shared.removeAll(ofProfile: store) {
            throw RPCError(code: 409, message: "profile \"\(name)\" was not removed: the Keychain cannot be read or changed now (is it locked?), and what is allowed for the profile there has to go with it. If this goes on with the Keychain unlocked, delete the item \"\(StandingSignIns.shared.service)\" in Keychain Access: that ends all permissions to confirm passwords without asking")
        }
        try await BrowserProfiles.remove(name) { users().isEmpty }
        // Workspaces that chose it go back to automatic (else their next pane would make it again, empty).
        for workspace in workspacesChoosing(name) { chooseBrowserProfile(nil, forWorkspace: workspace.id) }
        return BrowserProfiles.names
    }

    // MARK: - Login Profiles window

    /// A pane that uses a profile, for the Login Profiles window: "workspace › pane".
    struct BrowserProfileUser: Equatable {
        let paneID: String
        let workspaceTitle: String
        let paneTitle: String
        let isBrowser: Bool
    }

    /// The panes using `name` (nil: the shared data): browser panes, and terminals whose pages open in it on purpose.
    func browserProfileUsers(_ name: String?) -> [BrowserProfileUser] {
        workspaces.flatMap { workspace in
            workspace.orderedPanes.compactMap { pane -> BrowserProfileUser? in
                let uses = pane.browser.map { $0.profile == name } ?? (pane.kind == .terminal && pane.browserProfileChosen
                                                                        && pane.browserProfile == name)
                guard uses else { return nil }
                return BrowserProfileUser(paneID: pane.id, workspaceTitle: DefaultTitle.localized(workspace.title),
                                          paneTitle: DefaultTitle.localized(pane.title), isBrowser: pane.browser != nil)
            }
        }
    }

    /// The workspaces that open new browser panes in `name` by choice.
    func workspacesChoosing(_ name: String?) -> [Workspace] {
        workspaces.filter { $0.chosenBrowserProfile == .some(name) }
    }

    /// `browser.profile_create`: lists a new, empty profile.
    func createBrowserProfile(_ raw: String) throws -> [String] {
        guard let name = try BrowserProfile.validated(raw) else { throw RPCError.invalidParams("missing param: profile") }
        try BrowserProfile.checkCanBeKept(name)
        guard BrowserProfiles.create(name) else { throw RPCError.invalidParams("a profile named \"\(name)\" already exists") }
        return BrowserProfiles.names
    }

    /// `browser.profile_rename`: gives a profile another name; its sign-ins stay, and the panes and workspaces using it
    /// go on with it under the new name (pages are not reloaded).
    func renameBrowserProfile(_ rawOld: String, to rawNew: String) throws -> [String] {
        guard let old = try BrowserProfile.validated(rawOld), let new = try BrowserProfile.validated(rawNew) else {
            throw RPCError.invalidParams("missing param: profile or name")
        }
        guard old != new else { return BrowserProfiles.names }
        try BrowserProfile.checkCanBeKept(new)
        try BrowserProfiles.rename(old, to: new)
        for workspace in workspaces {
            if workspace.browserProfile == old { workspace.browserProfile = new }
            if workspace.chosenBrowserProfile == .some(old) { workspace.chosenBrowserProfile = .some(new) }
            for pane in workspace.orderedPanes {
                if pane.browserProfile == old { pane.browserProfile = new }
                pane.browser?.renameProfile(from: old, to: new)
            }
            emit(.workspace(id: workspace.id))
        }
        scheduleSave()
        return BrowserProfiles.names
    }

    /// Settings › Browser › Login Profiles…: the profile new browser panes of `workspaceID` use (`.some(nil)`: the
    /// shared data; nil: automatic). Panes already open keep theirs.
    func chooseBrowserProfile(_ choice: String??, forWorkspace workspaceID: String) {
        guard let workspace = workspace(id: workspaceID), workspace.chosenBrowserProfile != choice else { return }
        // A profile being removed is about to go: choosing it now would leave the workspace pointing at nothing.
        if case .some(.some(let name)) = choice, BrowserProfiles.isRemoving(name) { return }
        workspace.chosenBrowserProfile = choice
        if case .some(.some(let name)) = choice { _ = BrowserProfiles.create(name) }
        scheduleSave()
        emit(.workspace(id: workspace.id))
    }
}
