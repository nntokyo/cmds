import AppKit
import Combine
import CmdsCore
import os
import UserNotifications

/// Files panes. (moved out of AppController.swift.)
extension AppController {
    /// `files.open`: lists a local folder in a files pane split off `paneID` (default: focused pane). When `paneID` is
    /// a files pane, it shows the folder instead. A file's folder is listed with the file selected. `path` must be
    /// absolute (the CLI resolves relative paths against its cwd). With `host`, a folder on that SSH host: `path` may
    /// also be `~/…`, relative to the remote home or empty (home); it is checked by the listing, which shows errors in
    /// the pane.
    @discardableResult
    func openFolder(paneID: String? = nil, path raw: String, host rawHost: String? = nil,
                    direction: SplitDirection = .right, focus: Bool = true, tree: Bool = false,
                    recordOpener: Bool = false) throws -> PaneInfo {
        if let rawHost {
            let info = try openRemoteFolder(paneID: paneID, host: rawHost, path: raw, direction: direction, focus: focus,
                                            recordOpener: recordOpener)
            if tree { showFolderTree(paneID: info.id) }
            return info
        }
        let info = try openLocalFolder(paneID: paneID, path: raw, direction: direction, focus: focus,
                                       recordOpener: recordOpener)
        if tree { showFolderTree(paneID: info.id) }
        return info
    }

    /// File › Open Folder Tree (⌃⌘E) and the folder tree button at the bottom of the sidebar: the focused pane's folder
    /// (else the workspace's, else home) as a tree in a files pane split to the right. A files pane of the workspace that
    /// already shows its tree is focused instead of opening another; a focused files pane shows its own tree.
    @discardableResult
    func openFolderTreePane() throws -> PaneInfo {
        if focusedPane == nil { createWorkspace() }
        guard let workspace = selectedWorkspace, let source = workspace.focusedPane else {
            throw RPCError.notFound("no workspace")
        }
        if let existing = workspace.orderedPanes.first(where: { $0.files?.showsFolderTree == true }) {
            try focusPane(id: existing.id)
            return try paneInfo(id: existing.id)
        }
        if source.files != nil {
            showFolderTree(paneID: source.id)
            try focusPane(id: source.id)
            return try paneInfo(id: source.id)
        }
        if let ssh = source.ssh {
            return try openFolder(paneID: source.id, path: source.workingDirectory ?? ssh.launch.remoteCwd ?? "",
                                  host: ssh.launch.host, tree: true)
        }
        let folder = [source.workingDirectory, workspace.localWorkingDirectory]
            .compactMap { $0 }.first { $0.hasPrefix("/") && FilesPane.isFolder($0) } ?? NSHomeDirectory()
        return try openFolder(paneID: source.id, path: folder, tree: true)
    }

    /// `tree` of `files.open` (#490): the files pane shows its folder tree, from the folder it lists unless the tree
    /// it already shows holds that folder.
    func showFolderTree(paneID: String) {
        guard let files = pane(id: paneID)?.files, !files.showsFolderTree else { return }
        files.setFolderTree(files.folder)
    }

    func openLocalFolder(paneID: String?, path raw: String, direction: SplitDirection, focus: Bool,
                                 recordOpener: Bool) throws -> PaneInfo {
        guard raw.hasPrefix("/") else { throw RPCError.invalidParams("path must be absolute: \(raw)") }
        let path = (raw as NSString).standardizingPath
        guard FileManager.default.fileExists(atPath: path) else { throw RPCError.notFound("no such file or folder: \(path)") }
        var folder = path
        var select: [String]?
        if !FilesPane.isFolder(path) {
            folder = (path as NSString).deletingLastPathComponent
            select = [(path as NSString).lastPathComponent]
        }
        let source = try resolvePane(paneID)
        if let files = source.files, !files.isRemote {
            files.navigate(to: folder, select: select)
            if focus { try focusPane(id: source.id) }
            return try paneInfo(id: source.id)
        }
        let info = try split(paneID: source.id, direction: direction, kind: .files, cwd: folder, focus: focus,
                             recordOpener: recordOpener)
        if let select { pane(id: info.id)?.files?.navigate(to: folder, select: select) }
        return info
    }

    func openRemoteFolder(paneID: String?, host rawHost: String, path raw: String, direction: SplitDirection,
                                  focus: Bool, recordOpener: Bool) throws -> PaneInfo {
        let host: String
        let path: String
        do {
            host = try RemoteFilesHost.validate(rawHost)
            path = try RemotePath.checked(raw)
        } catch let error as SSHLaunch.InvalidInput {
            throw RPCError.invalidParams(error.description)
        } catch let error as S3Endpoint.Invalid {
            throw RPCError.invalidParams(error.description)
        } catch let error as RemotePath.Invalid {
            throw RPCError.invalidParams(error.description)
        }
        let source = try resolvePane(paneID)
        if let files = source.files, files.host == host {
            files.waitingForConnect = false
            files.navigate(to: path.isEmpty ? "~" : path)
            if focus { try focusPane(id: source.id) }
            return try paneInfo(id: source.id)
        }
        return try split(paneID: source.id, direction: direction, kind: .files, cwd: path, focus: focus, filesHost: host,
                         recordOpener: recordOpener)
    }

    /// The files pane that Copy / Move to Other Pane of `pane` goes to: of the workspace's other files panes, the one
    /// focused most recently.
    func otherFilesPane(for pane: Pane) -> Pane? {
        guard let workspace = workspace(id: pane.workspaceID) else { return nil }
        return workspace.orderedPanes.filter { $0.files != nil && $0.id != pane.id }.max { $0.focusedAt < $1.focusedAt }
    }

    /// The terminal that files panes with Follow Terminal follow: the workspace's local terminal pane focused most
    /// recently (else the first one).
    func followedTerminal(in workspace: Workspace) -> Pane? {
        workspace.orderedPanes.filter { $0.kind == .terminal && $0.ssh == nil }.max { $0.focusedAt < $1.focusedAt }
    }

    /// `terminal` changed directory or took focus: files panes following it go there.
    func followTerminal(_ terminal: Pane, in workspace: Workspace) {
        guard terminal.kind == .terminal, terminal.ssh == nil, let directory = terminal.workingDirectory,
              followedTerminal(in: workspace) === terminal else { return }
        for pane in workspace.orderedPanes { pane.files?.follow(directory) }
    }

    /// Follow Terminal was switched on in a files pane: go to the followed terminal's directory now.
    func followTerminal(filesPane pane: Pane) {
        guard let workspace = workspace(id: pane.workspaceID),
              let directory = followedTerminal(in: workspace)?.workingDirectory else { return }
        pane.files?.follow(directory)
    }
}
