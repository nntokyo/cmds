import Foundation
import CmdsCore

/// Persisted window contents: workspaces with their layout and per-pane cwd/url.
/// Pane/workspace IDs are not persisted; they are reassigned on launch.
struct SessionState: Codable {
    indirect enum Node: Codable {
        case terminal(cwd: String?)
        /// `emulation`: device size, user agent, color scheme (#168); `responsive`: the responsive view (#170). Added
        /// later: older sessions lack them, older versions ignore them.
        case browser(url: String?, emulation: BrowserEmulation?, responsive: BrowserResponsive?)
        /// Preview pane (file path; `format` = forced rendering such as `diff`). Added later: older sessions lack it.
        case preview(path: String, format: String?)
        /// Files pane (folder; `showHidden`/`follow` only when on). Added later: older versions cannot read it.
        /// `host`: a folder on that SSH host, reconnected only when the user clicks Connect (added later; older
        /// versions open the path on the Mac, or the home folder). `tree`: the folder tree's root while it is shown
        /// (#484; added later, older versions ignore it and show the list alone).
        case files(path: String, showHidden: Bool?, follow: Bool?, host: String?, tree: String? = nil)
        /// SSH pane: reconnected only when the user clicks Connect (never on launch).
        case ssh(host: String, remoteCwd: String?)
        case split(axis: SplitAxis, ratio: Double, first: Node, second: Node)
    }

    /// Panes of `layout` (reading order) stacked as tabs in the place of the first: `paneIndices` in tab order,
    /// `selected` the index (into `paneIndices`) of the tab shown. `layout` keeps a group's panes as even columns, so
    /// older versions, which ignore this field, show them side by side instead of losing the session.
    struct TabGroup: Codable {
        var paneIndices: [Int]
        var selected: Int
    }

    struct WorkspaceState: Codable {
        var title: String?
        var workingDirectory: String?
        var layout: Node
        /// Index of the focused pane in reading order.
        var focusedPaneIndex: Int?
        /// Agent sessions remembered per terminal pane (docs/guide/ai-agents.md "Resuming sessions"). Added later: older
        /// sessions lack it; records that cannot be decoded are dropped instead of failing the whole file.
        var agentSessions: [PaneAgentSession]? = nil
        /// Claude account of each terminal pane that has one (its shell gets the account's `CLAUDE_CONFIG_DIR` again).
        /// Added later; an account removed meanwhile is ignored.
        var paneAccounts: [PaneAccount]? = nil
        /// Schedule tag of each terminal pane that has one (`Pane.scheduleTag`). Added later (schedules phase 2): older
        /// versions ignore it and drop it when they save, so a schedule then finds no pane and skips its run.
        var paneTags: [PaneTag]? = nil
        /// The opener of each pane opened from a terminal pane of the workspace (`Pane.openedBy`, #165; terminal panes
        /// too since #171). Added later: older sessions lack it, older versions ignore it.
        var paneOpeners: [PaneOpener]? = nil
        /// The worktree cmds created the workspace in (`Workspace.worktreePath`, #172). Added later: older sessions lack
        /// it, older versions ignore it.
        var worktree: String? = nil
        /// Tab groups (`TabGroup`). Added later: older sessions lack it, older versions ignore it.
        var tabGroups: [TabGroup]? = nil
        /// Login profile of each browser pane that has one, and of the pages each terminal pane opens
        /// (`BrowserPane.profile`, `Pane.browserProfile`). Added later: older sessions lack it, older versions ignore it.
        var paneProfiles: [PaneProfile]? = nil
        /// Mail panes (#1444). In `layout` each is a browser without a page: an older cmds that reads the session shows that, and
        /// would lose the whole workspace over a kind it does not know.
        var paneMails: [PaneMail]? = nil
        /// The workspace's environment variables as `NAME=value` lines (`WorkspaceEnvironment.lines`; a secret only
        /// as its Keychain reference). Added later: older sessions lack it, older versions ignore it.
        var environment: [String]? = nil
        /// `Workspace.checkCommand` and `checkPaneTag` (#1369). Added later: older sessions lack them, older versions ignore them.
        var checkCommand: String? = nil
        var checkPaneTag: String? = nil
        /// `Workspace.browserProfile`. Added later: older sessions lack it, older versions ignore it.
        var browserProfile: String? = nil
        /// `Workspace.separateSignIns`. Absent (a workspace saved before it existed): false, its sign-ins stay as they were.
        var separateSignIns: Bool? = nil
        /// `Workspace.standingSignInID` (#1342). Added later: an older version drops it, and what was allowed there has to be allowed again.
        var standingSignInID: String? = nil
        /// `Workspace.chosenBrowserProfile`: a name, "" for the shared data; absent: automatic. Added later: older
        /// versions ignore it.
        var chosenBrowserProfile: String? = nil
        /// `Workspace.group` (#525). Added later: older versions ignore it (and drop it when they save).
        var group: String? = nil
        /// Indices (reading order of `layout`) of the terminal panes shown as a chat (#593): shown so again once their
        /// agent runs there after the relaunch (`Pane.chatWanted`). Added later: older versions ignore it.
        var chatPanes: [Int]? = nil
    }

