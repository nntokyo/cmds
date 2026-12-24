import Foundation

/// An answer in one's own words to an agent's question, typed into "Type something else" (`team answer --text` #838, the
/// phone's chat #1282).
public enum OwnAnswer {
    /// Characters it may have.
    public static let limit = 500

    public enum Problem: Equatable, Sendable {
        case empty
        case tooLong
        /// More than one line, or characters a terminal acts on.
        case control
        /// Claude Code's input takes Return after a backslash as a new line.
        case backslash
        /// Reads on screen as a permission prompt or a check box: cmds could not tell the question from one, and would
        /// leave the text there unsent.
        case misread
    }

    /// Why `text` cannot be typed as it is; nil when it can.
    public static func problem(_ text: String) -> Problem? {
        let words = text.trimmingCharacters(in: .whitespaces)
        if words.isEmpty { return .empty }
        if text.count > limit { return .tooLong }
        let bad: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        if text.unicodeScalars.contains(where: { bad.contains($0.properties.generalCategory) }) { return .control }
        if words.hasSuffix("\\") { return .backslash }
        // Compared without spaces: the screen may break the text anywhere.
        func squeezed(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace } }
        let shown = squeezed(text)
        return shown.hasPrefix("[]") || shown.hasPrefix("[✔]")
            || AskDetector.claudePermission.contains { shown.contains(squeezed($0)) } ? .misread : nil
    }

    /// The question on Claude Code's screen that takes such an answer, and the number of its option for it: one question,
    /// one choice, nothing typed there yet (the cursor may be on it). `columns`: the terminal's width, as the chat reads it.
    public static func question(onScreen screen: String, columns: Int?) -> (question: String, number: Int)? {
        guard AskDetector.kind(.claude, screen: screen) == .question,
              let selector = ClaudeQuestionScreen.parse(screen, columns: columns), !selector.severalQuestions,
              !selector.multipleChoice, let question = selector.question, let number = selector.ownAnswerNumber else { return nil }
        return (question, number)
    }
}
