import Foundation

/// URLs and file paths found in terminal text (#1047, docs/internals/terminal-engine.md stage 4 step 7): libghostty's
/// default link pattern (`config/url.zig` `regex`) as an `NSRegularExpression`, and the lookup of the link under a
/// cell as `Surface.linkAtPin` does it (the logical line around the cell, soft wraps joined, cut at a change of the
/// shell integration's semantic content; every match on it in turn, the first one covering the cell wins).
///
/// Only detection lives here: whether a link may open (its scheme, a path that exists) is decided elsewhere.
///
/// The pattern is built from the same named pieces as url.zig so the two can be compared piece by piece. ICU reads a
/// few things differently from Oniguruma; every change is marked `ICU:` next to the piece:
/// - `[:` opening a character class starts a POSIX property in ICU (`[:alpha:]`), so the IPv6 class escapes the colon.
/// - `$` and `&` are escaped inside classes: ICU sets give `$` (variables) and `&&` (intersection) meanings.
/// - ICU lookbehinds need a bounded length: `(?<!\$\d*)(?<!\w)` becomes `(?<!\$)(?<!\w)`, which accepts and rejects
///   exactly the same positions (see `bareRelativePathPrefix`).
/// - `\w` and `\d` are Unicode-aware in both (Oniguruma's default syntax without ASCII_RANGE, ICU's default); ICU's
///   `\w` also counts Join_Control (ZWJ/ZWNJ) as a word character, so the text searched has them replaced with
///   U+FFFF (a non-word character in no class here, one UTF-16 unit like them): they end a match as in Oniguruma.
/// - Two pieces are rewritten to match the same strings without nested quantifiers, since `NSRegularExpression` has
///   no retry limit (Oniguruma has one) and a long line of dots would otherwise backtrack exponentially: IPv6's
///   `X+(?:X*)+` is `X+`, and the scheme branch's `(?:ipv6|C+ suffix?)+` is `(?:ipv6|C suffix?)+`.
public enum VTLinkDetector {
    // MARK: Pattern pieces (url.zig)

    static let urlSchemes =
        #"https?://|mailto:|ftp://|file:|ssh:|git://|ssh://|tel:|magnet:|ipfs://|ipns://|gemini://|gopher://|news:"#

    /// ICU: `[\:0-9a-fA-F]` for url.zig's `[:0-9a-fA-F]` (a class opening with `[:` is a POSIX property in ICU), and
    /// url.zig's `[…]+(?:[…]*)+` (the same strings) as `[…]+`, without the nested quantifier.
    static let ipv6URLPattern = #"(?:\[[\:0-9a-fA-F]+\](?::[0-9]+)?)"#

    /// ICU: `\$` and `\&` escaped in the class.
    static let schemeURLChars = #"[\w\-.~:/?#@!\$\&*+,;=%]"#

    /// ICU: `\$` and `\&` escaped in the class; url.zig's `\/` is written `/` (the same literal in both).
    static let pathChars = #"[\w\-.~:/?#@!\$\&*+;=%]"#

    static let optionalBracketedWordSuffix = #"(?:[\(\[]\w*[\)\]])?"#

    static let noTrailingPunctuation = #"(?<![,.])"#

    static let noTrailingColon = #"(?<!:)"#

    static let dottedPathLookahead = "(?=" + pathChars + "*\\.)"

    static let nonDottedPathLookahead = "(?!" + pathChars + "*\\.)"

    static let dottedPathSpaceSegments =
        #"(?:(?<!:) (?!\w+://)(?!\.{0,2}/)(?!~/)"# + pathChars + #"*[/.])*"#

    static let anyPathSpaceSegments =
        #"(?:(?<!:) (?!\w+://)(?!\.{0,2}/)(?!~/)"# + pathChars + #"+)*"#

    /// Branch 1: URLs with explicit schemes (http, mailto, ftp, etc.). url.zig repeats `chars+ suffix?`; one character
    /// per repetition (`chars suffix?`) matches the same strings (a run of characters is that many repetitions, the
    /// suffix after its last) without splitting a run in exponentially many ways when the match must back off
    /// trailing dots.
    static let schemeURLBranch =
        "(?:" + urlSchemes + ")" +
        "(?:" + ipv6URLPattern + "|" + schemeURLChars + optionalBracketedWordSuffix + ")+" +
        noTrailingPunctuation

