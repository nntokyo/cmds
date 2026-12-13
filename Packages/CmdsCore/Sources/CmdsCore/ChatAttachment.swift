import Foundation

/// Files attached in the chat view's message box (#593): they go into the message as their paths, which the agent
/// reads (Claude Code also turns a pasted image path into an image of the message). An image pasted from the
/// clipboard has no file: it is saved as a PNG in cmds' own folder first and removed after `keepDays`.
public enum ChatAttachment {
    /// The folder for pasted images, inside cmds' support folder.
    public static func folder(supportDirectory: URL) -> URL {
        supportDirectory.appendingPathComponent("chat-attachments", isDirectory: true)
    }

    public static let keepDays = 7

    /// A path as it goes into the message: as is when it has no blanks or quotes, else in double quotes (a `"` or
    /// `\` inside escaped). Nil for a path with a line break or another control character: it would split the message
    /// or turn into keys in the CLI.
    public static func reference(path: String) -> String? {
        guard !path.isEmpty, !path.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) })
        else { return nil }
        let plain = path.unicodeScalars.allSatisfy { !CharacterSet.whitespaces.contains($0) && !"\"'\\`$".unicodeScalars.contains($0) }
        if plain { return path }
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// `draft` with the references of `paths` added: after a space on the same line, or alone when the draft is
    /// empty. Paths that cannot go into a message are skipped (`reference`).
    public static func adding(_ paths: [String], to draft: String) -> String {
        let refs = paths.compactMap(reference(path:))
        guard !refs.isEmpty else { return draft }
        let joined = refs.joined(separator: " ")
        if draft.isEmpty { return joined + " " }
        let separator = draft.last?.isWhitespace == true ? "" : " "
        return draft + separator + joined + " "
    }

    /// Saves a pasted image's PNG data in `folder` (made only readable by this user) under a new name, after removing
    /// images older than `keepDays`. Returns the file.
    public static func savePastedImage(_ png: Data, in folder: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        prune(folder, now: now)
        let stamp = Self.stampFormatter.string(from: now)
        let url = folder.appendingPathComponent("pasted-\(stamp)-\(UUID().uuidString.prefix(8).lowercased()).png")
        guard fm.createFile(atPath: url.path, contents: png, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return url
    }

    /// Removes the pasted images in `folder` older than `keepDays` (only files this code names `pasted-….png`).
    public static func prune(_ folder: URL, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        for name in names where name.hasPrefix("pasted-") && name.hasSuffix(".png") {
            let url = folder.appendingPathComponent(name)
            guard let date = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, date < cutoff else { continue }
            try? fm.removeItem(at: url)
        }
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
}
