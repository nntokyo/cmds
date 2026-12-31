import AppKit
import CmdsCore
import Quartz
import UniformTypeIdentifiers

/// Attachments of a mail (#1444): shown by Quick Look or saved, never opened. Each file gets the mark of something from the internet, so
/// that macOS checks it before it is opened.
@MainActor
final class MailAttachments: NSObject, NSWindowDelegate {
    static let shared = MailAttachments()

    private var window: NSPanel?
    private weak var owner: NSView?
    private var folder: URL?

    /// Not kinds that are pages, programs or playlists: Quick Look would run a part of them, or load from the internet.
    nonisolated static func canPreview(_ attachment: MailModel.Attachment, _ data: Data) -> Bool {
        let name = safeName(attachment)
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? UTType(mimeType: attachment.type)
        guard let type, attachment.size <= 100 * 1024 * 1024 else { return false }
        let kinds: [UTType] = [.image, .pdf, .plainText, .audio, .movie, .rtf]
        let ending = (name as NSString).pathExtension.lowercased()
        let office = ["docx", "xlsx", "pptx", "doc", "xls", "ppt", "csv", "pages", "numbers", "key"]
        return !type.conforms(to: .playlist) && !["m3u", "m3u8", "pls"].contains(ending) && !type.conforms(to: .svg) && !type.conforms(to: .html) && !type.conforms(to: .script)
            && (kinds.contains { type.conforms(to: $0) } || office.contains(ending))
            && MailPage.isOfficeFile(data, ending: ending)
    }

    /// The name a stranger gave: no folders, no leading dot, not longer than a file system takes.
    nonisolated static func safeName(_ attachment: MailModel.Attachment) -> String {
        let plain = attachment.name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "_")
        let name = String(plain.drop { $0 == "." || $0 == " " })
        guard !name.isEmpty else { return "attachment" }
        guard name.utf8.count > 200 else { return name }
        let ending = String((name as NSString).pathExtension.prefix(20))
        var stem = String((name as NSString).deletingPathExtension.prefix(150))
        while stem.utf8.count > 170 { stem.removeLast() }
        return ending.isEmpty ? stem : "\(stem).\(ending)"
    }

    private nonisolated static func write(_ attachment: MailModel.Attachment, to url: URL) throws {
        try attachment.part.data.write(to: url, options: .atomic)
        var marked = url
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment as String, kLSQuarantineAgentNameKey as String: "cmds"]
        do { try marked.setResourceValues(values) } catch {
            // Without the mark macOS would not check it.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func save(_ attachment: MailModel.Attachment, in window: NSWindow?, failed: @escaping (String) -> Void) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.safeName(attachment)
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let url = panel.url else { return }
            Task {
                do { try await Task.detached { try Self.write(attachment, to: url) }.value } catch {
                    failed(String(localized: "The attachment could not be saved.", comment: "mail pane (#1444)"))
                }
            }
        }
    }

    func preview(_ attachment: MailModel.Attachment, for owner: NSView?, failed: @escaping (String) -> Void) {
        close()
        let folder = CmdsEnv.supportDirectoryURL().appendingPathComponent("mail-cache/preview-\(UUID().uuidString)", isDirectory: true)
        self.folder = folder
        self.owner = owner
        let file = folder.appendingPathComponent(Self.safeName(attachment))
        Task {
            do {
                try await Task.detached {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try Self.write(attachment, to: file)
                }.value
            } catch {
                return failed(String(localized: "The attachment could not be shown.", comment: "mail pane (#1444)"))
            }
            // Another was asked for meanwhile.
            guard self.folder == folder, let view = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 720, height: 540), style: .normal) else {
                return Self.remove(folder)
            }
            let window = NSPanel(contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
            window.title = file.lastPathComponent
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.delegate = self
            view.previewItem = file as NSURL
            self.window = window
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func close(for owner: NSView) { if self.owner === owner { close() } }

    private func close() {
        window?.delegate = nil
        (window?.contentView as? QLPreviewView)?.close()
        window?.close()
        window = nil
        if let folder { Self.remove(folder) }
        folder = nil
    }

    func windowWillClose(_ notification: Notification) { close() }

    private static func remove(_ folder: URL) { Task.detached { try? FileManager.default.removeItem(at: folder) } }

    /// What a cmds that was ended while a preview was open left behind.
    nonisolated static func removeLeftovers() {
        let folder = CmdsEnv.supportDirectoryURL().appendingPathComponent("mail-cache", isDirectory: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("preview-") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
