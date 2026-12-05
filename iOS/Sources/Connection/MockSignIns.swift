import CmdsCore
import Foundation

/// The demo Mac's saved passwords and login profiles (`-mock`, `SyncFeature.signIns`), changed by `signInAction` as the
/// Mac would. `-mockNoSignIns` starts with none (the empty state).
struct MockSignIns {
    private(set) var passwords: [SyncSavedPassword]
    private(set) var profileNames: [String]
    /// Workspace id → choice (a name, "" for the shared data); absent: automatic.
    private(set) var choices: [String: String]

    init(now: Date = Date()) {
        if ProcessInfo.processInfo.arguments.contains("-mockNoSignIns") {
            passwords = []
            profileNames = []
            choices = [:]
            return
        }
        let day: TimeInterval = 86400
        passwords = [
            SyncSavedPassword(site: "https://github.com", username: "octo-dev", modified: now.addingTimeInterval(-2 * day)),
            SyncSavedPassword(site: "http://localhost:3000", username: "admin", modified: now.addingTimeInterval(-3600)),
            SyncSavedPassword(site: "https://staging.example.com", username: "qa@example.com",
                              modified: now.addingTimeInterval(-30 * day)),
        ]
        profileNames = ["client-a", "testing"]
        choices = ["w-api": "testing"]
    }

    func message(id: String, workspaces: [WorkspaceInfo]) -> ServerMessage.SignIns {
        func panes(_ name: String?) -> [String] {
            // The demo's browser pane "Sign in — api" uses the profile of its workspace.
            workspaces.flatMap { workspace in
                workspace.panes.filter { $0.kind == .browser }
                    .filter { _ in (choices[workspace.id].map { $0.isEmpty ? nil : $0 } ?? nil) == name }
                    .map { "\(workspace.title) › \($0.title)" }
            }
        }
        let profiles = ([nil] + profileNames.map { Optional($0) }).map { name in
            SyncLoginProfile(name: name, panes: panes(name),
                             chosenBy: choices.values.filter { $0 == (name ?? "") }.count)
        }
        return .init(id: id, passwords: passwords, profiles: profiles,
                     workspaces: workspaces.map { SyncWorkspaceProfile(id: $0.id, title: $0.title, choice: choices[$0.id]) })
    }

    /// Like the Mac's `actOnSignIns`: nil when done, else why not.
    mutating func act(_ action: ClientMessage.SignInAction) -> String? {
        switch SyncSignIns.Action(rawValue: action.action) {
        case .deletePassword:
            guard let index = passwords.firstIndex(where: { $0.site == action.site && $0.username == action.username }) else {
                return "no saved password for that site and user name"
            }
            passwords.remove(at: index)
        case .createProfile:
            guard let name = (try? BrowserProfile.validated(action.profile ?? "")) ?? nil else {
                return "a profile name cannot be empty"
            }
            guard !profileNames.contains(name) else { return "a profile named \"\(name)\" exists already" }
            profileNames.append(name)
            profileNames.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        case .chooseProfile:
            guard let workspace = action.workspace else { return "workspace not found" }
            if let choice = action.profile, !choice.isEmpty, !profileNames.contains(choice) {
                return "no profile named \"\(choice)\""
            }
            choices[workspace] = action.profile
        case nil:
            return "unknown sign-in action: \(action.action)"
        }
        return nil
    }
}
