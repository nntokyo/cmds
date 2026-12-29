import AppKit
import CmdsCore

/// Edit › Find › Find in Project (#1368): what the panel (`CommandPalette`) lists for each text: files by name, then lines. git and the comparing of names
/// run off the main thread; a new text, or the panel's end, stops what still runs.
@MainActor
final class ProjectFinder {
    typealias Results = [(item: CommandPaletteItem, result: FuzzyMatch.Result)]

    /// `first`: the files, lines follow. `whole`: these files with the lines after them. `only`: all at once.
    enum Stage { case first, whole, only }

    /// The results so far for the last text.
    var onResults: ((_ results: Results, _ stage: Stage) -> Void)?

    private weak var controller: AppController?
    private let pane: Pane
    private let folder: String
    /// Read once, when the panel opens.
    private let files: Task<Result<ProjectSearch.Files, Error>, Never>
    private let reading = CommandOutput.Cancellation()
    private var searching: CommandOutput.Cancellation?

    init(folder: String, pane: Pane, controller: AppController) {
        (self.folder, self.pane, self.controller) = (folder, pane, controller)
        files = Task.detached(priority: .userInitiated) { [reading] in Result { try ProjectSearch.files(in: folder, cancellation: reading) } }
    }

    func stop() {
        reading.cancel()
        searching?.cancel()
        onResults = nil
    }

    func search(_ text: String) {
        searching?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces), cancellation = CommandOutput.Cancellation()
        searching = cancellation
        guard !query.isEmpty else { onResults?([], .only); return }
        Task { [weak self, files] in
            let project: ProjectSearch.Files
            switch await files.value {
            case .success(let read): project = read
            case .failure(let error):
                guard !cancellation.isCancelled else { return }
                self?.onResults?([Self.note(for: error, folder: self?.folder ?? "")], .only)
                return
            }
            let names = await Task.detached(priority: .userInitiated) {
                let found = ProjectSearch.names(query, in: project, cancellation: cancellation)
                return (hits: ProjectSearch.openable(found.hits, in: project.top), isCut: found.isCut)
            }.value
            guard !cancellation.isCancelled, let self else { return }
            var results = names.hits.map { self.result($0, top: project.top) }
            onResults?(results, .first)
            let lines = await Task.detached(priority: .userInitiated) { Result { try ProjectSearch.lines(query, in: project, cancellation: cancellation) } }.value
            guard !cancellation.isCancelled else { return }
            switch lines {
            case .success(let found):
                results += found.hits.map { self.result($0, top: project.top) }
                if names.isCut || found.isCut || project.isCut {
                    results.append(Self.note(String(localized: "There is more: type more of the text", comment: "Find in Project (#1368): last row, not everything is listed")))
                } else if results.isEmpty {
                    results.append(Self.note(String(localized: "Not found")))
                }
            case .failure(let error): results.append(Self.note(for: error, folder: project.top))
            }
            onResults?(results, .whole)
        }
    }

    // Its rows hold the finder: the panel, its only other owner, is gone when the chosen row runs.
    private func result(_ hit: ProjectSearch.FileHit, top: String) -> Results.Element {
        let item = CommandPaletteItem(kind: .file, title: hit.name, detail: hit.folder) { [self] in open(hit.path, in: top) }
        return (item, FuzzyMatch.Result(score: 0, positions: hit.positions))
    }

    private func result(_ hit: ProjectSearch.LineHit, top: String) -> Results.Element {
        let item = CommandPaletteItem(kind: .text, title: hit.text, detail: "\(hit.path):\(hit.line)") { [self] in open(hit.path, line: hit.line, in: top) }
        return (item, FuzzyMatch.Result(score: 0, positions: hit.positions))
    }

    private func open(_ path: String, line: Int? = nil, in top: String) {
        guard let controller, controller.pane(id: pane.id) != nil else { return NSSound.beep() }
        controller.openFileFromTerminal(pane, path: (top as NSString).appendingPathComponent(path), line: line, focus: true)
    }

    private static func note(_ text: String, detail: String = "") -> Results.Element {
        (CommandPaletteItem(kind: .note, title: text, detail: detail) {}, FuzzyMatch.Result(score: 0, positions: []))
    }

    private static func note(for error: Error, folder: String) -> Results.Element {
        switch error as? ProjectSearch.Failure {
        case .notARepository?:
            note(String(localized: "This folder is not in a git repository", comment: "Find in Project (#1368)"), detail: folder.abbreviatingHome)
        case .failed(let why)?: note(String(localized: "git could not search", comment: "Find in Project (#1368); git's own words follow in the line below"), detail: why)
        default: note(String(localized: "git could not search", comment: "Find in Project (#1368); git's own words follow in the line below"), detail: "\(error)")
        }
    }
}
