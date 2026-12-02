#if DEBUG
import AppKit
import CmdsCore

/// Tests only (`debug.files` / `debug.files_snapshot`, docs/internals/testing.md): drive a files pane without UI
/// scripting.
extension FilesPane {
    /// `state` (default) reports; `select` (names), `copyToOther`, `moveToOther`, `newFolder`, `rename` (name,
    /// newName), `paste` (paths, move; `host:/path` for remote items), `trash`, `reload` (also Connect), `goto` (path),
    /// `hidden` (on), `follow` (on), `preview`, `terminal`, `back`, `forward`, `up`, `edit` (remote: download the
    /// selected files for editing; opened in their apps only with `open: true`), `stopEditing`, `compare` (opens Compare and Sync with the other pane; then `debug.compare`). `conflict` answers
    /// name conflicts of later operations without asking (keepBoth, replace, skip, stop; for an edited file changed on
    /// the server: replace keeps mine, skip keeps theirs, keepBoth saves mine as a copy). `editing` lists the edits of
    /// this pane: name, server path, copy, busy, notUploaded.
    func debugPerform(_ params: JSONValue?) throws -> JSONValue {
        let action = params?["action"]?.stringValue ?? "state"
        if let raw = params?["conflict"]?.stringValue {
            let answers: [String: FileOperation.Resolution] = ["keepBoth": .keepBoth, "replace": .replace, "skip": .skip, "stop": .stop]
            guard let answer = answers[raw] else { throw RPCError.invalidParams("conflict must be keepBoth, replace, skip or stop") }
            debugConflictAnswer = answer
        }
        switch action {
        case "state": break
        case "select": selectNames((params?["names"]?.arrayValue ?? []).compactMap(\.stringValue))
        case "copyToOther": copyToOtherPane()
        case "moveToOther": moveToOtherPane()
        case "newFolder": newFolder()
        case "rename":
            guard let name = params?["name"]?.stringValue, let newName = params?["newName"]?.stringValue,
                  let row = rows.firstIndex(where: { $0.name == name }) else { throw RPCError.invalidParams("name/newName") }
            rename(rows[row], to: newName)
        case "beginRename":
            // As F2 / Rename: the name of `name` becomes editable (#504).
            guard let name = params?["name"]?.stringValue, let row = rows.firstIndex(where: { $0.name == name }) else {
                throw RPCError.invalidParams("name")
            }
            window?.makeFirstResponder(tableView)
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            renameSelection()
        case "typeRename":
            // As typing `text` into the name being edited and pressing Return (#504).
            guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else {
                throw RPCError.invalidParams("no name is being edited")
            }
            editor.string = params?["text"]?.stringValue ?? ""
            editor.insertNewline(nil)
        case "paste":
            let paths = (params?["paths"]?.arrayValue ?? []).compactMap(\.stringValue)
            let move = params?["move"]?.boolValue ?? false
            let sources = try paths.map { path -> FileLocation in
                do { return try FileLocation.parse(path) } catch { throw RPCError.invalidParams("\(error)") }
            }
            copyOrMoveHere(sources, move: move)
        case "trash": moveToTrash()
        case "reload": reload()
        case "goto":
            guard let path = params?["path"]?.stringValue else { throw RPCError.invalidParams("path") }
            navigate(to: isRemote ? RemotePath.resolve(typed: path, in: folder) : FileNames.resolve(typed: path, in: folder))
        case "hidden": setShowHidden(params?["on"] != .bool(false))
        case "follow": setFollowsTerminal(params?["on"] != .bool(false))
        case "preview": previewSelection()
        case "open": openSelection()  // as Return on the selection
        case "terminal": openTerminalHere()
        case "back": goBack()
        case "forward": goForward()
        case "up": goUp()
        case "edit":
            let files = selectedEntries.filter { !$0.isFolder }
            guard isRemote, !files.isEmpty else { throw RPCError.invalidParams("select files of a remote pane first") }
            editRemoteFiles(files, open: params?["open"]?.boolValue ?? false)
        case "stopEditing": stopEditing()
        case "compare": compareWithOtherPane()
        case "tree": setFolderTree(params?["on"] != .bool(false) ? (treeRoot ?? folder) : nil)
        case "treeClick":
            // As a click on the row: the list follows (a folder is shown, a file's folder with it selected).
            guard let path = params?["path"]?.stringValue, let row = treePanel.debugRow(path) else {
                throw RPCError.invalidParams("path: a row of the tree")
            }
            treePanel.outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        case "treeExpand", "treeCollapse":
            guard let path = params?["path"]?.stringValue, let row = treePanel.debugRow(path) else {
                throw RPCError.invalidParams("path: a row of the tree")
            }
            let item = treePanel.outline.item(atRow: row)
            if action == "treeExpand" { treePanel.outline.expandItem(item) } else { treePanel.outline.collapseItem(item) }
        case "treeDoubleClick":
            guard let path = params?["path"]?.stringValue, treePanel.debugRow(path) != nil else {
                throw RPCError.invalidParams("path: a row of the tree")
            }
            treePanel.debugOpen(path)
        default: throw RPCError.invalidParams("unknown action \(action)")
        }
        return .object([
            "folder": .string(folder),
            "rows": .array(rows.map { .string($0.name) }),
            "selected": .array(selectedEntries.map { .string($0.name) }),
            "git": gitStates.map { states in .object(states.mapValues { .string($0.rawValue) }) } ?? .null,
            "busy": .bool(operation != nil || activeTransfer != nil || remoteActivity != nil),
            "host": host.map(JSONValue.string) ?? .null,
            "connectionError": connectionError.map(JSONValue.string) ?? .null,
            "loadError": loadError.map(JSONValue.string) ?? .null,
            "waitingForConnect": .bool(waitingForConnect),
            "status": .string(statusLabel.stringValue),
            "back": .number(Double(backStack.count)),
            "forward": .number(Double(forwardStack.count)),
            "showHidden": .bool(showHidden),
            "follow": .bool(followsTerminal),
            "tree": treeRoot.map(JSONValue.string) ?? .null,
            "renaming": .bool((window?.firstResponder as? NSTextView)?.isFieldEditor == true
                              && (window?.firstResponder as? NSTextView)?.delegate is NSTextField),
            // Rows of the tree as shown: "  " per level, "▸"/"▾" for closed/open folders, "*" for the selected row.
            "treeRows": .array(showsFolderTree ? treePanel.debugRows().map(JSONValue.string) : []),
            "editing": .array(RemoteEdits.shared.sessions(of: self).map { session in
                .object([
                    "name": .string(session.name),
                    "path": .string(session.remotePath),
                    "copy": .string(session.copy.path),
                    "busy": .bool(session.uploads.isBusy),
                    "notUploaded": .bool(session.notUploaded),
                ])
            }),
        ])
    }

    /// PNG of the pane as drawn, also while the window is hidden.
    func debugSnapshot() throws -> Data {
        layoutSubtreeIfNeeded()
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { throw RPCError(code: 500, message: "no bitmap") }
        cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw RPCError(code: 500, message: "PNG encoding failed") }
        return png
    }
}
#endif
