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
    /// Requests per client within `signInsWindow`: each one reads the Keychain's list on the main thread.
    static let maxSignInsRequests = 5
    static let signInsWindow: TimeInterval = 1
    /// Most profiles the phone may make (the Mac's own window has no limit).
    static let maxProfilesFromPhone = 100

    /// A phone that announced `SyncFeature.signIns`, within its budget of requests; else answered with an error.
    func allowsSignIns(_ client: Client) -> Bool {
        guard client.managesSignIns else {
            sendError(.badRequest, "signIns was not announced in hello.features", to: client)
            return false
        }
        let now = Date()
        client.signInsRequests = client.signInsRequests.filter { now.timeIntervalSince($0) < Self.signInsWindow }
        guard client.signInsRequests.count < Self.maxSignInsRequests else {
            sendError(.rateLimited, "too many sign-ins requests; slow down", to: client)
            return false
        }
        client.signInsRequests.append(now)
        return true
    }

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
                                 choice: workspace.chosenBrowserProfile.map { $0 ?? "" }, group: workspace.group)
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
                // Which site stays out of the log readable by other programs (`privacy: .private`).
                syncLog.notice("saved password for \(site.display, privacy: .private) removed from \(client.deviceName, privacy: .public)")
            case .createProfile:
                guard BrowserProfiles.names.count < Self.maxProfilesFromPhone else {
                    return answer(false, "too many login profiles; remove some on the Mac first")
                }
                _ = try controller.createBrowserProfile(request.profile ?? "")
                syncLog.info("login profile created from \(client.deviceName, privacy: .public)")
            case .chooseProfile:
                guard let workspace = request.workspace, controller.workspace(id: workspace) != nil else {
                    return answer(false, "workspace not found")
                }
                let choice = try SyncSignIns.choice(request.profile)
                if case .some(.some(let name)) = choice {
                    guard BrowserProfiles.names.contains(name) else { return answer(false, "no profile named \"\(name)\"") }
                    guard !BrowserProfiles.isRemoving(name) else { return answer(false, "profile \"\(name)\" is being removed") }
                }
                controller.chooseBrowserProfile(choice, forWorkspace: workspace)
                syncLog.info("workspace \(workspace, privacy: .public) browser profile chosen from \(client.deviceName, privacy: .public)")
            case nil:
                return answer(false, "unknown sign-in action: \(request.action.prefix(40))")
            }
            answer(true)
        } catch let error as RPCError {
            answer(false, error.message)
        } catch {
            answer(false, "\(error)")
        }
    }
}
