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
///   `\w` also counts Join_Control (ZWJ/ZWNJ) as a word character, which only matters for text that has them.
public enum VTLinkDetector {
    // MARK: Pattern pieces (url.zig)

    static let urlSchemes =
        #"https?://|mailto:|ftp://|file:|ssh:|git://|ssh://|tel:|magnet:|ipfs://|ipns://|gemini://|gopher://|news:"#

    /// ICU: `[\:0-9a-fA-F]` for url.zig's `[:0-9a-fA-F]` (a class opening with `[:` is a POSIX property in ICU).
    static let ipv6URLPattern = #"(?:\[[\:0-9a-fA-F]+(?:[\:0-9a-fA-F]*)+\](?::[0-9]+)?)"#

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

    /// Branch 1: URLs with explicit schemes (http, mailto, ftp, etc.).
    static let schemeURLBranch =
        "(?:" + urlSchemes + ")" +
        "(?:" + ipv6URLPattern + "|" + schemeURLChars + "+" + optionalBracketedWordSuffix + ")+" +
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
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }

    // MARK: Cells

    /// The link covering a cell of `rows` (row and column indices into `rows`), or nil. The text searched is the
    /// cell's logical line: the rows soft-wrapped into one (`VTRow.wrapped`), limited to the run of cells around the
    /// cell with the same `VTCell.semantic` (libghostty's `selectLine` with `semantic_prompt_boundary`), so a path
    /// is not joined with the prompt beside it. Empty cells read as spaces and wide tails add nothing, as libghostty's
    /// plain formatter writes them; the line does not reach past the ends of `rows`.
    ///
    /// A click on a wide tail counts as a click on its character. Unlike libghostty, a match ending in a wide
    /// character covers its tail column too (libghostty's selection ends at the head cell, so the tail is outside).
    public static func link(in rows: [VTRow], row: Int, column: Int) -> VTLinkMatch? {
        guard rows.indices.contains(row), rows[row].cells.indices.contains(column) else { return nil }

        // The logical line: the first row is the one the row before does not wrap into.
        var first = row
        while first > 0, rows[first - 1].wrapped { first -= 1 }
        var last = row
        while last < rows.count - 1, rows[last].wrapped { last += 1 }
        var cells: [(row: Int, column: Int)] = []
        for r in first...last { for c in rows[r].cells.indices { cells.append((r, c)) } }
        func cell(_ i: Int) -> VTCell { rows[cells[i].row].cells[cells[i].column] }

        // The run of cells with the clicked cell's semantic content.
        guard var clicked = cells.firstIndex(where: { $0.row == row && $0.column == column }) else { return nil }
        let semantic = cell(clicked).semantic
        var lower = clicked
        while lower > 0, cell(lower - 1).semantic == semantic { lower -= 1 }
        var upper = clicked
        while upper < cells.count - 1, cell(upper + 1).semantic == semantic { upper += 1 }
        if cell(clicked).isWideTail, clicked > lower { clicked -= 1 }

        // The text, with the UTF-16 offset each cell's text starts at.
        var text = ""
        var starts: [(offset: Int, cell: Int)] = []
        var offset = 0
        for i in lower...upper {
            let c = cell(i)
            if c.isWideTail { continue }
            let piece = c.text.isEmpty ? " " : c.text
            starts.append((offset, i))
            text += piece
            offset += piece.utf16.count
        }

        for match in regex.matches(in: text, range: NSRange(location: 0, length: offset)) {
            let range = match.range
            let covered = starts.filter { $0.offset >= range.location && $0.offset < range.upperBound }
            guard let head = covered.first?.cell, var tail = covered.last?.cell else { continue }
            if tail < upper, cell(tail + 1).isWideTail { tail += 1 }
            guard (head...tail).contains(clicked) else { continue }
            return VTLinkMatch(text: (text as NSString).substring(with: range),
                               startRow: cells[head].row, startColumn: cells[head].column,
                               endRow: cells[tail].row, endColumn: cells[tail].column)
        }
        return nil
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
