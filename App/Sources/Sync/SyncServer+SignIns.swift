import CmdsCore
import Foundation

/// The saved passwords and login profiles on the phone (`SyncFeature.signIns`, docs/internals/sync-protocol.md
/// "Sign-ins"): the sites and user names of the saved passwords, with Remove; the login profiles, the panes using
/// them and each workspace's profile for new browser panes, with New Profile and the workspace choice. A password is
/// never read for this, so none can reach the phone; what is sent is built by `SyncSignIns` (CmdsCore). Showing,
/// copying, adding, editing, importing and exporting passwords, renaming and removing profiles and their website data
/// stay on the Mac (Settings › Browser). Only an authenticated phone gets here; the Mac logs what it did, never a site's
/// password.
extension SyncServer {
    /// `requestSignIns`, and after every `signInAction`.
    func sendSignIns(id: String, to client: Client) {
        let controller = AppController.shared
        let passwords = SyncSignIns.passwords(BrowserPasswordStore.all().map { ($0.site, $0.username, $0.modified) })
        let profiles = ([nil] + BrowserProfiles.names.map { Optional($0) }).map { name in
            SyncLoginProfile(name: name,
                             panes: controller.browserProfileUsers(name).map { "\($0.workspaceTitle) › \($0.paneTitle)" },
                             chosenBy: controller.workspacesChoosing(name).count)
        }
        let workspaces = controller.workspaces.map { workspace in
            SyncWorkspaceProfile(id: workspace.id, title: DefaultTitle.localized(workspace.title),
                                 choice: workspace.chosenBrowserProfile.map { $0 ?? "" })
        }
        send(.signIns(.init(id: id, passwords: passwords, profiles: profiles, workspaces: workspaces)), to: client)
    }

    /// `signInAction`: answered with `signInActionResult`, then `signIns` as they are now.
    func actOnSignIns(_ request: ClientMessage.SignInAction, from client: Client) {
        func answer(_ ok: Bool, _ message: String? = nil) {
            send(.signInActionResult(.init(id: request.id, ok: ok, message: message)), to: client)
            sendSignIns(id: request.id, to: client)
        }
        let controller = AppController.shared
        do {
            switch SyncSignIns.Action(rawValue: request.action) {
            case .deletePassword:
                guard let site = PasswordSite(url: URL(string: request.site ?? "")),
                      let entry = BrowserPasswordStore.all().first(where: { $0.site == site && $0.username == (request.username ?? "") })
                else { return answer(false, "no saved password for that site and user name") }
                guard BrowserPasswordStore.delete(entry) else { return answer(false, "the Keychain did not remove it") }
                NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
                syncLog.notice("saved password for \(site.display, privacy: .public) removed from \(client.deviceName, privacy: .public)")
            case .createProfile:
                _ = try controller.createBrowserProfile(request.profile ?? "")
                syncLog.info("login profile created from \(client.deviceName, privacy: .public)")
            case .chooseProfile:
                guard let workspace = request.workspace, controller.workspace(id: workspace) != nil else {
                    return answer(false, "workspace not found")
                }
                let choice = try SyncSignIns.choice(request.profile)
                if case .some(.some(let name)) = choice, !BrowserProfiles.names.contains(name) {
                    return answer(false, "no profile named \"\(name)\"")
                }
                controller.chooseBrowserProfile(choice, forWorkspace: workspace)
                syncLog.info("workspace \(workspace, privacy: .public) browser profile chosen from \(client.deviceName, privacy: .public)")
            case nil:
                return answer(false, "unknown sign-in action: \(request.action)")
            }
            answer(true)
        } catch let error as RPCError {
            answer(false, error.message)
        } catch {
            answer(false, "\(error)")
        }
    }
}
