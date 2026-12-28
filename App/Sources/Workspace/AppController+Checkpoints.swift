import AppKit
import CmdsCore

/// The project's files when the last prompt was sent in a pane, for Show Changes Since the Last Prompt (#1366). Goes with the pane; not kept
/// over a restart. Read and written on `AppController.checkpointQueue` only.
final class LastPromptFiles: @unchecked Sendable {
    /// `files`: the checkpoint, or why there is none.
    var last: (date: Date, directory: String, files: Result<GitCheckpoint.Checkpoint, Error>)?
}

/// Checkpoints of a git project at each Claude Code prompt, and restoring one (#1096, `GitCheckpoint`).
extension AppController {
    /// One queue for every checkpoint: git commands of two turns never overlap in a repository.
    static let checkpointQueue = DispatchQueue(label: "cmds.checkpoints", qos: .utility)

    /// A prompt was sent to Claude Code in `pane`: its project's files are saved, if it is a git project.
    func takeCheckpoint(_ pane: Pane, title: String) {
        let lastPrompt = pane.lastPromptFiles
        guard AppSettings.shared.agentCheckpoints, pane.ssh == nil, let directory = pane.workingDirectory else {
            // An older prompt's files are not the last prompt's.
            return Self.checkpointQueue.async { lastPrompt.last = nil }
        }
        let now = Date()
        Self.checkpointQueue.async {
            let files = Result { try GitCheckpoint.current(in: directory, title: title).checkpoint }
            lastPrompt.last = (now, directory, files)
            // Not a git project, a repository left out (LFS, sparse checkout, submodules), too many new files: nothing to do.
            if case .failure(let error) = files, !(error is GitCheckpoint.Failure) {
                NSLog("cmds checkpoint: %@", String(describing: error))
            }
        }
    }

    /// What changed since the last prompt in the pane `focused`, else since the latest one in `panes` (#1366). The checkpoints' queue is asked
    /// first, so that a prompt sent just before counts; git then runs outside it: another pane's checkpoint does not wait for the comparison.
    static func changesSinceLastPrompt(in panes: [(id: String, title: String, files: LastPromptFiles)], focused: String?) async throws -> Worktrees.Changes {
        let found: (title: String, date: Date, directory: String, files: Result<GitCheckpoint.Checkpoint, Error>)? = await withCheckedContinuation { continuation in
            checkpointQueue.async {
                let had = panes.compactMap { pane in pane.files.last.map { (id: pane.id, title: pane.title, last: $0) } }
                let chosen = had.first { $0.id == focused } ?? had.max { $0.last.date < $1.last.date }
                continuation.resume(returning: chosen.map { ($0.title, $0.last.date, $0.last.directory, $0.last.files) })
            }
        }
        guard let found else {
            throw RPCError.notFound(String(localized: "There is nothing to compare with yet: cmds has saved no files at a prompt to Claude Code here since it started. Check that Settings › Agents › Checkpoints is on and that Claude Code has cmds's hooks, then send a prompt. This works from that prompt on.", comment: "Show Changes Since the Last Prompt (#1366)"))
        }
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let name = "the last prompt in “\(found.title.components(separatedBy: .newlines).joined(separator: " "))”, \(time.string(from: found.date))"
        return try await git { try GitCheckpoint.changes(since: found.files.get(), named: name, in: found.directory) }
    }

