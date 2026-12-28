import Foundation

/// Unified diff (`git diff`, `diff -u`, `.patch`) → coloured HTML: one box per file with its name and +/- counts,
/// old/new line numbers, added lines green, removed red, hunk headers blue. Lines outside hunks (commit messages,
/// `index …`) are shown dimmed. With more than one file, a list of them comes first (#1367): plain links and a `<details>`, so it works
/// with the keyboard and VoiceOver without a script.
public enum DiffHTML {
    /// `heading`: what the list of files is headed, by their number.
    public static func page(_ diff: String, title: String, heading: (Int) -> String = { "\($0) files" }) -> String {
        PreviewHTML.page(title: title, bodyClass: "diff", body: render(diff, heading: heading))
    }

    public static func render(_ diff: String, heading: (Int) -> String = { "\($0) files" }) -> String {
        let lines = diff.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var files: [FileSection] = []
        var current = FileSection()
        var oldLine = 0
        var newLine = 0
        // Lines left in the current hunk (from its header); file headers are only recognised outside hunks.
        var oldLeft = 0
        var newLeft = 0

        func startFile() {
            if !current.rows.isEmpty || current.name != nil { files.append(current) }
            current = FileSection()
        }

        var index = 0
        while index < lines.count {
            let line = String(lines[index])
            index += 1
            if oldLeft > 0 || newLeft > 0 {
                if line.hasPrefix("+") {
                    current.rows.append(.add(newLine, String(line.dropFirst())))
                    current.added += 1
                    newLine += 1
                    newLeft -= 1
                    continue
                }
                if line.hasPrefix("-") {
                    current.rows.append(.del(oldLine, String(line.dropFirst())))
                    current.removed += 1
                    oldLine += 1
                    oldLeft -= 1
                    continue
                }
                if line.hasPrefix(" ") || line.isEmpty {
                    current.rows.append(.context(oldLine, newLine, String(line.dropFirst())))
                    oldLine += 1
                    newLine += 1
                    oldLeft -= 1
                    newLeft -= 1
                    continue
                }
                if !line.hasPrefix("\\") {
                    // Malformed hunk: treat the rest as headers.
                    oldLeft = 0
                    newLeft = 0
                }
            }
            if line.hasPrefix("\\") {
                current.rows.append(.meta(line)) // "\ No newline at end of file"
                continue
            }
            if line.hasPrefix("diff ") {
                startFile()
                // Never without a name: a file must not be missing from the list.
                let isHeader = line.hasPrefix("diff -") // not a commit's message that begins with the word
                current.name = Self.name(fromDiffGit: line) ?? (isHeader ? line.dropFirst(5).split(separator: " ").drop { $0.hasPrefix("--") }.joined(separator: " ") : nil)
                current.rows.append(.meta(line))
                continue
            }
            if line.hasPrefix("--- "), index < lines.count, lines[index].hasPrefix("+++ ") {
                if current.rows.contains(where: \.isHunk) { startFile() }
                let oldName = Self.path(String(line.dropFirst(4)))
                let newName = Self.path(String(lines[index].dropFirst(4)))
                current.name = newName == "/dev/null" ? oldName : newName
                current.rows.append(.meta(line))
                current.rows.append(.meta(String(lines[index])))
                index += 1
                continue
            }
            if line.hasPrefix("@@"), let hunk = Self.hunkHeader(line) {
                (oldLine, oldLeft, newLine, newLeft) = hunk
                current.rows.append(.hunk(line))
                continue
            }
            if line.isEmpty, index == lines.count { continue } // final newline
            current.rows.append(.meta(line))
        }
        startFile()
        if files.isEmpty { return "<p style=\"padding:12px;color:var(--muted)\">Empty diff</p>" }
        return list(files, heading: heading) + files.enumerated().map { $1.html(id: id($0)) }.joined()
    }

    private static func id(_ index: Int) -> String { "file-\(index + 1)" }

    /// The files with a name, each a link to its box. A commit's message before the first file is no file.
    private static func list(_ files: [FileSection], heading: (Int) -> String) -> String {
        let named = files.enumerated().filter { $1.name != nil }
        guard named.count > 1 else { return "" }
        let added = named.reduce(0) { $0 + $1.element.added }, removed = named.reduce(0) { $0 + $1.element.removed }
        let rows = named.map { "<li><a href=\"#\(id($0))\">\(PreviewHTML.escape($1.name ?? ""))</a>\($1.stat)</li>" }.joined(separator: "\n")
        return "<details class=\"files\" open><summary>\(PreviewHTML.escape(heading(named.count)))\(stat(added, removed))</summary><ul role=\"list\">\(rows)</ul></details>\n"
    }

    private static func stat(_ added: Int, _ removed: Int) -> String {
        " <span class=\"stat\"><span class=\"a\">+\(added)</span> <span class=\"d\">−\(removed)</span></span>"
    }

