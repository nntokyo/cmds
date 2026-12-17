import AppKit
import CmdsCore
import WebKit

/// ER diagrams in the Markdown preview (#878, maps-detail.md 5.1): the app's own script and its messages (moving,
/// resetting and editing tables), and writing edits back to the file.
extension PreviewPane {

    /// The world of the preview's own script: pages run no script, and could not reach this one if they did.
    static let erWorld = WKContentWorld.world(name: ERInteraction.worldName)

    static var erLabels: [String: String] {
        ["zoomOut": String(localized: "Zoom Out"), "zoomIn": String(localized: "Zoom In"),
         "fit": String(localized: "Fit"), "actual": String(localized: "Actual Size"),
         "reset": String(localized: "Reset Layout"),
         "resetHelp": String(localized: "Put every box back where cmds lays it out"),
         "hint": String(localized: "Click a table to see its relationships · drag a table to move it (⌥ arrow keys) · ⌘-scroll to zoom"),
         "close": String(localized: "Close"), "edit": String(localized: "Edit…"), "add": String(localized: "Add Table…")]
    }

    private var erMessagesApply: Bool { renderMode == .markdown && shownPath == path && (loadingPath == nil || loadingPath == path) }

    func erMoved(ordinal: Int, name: String, to point: ERPoint) {
        guard erMessagesApply, ERArrangementStore.shared.move(fileAt: path, ordinal: ordinal, name: name, to: point) else { return }
        renderHTML(keepScroll: true)
    }

    func erReset(ordinal: Int) {
        guard erMessagesApply else { return }
        ERArrangementStore.shared.reset(fileAt: path, ordinal: ordinal)
        renderHTML(keepScroll: true)
    }

    /// Edits a table (`table` empty: adds one) of the ER diagram on `lines` (1-based file lines of the block's
    /// content) in the app's sheet, then writes only that block back. The block must still be the one drawn (`hash`)
    /// when the sheet opens, and unchanged when it saves.
    func erEdit(ordinal: Int, lines range: Range<Int>, hash: String, table: String) {
        guard erMessagesApply, let window else { return }
        // The real file behind a link: written in place, so links, extended attributes and hard links stay.
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let file = Self.readFileText(target), let block = file.mermaidBlock(range) else {
            return erProblem(String(localized: "This diagram cannot be edited here: the file is not UTF-8 text, is larger than 8 MB, or its lines changed."))
        }
        guard ERTextEdit.fingerprint(block) == hash else {
            return erProblem(String(localized: "The diagram changed since it was drawn. Try again once the preview shows it."))
        }
        let original: ERTextEdit.Table?
        if table.isEmpty {
            original = nil
        } else {
            switch ERTextEdit.table(named: table, in: block, firstLine: range.lowerBound) {
            case .failure(let refusal): return erProblem(refusal.message)
            case .success(let found): original = found
            }
        }
        let names = ERTextEdit.tableNames(block, firstLine: range.lowerBound)
        let fileName = target.lastPathComponent
        ERTableEditor.present(on: window, table: original, otherTables: names, fileName: fileName) { [weak self] edited in
            guard let self else { return nil }
            guard let now = Self.readFileText(target), now.mermaidBlock(range) == block else {
                return String(localized: "The diagram's lines in the file changed since this sheet opened. Cancel and try again.")
            }
            let newLines: [String]
            switch ERTextEdit.apply(edited, original: original, to: block, firstLine: range.lowerBound) {
            case .failure(let refusal): return refusal.message
            case .success(let result): newLines = result
            }
            let before = Self.fileData(target) ?? Data()
            let after = now.replacing(range, with: newLines)
            if let problem = Self.writeInPlace(after, to: target) { return problem }
            if let original, original.name != edited.name {
                ERArrangementStore.shared.rename(fileAt: self.path, ordinal: ordinal, from: original.name, to: edited.name)
            }
            let undo = self.webView?.undoManager ?? self.window?.undoManager
            undo?.registerUndo(withTarget: self) { pane in pane.restoreFile(target, to: before, ifStill: after) }
            undo?.setActionName(original == nil ? String(localized: "Add Table") : String(localized: "Edit Table"))
            return nil
        }
    }

    private func erProblem(_ text: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Cannot Edit the Diagram")
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    /// Undo of a table edit: only while the file is still as the edit left it (then redo is offered).
    private func restoreFile(_ target: URL, to old: Data, ifStill written: Data) {
        guard Self.fileData(target) == written else {
            return erProblem(String(localized: "The file changed after the edit, so it was not undone."))
        }
        if let problem = Self.writeInPlace(old, to: target) { return erProblem(problem) }
        let undo = webView?.undoManager ?? window?.undoManager
        undo?.registerUndo(withTarget: self) { pane in pane.restoreFile(target, to: written, ifStill: old) }
    }

    private nonisolated static func fileData(_ url: URL) -> Data? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= ERFileText.maxBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    private nonisolated static func readFileText(_ url: URL) -> ERFileText? { fileData(url).flatMap(ERFileText.init) }

    /// Writes over the file's own bytes (same file, so its links, attributes and permissions stay); a message if not.
    private nonisolated static func writeInPlace(_ data: Data, to url: URL) -> String? {
        do {
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: data)
            try handle.truncate(atOffset: UInt64(data.count))
            try handle.synchronize()
            return nil
        } catch {
            return String(localized: "The file could not be written: \(error.localizedDescription)")
        }
    }

    func restoreERState() {
        guard let state = pendingERState else { return }
        pendingERState = nil
        webView?.evaluateJavaScript("window.cmdsER && window.cmdsER.restore(JSON.parse(\(Self.jsString(state))))",
                                    in: nil, in: Self.erWorld) { _ in }
    }
}

#if DEBUG
extension PreviewPane {
    /// Tests only (`debug.map_action`): a DOM click on the page's `index`-th map action link, in the app's own world.
    func debugClickMapAction(_ index: Int, order: Bool = false) {
        let selector = "a[href=\"\(MapAction.scheme):\(shownMap.nonce)-\(order ? "o" : "")\(index)\"]"
        // A mouse event, not `click()`: the drawn link is an SVG element, which has no `click()`.
        let script = "document.querySelector(\(Self.jsString(selector)))?.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true, view: window}))"
        webView?.evaluateJavaScript(script, in: nil, in: Self.erWorld) { _ in }
    }
}
#endif
