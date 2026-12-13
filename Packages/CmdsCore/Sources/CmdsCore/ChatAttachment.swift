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
    /// `\` inside escaped); `quoted` always quotes it (a message must not start with `/`, which Claude Code takes for
    /// one of its commands). Nil for a path with a line break, another control character or a character that changes
    /// the direction of text: it would split the message, turn into keys in the CLI or show a misleading name.
    public static func reference(path: String, quoted: Bool = false) -> String? {
        guard !path.isEmpty, !path.unicodeScalars.contains(where: refused) else { return nil }
        let plain = path.unicodeScalars.allSatisfy { !CharacterSet.whitespaces.contains($0) && !"\"'\\`$@".unicodeScalars.contains($0) }
        if plain, !quoted { return path }
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Controls (C0, DEL, C1), line and paragraph separators, and bidirectional controls.
    private static func refused(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: true
        default: false
        }
    }

    /// The text to add after `draft` for `paths`: a space when the draft does not end in one, the references, and a
    /// space to go on typing. When the draft is blank, the first path is quoted (`reference`). Empty when no path can
    /// go into a message.
    public static func addition(_ paths: [String], to draft: String) -> String {
        let blank = draft.allSatisfy(\.isWhitespace)
        let refs = paths.enumerated().compactMap { index, path in reference(path: path, quoted: blank && index == 0) }
        guard !refs.isEmpty else { return "" }
        let separator = draft.isEmpty || draft.last?.isWhitespace == true ? "" : " "
        return separator + refs.joined(separator: " ") + " "
    }

    /// `draft` with `addition` after it.
    public static func adding(_ paths: [String], to draft: String) -> String { draft + addition(paths, to: draft) }

    /// Saves a pasted image's PNG data in `folder` (made only readable by this user) under a new name, after removing
    /// images older than `keepDays`. Returns the file.
    public static func savePastedImage(_ png: Data, in folder: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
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
