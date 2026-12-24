import Foundation

/// Find in a chat view (#1028 item 6) over the items not drawn yet (behind "Show Earlier"): the text each item shows
/// when drawn (closed tool calls and thinking show none to search), and how many hits it has.
public enum ChatFindText {
    /// The text an item shows to Find when drawn closed: a prompt, a reply (its Markdown without inline marks or link
    /// addresses), a command and the start of its output as drawn before Show All (`outputLines` lines, at most
    /// `outputCharacters` characters), a note. Close to the drawn text, not always the same,
    /// so counts made from it are estimates until the item is drawn.
    public static func text(of item: ChatTranscript.Item, outputLines: Int = 40, outputCharacters: Int = 10_000) -> String {
        switch item {
        case .prompt(let text, _): ChatStyledText.plain(text)
        case .reply(let text): drawn(ChatStyledText.withoutEscapes(text))
        case .command(let name, let output):
            output.isEmpty ? "› " + ChatStyledText.plain(name)
                : "› " + ChatStyledText.plain(name) + "\n" + start(ChatStyledText.withoutEscapes(output), lines: outputLines, characters: outputCharacters)
        case .notice(let text): ChatStyledText.plain(text)
        case .tool, .thinking, .compacted, .interrupted, .images: ""
        }
    }

    /// A reply as its blocks are drawn: code as it is, without the lines around it, the rest without inline marks.
    static func drawn(_ markdown: String) -> String {
        // Kept for the next key typed in the find bar: reading the Markdown is nearly all of a search's work.
        let key = markdown as NSString
        if let kept = drawnTexts.object(forKey: key) { return kept as String }
        let text = blocks(markdown)
        drawnTexts.setObject(text as NSString, forKey: key, cost: text.utf16.count * 2)
        return text
    }

    /// NSCache is thread-safe, and gives its memory back when the Mac needs it.
    private nonisolated(unsafe) static let drawnTexts: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.totalCostLimit = 16 << 20
        return cache
    }()

    private static func blocks(_ markdown: String) -> String {
        ChatMarkdownBlocks.split(markdown).map { block in
            switch block {
            case .text(let text), .heading(_, let text), .quote(_, let text): inline(text)
            case .listItem(let item): inline(item.text)
            case .code(_, let text, _): text
            case .table(let header, _, let rows, _):
                ([header] + rows).map { $0.map(inline).joined(separator: "\t") }.joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    /// Markdown's text without its inline marks (`**`, `` ` ``) and link addresses, as a reply draws it.
    static func inline(_ markdown: String) -> String {
        guard let parsed = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                                                    failurePolicy: .returnPartiallyParsedIfPossible))
        else { return markdown }
        return String(parsed.characters)
    }

    /// The first `lines` lines of `text`, at most `characters` characters of them.
    static func start(_ text: String, lines: Int, characters: Int) -> String {
        var end = text.startIndex, count = 0
        while end < text.endIndex, count < lines {
            end = text[end...].firstIndex(where: { $0 == "\n" || $0 == "\r\n" }).map { text.index(after: $0) } ?? text.endIndex
            count += 1
        }
        return String(text[..<end].prefix(characters))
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

    /// The items of `items` with hits, newest first (or `oldestFirst`), as (index, hits), together at most `limit` hits.
    public static func hits(in items: ArraySlice<ChatTranscript.Item>, needle: String, matchCase: Bool,
                            expression: NSRegularExpression?, limit: Int, oldestFirst: Bool = false) -> [(item: Int, hits: Int)] {
        var result: [(item: Int, hits: Int)] = []
        var total = 0
        for index in oldestFirst ? Array(items.indices) : items.indices.reversed() where total < limit {
            let hits = count(in: text(of: items[index]), needle: needle, matchCase: matchCase, expression: expression, limit: limit - total)
            if hits > 0 { result.append((index, hits)) }
            total += hits
        }
        return result
    }
}
