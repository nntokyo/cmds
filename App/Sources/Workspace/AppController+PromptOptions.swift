import Foundation
import CmdsCore

/// Picking an option of the menu an agent shows (#962): the menu bar's reply panel, the chat view and the assistant.
extension AppController {
    /// How long after the cursor keys the screen is read again before Return.
    static let pickReturnDelay: TimeInterval = 0.25

    /// Picks option `number` on the pane's screen. A permission prompt or Codex's approval takes the digit. Claude Code's
    /// question selector takes a digit as text for "Type something else", so there the cursor is moved to the option
    /// and Return pressed, only if the same question still shows with the cursor on it.
    func pickPromptOption(paneID: String, number: Int) {
        guard let terminal = pane(id: paneID)?.terminal else { return }
        guard let question = ClaudeQuestionScreen.parse(terminal.visibleText()) else {
            terminal.typeText("\(number)")
            return
        }
        guard let keys = question.cursorKeys(to: number) else { return }
        if !keys.isEmpty { terminal.typeText(keys) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pickReturnDelay) { [weak self] in
            guard let terminal = self?.pane(id: paneID)?.terminal,
                  let now = ClaudeQuestionScreen.parse(terminal.visibleText()),
                  now.heading == question.heading, now.question == question.question,
                  now.options.map(\.label) == question.options.map(\.label),
                  now.options.first(where: \.selected)?.number == number else { return }
            terminal.typeText("\r")
        }
    }
}
