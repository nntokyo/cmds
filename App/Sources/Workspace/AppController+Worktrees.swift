import AppKit
import CmdsCore

/// Worktree workspaces (docs/guide/workspaces-and-panes.md "Worktree workspaces", #172): a workspace in a new git
/// worktree, Show Changes, and removing the worktree when its workspace closes. git always runs off the main thread
/// (`Worktrees` blocks); only the results come back here. Failures are `WorktreeError`s (the socket API sends their
/// English `description`, the UI its own text) or `RPCError`s.
extension AppController {
    /// `cmds new --worktree`: creates the branch and worktree from `directory`'s repository, remembers it in
    /// `WorktreeRegistry` and opens a workspace there. Returns the workspace and a warning when `git fetch` failed.
    func createWorktreeWorkspace(from directory: String, request: Worktrees.Request, title: String? = nil,
                                 command: String? = nil, account: ClaudeAccount? = nil) async throws
        -> (info: WorkspaceInfo, warning: String?) {
        let directory = (directory as NSString).expandingTildeInPath
        let creation = try await Self.git { try Worktrees.create(request, from: directory) }
        WorktreeRegistry.shared.add(creation.record)
        let info = createWorkspace(title: title, cwd: creation.record.path, command: command, account: account)
        workspace(id: info.id)?.worktreePath = creation.record.path
        return (try workspaceInfo(id: info.id), creation.fetchWarning)
    }

    // MARK: - Show Changes

    /// Folder of the diff Show Changes writes for a workspace (`$TMPDIR/cmds-changes/<workspace>`, replaced each time).
    static func changesFolder(workspaceID: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cmds-changes", isDirectory: true)
            .appendingPathComponent(workspaceID, isDirectory: true)
    }