    static let rootedOrRelativePathPrefix =
        #"(?:\.\./|\./|(?<!\w)~/|(?:[\w][\w\-.]*/)*(?<!\w)\$[A-Za-z_]\w*/|\.[\w][\w\-.]*/|(?<![\w~/])/(?!/))"#

    /// Branch 2: absolute paths and dot-relative paths (/, ./, ../). A dotted segment is treated as file-like, while
    /// the undotted case stays broad to capture directory-like paths with spaces.
    static let rootedOrRelativePathBranch =
        rootedOrRelativePathPrefix +
        "(?:" +
        dottedPathLookahead + pathChars + "+" + dottedPathSpaceSegments + noTrailingColon +
        "|" +
        nonDottedPathLookahead + pathChars + "+" + anyPathSpaceSegments + noTrailingColon +
        ")"

    /// url.zig: `(?<!\$\d*)(?<!\w)[\w][\w\-.]*\/`. ICU: the unbounded `(?<!\$\d*)` is `(?<!\$)`. With one or more
    /// digits the character before the position is a digit, which `(?<!\w)` already rejects, so only the empty
    /// `\d*` case (a `$` right before) is left for the first lookbehind: the two forms reject the same positions.
    static let bareRelativePathPrefix = #"(?<!\$)(?<!\w)[\w][\w\-.]*/"#

    /// Branch 3: bare relative paths such as src/config/url.zig.
    static let bareRelativePathBranch =
        dottedPathLookahead + bareRelativePathPrefix + pathChars + "+" + noTrailingColon

    /// The whole pattern (url.zig `regex`).
    public static let pattern = schemeURLBranch + "|" + rootedOrRelativePathBranch + "|" + bareRelativePathBranch

    /// The compiled pattern (it has no capture groups: a match's `numberOfRanges` is 1, url.zig's `num_matches`).
    public static let regex: NSRegularExpression = {
        do { return try NSRegularExpression(pattern: pattern) } catch {
            preconditionFailure("VTLinkDetector pattern does not compile: \(error)")
        }
    }()

    // MARK: Text

    /// Every link in `text`, left to right, not overlapping (each search starts where the last match ended, as
    /// libghostty's search iterator and `renderCellMap` step through a string).
    public static func links(in text: String) -> [Range<String.Index>] {
        regex.matches(in: searchable(text), range: NSRange(location: 0, length: text.utf16.count))
            .compactMap { Range($0.range, in: text) }
    }