    private struct FileSection {
        var name: String?
        var rows: [Row] = []
        var added = 0
        var removed = 0

        var stat: String { DiffHTML.stat(added, removed) }

        func html(id: String) -> String {
            var out = "<div class=\"file\" id=\"\(id)\">"
            if let name {
                out += "<h2 class=\"file-name\">\(PreviewHTML.escape(name))\(stat)</h2>"
            }
            out += "<table class=\"diff\">"
            for row in rows { out += row.html }
            return out + "</table></div>\n"
        }
    }

    private enum Row {
        case meta(String)
        case hunk(String)
        case add(Int, String)
        case del(Int, String)
        case context(Int, Int, String)

        var isHunk: Bool {
            if case .hunk = self { return true }
            return false
        }

        var html: String {
            func cell(_ n: Int?) -> String { "<td class=\"ln\">\(n.map(String.init) ?? "")</td>" }
            switch self {
            case .meta(let text):
                return "<tr class=\"meta\"><td class=\"ln\"></td><td class=\"ln\"></td><td>\(PreviewHTML.escape(text))</td></tr>"
            case .hunk(let text):
                return "<tr class=\"hunk\"><td class=\"ln\"></td><td class=\"ln\"></td><td>\(PreviewHTML.escape(text))</td></tr>"
            case .add(let n, let text):
                return "<tr class=\"add\">\(cell(nil))\(cell(n))<td class=\"code\">\(PreviewHTML.escape(text))</td></tr>"
            case .del(let n, let text):
                return "<tr class=\"del\">\(cell(n))\(cell(nil))<td class=\"code\">\(PreviewHTML.escape(text))</td></tr>"
            case .context(let old, let new, let text):
                return "<tr class=\"ctx\">\(cell(old))\(cell(new))<td class=\"code\">\(PreviewHTML.escape(text))</td></tr>"
            }
        }
    }

    /// `@@ -a,b +c,d @@` → (old start, old count, new start, new count); counts default to 1.
    static func hunkHeader(_ line: String) -> (Int, Int, Int, Int)? {
        let pattern = #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        func group(_ i: Int, default value: Int) -> Int {
            guard let range = Range(match.range(at: i), in: line) else { return value }
            return Int(line[range]) ?? value
        }
        return (group(1, default: 0), group(2, default: 1), group(3, default: 0), group(4, default: 1))
    }

    static func name(fromDiffGit line: String) -> String? {
        guard line.hasPrefix("diff --git ") else { return nil }
        // "diff --git a/x b/x": take the b/ side, which may be quoted by itself ("b/\346….txt"). A quote in a name is written as \".
        if line.hasSuffix("\""), let start = line.range(of: " \"", options: .backwards) {
            return path(String(line[line.index(before: start.upperBound)...]))
        }
        // The person's git may leave the a/ and b/ out, or write others: the same name twice all the same.
        let both = line.dropFirst(11), half = both.count / 2
        let old = both.prefix(half), new = both.suffix(half)
        if both.count % 2 == 1, both.dropFirst(half).first == " " {
            if old == new { return String(new) }
            if old.count > 2, old.dropFirst().first == "/", new.dropFirst().first == "/", old.dropFirst(2) == new.dropFirst(2) { return String(new.dropFirst(2)) }
        }
        guard let range = line.range(of: " b/", options: .backwards) else { return nil }
        return String(line[range.upperBound...])
    }

    /// A name as git writes one with other than plain letters: `"b/\346\227\245.txt"` (bytes in octal, `\"`, `\\`, `\t`, `\n`).
    static func unquoted(_ raw: String) -> String {
        let source = Array(raw.utf8)
        guard source.count > 1, source.first == UInt8(ascii: "\""), source.last == UInt8(ascii: "\"") else { return raw }
        let escapes: [UInt8: UInt8] = [UInt8(ascii: "a"): 7, UInt8(ascii: "b"): 8, UInt8(ascii: "t"): 9, UInt8(ascii: "n"): 10, UInt8(ascii: "v"): 11, UInt8(ascii: "f"): 12, UInt8(ascii: "r"): 13]
        var bytes: [UInt8] = [], i = 1
        let end = source.count - 1
        while i < end {
            guard source[i] == UInt8(ascii: "\\"), i + 1 < end else { bytes.append(source[i]); i += 1; continue }
            if i + 3 < end, let byte = UInt8(String(decoding: source[(i + 1)...(i + 3)], as: UTF8.self), radix: 8) {
                bytes.append(byte)
                i += 4
            } else {
                bytes.append(escapes[source[i + 1]] ?? source[i + 1])
                i += 2
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func path(_ raw: String) -> String {
        var path = raw
        if let tab = path.firstIndex(of: "\t") { path = String(path[..<tab]) } // "--- file\t2024-01-01 …"
        path = unquoted(path)
        if path.hasPrefix("a/") || path.hasPrefix("b/") { path.removeFirst(2) }
        return path
    }
}
