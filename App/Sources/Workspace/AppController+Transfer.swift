import AppKit
import CmdsCore

/// Moving workspaces and their agent sessions between cmds instances (`state.export` / `state.import`,
/// File › Export Workspaces… / Import Workspaces…; docs/guide/ai-agents.md "Moving to a new version").
///
/// Export is the session state (`sessionState()`, the same data session.json keeps) as a `WorkspaceBundle`.
/// Import validates the bundle, recreates its workspaces after the existing ones (or instead of them) the way a
/// relaunch restores session.json, and gives each pane its agent session as resume offer: Ask shows the banner,
/// Always queues it for when the shell prompt is ready, Never registers nothing.
extension AppController {
    func exportBundle() throws -> WorkspaceBundle {
        let state = sessionState()
        func convert(_ node: SessionState.Node, sessions: [Int: AgentSession], profiles: [Int: String],
                     next: inout Int) -> WorkspaceBundle.Node {
            switch node {
            case .split(let axis, let ratio, let first, let second):
                let a = convert(first, sessions: sessions, profiles: profiles, next: &next)
                let b = convert(second, sessions: sessions, profiles: profiles, next: &next)
                return .split(axis: axis, ratio: ratio.isFinite ? ratio : 0.5, first: a, second: b)
            case .terminal(let cwd):
                defer { next += 1 }
                var pane = WorkspaceBundle.Pane.terminal(cwd: cwd, session: sessions[next])
                pane.profile = profiles[next]
                return .pane(pane)
            case .ssh(let host, let remoteCwd):
                defer { next += 1 }
                return .pane(.ssh(host: host, remoteCwd: remoteCwd, session: sessions[next]))
            case .browser(let url, let emulation, let responsive):
                defer { next += 1 }
                return .pane(WorkspaceBundle.Pane(kind: .browser, url: url.flatMap(WorkspaceBundle.portableURL),
                                                  emulation: emulation, responsive: responsive, profile: profiles[next]))
            case .preview(let path, let format):
                defer { next += 1 }
                // An issues pane (#1119) as a files pane on its folder: a preview of a folder would show only that it
                // is one, and the `issues` format is newer than bundle version 1 (older cmds would refuse the bundle).
                if format == PreviewFormat.issues.rawValue { return .pane(WorkspaceBundle.Pane(kind: .files, path: path)) }
                // `source` is newer than bundle version 1 too: shown as the file's own format.
                return .pane(WorkspaceBundle.Pane(kind: .preview, path: path,
                                                  format: format == PreviewFormat.source.rawValue ? nil : format))
            case .files(let path, _, _, let host, _):
                defer { next += 1 }
                return .pane(WorkspaceBundle.Pane(kind: .files, host: host, path: path))
            }
        }
        let workspaces = state.workspaces.map { saved -> WorkspaceBundle.Workspace in
            // Antigravity sessions (#590) stay out of bundle version 1: cmds 0.60.0 and older fail to decode the whole
            // bundle on an agent they cannot resume. The pane is exported without its session.
            let exported = (saved.agentSessions ?? []).filter { $0.session.agent != .antigravity }
            let sessions = Dictionary(exported.map { ($0.paneIndex, $0.session) }) { first, _ in first }
            let profiles = Dictionary((saved.paneProfiles ?? []).map { ($0.paneIndex, $0.profile) }) { first, _ in first }
            var next = 0
            let layout = convert(saved.layout, sessions: sessions, profiles: profiles, next: &next)
            return WorkspaceBundle.Workspace(title: saved.title, workingDirectory: saved.workingDirectory,
                                             focusedPaneIndex: saved.focusedPaneIndex.flatMap { $0 < next ? $0 : nil },
                                             layout: layout, group: saved.group)
        }
        let info = Bundle.main.infoDictionary ?? [:]
        let bundle = WorkspaceBundle(
            workspaces: workspaces,
            selectedIndex: state.selectedIndex.flatMap { workspaces.indices.contains($0) ? $0 : nil },
            source: .init(version: info["CFBundleShortVersionString"] as? String, build: info["CFBundleVersion"] as? String))
        do {
            return try bundle.validated()
        } catch let error as TransferError {
            throw RPCError(code: 500, message: "cannot export: \(error.message)")
        }
    }