    /// `text` with ZWJ and ZWNJ as U+FFFF (see the ICU notes above); the same UTF-16 length, so ranges carry over.
    static func searchable(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0 == "\u{200C}" || $0 == "\u{200D}" }) else { return text }
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            scalars.append(scalar == "\u{200C}" || scalar == "\u{200D}" ? "\u{FFFF}" : scalar)
        }
        return String(scalars)
    }

    /// The longest stretch of a line searched around a click: the patterns' lookaheads scan ahead from every
    /// position, so a line of thousands of path characters would cost quadratic time. Longer links are not found.
    static let window = 4096

    // MARK: Cells

    /// The link covering a cell of `rows` (row and column indices into `rows`), or nil. The text searched is the
    /// cell's logical line: the rows soft-wrapped into one (`VTRow.wrapped`), limited to the run of cells around the
    /// cell with the same `VTCell.semantic` (libghostty's `selectLine` with `semantic_prompt_boundary`), so a path
    /// is not joined with the prompt beside it. Empty cells read as spaces and wide tails add nothing, as libghostty's
    /// plain formatter writes them; the line does not reach past the ends of `rows`.
    ///
    /// A click on a wide tail counts as a click on its character. Unlike libghostty, a match ending in a wide
    /// character covers its tail column too (libghostty's selection ends at the head cell, so the tail is outside).
    /// The empty cell a wide character leaves at the end of a row when it wraps (libghostty's spacer head) writes
    /// nothing and is in no link.
    public static func link(in rows: [VTRow], row: Int, column: Int) -> VTLinkMatch? {
        guard rows.indices.contains(row), rows[row].cells.indices.contains(column) else { return nil }

        // The logical line: the first row is the one the row before does not wrap into.
        var first = row
        while first > 0, rows[first - 1].wrapped { first -= 1 }
        var last = row
        while last < rows.count - 1, rows[last].wrapped { last += 1 }
        var cells: [(row: Int, column: Int)] = []
        for r in first...last {
            let spacer = endsInSpacerHead(rows[r], next: r + 1 < rows.count ? rows[r + 1] : nil)
            for c in rows[r].cells.indices where !(spacer && c == rows[r].cells.count - 1) { cells.append((r, c)) }
        }
        func cell(_ i: Int) -> VTCell { rows[cells[i].row].cells[cells[i].column] }

        // The run of cells with the clicked cell's semantic content.
        guard var clicked = cells.firstIndex(where: { $0.row == row && $0.column == column }) else { return nil }
        let semantic = cell(clicked).semantic
        var lower = clicked
        while lower > 0, cell(lower - 1).semantic == semantic { lower -= 1 }
        var upper = clicked
        while upper < cells.count - 1, cell(upper + 1).semantic == semantic { upper += 1 }
        if cell(clicked).isWideTail, clicked > lower { clicked -= 1 }
        // At most `window` cells on each side.
        lower = max(lower, clicked - window)
        upper = min(upper, clicked + window)

        // The text, with the UTF-16 span of each cell's text.
        var text = ""
        var spans: [(start: Int, end: Int, cell: Int)] = []
        var offset = 0
        var clickedEnd = 0
        for i in lower...upper {
            let c = cell(i)
            if c.isWideTail { continue }
            let piece = c.text.isEmpty ? " " : c.text
            let length = piece.utf16.count
            if i == clicked { clickedEnd = offset + length }
            spans.append((offset, offset + length, i))
            text += piece
            offset += length
        }

        var found: VTLinkMatch?
        regex.enumerateMatches(in: searchable(text), range: NSRange(location: 0, length: offset)) { match, _, stop in
            guard let range = match?.range else { return }
            // Matches come left to right: one starting after the clicked cell's text cannot cover it.
            if range.location >= clickedEnd {
                stop.pointee = true
                return
            }
            // The cells whose text overlaps the match (a match may start inside a cell's cluster).
            let covered = spans.filter { $0.end > range.location && $0.start < range.upperBound }
            guard let head = covered.first?.cell, var tail = covered.last?.cell else { return }
            if tail < upper, cell(tail + 1).isWideTail { tail += 1 }
            guard (head...tail).contains(clicked) else { return }
            found = VTLinkMatch(text: (text as NSString).substring(with: range),
                                startRow: cells[head].row, startColumn: cells[head].column,
                                endRow: cells[tail].row, endColumn: cells[tail].column)
            stop.pointee = true
        }
        return found
    }

    /// The row ends in the empty cell a wide character left when it did not fit and wrapped to the next row.
    static func endsInSpacerHead(_ row: VTRow, next: VTRow?) -> Bool {
        guard row.wrapped, let next, next.cells.first?.width == 2, let last = row.cells.last else { return false }
        return last.text.isEmpty && !last.isWideTail
    }
}

/// A detected link on the grid: its text and the cells it covers, from start to end inclusive (row and column
/// indices into the rows searched; the end row is below the start row when the link wraps).
public struct VTLinkMatch: Equatable, Sendable {
    public var text: String
    public var startRow: Int
    public var startColumn: Int
    public var endRow: Int
    public var endColumn: Int

    public init(text: String, startRow: Int, startColumn: Int, endRow: Int, endColumn: Int) {
        self.text = text
        self.startRow = startRow
        self.startColumn = startColumn
        self.endRow = endRow
        self.endColumn = endColumn
    }
}

extension VTScreen {
    /// The detected link covering a cell of the visible screen, or nil (`VTLinkDetector.link(in:row:column:)` over
    /// the grid).
    public func link(atRow row: Int, column: Int) -> VTLinkMatch? {
        VTLinkDetector.link(in: grid, row: row, column: column)
    }
}
