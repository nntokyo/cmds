import Foundation

/// Whether a coding agent's input box holds text a person typed and has not sent: cmds then types nothing
/// into the pane, because a pasted prompt would join that text and Return would send both. Read off the visible
/// screen, with each row's styles where the engine gives them.
///
/// - Claude Code draws its input between the last two horizontal rules (`────`), the first row starting with its
///   prompt mark (`❯`, or `!`, `#`, `&`, `>` in its other modes); every further row of a longer text is inside too.
/// - Codex has no rules: its input is the last row near the bottom that starts with `› `.
/// - Claude Code is typed into only while that box is on screen (`State.missing`): its dialogs (the folder trust
///   question, whose choices carry no numbers) take Return as an answer.
/// - A placeholder or a suggested prompt is not typed text: both agents draw it faint or grey, and the cursor block
///   over its first character is drawn inverse. With no styles to look at, any text counts (the safe side).
public enum AgentInputBox {
    static let promptMarks: Set<Character> = ["❯", ">", "›", "!", "#", "&"]
    static let ruleCharacters: Set<Character> = ["─", "━"]
    static let minRuleLength = 10
    /// How many of the screen's last non-blank rows the Codex prompt row is looked for in.
    static let codexRows = 8

    public enum State: Equatable, Sendable {
        /// No input box on screen: the agent shows something else (a question, a dialog such as "Is this a project
        /// you trust?", a menu), or is not at its prompt.
        case missing
        case empty
        /// The box holds text a person typed.
        case typed
    }

    public static func state(rows: [String], runs: [[StyleRun]]? = nil) -> State {
        if let box = claudeBox(rows) {
            // Earlier lines scrolled away: the box holds text even when the rows shown are blank.
            if claudeBoxScrolled(rows, box: box) { return .typed }
            for row in box where containsTypedText(rows[row], runs: runs?[safe: row], skippingMark: row == box.lowerBound) {
                return .typed
            }
            return .empty
        }
        guard let row = codexRow(rows) else { return .missing }
        return containsTypedText(rows[row], runs: runs?[safe: row], skippingMark: true) ? .typed : .empty
    }

    /// Whether the box holds exactly `pasted`, read just before cmds presses Return after pasting it (#858): text a
    /// resumed agent put back, or a person typed, between the paste and Return must not be sent with it.
    /// - `.matches`: the box's text is the paste (white space aside: the box wraps long lines), or Claude Code shows it
    ///   collapsed (`[Pasted text #1 +12 lines]`) and nothing else, or the box shows the paste's last lines with its
    ///   first ones scrolled away (`↑ N more`).
    /// - `.differs`: anything else in the box (more text, other text, a part of it).
    /// - `.unknown`: no box on screen.
    /// - Codex: its prompt row and the rows under it, up to a blank row, must start with the paste. Rows under the
    ///   input may be its own hints, so text after the paste is not told apart there; text before it is.
    public enum PasteCheck: Equatable, Sendable { case matches, differs, unknown }