    /// Pane › Restore Checkpoint…: lists the project's checkpoints, shows how many files a restore changes and
    /// asks before restoring.
    func chooseCheckpoint(for pane: Pane) {
        guard pane.ssh == nil, let directory = pane.workingDirectory else { return NSSound.beep() }
        let window = pane.container.window
        Self.checkpointQueue.async {
            let listed = Result { try GitCheckpoint.list(in: directory) }
            DispatchQueue.main.async {
                let list: [GitCheckpoint.Checkpoint]
                switch listed {
                case .success(let found): list = found
                case .failure(let error): return Self.showError(error, in: window)
                }
                guard !list.isEmpty else {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "No checkpoints yet", comment: "Restore Checkpoint (#1096)")
                    alert.informativeText = String(localized: "A checkpoint is saved when you send a prompt to Claude Code in a git project (Settings › Agents › Checkpoints).", comment: "Restore Checkpoint (#1096)")
                    Self.present(alert, in: window) { _ in }
                    return
                }
                self.askWhichCheckpoint(list, directory: directory, window: window)
            }
        }
    }

    private func askWhichCheckpoint(_ list: [GitCheckpoint.Checkpoint], directory: String, window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Restore the project to before…", comment: "Restore Checkpoint (#1096)")
        alert.informativeText = String(localized: "Each checkpoint is the project’s files when that prompt was sent.", comment: "Restore Checkpoint (#1096)")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 420, height: 26), pullsDown: false)
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        // Items added to the menu itself: `addItem(withTitle:)` drops one whose title is already there.
        for checkpoint in list {
            popup.menu?.addItem(NSMenuItem(title: "\(formatter.string(from: checkpoint.date))  \(checkpoint.title)",
                                           action: nil, keyEquivalent: ""))
        }
        alert.accessoryView = popup
        alert.addButton(withTitle: String(localized: "Continue…", comment: "Restore Checkpoint (#1096)"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        Self.present(alert, in: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let checkpoint = list[popup.indexOfSelectedItem]
            Self.checkpointQueue.async {
                let changes = Result { try GitCheckpoint.changes(to: checkpoint, in: directory) }
                DispatchQueue.main.async {
                    switch changes {
                    case .success(let paths): self.confirmRestore(checkpoint, changes: paths, directory: directory, window: window)
                    case .failure(let error): Self.showError(error, in: window)
                    }
                }
            }
        }
    }

    private func confirmRestore(_ checkpoint: GitCheckpoint.Checkpoint, changes: [String], directory: String,
                                window: NSWindow?) {
        let alert = NSAlert()
        guard !changes.isEmpty else {
            alert.messageText = String(localized: "Nothing to restore", comment: "Restore Checkpoint (#1096)")
            alert.informativeText = String(localized: "The files are the same as at that checkpoint.", comment: "Restore Checkpoint (#1096)")
            Self.present(alert, in: window) { _ in }
            return
        }
        alert.messageText = String(localized: "Restore \(changes.count) files?", comment: "Restore Checkpoint (#1096)")
        let shown = changes.prefix(8).joined(separator: "\n") + (changes.count > 8 ? "\n…" : "")
        alert.informativeText = String(localized: "The files go back to how they were before “\(checkpoint.title)”. Files added since go to the Trash. Your commits, branches and staged changes stay as they are, and a checkpoint of the files as they are now is saved first, so this can be undone.\n\n\(shown)", comment: "Restore Checkpoint (#1096)")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Restore", comment: "Restore Checkpoint (#1096)"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        Self.present(alert, in: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Self.checkpointQueue.async {
                let result = Result {
                    try GitCheckpoint.restore(checkpoint, in: directory) { url in
                        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    }
                }
                DispatchQueue.main.async {
                    let done = NSAlert()
                    switch result {
                    case .success(let restore):
                        done.messageText = String(localized: "Restored", comment: "Restore Checkpoint (#1096)")
                        var text = restore.removed.isEmpty
                            ? String(localized: "\(restore.restored.count) files restored.", comment: "Restore Checkpoint (#1096)")
                            : String(localized: "\(restore.restored.count) files restored; \(restore.removed.count) added since are in the Trash.", comment: "Restore Checkpoint (#1096)")
                        if !restore.skipped.isEmpty {
                            text += "\n\n" + String(localized: "Left as they are (ignored now, or a folder now): \(restore.skipped.prefix(8).joined(separator: ", "))", comment: "Restore Checkpoint (#1096)")
                        }
                        done.informativeText = text
                    case .failure(let error):
                        done.messageText = String(localized: "Could not restore", comment: "Restore Checkpoint (#1096)")
                        done.informativeText = error.localizedDescription
                    }
                    Self.present(done, in: window) { _ in }
                }
            }
        }
    }

    private static func showError(_ error: Error, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Could not restore", comment: "Restore Checkpoint (#1096)")
        alert.informativeText = error.localizedDescription
        present(alert, in: window) { _ in }
    }

    private static func present(_ alert: NSAlert, in window: NSWindow?, then: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window { alert.beginSheetModal(for: window, completionHandler: then) } else { then(alert.runModal()) }
    }
}