    /// A closed workspace's Show Changes diff goes with it (`closeWorkspace`; #176).
    func removeChangesFolder(workspaceID: String) {
        let folder = Self.changesFolder(workspaceID: workspaceID)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            NSLog("cmds: could not remove the Show Changes diff \(folder.path): \(error)")
        }
    }

    /// What Show Changes compares the working tree with; the raw value is in the file's name.
    enum ShowChangesScope: String {
        case branch = "changes"
        /// Only what is not committed, which is what the number in the sidebar counts (#1356).
        case uncommitted
        /// What changed since the last prompt to Claude Code (#1366).
        case lastPrompt = "since the last prompt"
    }

    /// Show Changes: the workspace's branch compared with its base (the worktree's for one cmds created, else the
    /// repository's default branch) as a diff preview, in the preview pane already showing it, else in a new one split
    /// to the right of the focused pane. The keyboard stays where it is. `scope`: what to compare with. `reveal`: a person asked for it, so a preview behind another tab or a zoomed pane is
    /// brought to the front.
    @discardableResult
    func showChanges(workspaceID: String?, _ scope: ShowChangesScope = .branch, reveal: Bool = false) async throws -> (pane: PaneInfo, path: String) {
        let workspace = try resolveWorkspace(workspaceID)
        guard !workspace.isRemote, let directory = Worktrees.folderToCompare(uncommitted: scope == .uncommitted, worktree: workspace.worktreePath,
                                                                                    workingDirectory: workspace.workingDirectory) else {
            throw RPCError.invalidParams("Show Changes needs a local folder (workspace \(workspace.id))")
        }
        let base = workspace.createdWorktree?.base
        let changes = switch scope {
        case .branch: try await Self.git { try Worktrees.changes(in: directory, base: base) }
        case .uncommitted: try await Self.git { try Worktrees.uncommittedChanges(in: directory) }
        case .lastPrompt:
            try await Self.changesSinceLastPrompt(in: workspace.orderedPanes.map { ($0.id, $0.title, $0.lastPromptFiles) }, focused: workspace.focusedPaneID)
        }
        // The workspace may have closed while git ran: then nothing is written (its folder is already gone).
        let current = try resolveWorkspace(workspace.id)

        let folder = Self.changesFolder(workspaceID: workspace.id)
        let name = (changes.branch ?? (changes.root as NSString).lastPathComponent).replacingOccurrences(of: "/", with: "-")
        let file = folder.appendingPathComponent("\(name) \(scope.rawValue).diff")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(changes.text.utf8).write(to: file, options: .atomic)
        } catch {
            throw RPCError(code: 500, message: "cannot write the diff: \((error as NSError).apiMessage)")
        }
        // Not one behind the pane with the keyboard: in front it would hide where the person types.
        let keyboardTabs = current.focusedPane.flatMap { current.root?.leaf(for: $0.id)?.tabs } ?? []
        if let existing = current.orderedPanes.first(where: { pane in
            (pane.preview.map { $0.path.hasPrefix(folder.path + "/") } ?? false)
                && !(reveal && pane.id != current.focusedPaneID && keyboardTabs.contains(pane.id))
        }), let preview = existing.preview {
            preview.open(path: file.path, format: .diff)
            var moved = false
            if reveal {
                if let root = current.root, root.isBackgroundTab(existing.id) { moved = root.leaf(for: existing.id)?.selectTab(existing.id) == true }
                if let zoomed = current.zoomedPaneID, zoomed != existing.id {
                    current.zoomedPaneID = nil
                    moved = true
                }
            }
            emit(moved ? .workspace(id: current.id) : .pane(workspaceID: current.id, paneID: existing.id))
            return (try paneInfo(id: existing.id), file.path)
        }
        guard let source = current.focusedPane ?? current.orderedPanes.first else { throw RPCError.notFound("no pane") }
        let pane = try split(paneID: source.id, direction: .right, kind: .preview, focus: false,
                             file: PreviewTarget(path: file.path, format: .diff))
        return (pane, file.path)
    }

    // MARK: - Remove

    /// The worktree closing this workspace may remove: one cmds created, that no other workspace is in.
    func worktreeToRemove(onClosing workspace: Workspace) -> WorktreeRecord? {
        guard let record = workspace.createdWorktree else { return nil }
        let others = workspaces.filter { $0 !== workspace }
        return others.contains { $0.createdWorktree?.path == record.path } ? nil : record
    }

    /// Why the worktree must stay (empty: it may be removed); git runs off the main thread.
    func worktreeRemovalRefusals(_ record: WorktreeRecord) async throws -> [WorktreeRefusal] {
        try await Self.git { try Worktrees.removalRefusals(record) }
    }

    /// `workspace.close` with `removeWorktree` (and Close and Remove Worktree): checks first and keeps the workspace
    /// open when the worktree must stay; otherwise closes it and removes the worktree (`git worktree remove`, checked
    /// again). Returns the removed worktree.
    @discardableResult
    func closeWorkspaceRemovingWorktree(id: String?) async throws -> WorktreeRecord {
        let workspace = try resolveWorkspace(id)
        guard let record = worktreeToRemove(onClosing: workspace) else {
            if let created = workspace.createdWorktree { throw WorktreeError.inUse(created.path) }
            throw WorktreeError.notCreatedByCmds(workspace.worktreePath ?? workspace.workingDirectory ?? workspace.id)
        }
        let refusals = try await worktreeRemovalRefusals(record)
        guard refusals.isEmpty else { throw WorktreeError.refused(refusals) }
        if self.workspace(id: workspace.id) != nil { try closeWorkspace(id: workspace.id) }
        // Its folder goes: nothing to open again (Reopen Closed Workspace would open the home folder instead), also
        // while git removes it; kept again if the removal fails.
        let kept = closedWorkspaces.entries.filter { $0.workspaceID == workspace.id }
        closedWorkspaces.forget(workspaceID: workspace.id)
        do {
            try await Self.git { try Worktrees.remove(record) }
        } catch {
            kept.forEach { closedWorkspaces.restore($0) }
            throw error
        }
        // Other workspaces closed earlier in the same folder.
        forgetClosedWorkspaces(in: record.path)
        WorktreeRegistry.shared.remove(record)
        emit(.workspaces)
        return record
    }

    // MARK: - Helpers

    /// Runs blocking git work off the main thread.
    static func git<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }
}