    /// The pane at `paneIndex` was opened from the terminal pane at `openerIndex` (reading order of `layout`).
    struct PaneOpener: Codable {
        var paneIndex: Int
        var openerIndex: Int
        /// A browser tab an agent opened (`Pane.agentTabOrder`: its place in the order agents' tabs opened), so reuse
        /// and the cap of agents' tabs go on after a relaunch. Added later: older sessions lack it.
        var agentTab: Int? = nil
    }

    /// The schedule tag of the pane at `paneIndex` (reading order of `layout`).
    struct PaneTag: Codable {
        var paneIndex: Int
        var tag: String
    }

    /// The mail pane at `paneIndex` (reading order of `layout`).
    struct PaneMail: Codable {
        var paneIndex: Int
        /// The id of a `MailAccount`; nil: none yet.
        var account: String?
        var folder: String?
    }

    /// The login profile of the pane at `paneIndex` (reading order of `layout`).
    struct PaneProfile: Codable {
        var paneIndex: Int
        var profile: String
    }

    /// The Claude account of the pane at `paneIndex` (reading order of `layout`).
    struct PaneAccount: Codable {
        var paneIndex: Int
        var account: String
    }

    /// The agent session of the pane at `paneIndex` (reading order of `layout`).
    struct PaneAgentSession: Codable {
        var paneIndex: Int
        var session: AgentSession
        /// The agent was working when this was saved (cut off by cmds quitting): with Resume Always it is told to
        /// continue after resuming (`ScheduleRunner.continueAfterRestart`). Added later: absent (an older cmds saved it)
        /// means unknown, and the transcript's last turn tells (`ClaudeTurnState`).
        var interrupted: Bool? = nil
        /// An account switch was resuming this session (#858): restored, it is resumed under `to` again. Added later.
        var switchResuming: AccountSwitch.Saved? = nil
        /// The pane's lineage (`Pane.sessionLineage`), oldest first. Added later.
        var lineage: [String]? = nil
        /// `RestartNotes.inARow` of the pane. Added later.
        var restartNotes: Int? = nil
    }

    /// The tiled view (several workspaces side by side). Added later: older sessions lack it, older versions ignore it.
    struct TilingState: Codable {
        /// Tiling every workspace the sidebar shows; else `workspaceIndices`.
        var all: Bool
        var workspaceIndices: [Int]?
        /// The tile shown alone (⇧⌘↩).
        var zoomedIndex: Int?
        /// A dragged arrangement: rows of workspace indices, top to bottom. Added later; nil = automatic grid.
        var rows: [[Int]]? = nil
    }

    /// Divider positions remembered for one tiling set (indices into `workspaces`) and grid shape.
    struct TileLayoutState: Codable {
        var workspaceIndices: [Int]
        var shape: [Int]
        var ratios: TileRatios
    }

    var workspaces: [WorkspaceState]
    var selectedIndex: Int?
    var tiling: TilingState? = nil
    var tileLayouts: [TileLayoutState]? = nil
    /// Sidebar groups that are collapsed (#525, `AppController.collapsedGroups`). Added later.
    var collapsedGroups: [String]? = nil
    /// The agent session last seen in each tagged pane, so a lost pane's tag goes to the pane its conversation is
    /// resumed in (`TagHandover`, #919). Added later: older versions ignore it.
    var tagSessions: TagSessions? = nil

    /// `TagHandover` records, read leniently: a record that cannot be read is dropped, never the whole session.
    struct TagSessions: Codable {
        var records: [TagHandover.Record]
        init(_ records: [TagHandover.Record]) { self.records = records }
        init(from decoder: Decoder) throws {
            records = ((try? [Lossy<TagHandover.Record>](from: decoder)) ?? []).compactMap(\.value)
        }
        func encode(to encoder: Encoder) throws { try records.encode(to: encoder) }
    }
}

enum SessionStore {
    /// `~/Library/Application Support/cmds`, or `$CMDS_SUPPORT_DIR` for an isolated (test) instance.
    static var directory: URL { CmdsEnv.supportDirectoryURL() }

    static var fileURL: URL { directory.appendingPathComponent("session.json") }

    /// Set when an unreadable session file could not be moved aside: saving would overwrite it (#3).
    @MainActor private static var saveBlocked = false
    /// When the session file read by `load` was written: about when the previous cmds quit.
    @MainActor static var lastSavedAt: Date?

