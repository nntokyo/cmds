import Foundation

/// Find in a chat view (#1028 item 6) over the items not drawn yet (behind "Show Earlier"): the text each item shows
/// when drawn (closed tool calls and thinking show none to search), and how many hits it has.
public enum ChatFindText {
    /// The text an item shows to Find when drawn closed: a prompt, a reply (its Markdown), a command and its output,
    /// a note. Close to the drawn text, not the same (Markdown marks, an output's first lines only), so counts made
    /// from it are estimates until the item is drawn.
    public static func text(of item: ChatTranscript.Item) -> String {
        switch item {
        case .prompt(let text, _): ChatStyledText.plain(text)
        case .reply(let text): ChatStyledText.withoutEscapes(text)
        case .command(let name, let output):
            output.isEmpty ? "› " + ChatStyledText.plain(name) : "› " + ChatStyledText.plain(name) + "\n" + ChatStyledText.withoutEscapes(output)
        case .notice(let text): ChatStyledText.plain(text)
        case .tool, .thinking, .compacted, .interrupted, .images: ""
        }
    }

    /// Hits of `needle` (or `expression`, when given) in `text`, at most `limit`.
    public static func count(in text: String, needle: String, matchCase: Bool, expression: NSRegularExpression?, limit: Int) -> Int {
        guard limit > 0, !text.isEmpty, !needle.isEmpty else { return 0 }
        let string = text as NSString
        let whole = NSRange(location: 0, length: string.length)
        var hits = 0
        if let expression {
            expression.enumerateMatches(in: text, range: whole) { match, _, stop in
                guard let range = match?.range, range.length > 0 else { return }
                hits += 1
                if hits >= limit { stop.pointee = true }
            }
            return hits
        }
        var rest = whole
        while hits < limit {
            let range = string.range(of: needle, options: matchCase ? [] : [.caseInsensitive], range: rest)
            guard range.location != NSNotFound else { break }
            hits += 1
            rest = NSRange(location: range.upperBound, length: string.length - range.upperBound)
        }
        return hits
    }

    /// The items of `items` with hits, newest first, as (index, hits), together at most `limit` hits.
    public static func hits(in items: ArraySlice<ChatTranscript.Item>, needle: String, matchCase: Bool,
                            expression: NSRegularExpression?, limit: Int) -> [(item: Int, hits: Int)] {
        var result: [(item: Int, hits: Int)] = []
        var total = 0
        for index in items.indices.reversed() where total < limit {
            let hits = count(in: text(of: items[index]), needle: needle, matchCase: matchCase, expression: expression, limit: limit - total)
            if hits > 0 { result.append((index, hits)) }
            total += hits
        }
        return result
    }
}
