import Foundation

/// Labels for generated Mermaid text (`cmds roadmap`, `cmds team map`; maps-detail.md Phase 2 "Writing Mermaid
/// text"). Issue titles from strangers, workspace and group names are text, never syntax: every character Mermaid or
/// cmds' preview could read as syntax is written as an entity code (`#58;`), line breaks become spaces and control
/// characters are removed. Both Mermaid and the preview decode the codes back to the characters.
public enum MermaidText {
    /// Written as `#N;` (decimal code point).
    static let coded: Set<Unicode.Scalar> = [
        ":", ";", "#", "%", "\"", "`", "(", ")", "[", "]", "{", "}", "<", ">", "&", "|", "\\", "*", "~", "=",
    ]

    /// `text` as one line of label text, at most `limit` characters (cut with `…`), `fallback` when nothing is left.
    /// A label whose first word is one of `keywords` (compared without case) gets its first letter coded, so a task
    /// called "Section 3" is not read as a `section` line.
    public static func label(_ text: String, limit: Int = 100, fallback: String = "untitled", keywords: Set<String> = []) -> String {
        // Every kind of white space becomes a space (Mermaid's `\s` and the preview's trimming skip them all).
        var plain = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar -> Unicode.Scalar in
            scalar.properties.isWhitespace ? " " : scalar
        }.filter { !MermaidMap.removed($0) }))
        plain = plain.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        if plain.count > limit { plain = String(plain.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespaces) + "…" }
        if plain.isEmpty { plain = fallback }
        var out = ""
        for scalar in plain.unicodeScalars {
            if coded.contains(scalar) { out += "#\(scalar.value);" } else { out.unicodeScalars.append(scalar) }
        }
        let firstWord = plain.prefix { !$0.isWhitespace }.lowercased()
        // A leading digit too: Mermaid's gantt lexer reads `2026-12-24` at the start of a line as a date, not as text.
        let startsWithDigit = !keywords.isEmpty && (plain.unicodeScalars.first.map { ("0"..."9").contains($0) } ?? false)
        if startsWithDigit || keywords.contains(firstWord) || keywords.contains(where: { firstWord.hasPrefix($0) && $0.count >= 5 }),
           let first = out.unicodeScalars.first, first.isASCII, first != "#" {
            out = "#\(first.value);" + String(out.unicodeScalars.dropFirst())
        }
        return out
    }

    /// The word that starts a `mindmap` block (Mermaid's lexer reads it anywhere, without case).
    public static let mindmapKeywords: Set<String> = ["mindmap"]

    /// Words that start a statement in a `gantt` block (Mermaid's lexer ignores case).
    public static let ganttKeywords: Set<String> = [
        "gantt", "dateformat", "inclusiveenddates", "topaxis", "axisformat", "tickinterval", "includes", "excludes",
        "todaymarker", "weekday", "weekend", "title", "acctitle", "accdescr", "section", "click", "call", "href",
        "displaymode", "vert",
    ]
}
