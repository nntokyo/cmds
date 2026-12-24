import Foundation

/// Claude Code's AskUserQuestion selector at the bottom of its screen (#838), as real screens show it (v2.1.351):
///
///     ────────────────────────────────────────
///       Ask · Color                               (several questions: `Ask  Fruits   Size   Submit`)
///       Which color do you prefer?
///       ❯ 1. Red
///            description
///         2. Green
///         3. Type something else
///       ↑/↓ to navigate · enter to select · esc to cancel
///
/// Unlike a permission prompt, a digit does not pick an option here: typed characters go to "Type something else" as
/// text. An option is picked by moving the cursor (↑/↓) and pressing Return. In a multiple choice (`[ ] label`,
/// "space to toggle") Return toggles the option; with several questions it moves to the next one.
///
/// Recognised only in full, from the last rule across the screen down: the `Ask` heading right below it, the options
/// (`AgentPromptOptions`) and the key hint with "esc to cancel" as the last line. Anything else is not this screen.
public struct ClaudeQuestionScreen: Equatable, Sendable {
    /// The heading after `Ask · ` (one question), or the tab names (several).
    public var heading: String
    /// More than one question (tabs in the heading).
    public var severalQuestions: Bool
    /// Options with a check box (`[ ]`, `[✔]`).
    public var multipleChoice: Bool
    /// The cursor is on "Type something else", which takes text (the hint says "enter to submit"): typed or not.
    public var editingOwnAnswer: Bool
    public var question: String?
    public var options: [AgentPromptOptions.Option]
    /// The "Type something else" option's number.
    public var ownAnswerNumber: Int?

    /// The label Claude Code gives the option for an answer of one's own.
    static let ownAnswerLabel = "Type something else"
    /// Rows an answer being typed may take.
    static let ownAnswerRows = 60
    /// The rule above the selector reaches across at least this share of the widest row.
    static let ruleShare = 0.8

    /// One question, one choice, nothing typed yet: the only form a manager agent may answer (`team answer`).
    public var isSimpleChoice: Bool { !severalQuestions && !multipleChoice && !editingOwnAnswer }

    /// `columns`: the terminal's width, as the chat reads the question with it (a pick names the question).
    public static func parse(_ screen: String, columns: Int? = nil) -> ClaudeQuestionScreen? {
        let rows = screen.components(separatedBy: "\n").map { AgentPromptOptions.unframed($0) }
        let width = rows.map(\.count).max() ?? 0
        guard width > 0,
              let rule = rows.indices.last(where: { isRule(rows[$0], width: width) }) else { return nil }
        let block = Array(rows[(rule + 1)...])
        let lines = block.filter { !AgentPromptOptions.isBlank($0) }
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces),
              lines.last != nil else { return nil }
        // The key hint, also wrapped over the last rows in a narrow pane (matched without spaces).
        let last = hintText(lines)
        // The heading: `Ask · Color` or `Ask  Fruits   Size   Submit`.
        let heading: String
        let several: Bool
        if first.hasPrefix("Ask · ") {
            heading = String(first.dropFirst("Ask · ".count)).trimmingCharacters(in: .whitespaces)
            several = false
        } else if first.hasPrefix("Ask  ") {
            heading = String(first.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            several = true
        } else {
            return nil
        }
        // An answer being typed may take many rows (500 characters in a narrow pane); the block's top is known here.
        let editing = last.contains("entertosubmit")
        let lastLines = editing ? ownAnswerRows : AgentPromptOptions.maxLinesPerOption
        guard !heading.isEmpty, last.contains("esctocancel"), last.contains("tonavigate"),
              let menu = AgentPromptOptions.parse(lines: block, columns: nil, lastOptionLines: lastLines) else { return nil }
        // Every word of a permission prompt keeps it out: never take one for a question.
        let lower = block.joined(separator: "\n").lowercased()
        guard !AskDetector.claudePermission.contains(where: lower.contains) else { return nil }
        let multiple = last.contains("spacetotoggle")
            || menu.options.contains { $0.label.hasPrefix("[ ]") || $0.label.hasPrefix("[✔]") }
        let own = menu.options.first { option in
            let label = option.label.hasPrefix("[") ? String(option.label.drop { $0 != "]" }.dropFirst()) : option.label
            return label.trimmingCharacters(in: .whitespaces).hasPrefix(ownAnswerLabel)
        }
        // The question as the chat reads it from the whole screen (`AgentPromptOptions.parse`): a pick names it.
        return ClaudeQuestionScreen(heading: heading, severalQuestions: several, multipleChoice: multiple,
                                    editingOwnAnswer: editing,
                                    question: AgentPromptOptions.parse(lines: screen.components(separatedBy: "\n"), columns: columns,
                                                                       lastOptionLines: lastLines)?.question ?? menu.question,
                                    options: menu.options, ownAnswerNumber: own?.number)
    }

