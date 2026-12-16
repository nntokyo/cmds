import CmdsCore
import Foundation
import WebKit

/// Boxes the person moved by hand in Markdown previews' ER diagrams (#878): file → diagram ordinal → entity name →
/// top-left. Kept in `er-arrangements.json` in the support folder, never in the Markdown file. Bounded: names and
/// points are checked, and only the most recently arranged files are kept.
@MainActor
final class ERArrangementStore {
    static let shared = ERArrangementStore(url: CmdsEnv.supportDirectoryURL().appendingPathComponent("er-arrangements.json"))

    static let maxFiles = 200
    static let maxEntities = 2_000
    static let maxNameLength = 500

    private struct File: Codable {
        var diagrams: [String: [String: ERPoint]]
        var used: Date
    }

    private let url: URL
    private var files: [String: File]

    init(url: URL) {
        self.url = url
        let data = try? Data(contentsOf: url)
        files = data.flatMap { try? JSONDecoder().decode([String: File].self, from: $0) } ?? [:]
    }

    func arrangements(forFileAt path: String) -> [Int: [String: ERPoint]] {
        guard let file = files[Self.key(path)] else { return [:] }
        var result: [Int: [String: ERPoint]] = [:]
        for (ordinal, points) in file.diagrams {
            guard let index = Int(ordinal) else { continue }
            result[index] = points.filter { $0.value.isValid }
        }
        return result
    }

    /// Keeps a moved box; false when the request is not one to keep (the caller then redraws nothing).
    @discardableResult
    func move(fileAt path: String, ordinal: Int, name: String, to point: ERPoint) -> Bool {
        guard (0..<10_000).contains(ordinal), !name.isEmpty, name.count <= Self.maxNameLength, point.isValid else { return false }
        let key = Self.key(path)
        var file = files[key] ?? File(diagrams: [:], used: Date())
        var points = file.diagrams[String(ordinal)] ?? [:]
        guard points[name] != nil || points.count < Self.maxEntities else { return false }
        points[name] = ERPoint(x: point.x.rounded(), y: point.y.rounded())
        file.diagrams[String(ordinal)] = points
        file.used = Date()
        files[key] = file
        trim()
        save()
        return true
    }

    /// A table renamed from the diagram keeps its place.
    func rename(fileAt path: String, ordinal: Int, from old: String, to new: String) {
        let key = Self.key(path)
        guard var file = files[key], var points = file.diagrams[String(ordinal)], let point = points.removeValue(forKey: old) else { return }
        points[new] = point
        file.diagrams[String(ordinal)] = points
        files[key] = file
        save()
    }

    /// Back to the automatic layout for one diagram.
    func reset(fileAt path: String, ordinal: Int) {
        let key = Self.key(path)
        guard var file = files[key], file.diagrams.removeValue(forKey: String(ordinal)) != nil else { return }
        if file.diagrams.isEmpty { files.removeValue(forKey: key) } else { files[key] = file }
        save()
    }

    private func trim() {
        guard files.count > Self.maxFiles else { return }
        for (key, _) in files.sorted(by: { $0.value.used < $1.value.used }).prefix(files.count - Self.maxFiles) {
            files.removeValue(forKey: key)
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(files) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private static func key(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path }
}

/// Receives the preview script's messages (`ERInteraction`) for one preview pane; holds the pane weakly.
final class ERMessageHandler: NSObject, WKScriptMessageHandler {
    weak var pane: PreviewPane?

    init(_ pane: PreviewPane) { self.pane = pane }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the app's own content world has this handler; the page cannot post to it. Check the shape anyway.
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
              let op = body["op"] as? String, let ordinal = body["er"] as? Int else { return }
        let name = body["name"] as? String
        let x = (body["x"] as? NSNumber)?.doubleValue, y = (body["y"] as? NSNumber)?.doubleValue
        MainActor.assumeIsolated {
            guard let pane else { return }
            switch op {
            case "move":
                guard let name, let x, let y else { return }
                pane.erMoved(ordinal: ordinal, name: name, to: ERPoint(x: x, y: y))
            case "reset":
                pane.erReset(ordinal: ordinal)
            case "edit":
                guard let first = body["first"] as? Int, let count = body["count"] as? Int, first > 1, (1...20_000).contains(count),
                      let hash = body["hash"] as? String, hash.count <= 32 else { return }
                pane.erEdit(ordinal: ordinal, lines: first..<(first + count), hash: hash, table: name ?? "")
            default:
                return
            }
        }
    }
}