    /// Recreates the (validated) bundle's workspaces. `resume` nil = the app's setting (View › Resume Agent Sessions
    /// on Launch).
    @discardableResult
    func importBundle(_ bundle: WorkspaceBundle, mode: ImportMode = .append, resume: AgentResumeMode? = nil) -> ImportResult {
        let resumeMode = resume ?? AgentResumeSettings.mode
        let previous = workspaces.map(\.id)
        let created = restoreWorkspaces(SessionState(bundle: bundle), resumeMode: resumeMode)
        // Imported members of a group that exists already join it (members stay together).
        normalizeGroups()
        var closed = 0
        if mode == .replace {
            for id in previous where (try? closeWorkspace(id: id, keepsToReopen: false)) != nil { closed += 1 }
            // The replaced session's collapsed groups do not carry over.
            collapsedGroups = []
        }
        if let selected = created[safe: bundle.selectedIndex ?? 0] ?? created.first {
            try? selectWorkspace(id: selected.id)
        }
        emit(.workspaces)
        var offers: [ImportResult.Offer] = []
        for workspace in created {
            for pane in workspace.orderedPanes {
                guard let offer = pane.resumeOffer else { continue }
                offers.append(.init(workspace: workspace.id, pane: pane.id, agent: offer.agent, sessionID: offer.sessionID,
                                    command: AgentResume.typedCommand(for: offer)))
            }
        }
        return ImportResult(workspaces: created.map(\.id), panes: created.reduce(0) { $0 + $1.panes.count },
                            closed: closed, resume: resumeMode, offers: offers)
    }
}

extension SessionState {
    /// The bundle as a session to restore. Local `~` paths are expanded (remote ones are left to the server's shell).
    init(bundle: WorkspaceBundle) {
        func local(_ path: String?) -> String? { path.map { ($0 as NSString).expandingTildeInPath } }
        func node(_ value: WorkspaceBundle.Node, sessions: inout [PaneAgentSession], profiles: inout [PaneProfile],
                  next: inout Int) -> Node {
            switch value {
            case .split(let axis, let ratio, let first, let second):
                let a = node(first, sessions: &sessions, profiles: &profiles, next: &next)
                let b = node(second, sessions: &sessions, profiles: &profiles, next: &next)
                return .split(axis: axis, ratio: ratio, first: a, second: b)
            case .pane(let pane):
                defer { next += 1 }
                if let session = pane.agentSession { sessions.append(PaneAgentSession(paneIndex: next, session: session)) }
                if let profile = pane.profile { profiles.append(PaneProfile(paneIndex: next, profile: profile)) }
                switch pane.kind {
                case .terminal:
                    if let host = pane.host { return .ssh(host: host, remoteCwd: pane.remoteCwd) }
                    return .terminal(cwd: local(pane.cwd))
                case .browser:
                    return .browser(url: pane.url, emulation: pane.emulation, responsive: pane.responsive)
                case .preview:
                    return .preview(path: pane.path ?? NSHomeDirectory(), format: pane.format)
                case .mail: return .browser(url: nil, emulation: nil, responsive: nil)
                case .files:
                    if let host = pane.host { return .files(path: pane.path ?? "", showHidden: nil, follow: nil, host: host) }
                    return .files(path: local(pane.path) ?? NSHomeDirectory(), showHidden: nil, follow: nil, host: nil)
                }
            }
        }
        workspaces = bundle.workspaces.map { workspace in
            var sessions: [PaneAgentSession] = []
            var profiles: [PaneProfile] = []
            var next = 0
            let layout = node(workspace.layout, sessions: &sessions, profiles: &profiles, next: &next)
            let focused = workspace.panes[safe: workspace.focusedPaneIndex ?? 0]
            let isRemote = focused?.kind == .terminal && focused?.host != nil
            return WorkspaceState(title: workspace.title,
                                  workingDirectory: isRemote ? workspace.workingDirectory : local(workspace.workingDirectory),
                                  layout: layout, focusedPaneIndex: workspace.focusedPaneIndex,
                                  agentSessions: sessions.isEmpty ? nil : sessions,
                                  paneProfiles: profiles.isEmpty ? nil : profiles,
                                  group: workspace.group.flatMap { try? WorkspaceGrouping.validatedName($0) })
        }
        selectedIndex = bundle.selectedIndex
    }
}