    /// The saved session, or nil if there is none. An unreadable file is moved to `session.json.corrupt-<date>`
    /// (kept) and nil is returned, so the next save does not overwrite the user's workspaces (#3).
    @MainActor static func load() -> SessionState? {
        // cmds writes the file last as it quits: its time is when the agents it ran were stopped (#980).
        lastSavedAt = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate]) as? Date
        switch StoredFile.load(SessionState.self, from: fileURL) {
        case .missing:
            return nil
        case .loaded(let state):
            return state
        case .unreadable(let error, .success(let backup)):
            NSLog("cmds: could not read session (\(error)); moved it to \(backup.path)")
            return nil
        case .unreadable(let error, .failure(let moveError)):
            NSLog("cmds: could not read session (\(error)) or move it aside (\(moveError)); not saving this run")
            saveBlocked = true
            return nil
        }
    }

    /// Writes the session, the agent history and the turn log off the main thread (#1362).
    static let queue = SaveQueue(label: "cmds.save") { name, error in
        NSLog("cmds: failed to save the \(name) (kept, and tried again with the next save): \(error)")
    }

    @MainActor static func save(_ state: SessionState) {
        guard !saveBlocked else { return }
        let url = fileURL
        queue.save("session", SaveQueue.Content(encode: {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(state)
        }, write: { data in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }, unchanged: { // its date says until when cmds ran (`lastSavedAt`), also after a crash
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }))
    }

    /// Before cmds ends: all that waits is written.
    static func finish() {
        let lost = queue.finish()
        if !lost.isEmpty { NSLog("cmds: not saved before cmds ended: \(lost.joined(separator: ", "))") }
    }
}

extension SessionState.WorkspaceState {
    private enum CodingKeys: String, CodingKey {
        case title, workingDirectory, layout, focusedPaneIndex, agentSessions, paneAccounts, paneTags, paneOpeners, worktree,
             tabGroups, paneProfiles, paneMails, environment, checkCommand, checkPaneTag, browserProfile, separateSignIns, standingSignInID, chosenBrowserProfile, group, chatPanes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        layout = try c.decode(SessionState.Node.self, forKey: .layout)
        focusedPaneIndex = try c.decodeIfPresent(Int.self, forKey: .focusedPaneIndex)
        let lossy = try? c.decodeIfPresent([Lossy<SessionState.PaneAgentSession>].self, forKey: .agentSessions)
        let sessions = lossy?.compactMap(\.value) ?? []
        agentSessions = sessions.isEmpty ? nil : sessions
        let accounts = (try? c.decodeIfPresent([Lossy<SessionState.PaneAccount>].self, forKey: .paneAccounts))?.compactMap(\.value) ?? []
        paneAccounts = accounts.isEmpty ? nil : accounts
        let tags = (try? c.decodeIfPresent([Lossy<SessionState.PaneTag>].self, forKey: .paneTags))?.compactMap(\.value) ?? []
        paneTags = tags.isEmpty ? nil : tags
        let openers = (try? c.decodeIfPresent([Lossy<SessionState.PaneOpener>].self, forKey: .paneOpeners))?.compactMap(\.value) ?? []
        paneOpeners = openers.isEmpty ? nil : openers
        worktree = try? c.decodeIfPresent(String.self, forKey: .worktree)
        let groups = (try? c.decodeIfPresent([Lossy<SessionState.TabGroup>].self, forKey: .tabGroups))?.compactMap(\.value) ?? []
        tabGroups = groups.isEmpty ? nil : groups
        let profiles = (try? c.decodeIfPresent([Lossy<SessionState.PaneProfile>].self, forKey: .paneProfiles))?
            .compactMap(\.value) ?? []
        paneProfiles = profiles.isEmpty ? nil : profiles
        let mails = (try? c.decodeIfPresent([Lossy<SessionState.PaneMail>].self, forKey: .paneMails))?.compactMap(\.value) ?? []
        paneMails = mails.isEmpty ? nil : mails
        environment = try? c.decodeIfPresent([String].self, forKey: .environment)
        checkCommand = (try? c.decodeIfPresent(String.self, forKey: .checkCommand)).flatMap { try? CheckRun.command($0) }
        checkPaneTag = try? c.decodeIfPresent(String.self, forKey: .checkPaneTag)
        browserProfile = (try? c.decodeIfPresent(String.self, forKey: .browserProfile)).flatMap { try? BrowserProfile.validated($0) }
        separateSignIns = try? c.decodeIfPresent(Bool.self, forKey: .separateSignIns)
        standingSignInID = try? c.decodeIfPresent(String.self, forKey: .standingSignInID)
        chosenBrowserProfile = (try? c.decodeIfPresent(String.self, forKey: .chosenBrowserProfile))
            .flatMap { $0.isEmpty ? "" : (try? BrowserProfile.validated($0)) ?? nil }
        group = (try? c.decodeIfPresent(String.self, forKey: .group)).flatMap { try? WorkspaceGrouping.validatedName($0) }
        chatPanes = (try? c.decodeIfPresent([Int].self, forKey: .chatPanes)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Decodes an element or nil, so one bad element does not fail its array.
private struct Lossy<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}
