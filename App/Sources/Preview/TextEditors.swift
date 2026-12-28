import AppKit
import CmdsCore

/// The editors on this Mac, and opening a file in the one chosen in Settings › General (#1359).
@MainActor
enum TextEditors {
    struct Installed { let app: TextEditorApp; let url: URL }

    static var installed: [Installed] {
        TextEditorApp.all.compactMap(find)
    }

    private static func find(_ app: TextEditorApp) -> Installed? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id),
              FileManager.default.isExecutableFile(atPath: app.toolPath(app: url.path)) else { return nil }
        return Installed(app: app, url: url)
    }

    /// nil: none chosen, or it is gone from this Mac.
    static var chosen: Installed? {
        AppSettings.shared.textEditor.flatMap { id in TextEditorApp.all.first { $0.id == id } }.flatMap(find)
    }

    static func open(_ file: FileReference, in editor: Installed) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: editor.app.toolPath(app: editor.url.path))
        process.arguments = editor.app.arguments(for: file)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let path = file.path, app = editor.url
        // Its tool failed: the app itself, without the line.
        @Sendable func openWithoutLine() {
            DispatchQueue.main.async { NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: app, configuration: .init()) }
        }
        process.terminationHandler = { if $0.terminationStatus != 0 { openWithoutLine() } }
        DispatchQueue.global(qos: .userInitiated).async {
            do { try process.run() } catch { openWithoutLine() }
        }
    }
}
