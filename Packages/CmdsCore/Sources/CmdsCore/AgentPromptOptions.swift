import Foundation

/// A numbered choice menu that a coding agent draws at the bottom of its screen (#213): Claude Code's permission
/// prompts and questions (`❯ 1. Yes` / `  2. Yes, and don't ask again …` / `  3. No, and tell Claude …`), Codex's
/// approvals (`› 1. Yes, proceed (y)`). The menu bar's reply panel shows the options as buttons.
///
/// Conservative on purpose, so a numbered list in an agent's answer never becomes buttons:
/// - Only the bottom of the screen counts: below the last option come at most `maxTrailingLines` other non-blank lines
///   (key hints such as "Esc to cancel", a status line); blank lines and borders are not counted.
/// - The options are lines `N. label` (or `N) label`) numbered 1, 2, 3… in order, 2 to 9 of them, their numbers in one
///   column (±1 cell), and exactly one carries the selection cursor (`❯`, `›`, `>` or `▶`) before its number: an
///   agent's menu always has one, a list in its output has none.
/// - Between options only lines indented at least to the label (a wrapped label, a description, joined to the label)
///   and single blank lines may stand; anything else means no menu.
/// - The question is the nearest line above option 1 ending in "?" (up to 4 lines of text up, stopping at a border or
///   more than 2 blank lines), else the nearest line of text.
/// Box drawing around the menu (`│ … │` sides, `╭──╮` borders) is stripped first.
public struct AgentPromptOptions: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        /// What to type to pick it (1–9).
        public var number: Int
        public var label: String
        /// The agent's cursor is on it (Return picks it).
        public var selected: Bool

        public init(number: Int, label: String, selected: Bool) {
            self.number = number
            self.label = label
            self.selected = selected
        }
    }

    public var question: String?
    public var options: [Option]
    /// What a permission asks to do (#1028), their common indentation removed:
    /// - Codex's command or edits, the lines between its question ("Would you like to …") and option 1;
    /// - else Claude Code's permission dialog above the question: the lines between the dialog's top edge and the
    ///   question (the tool and its command, the file and its content, as far as the screen shows them). Only for a
    ///   permission (a dashed rule frames the command or content, or the question starts "Do you want to"), never on
    ///   Claude Code's question selector (AskUserQuestion: its key hint "to navigate · … esc to cancel").
    /// Nil otherwise, so output above a menu never counts.
    public var details: String?
    /// The terminal's width it was read at (given, or its widest rule): nil when unknown.
    public var columns: Int?

    public init(question: String?, options: [Option], details: String? = nil, columns: Int? = nil) {
        self.question = question
        self.options = options
        self.details = details
        self.columns = columns
    }

    /// At one width, equal only with the same details (two commands that differ in a space are two questions). Read at
    /// another width (the pane was resized), equal also when only the details' white space differs: the terminal
    /// wrapped them again, also inside a long word.
    public static func == (a: AgentPromptOptions, b: AgentPromptOptions) -> Bool {
        guard a.question == b.question, a.options == b.options else { return false }
        return a.columns == b.columns ? a.details == b.details : squeezed(a.details) == squeezed(b.details)
    }

    private static func squeezed(_ text: String?) -> String? {
        text.map { String($0.filter { !$0.isWhitespace }) }
    }

    /// Non-blank lines (other than borders) allowed below the last option.
    public static let maxTrailingLines = 4
    /// Lines of one option (a long wrapped label or a description), beyond which the block is not a menu.
    static let maxLinesPerOption = 6
    static let cursorMarks: Set<Character> = ["❯", "›", ">", "▶"]
    /// Lines of text the question is looked for in above option 1, and the blank lines in a row that may stand between them.
    static let maxQuestionLines = 4
    static let maxBlankLinesAboveOptions = 2
    /// Rows looked at above the question for the dialog's top edge (the screen, in practice).
    static let maxDetailLines = 200
    /// Rows of a wrapped question joined to it.
    static let maxQuestionRows = 3

    /// The menu at the bottom of `text` (a pane's visible screen, rows separated by "\n"); nil when there is none.
    /// The screen asks something only the person answers (#858): a numbered choice (a permission prompt, an agent's
    /// question) or Claude Code's question about a session another account started. Another agent's raw send
    /// (`cmds send`, MCP `terminal_send`) would answer it, so it is refused then.
    public static func asksThePerson(screen: String) -> Bool {
        if parse(screen) != nil { return true }
        // The account question replaces the input box; its words in output above a box are not it (#787).
        return ClaudeFolderTrust.otherAccountQuestion(screen: screen)
            && AgentInputBox.state(rows: screen.components(separatedBy: "\n")) == .missing
    }

    /// `columns`: the terminal's width (a wrapped question is joined by it); else its widest rule's.
    public static func parse(_ text: String, columns: Int? = nil) -> AgentPromptOptions? {
        parse(lines: text.components(separatedBy: "\n"), columns: columns)
    }

    public static func parse(lines rawLines: [String], columns given: Int? = nil) -> AgentPromptOptions? {
        parse(lines: rawLines, columns: given, lastOptionLines: maxLinesPerOption)
    }

    /// `lastOptionLines`: rows the last option may have (more while an answer of one's own is typed into it,
    /// `ClaudeQuestionScreen`).
    static func parse(lines rawLines: [String], columns given: Int?, lastOptionLines: Int) -> AgentPromptOptions? {
        let lines = rawLines.map(unframed)
        // The last option, near the bottom.
        var trailing = 0
        var lastIndex: Int?
        for index in lines.indices.reversed() {
            let line = lines[index]
            if isBlank(line) || isBorder(line) { continue }
            if optionLine(line) != nil {
                lastIndex = index
                break
            }
            trailing += 1
            if trailing > maxTrailingLines + lastOptionLines { return nil }
        }
        guard let lastIndex, let last = optionLine(lines[lastIndex]), last.number >= 2 else { return nil }

        // Up to option 1: options counting down, lines that may continue the option above them, single blank lines.
        var optionIndices = [lastIndex]
        var expected = last.number - 1
        var blankRun = 0
        var linesSinceOption = 0
        var index = lastIndex - 1
        while expected >= 1 {
            guard index >= 0 else { return nil }
            let line = lines[index]
            if isBlank(line) {
                blankRun += 1
                if blankRun > 1 { return nil }
            } else if let option = optionLine(line) {
                guard option.number == expected else { return nil }
                optionIndices.insert(index, at: 0)
                expected -= 1
                blankRun = 0
                linesSinceOption = 0
            } else {
                if isBorder(line) { return nil }
                blankRun = 0
                linesSinceOption += 1
                if linesSinceOption >= maxLinesPerOption { return nil }
            }
            index -= 1
        }

        // Down from option 1: each option with its continuation lines.
        var options: [Option] = []
        var numberColumns: [Int] = []
        for (position, start) in optionIndices.enumerated() {
            guard let parsed = optionLine(lines[start]) else { return nil }
            var label = parsed.label
            let end = position + 1 < optionIndices.count ? optionIndices[position + 1] : lines.count
            var continued = 0
            for line in lines[(start + 1)..<end] {
                if isBlank(line) {
                    if position + 1 == optionIndices.count { break }  // below the last option: hints follow
                    continue
                }
                guard indentation(line) >= parsed.labelColumn, !isBorder(line) else {
                    if position + 1 == optionIndices.count { break }  // a hint below the menu
                    return nil
                }
                continued += 1
                label += " " + line.trimmingCharacters(in: .whitespaces)
            }
            if position + 1 == optionIndices.count {
                // What stands below the menu, not counting the last option's own lines.
                let below = lines[(start + 1)...].filter { !isBlank($0) && !isBorder($0) }.count - continued
                if below > maxTrailingLines { return nil }
            }
            options.append(Option(number: parsed.number, label: label, selected: parsed.selected))
            numberColumns.append(parsed.numberColumn)
        }
        guard options.count >= 2, options.count(where: { $0.selected }) == 1,
              let low = numberColumns.min(), let high = numberColumns.max(), high - low <= 1 else { return nil }

        // The terminal's width: given (not a pane not laid out yet), else its widest rule (Claude Code's and agy's
        // rules span it); unknown without.
        let columns = given.flatMap { $0 >= minColumns ? $0 : nil } ?? lines.filter(isBorder).map(width).max()
        let asked = question(above: optionIndices[0], in: lines, raw: rawLines, columns: columns)
        // Claude Code's question selector (AskUserQuestion) has no details, whatever its question says: its key hint
        // below the options, also wrapped over rows in a narrow pane (between words, or inside one until the agent
        // draws it again after a resize).
        let hint = (squeezed(lines[(lastIndex + 1)...].filter { !isBlank($0) && !isBorder($0) }.joined()) ?? "").lowercased()
        guard !(hint.contains("tonavigate") && hint.contains("esctocancel")) else {
            return AgentPromptOptions(question: asked?.text, options: options, columns: columns)
        }
        let wording = asked.map { unmarked($0.text) } ?? ""
        let permission = wording.hasPrefix("Do you want to")
        // Codex: "Would you like to run the following command?" (or "Allow …?") with the command below it.
        let below = wording.hasPrefix("Would you like to") || wording.hasPrefix("Allow ")
        let between = below ? asked.map { dedented(Array(lines[($0.last + 1)..<optionIndices[0]])) } ?? nil : nil
        return AgentPromptOptions(question: asked?.text, options: options,
                                  details: between ?? details(above: asked?.first ?? optionIndices[0], in: lines,
                                                              permission: permission),
                                  columns: columns)
    }

    /// A question without a leading bullet or prompt mark ("• ", "› ", "> ", "? ").
    private static func unmarked(_ text: String) -> String {
        guard let mark = mark(text) else { return text }
        return String(text.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
    }

    /// The bullet or prompt mark `text` starts with.
    private static func mark(_ text: String) -> String? {
        ["• ", "› ", "> ", "? ", "❯ "].first { text.hasPrefix($0) }
    }

    /// Fewer columns than this given for the terminal: not its width (a pane not laid out yet).
    static let minColumns = 10

    /// `block` without blank lines at either end and without its common indentation; nil when nothing is left.
    static func dedented(_ block: [String]) -> String? {
        var block = block
        while let first = block.first, isBlank(first) { block.removeFirst() }
        while let last = block.last, isBlank(last) { block.removeLast() }
        guard !block.isEmpty else { return nil }
        let indent = block.filter { !isBlank($0) }.map(indentation).min() ?? 0
        return block.map { isBlank($0) ? "" : String($0.dropFirst(indent)) }.joined(separator: "\n")
    }

    /// Claude Code's permission dialog above line `index` (its question): the lines between the dialog's top edge and
    /// `index`. The top edge is a border wide enough for every line below it (`────` across the screen, `╭──╮`), not
    /// a closing one (`╰──╯`) or a divider: boxes inside the dialog and dashed rules around its command (`╌╌╌`) are
    /// part of it, a rule shown as one blank line. When the edge is above the screen, the rows from the top, after
    /// "…". Nil unless it is a permission: a dashed rule in it, or `permission` (the question asks "Do you want to …").
    static func details(above index: Int, in lines: [String], permission: Bool) -> String? {
        var top: Int?
        var widest = 0
        var framed = false
        // Boxes inside the dialog passed from below (their bottom seen, not yet their top).
        var inner = 0
        var i = index - 1
        while i >= 0, index - i <= maxDetailLines {
            let line = lines[i]
            if isInnerRule(line) {
                framed = true
            } else if isBorder(line) {
                if !opensBox(line) {
                    if closesBox(line) { inner += 1 }
                } else if inner > 0 {
                    if line.contains(where: { "╭┌╔┏╒╓┍┎".contains($0) }) { inner -= 1 }
                } else if width(line) >= widest {
                    top = i
                    break
                }
            } else {
                widest = max(widest, width(line))
            }
            i -= 1
        }
        guard framed || permission else { return nil }
        // The edge scrolled away: only a dialog framing a command or content is taken from the screen's top.
        let from = top.map { $0 + 1 } ?? (framed && i < 0 ? 0 : nil)
        guard let from, from < index else { return nil }
        var block: [String] = []
        for line in lines[from..<index] {
            let shown = isInnerRule(line) ? "" : line
            // One blank line for a rule next to a blank one.
            if isBlank(shown), let last = block.last, isBlank(last) { continue }
            block.append(shown)
        }
        guard let text = dedented(block) else { return nil }
        return top == nil ? "…\n" + text : text
    }

    /// Cells a row takes (a wide character two), without trailing spaces.
    static func width(_ line: String) -> Int {
        var text = Substring(line)
        while text.last == " " { text = text.dropLast() }
        return TerminalCells.width(of: String(text))
    }

    /// A box's bottom border (`╰──╯`, `└──┘`, `╚══╝`, `┗━━┛`).
    static func closesBox(_ line: String) -> Bool {
        line.contains { "╰└╚┗╘╙┕┖".contains($0) }
    }

    /// A border that can be a box's top: no closing corner (`╰ ╯ └ ┘`) or divider junction (`├ ┤ ┼ ┴`).
    static func opensBox(_ line: String) -> Bool {
        !line.unicodeScalars.contains { closing.contains($0.value) }
    }

    /// ╰ ╯ └ ┘ ├ ┤ ┼ ┴ ╞ ╡ ╟ ╢ ╠ ╣ ╪ ╫ ╬ ╧ ╨ ╩, the double and heavy bottoms ╚ ╝ ┗ ┛ ╘ ╛ ╙ ╜ ┕ ┙ ┖ ┚, and the heavy and
    /// mixed dividers ┝…┣ ┥…┫ ┵…┻ ┽…╋.
    private static let closing: Set<UInt32> = {
        var set: Set<UInt32> = [0x2570, 0x256F, 0x2514, 0x2518, 0x251C, 0x2524, 0x253C, 0x2534,
                                0x255E, 0x2561, 0x255F, 0x2562, 0x2560, 0x2563, 0x256A, 0x256B,
                                0x256C, 0x2567, 0x2568, 0x2569,
                                0x255A, 0x255D, 0x2517, 0x251B, 0x2558, 0x255B, 0x2559, 0x255C,
                                0x2515, 0x2519, 0x2516, 0x251A]
        for range: ClosedRange<UInt32> in [0x251D...0x2523, 0x2525...0x252B, 0x2535...0x253B, 0x253D...0x254B] {
            set.formUnion(range)
        }
        return set
    }()

    /// The nearest non-blank line above the first option, if it is text; a line ending in "?" a little higher wins
    /// (Codex shows the command between its question and the options).
    private static func question(above index: Int, in lines: [String], raw: [String],
                                 columns: Int?) -> (text: String, first: Int, last: Int)? {
        var texts: [(text: String, index: Int)] = []
        var blanks = 0
        var i = index - 1
        while i >= 0, texts.count < maxQuestionLines {
            let line = lines[i]
            i -= 1
            if isBlank(line) {
                blanks += 1
                if blanks > maxBlankLinesAboveOptions { break }
                continue
            }
            if isBorder(line) || optionLine(line) != nil { break }
            blanks = 0
            texts.append((line.trimmingCharacters(in: .whitespaces), i + 1))
        }
        guard let asked = texts.first(where: { $0.text.hasSuffix("?") || $0.text.hasSuffix("？") }) ?? texts.first else { return nil }
        // A question wrapped in a narrow pane: a row right above it is its start when it was wrapped there, the same
        // indentation (or hanging under a bulleted row's text), not the end of a sentence, and too full for the
        // question row's first word: at the terminal's width less a margin of `wrapSlack` cells at the right, where
        // agents pad their dialogs, or before a box's right side and its padding. A short heading such as "Edit file",
        // a command or output above the question are not. Without the width, nothing is joined.
        var text = asked.text
        var first = asked.index
        while let columns, columns >= minColumns, asked.index - first + 1 < maxQuestionRows, first > 0 {
            let row = lines[first - 1], current = lines[first]
            let above = row.trimmingCharacters(in: .whitespaces)
            let next = current.trimmingCharacters(in: .whitespaces)
            let hanging = mark(above).map { indentation(row) + TerminalCells.width(of: $0) }
            guard !above.isEmpty, !isBorder(row), optionLine(row) == nil,
                  indentation(current) == indentation(row) || indentation(current) == hanging,
                  let end = above.last, let start = next.first, !".:?!。：？！".contains(end) else { break }
            // Wide characters wrap anywhere: no space where they were cut.
            let spaced = TerminalCells.width(of: end) == 1 && TerminalCells.width(of: start) == 1
            let room = room(raw[first - 1], columns: columns)
            guard room.end + (spaced ? 1 : 0) + firstWordWidth(current) > room.limit else { break }
            text = above + (spaced ? " " : "") + text
            first -= 1
        }
        return (text, first, asked.index)
    }

    /// Cells at the right of a wrapped row that may stay empty: an agent's dialog padding.
    static let wrapSlack = 2

    /// Where a screen row's text ends and where it may end, in cells from the left: in a box, before its right side
    /// and the padding cell inside it; else at the terminal's width less `wrapSlack`.
    private static func room(_ row: String, columns: Int) -> (end: Int, limit: Int) {
        var text = Substring(row)
        while let last = text.last, last == " " || last == "\u{00A0}" { text = text.dropLast() }
        guard let last = text.last, sides.contains(last) else { return (TerminalCells.width(of: String(text)), columns - wrapSlack) }
        var inner = text.dropLast()
        let side = TerminalCells.width(of: String(inner))
        while let last = inner.last, last == " " || last == "\u{00A0}" { inner = inner.dropLast() }
        return (TerminalCells.width(of: String(inner)), side - 1)
    }

    /// Cells of a row's first word: up to a space or a wide character (text with wide characters wraps anywhere).
    private static func firstWordWidth(_ row: String) -> Int {
        let text = row.drop { $0 == " " || $0 == "\u{00A0}" }
        guard let first = text.first else { return 0 }
        if TerminalCells.width(of: first) > 1 { return TerminalCells.width(of: first) }
        return TerminalCells.width(of: String(text.prefix { $0 != " " && $0 != "\u{00A0}" && TerminalCells.width(of: $0) <= 1 }))
    }

    // MARK: Lines

    struct OptionLine {
        var number: Int
        var label: String
        var selected: Bool
        /// Cell column of the number.
        var numberColumn: Int
        /// Cell column where the label starts (continuation lines are indented at least this far).
        var labelColumn: Int
    }

    /// `[spaces][cursor mark][spaces]N. label` or `N) label`, N 1–9.
    static func optionLine(_ line: String) -> OptionLine? {
        let characters = Array(line)
        var i = 0
        var column = 0
        func skipSpaces() {
            while i < characters.count, characters[i] == " " || characters[i] == "\u{00A0}" {
                i += 1
                column += 1
            }
        }
        skipSpaces()
        var selected = false
        if i < characters.count, cursorMarks.contains(characters[i]) {
            selected = true
            column += TerminalCells.width(of: characters[i])
            i += 1
            skipSpaces()
        }
        guard i + 2 < characters.count, let digit = characters[i].wholeNumberValue, characters[i].isASCII,
              (1...9).contains(digit), characters[i + 1] == "." || characters[i + 1] == ")",
              characters[i + 2] == " " else { return nil }
        let numberColumn = column
        i += 2
        column += 2
        skipSpaces()
        let label = String(characters[i...]).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }
        return OptionLine(number: digit, label: label, selected: selected, numberColumn: numberColumn, labelColumn: column)
    }

    /// Cells of leading spaces.
    static func indentation(_ line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\u{00A0}" }.count
    }

    static func isBlank(_ line: String) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\u{00A0}" }
    }

    /// A line of box drawing (`╭────╮`, `────`), possibly with spaces.
    public static func isBorder(_ line: String) -> Bool {
        var drawing = false
        for scalar in line.unicodeScalars where scalar != " " {
            guard (0x2500...0x259F).contains(scalar.value) else { return false }
            drawing = true
        }
        return drawing
    }

    /// A dashed rule (`╌╌╌╌`, `┄┄┄┄`), possibly with spaces: Claude Code's frame around a command or a diff inside its
    /// dialog.
    static func isInnerRule(_ line: String) -> Bool {
        var drawing = false
        for scalar in line.unicodeScalars where scalar != " " {
            guard dashes.contains(scalar.value) else { return false }
            drawing = true
        }
        return drawing
    }

    /// ┄ ┅ ┈ ┉ ╌ ╍
    private static let dashes: Set<UInt32> = [0x2504, 0x2505, 0x2508, 0x2509, 0x254C, 0x254D]

    private static let sides: Set<Character> = ["│", "┃", "║"]

    /// The line without a box's sides (`│ text │` → ` text`; the inner indentation stays) or trailing spaces.
    static func unframed(_ line: String) -> String {
        var text = Substring(line)
        while let last = text.last, last == " " || last == "\u{00A0}" { text = text.dropLast() }
        if let last = text.last, sides.contains(last) {
            text = text.dropLast()
            while let last = text.last, last == " " { text = text.dropLast() }
        }
        let leading = text.prefix { $0 == " " }
        let rest = text.dropFirst(leading.count)
        if let first = rest.first, sides.contains(first) { text = rest.dropFirst() }
        return String(text)
    }
}
