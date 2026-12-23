import AppKit
import CmdsCore
import UniformTypeIdentifiers

/// The pasteboard by MIME type, as programs in a terminal read and write it.
@MainActor
enum TerminalPasteboard {
    /// Its text; the paths of files, quoted for a shell.
    static func text(_ pasteboard: NSPasteboard) -> String? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return ShellQuoting.quote(urls.map(\.path))
        }
        return pasteboard.string(forType: .string)
    }

    static func data(_ pasteboard: NSPasteboard, type: String) -> Data? {
        if VTClipboardContent.isText(type) { return text(pasteboard).map { Data($0.utf8) } }
        guard let type = UTType(mimeType: type) else { return nil }
        return pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier))
    }

    static func types(_ pasteboard: NSPasteboard) -> [String] {
        var seen = Set<String>()
        return (pasteboard.types ?? []).compactMap { type in
            type == .string || type == .fileURL ? "text/plain" : UTType(type.rawValue)?.preferredMIMEType
        }.filter { seen.insert($0).inserted }
    }

    static func write(_ pasteboard: NSPasteboard, _ contents: [(type: String, data: Data)]) {
        pasteboard.clearContents()
        for content in contents {
            if content.type.hasPrefix("text/plain") {
                pasteboard.setString(String(decoding: content.data, as: UTF8.self), forType: .string)
            } else if let type = UTType(mimeType: content.type) {
                pasteboard.setData(content.data, forType: NSPasteboard.PasteboardType(type.identifier))
            }
        }
    }
}
