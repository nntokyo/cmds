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

    /// Its contents of these types; text once, whatever names it is asked for by.
    static func contents(_ pasteboard: NSPasteboard, types: [String]) -> [VTClipboardContent] {
        var seen = Set<String>()
        return types.map { VTClipboardContent.isText($0) ? "text/plain" : $0 }.filter { seen.insert($0).inserted }.compactMap { type in
            data(pasteboard, type: type).map { VTClipboardContent(type: type, data: $0) }
        }
    }

    /// In place of what it has. False: none of the contents could be put there.
    @discardableResult
    static func write(_ pasteboard: NSPasteboard, _ contents: [VTClipboardContent]) -> Bool {
        pasteboard.clearContents()
        func isText(_ content: VTClipboardContent) -> Bool { VTClipboardContent.isText(content.type) || content.type.hasPrefix("text/plain") }
        var isWritten = contents.isEmpty
        // Text once, whatever names it has.
        if let text = contents.first(where: { $0.type == "text/plain" }) ?? contents.first(where: isText) {
            isWritten = pasteboard.setString(String(decoding: text.data, as: UTF8.self), forType: .string)
        }
        for content in contents where !isText(content) {
            guard let type = UTType(mimeType: content.type) else { continue }
            if pasteboard.setData(content.data, forType: NSPasteboard.PasteboardType(type.identifier)) { isWritten = true }
        }
        return isWritten
    }
}
