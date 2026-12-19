import Foundation

/// The pictures of an issue page (#1119): where they may load from, and GitHub's `<img>` tags drawn as pictures.
///
/// Only GitHub's own storage of what people attach to issues: an address of anyone else's written in an issue would
/// tell its owner that the issue was read. Not GitHub's image proxy (camo), which fetches anyone's address on each view,
/// and on github.com itself only the attachment paths: a release download there counts each fetch where anyone sees it.
enum IssueImages {
    /// Hosts whose every address is attachment storage.
    static let storageHosts = [
        "user-images.githubusercontent.com", "private-user-images.githubusercontent.com",
        "objects.githubusercontent.com", "avatars.githubusercontent.com",
    ]

    /// Attachment paths on github.com: since 2024 for every repository, before that under the repository's own (nil:
    /// no repository, only the shared ones).
    static func gitHubPaths(repository: String?) -> [String] {
        ["/user-attachments/"] + (repository.map { ["/\($0)/assets/"] } ?? [])
    }

    /// The page's sources for pictures and videos (Content-Security-Policy `img-src`, `media-src`).
    static func sources(repository: String?) -> String {
        (gitHubPaths(repository: repository).map { "https://github.com" + $0 } + storageHosts.map { "https://" + $0 })
            .joined(separator: " ")
    }

    /// An address the page may load a picture from.
    static func isAllowed(_ url: URL, repository: String) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased() else { return false }
        if storageHosts.contains(host) { return true }
        guard host == "github.com" else { return false }
        let path = url.path.lowercased()
        return gitHubPaths(repository: repository.lowercased()).contains { path.hasPrefix($0) }
    }

    /// GitHub writes an attached picture as an HTML tag (`<img width="…" alt="…" src="https://github.com/user-attachments/…">`),
    /// which the Markdown renderer shows as text: one whose address `isAllowed` becomes `![alt](src)` (its other
    /// attributes dropped). Code stays as written: fenced blocks and code spans (an indented block is not told apart).
    static func asMarkdown(_ markdown: String, repository: String) -> String {
        guard markdown.range(of: "<img", options: .caseInsensitive) != nil else { return markdown }
        var output: [String] = []
        var text: [String] = []
        var fence: (character: Character, length: Int)?
        func flush() {
            guard !text.isEmpty else { return }
            output.append(convert(text.joined(separator: "\n"), repository: repository))
            text.removeAll()
        }
        for line in markdown.components(separatedBy: "\n") {
            if let open = fence {
                output.append(line)
                if closes(line, open) { fence = nil }
            } else if let open = opens(line) {
                flush()
                output.append(line)
                fence = open
            } else {
                text.append(line)
            }
        }
        flush()
        return output.joined(separator: "\n")
    }

    /// A fence that opens a code block: up to three spaces, then three or more backticks (with none in the info string
    /// after them) or tildes.
    static func opens(_ line: String) -> (character: Character, length: Int)? {
        let indent = line.prefix { $0 == " " }
        guard indent.count <= 3 else { return nil }
        let rest = line.dropFirst(indent.count)
        guard let first = rest.first, first == "`" || first == "~" else { return nil }
        let run = rest.prefix { $0 == first }
        guard run.count >= 3 else { return nil }
        if first == "`", rest.dropFirst(run.count).contains("`") { return nil }
        return (first, run.count)
    }

    /// A line that closes the block `open` opened: up to three spaces, at least as many of its fence characters, and
    /// nothing but spaces after them.
    static func closes(_ line: String, _ open: (character: Character, length: Int)) -> Bool {
        let indent = line.prefix { $0 == " " }
        guard indent.count <= 3 else { return false }
        let rest = line.dropFirst(indent.count)
        let run = rest.prefix { $0 == open.character }
        return run.count >= open.length && rest.dropFirst(run.count).allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" }
    }

    /// The tags of `text` (lines outside fenced code) outside its code spans, as Markdown pictures.
    private static func convert(_ text: String, repository: String) -> String {
        let spans = codeSpans(in: text)
        var result = text
        // From the last: the ranges of the earlier tags stay where they are.
        for match in tags.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text), !spans.contains(where: { $0.overlaps(range) }),
                  let image = picture(String(text[range]), repository: repository),
                  let target = Range(match.range, in: result) else { continue }
            result.replaceSubrange(target, with: image)
        }
        return result
    }

    /// Code spans: a run of backticks to the next run of the same length (CommonMark), across lines.
    static func codeSpans(in text: String) -> [Range<String.Index>] {
        var spans: [Range<String.Index>] = []
        var index = text.startIndex
        while let open = text[index...].firstIndex(of: "`") {
            let openEnd = text[open...].firstIndex { $0 != "`" } ?? text.endIndex
            let length = text.distance(from: open, to: openEnd)
            var search = openEnd
            var closed: String.Index?
            while let candidate = text[search...].firstIndex(of: "`") {
                let candidateEnd = text[candidate...].firstIndex { $0 != "`" } ?? text.endIndex
                if text.distance(from: candidate, to: candidateEnd) == length {
                    closed = candidateEnd
                    break
                }
                search = candidateEnd
            }
            guard let closed else {
                // No closing run: these backticks are text.
                index = openEnd
                continue
            }
            spans.append(open..<closed)
            index = closed
        }
        return spans
    }

    /// `<img …>`, its attribute values quoted or not (a `>` inside quotes does not end it), across lines.
    private static let tags = try! NSRegularExpression(pattern: #"<img(?=[\s/>])(?:[^<>"']|"[^"]*"|'[^']*')*>"#,
                                                       options: [.caseInsensitive])

    /// The attributes of a tag in order: a name, then `="…"`, `='…'` or a bare value. A name inside another's
    /// quoted value is never taken for one.
    private static let attributes = try! NSRegularExpression(
        pattern: #"([^\s"'<>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?"#)

    /// `![alt](src)` for a tag whose `src` `isAllowed`; nil for any other.
    static func picture(_ tag: String, repository: String) -> String? {
        var values: [String: String] = [:]
        // After "<img".
        let inside = NSRange(tag.index(tag.startIndex, offsetBy: 4)..., in: tag)
        for match in attributes.matches(in: tag, range: inside) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            let name = tag[nameRange].lowercased()
            guard values[name] == nil else { continue }
            for group in 2...4 {
                if let range = Range(match.range(at: group), in: tag) {
                    values[name] = entities(String(tag[range]))
                    break
                }
            }
        }
        guard let src = values["src"]?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: src),
              isAllowed(url, repository: repository) else { return nil }
        // No character that would end the label or the address early.
        let alt = (values["alt"] ?? "").filter { !"[]\\\n\r".contains($0) }
        var address = url.absoluteString
        for (character, escaped) in [("(", "%28"), (")", "%29"), (" ", "%20"), ("<", "%3C"), (">", "%3E")] {
            address = address.replacingOccurrences(of: character, with: escaped)
        }
        return "![\(alt)](\(address))"
    }

    /// The few entities an attribute value has in GitHub's tags.
    private static func entities(_ value: String) -> String {
        value.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
