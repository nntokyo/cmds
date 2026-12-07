import Foundation

// The Mac's saved passwords and login profiles on the phone (`SyncFeature.signIns`; docs/internals/sync-protocol.md
// "Sign-ins"): the phone asks with `requestSignIns` and gets `signIns`; `signInAction` removes a saved password, makes
// a login profile or picks the profile of a workspace's new browser panes. A password itself never goes to the phone:
// the summary is built here (`SyncSignIns.message`) from sites, user names and dates only, and no message carries one.
// Renaming or removing a profile, a site's data and anything that shows, copies, adds or edits a password stay on the
// Mac.

extension SyncFeature {
    public static let signIns = "signIns"
}

/// A saved password as the phone shows it: the site and the user name, never the password.
public struct SyncSavedPassword: Codable, Hashable, Sendable {
    /// `https://example.com`, `http://localhost:3000` (`PasswordSite.origin`).
    public var site: String
    public var username: String
    /// When it last changed on the Mac, in seconds since 1970 (as the protocol's other dates).
    public var modified: Double?

    public init(site: String, username: String, modified: Date?) {
        self.site = site
        self.username = username
        self.modified = modified?.timeIntervalSince1970
    }

    public var modifiedDate: Date? { modified.map(Date.init(timeIntervalSince1970:)) }
}

/// A login profile as the phone shows it.
public struct SyncLoginProfile: Codable, Equatable, Sendable {
    /// Nil for the shared (default) data.
    public var name: String?
    /// The panes using it, as "workspace › pane".
    public var panes: [String]
    /// How many workspaces open their new browser panes in it by choice.
    public var chosenBy: Int

    public init(name: String?, panes: [String], chosenBy: Int) {
        self.name = name
        self.panes = panes
        self.chosenBy = chosenBy
    }
}

/// A workspace and the profile its new browser panes use.
public struct SyncWorkspaceProfile: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// The chosen profile: a name, "" for the shared data; nil: automatic.
    public var choice: String?
    /// Its sidebar group (#543); nil from an older Mac or without one. In the Mac's order, a group's members together.
    public var group: String?

    public init(id: String, title: String, choice: String?, group: String? = nil) {
        self.id = id
        self.title = title
        self.choice = choice
        self.group = group
    }
}

extension ClientMessage {
    /// Asks for `signIns` (when the phone's Sign-ins screen opens or is pulled to refresh).
    public struct RequestSignIns: Codable, Equatable, Sendable {
        public var id: String
        public init(id: String) { self.id = id }
    }

    /// `action`: `deletePassword` (`site`, `username`), `createProfile` (`profile`), `chooseProfile` (`workspace`,
    /// `profile`: a name, "" for the shared data, absent for automatic). Answered with `signInActionResult`, then
    /// `signIns`.
    public struct SignInAction: Codable, Equatable, Sendable {
        public var id: String
        public var action: String
        public var site: String?
        public var username: String?
        public var profile: String?
        public var workspace: String?

        public init(id: String, action: String, site: String? = nil, username: String? = nil, profile: String? = nil,
                    workspace: String? = nil) {
            self.id = id
            self.action = action
            self.site = site
            self.username = username
            self.profile = profile
            self.workspace = workspace
        }
    }
}

extension ServerMessage {
    /// The saved passwords (sites and user names), the login profiles and the workspaces' choices.
    public struct SignIns: Codable, Equatable, Sendable {
        /// The `requestSignIns` or `signInAction` it answers.
        public var id: String
        public var passwords: [SyncSavedPassword]
        /// The shared data first, then the profiles by name.
        public var profiles: [SyncLoginProfile]
        public var workspaces: [SyncWorkspaceProfile]

        public init(id: String, passwords: [SyncSavedPassword], profiles: [SyncLoginProfile], workspaces: [SyncWorkspaceProfile]) {
            self.id = id
            self.passwords = passwords
            self.profiles = profiles
            self.workspaces = workspaces
        }
    }

    public struct SignInActionResult: Codable, Equatable, Sendable {
        public var id: String
        public var ok: Bool
        /// Why not, for people.
        public var message: String?

        public init(id: String, ok: Bool, message: String? = nil) {
            self.id = id
            self.ok = ok
            self.message = message
        }
    }
}

public enum SyncSignIns {
    public enum Action: String, Sendable {
        case deletePassword, createProfile, chooseProfile
    }

    /// The summary for the phone: sites and user names only (the type has no field for a password).
    public static func passwords(_ entries: [(site: PasswordSite, username: String, modified: Date?)]) -> [SyncSavedPassword] {
        entries.map { SyncSavedPassword(site: $0.site.origin, username: $0.username, modified: $0.modified) }
    }

    /// The `chooseProfile` choice: nil → automatic, "" → the shared data, else a valid profile name.
    public static func choice(_ raw: String?) throws -> String?? {
        guard let raw else { return nil }
        if raw.isEmpty { return .some(nil) }
        guard let name = try BrowserProfile.validated(raw) else { throw RPCError.invalidParams("a profile name cannot be only spaces") }
        return .some(name)
    }
}
