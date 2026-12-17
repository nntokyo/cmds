import Foundation

/// Writes a generated map into a Markdown file between marker comments, `<!-- cmds:NAME -->` and
/// `<!-- /cmds:NAME -->`, leaving the rest of the file as it is (#855, maps-detail.md Phase 2 "Markers").
public enum MapFile {
    public struct Failure: Error, Equatable, CustomStringConvertible, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
    }

    public enum Outcome: Equatable, Sendable { case created, replaced, appended, unchanged }

    public static let maxBytes = 8 << 20

    public static func isValidMarker(_ name: String) -> Bool {
        (1...64).contains(name.count) && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// Replaces the block of `marker` in the file at `path` with `block`, or appends it; creates the file when there is
    /// none. Writes only when the text changed, only when the file is still what was read (date and size), and through
    /// the file itself (not a rename), so symlinks and hard links stay.
    public static func replaceBlock(path: String, marker: String, with block: [String]) -> Result<Outcome, Failure> {
        replaceBlock(path: path, marker: marker, with: block, beforeWrite: {})
    }

    /// `beforeWrite`: runs between reading and the check before writing (tests change the file there).
    static func replaceBlock(path: String, marker: String, with block: [String], beforeWrite: () -> Void) -> Result<Outcome, Failure> {
        guard isValidMarker(marker) else { return .failure(Failure("a marker name is letters, digits, - and _ (up to 64)")) }
        let url = URL(fileURLWithPath: path)
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                return .failure(Failure("\(path) is a link to a file that does not exist"))
            }
            let text = (wrapped(block, marker: marker, eol: "\n")).joined(separator: "\n") + "\n"
            // `.withoutOverwriting`: a file that appeared meanwhile is left alone.
            do {
                try Data(text.utf8).write(to: url, options: .withoutOverwriting)
            } catch {
                return .failure(Failure("cannot create \(path): \(error.localizedDescription)"))
            }
            return .success(.created)
        }
        return rewrite(path: path, beforeWrite: beforeWrite) { text in
            switch replacing(in: text, marker: marker, with: block) {
            case .failure(let failure): return .failure(Failure("\(path): \(failure.message)"))
            case .success(nil): return .success(nil)
            case .success(let changed?): return .success(changed)
            }
        }
    }

    /// Changes an existing Markdown file with `change` (nil: leave it), with `replaceBlock`'s care: UTF-8 only, at
    /// most 8 MB, a byte order mark kept, written in place (links stay) only when the file is still what was read and
    /// there is room. Used by `cmds map add` / `map done` (#852 phase 3).
    public static func rewrite(path: String, _ change: (String) -> Result<(text: String, outcome: Outcome)?, Failure>)
        -> Result<Outcome, Failure> {
        rewrite(path: path, beforeWrite: {}, change)
    }

    static func rewrite(path: String, beforeWrite: () -> Void,
                        _ change: (String) -> Result<(text: String, outcome: Outcome)?, Failure>) -> Result<Outcome, Failure> {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return .failure(Failure("no such file: \(path)")) }
        let target = url.resolvingSymlinksInPath()
        guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return .failure(Failure("not a regular file: \(path)"))
        }
        guard let before = stamp(target) else { return .failure(Failure("cannot read \(path)")) }
        guard before.size <= maxBytes else { return .failure(Failure("\(path) is larger than 8 MB")) }
        guard let data = try? Data(contentsOf: target) else { return .failure(Failure("cannot read \(path)")) }
        let bom = data.starts(with: [0xEF, 0xBB, 0xBF])
        guard let text = String(data: bom ? data.dropFirst(3) : data, encoding: .utf8) else {
            return .failure(Failure("\(path) is not UTF-8 text"))
        }
        let result: (text: String, outcome: Outcome)
        switch change(text) {
        case .failure(let failure): return .failure(failure)
        case .success(nil): return .success(.unchanged)
        case .success(let changed?): result = changed
        }
        let output = (bom ? Data([0xEF, 0xBB, 0xBF]) : Data()) + Data(result.text.utf8)
        beforeWrite()
        // Written in place (links stay), so a write cut short by a full disk would damage the file: room is checked
        // first.
        if let room = try? target.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           room < output.count + (1 << 20) {
            return .failure(Failure("\(path): not enough free space to write it safely"))
        }
        guard stamp(target) == before else { return .failure(Failure("\(path): the file changed meanwhile; nothing was written")) }
        do {
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: output)
            try handle.truncate(atOffset: UInt64(output.count))
        } catch {
            return .failure(Failure("cannot write \(path): \(error.localizedDescription)"))
        }
        return .success(result.outcome)
    }

    struct Stamp: Equatable { var date: Date; var size: Int }

    static func stamp(_ url: URL) -> Stamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attributes[.modificationDate] as? Date, let size = (attributes[.size] as? NSNumber)?.intValue else { return nil }
        return Stamp(date: date, size: size)
    }

    /// The new text, or nil when it would not change. Lines keep their endings; new lines use the file's (CRLF when
    /// the file has any). Markers inside code fences do not count.
    static func replacing(in text: String, marker: String, with block: [String]) -> Result<(text: String, outcome: Outcome)?, Failure> {
        let eol = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: "\n")
        let endsWithBreak = lines.last == ""
        if endsWithBreak { lines.removeLast() }
        let open = "<!-- cmds:\(marker) -->", close = "<!-- /cmds:\(marker) -->"
        var starts: [Int] = [], ends: [Int] = []
        // Code fences as CommonMark reads them: up to 3 spaces, then 3 or more ` or ~ (a ` fence's info has no `);
        // closed by the same character, at least as many, and nothing else. Markers count only outside fences and
        // indented by at most 3 spaces (4 make an indented code block).
        var fence: (character: Character, count: Int, line: Int)?
        for (i, raw) in lines.enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let indent = line.prefix { $0 == " " }.count
            // A tab within the indent counts as 4 spaces: an indented code block.
            guard indent <= 3, line.dropFirst(indent).first != "\t" else { continue }
            let rest = line.dropFirst(indent)
            if let open = fence {
                let run = rest.prefix { $0 == open.character }.count
                if run >= open.count, rest.dropFirst(run).allSatisfy({ $0 == " " || $0 == "\t" }) { fence = nil }
                continue
            }
            if let first = rest.first, first == "`" || first == "~" {
                let run = rest.prefix { $0 == first }.count
                if run >= 3, first == "~" || !rest.dropFirst(run).contains("`") {
                    fence = (first, run, i)
                    continue
                }
            }
            let trimmed = rest.trimmingCharacters(in: .whitespaces)
            if trimmed == open { starts.append(i) }
            if trimmed == close { ends.append(i) }
        }
        let cr = eol == "\r\n" ? "\r" : ""
        let inner = block.map { $0 + cr }
        let outcome: Outcome
        switch (starts.count, ends.count) {
        case (0, 0):
            // Appended after the last fence closes, so a file ending in an open code fence is refused.
            if let open = fence {
                return .failure(Failure("the code fence on line \(open.line + 1) is never closed, so a block added at the end would be inside it"))
            }
            // Appended after a blank line, in the file's line endings (`\r\n` is one Character, so bytes are checked).
            var base = text
            if !base.isEmpty, base.unicodeScalars.last != "\n" { base += eol }
            if !base.isEmpty, lines.last.map({ !$0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r"))).isEmpty }) == true {
                base += eol
            }
            return .success((base + wrapped(block, marker: marker, eol: eol).joined(separator: eol) + eol, .appended))
        case (1, 1) where starts[0] < ends[0]:
            if Array(lines[(starts[0] + 1)..<ends[0]]) == inner { return .success(nil) }
            lines.replaceSubrange((starts[0] + 1)..<ends[0], with: inner)
            outcome = .replaced
        case (1, 0):
            return .failure(Failure("\(open) on line \(starts[0] + 1) has no \(close)"))
        case (0, 1):
            return .failure(Failure("\(close) on line \(ends[0] + 1) has no \(open) before it"))
        case (1, 1):
            return .failure(Failure("\(close) on line \(ends[0] + 1) comes before \(open)"))
        default:
            let all = (starts + ends).sorted().map { String($0 + 1) }.joined(separator: ", ")
            return .failure(Failure("more than one \(open) block (lines \(all))"))
        }
        return .success((lines.joined(separator: "\n") + (endsWithBreak ? "\n" : ""), outcome))
    }

    static func wrapped(_ block: [String], marker: String, eol: String) -> [String] {
        ["<!-- cmds:\(marker) -->"] + block + ["<!-- /cmds:\(marker) -->"]
    }
}