    public static func check(pasted: String, rows: [String], runs: [[StyleRun]]? = nil) -> PasteCheck {
        let want = squeezed(pasted)
        if let box = claudeBox(rows) {
            let scrolled = claudeBoxScrolled(rows, box: box) || rows[box.upperBound].contains("↓")
                || rows[box.lowerBound - 1].contains("↑")
            let text = squeezed(box.enumerated().map { offset, row in
                visibleText(rows[row], runs: runs?[safe: row], skippingMark: offset == 0 && !claudeBoxScrolled(rows, box: box))
            }.joined())
            if text == want, !scrolled { return .matches }
            // Claude Code collapses a long paste into one token: only cmds' own paste can be in it, and nothing else.
            if !scrolled, text.range(of: #"^\[Pastedtext#\d+(\+\d+lines)?\]$"#, options: .regularExpression) != nil,
               pasted.count > 200 || pasted.contains("\n") {
                return .matches
            }
            // Earlier lines scrolled away: the rows shown must be the paste's last part, and the paste long enough to
            // need scrolling. Text put before the paste would be in the hidden part; cmds cannot see it (named in the
            // guide), but text after it, or a different end, is caught.
            if scrolled, !text.isEmpty, want.hasSuffix(text), want.count > text.count { return .matches }
            return .differs
        }
        guard let row = codexRow(rows) else { return .unknown }
        let below = rows[row...].prefix { !$0.allSatisfy(\.isWhitespace) }
        let text = squeezed(below.enumerated().map { offset, line in
            visibleText(line, runs: runs?[safe: row + offset], skippingMark: offset == 0)
        }.joined())
        return text.hasPrefix(want) && !want.isEmpty ? .matches : .differs
    }

    /// The row's characters that are not drawn as a placeholder, without the prompt mark when `skippingMark`.
    static func visibleText(_ row: String, runs: [StyleRun]?, skippingMark: Bool) -> String {
        var column = 0
        var markSkipped = !skippingMark
        var text = ""
        for character in row {
            let width = TerminalCells.width(of: character)
            defer { column += width }
            if !markSkipped {
                if character.isWhitespace { continue }
                markSkipped = true
                continue
            }
            if let runs, let style = runs.first(where: { $0.column <= column && column < $0.end })?.style,
               isPlaceholder(style), !style.attributes.contains(.inverse) {
                continue
            }
            text.append(character)
        }
        return text
    }

    /// Text without any white space: the box wraps a long line anywhere and indents its later rows.
    static func squeezed(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }

    public static func hasTypedText(rows: [String], runs: [[StyleRun]]? = nil) -> Bool {
        state(rows: rows, runs: runs) == .typed
    }

    /// The rows between the last two rules, when the first of them starts with a prompt mark, or the rule above notes
    /// that earlier lines of the input are scrolled away (`claudeBoxScrolled`: the mark is not on screen then).
    /// The top rule may carry the session's name (`isTitledRule`); the bottom one is a plain rule.
    static func claudeBox(_ rows: [String]) -> Range<Int>? {
        guard let bottom = rows.indices.last(where: { isRule(rows[$0]) }),
              let top = rows[..<bottom].indices.last(where: {
                  isRule(rows[$0]) || (isTitledRule(rows[$0]) && spansLikeRule(rows[$0], rows[bottom]))
              }) else { return nil }
        let box = (top + 1)..<bottom
        guard !box.isEmpty else { return nil }
        if let mark = rows[box.lowerBound].first(where: { !$0.isWhitespace }), promptMarks.contains(mark) { return box }
        return rows[box.lowerBound - 1].contains("↑") ? box : nil
    }

    /// Claude Code's input box shows its later lines only (its first line, with the mode's mark, is scrolled away).
    static func claudeBoxScrolled(_ rows: [String], box: Range<Int>) -> Bool {
        guard let mark = rows[box.lowerBound].first(where: { !$0.isWhitespace }) else { return true }
        return !promptMarks.contains(mark)
    }

    /// A titled rule counts only drawn as Claude Code draws its rules: from the first column, as wide as the bottom
    /// rule (give or take a wide character the width table misjudges). Output or a typed line that merely looks like
    /// one (`─ Worked for 1m ─`, `──── Summary ────` above a dialog) is narrower or indented.
    static func spansLikeRule(_ titled: String, _ bottom: String) -> Bool {
        // A name too long for its leading rule character starts at the first column with one space (#719).
        // Its next character is the name: not a space, not a rule character (an indented rule is not this).
        let spaceLed = titled.first == " "
            && titled.dropFirst().first.map { $0 != " " && !ruleCharacters.contains($0) } == true
        guard let first = titled.first, ruleCharacters.contains(first) || spaceLed else { return false }
        let width = { (row: String) in SEOAudit.displayWidth(String(row.drop { $0 == " " }.reversed().drop { $0 == " " }.reversed())) }
        let bottomIndent = bottom.prefix { $0 == " " }.count
        // The leading space is a column of the rule's width too.
        return bottomIndent == 0 && abs(width(titled) + (spaceLed ? 1 : 0) - width(bottom)) <= 2
    }

    /// Claude Code's rule above the input box with the session's name in it (`─── my session ───`; a long name is
    /// cut, leaving one rule character on each side: `─ my long session na… ─`; a name filling the width loses the
    /// leading one: ` 審査状況を確認して… (Branch) ─`, #719).
    static func isTitledRule(_ row: String) -> Bool {
        var trimmed = row.trimmingCharacters(in: .whitespaces)
        // Without its leading rule character: read as if it had one (the name still needs a space before it).
        if row.hasPrefix(" "), let first = trimmed.first, !ruleCharacters.contains(first) { trimmed = "─ " + trimmed }
        guard let first = trimmed.first, let last = trimmed.last, ruleCharacters.contains(first), ruleCharacters.contains(last),
              trimmed.count >= minRuleLength else { return false }
        let leading = trimmed.prefix { ruleCharacters.contains($0) }
        let trailing = trimmed.reversed().prefix { ruleCharacters.contains($0) }
        let title = trimmed.dropFirst(leading.count).dropLast(trailing.count)
        // A space between the rule and the name on both sides; the name itself has more than rule characters.
        return title.count >= 3 && title.first == " " && title.last == " "
            && !title.allSatisfy { $0 == " " || ruleCharacters.contains($0) }
    }

    /// A row of rule characters; Claude Code's may carry a scroll note when its input holds more lines than it shows
    /// (`─── ↑ 2 more ────`, `─── ↓ 1 more ───`).
    static func isRule(_ row: String) -> Bool {
        var trimmed = row.trimmingCharacters(in: .whitespaces)
        if let note = trimmed.range(of: #" [↑↓] \d+ more "#, options: .regularExpression) { trimmed.removeSubrange(note) }
        return trimmed.count >= minRuleLength && trimmed.allSatisfy { ruleCharacters.contains($0) }
    }

    /// `window`: how many of the last non-blank rows to look in (more for a box holding a longer text).
    static func codexRow(_ rows: [String], window: Int = codexRows) -> Int? {
        let filled = rows.indices.filter { !rows[$0].allSatisfy(\.isWhitespace) }.suffix(window)
        return filled.last { index in
            let trimmed = rows[index].drop { $0 == " " }
            return trimmed.first == "›" && (trimmed.dropFirst().first.map { $0 == " " } ?? true)
        }
    }

    /// A character that is not blank and not drawn as a placeholder (faint, grey) or under the cursor (inverse).
    static func containsTypedText(_ row: String, runs: [StyleRun]?, skippingMark: Bool) -> Bool {
        var column = 0
        var markSkipped = !skippingMark
        for character in row {
            let width = TerminalCells.width(of: character)
            defer { column += width }
            guard !character.isWhitespace else { continue }
            guard markSkipped else {
                markSkipped = true
                continue
            }
            guard let runs else { return true }
            let style = runs.first { $0.column <= column && column < $0.end }?.style
            if let style, isPlaceholder(style) { continue }
            return true
        }
        return false
    }

    static func isPlaceholder(_ style: TerminalStyle) -> Bool {
        if style.attributes.contains(.faint) || style.attributes.contains(.inverse) { return true }
        switch style.foreground {
        case .palette(let index)?: return index == 8 || (232...250).contains(index)
        case .rgb(let r, let g, let b)?:
            let high = max(r, g, b), low = min(r, g, b)
            return high - low <= 24 && high <= 200
        case nil: return false
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