    /// The Antigravity CLI's question selector (agy 1.6, captured in a real pane; #1018), the same kind of control:
    ///
    ///     ────────────────────────────────────────
    ///     Question 1/1: Which color do you choose?
    ///     > 1. Red
    ///       2. Blue
    ///       3. Write-in...
    ///       ↑/↓ Navigate · enter Select · esc Skip
    ///     esc to cancel                    auto · Gemini 4 Neon · high · ⚑ 1 needs you
    ///
    /// A digit does nothing there; ↑/↓ and Return pick. Recognised only in full: the `Question N/M:` heading right
    /// below the last rule, the options, and the key hint as one of the last two lines (agy's status line follows).
    public static func parseAntigravity(_ screen: String, columns: Int? = nil) -> ClaudeQuestionScreen? {
        let rows = screen.components(separatedBy: "\n").map { AgentPromptOptions.unframed($0) }
        let width = rows.map(\.count).max() ?? 0
        guard width > 0,
              let rule = rows.indices.last(where: { isRule(rows[$0], width: width) }) else { return nil }
        let block = Array(rows[(rule + 1)...])
        let lines = block.filter { !AgentPromptOptions.isBlank($0) }.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first, first.hasPrefix("Question "), let colon = first.firstIndex(of: ":") else { return nil }
        let heading = String(first[..<colon])
        let counts = heading.dropFirst("Question ".count).split(separator: "/")
        guard counts.count == 2, let total = Int(counts[1]), counts[0].allSatisfy(\.isNumber), total >= 1 else { return nil }
        guard let hint = lines.suffix(2).first(where: { line in
            let lower = line.lowercased()
            return lower.contains("navigate") && lower.contains("enter select")
        }) else { return nil }
        guard let hintRow = block.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == hint }),
              let menu = AgentPromptOptions.parse(lines: Array(block[..<hintRow])) else { return nil }
        let lower = hint.lowercased()
        let own = menu.options.first { $0.label.hasPrefix(antigravityOwnAnswerLabel) }
        return ClaudeQuestionScreen(heading: heading, severalQuestions: total > 1,
                                    multipleChoice: lower.contains("toggle")
                                        || menu.options.contains { $0.label.hasPrefix("[ ]") || $0.label.hasPrefix("[x]") },
                                    editingOwnAnswer: lower.contains("submit"),
                                    // As the chat reads it (`AgentPromptOptions`, the whole screen): a pick names it.
                                    question: AgentPromptOptions.parse(screen, columns: columns)?.question ?? menu.question,
                                    options: menu.options, ownAnswerNumber: own?.number)
    }

    /// agy's option for an answer of one's own.
    static let antigravityOwnAnswerLabel = "Write-in"

    /// The screen ends with the selector's key hint ("↑/↓ to navigate · … · esc to cancel", also wrapped over its last
    /// rows), recognised or not: a digit must not be typed there (it would become text). Permission prompts end in
    /// "Esc to cancel · Tab to amend".
    public static func hasSelectorHint(_ screen: String) -> Bool {
        let hint = hintText(screen.components(separatedBy: "\n").filter { !AgentPromptOptions.isBlank($0) })
        return hint.contains("tonavigate") && hint.contains("esctocancel")
    }

    /// The last rows of a screen (where its key hint is, wrapped over up to four in a narrow pane: as many as the chat
    /// reads below a menu's last option), lowercased and without spaces.
    static func hintText(_ lines: [String]) -> String {
        String(lines.suffix(AgentPromptOptions.maxTrailingLines).joined().lowercased().filter { !$0.isWhitespace })
    }

    /// A row of `─` across the screen (the line above Claude Code's input box and its selectors).
    static func isRule(_ row: String, width: Int) -> Bool {
        let trimmed = row.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "─" }) else { return false }
        return Double(trimmed.count) >= Double(width) * ruleShare
    }

    /// The keys that move the cursor from the selected option to `number` (↑ or ↓, one per option); nil when no option
    /// is selected or `number` is not an option.
    public func cursorKeys(to number: Int) -> String? {
        guard let from = options.firstIndex(where: \.selected),
              let to = options.firstIndex(where: { $0.number == number }) else { return nil }
        let key = to > from ? "\u{1B}[B" : "\u{1B}[A"
        return String(repeating: key, count: abs(to - from))
    }
}
