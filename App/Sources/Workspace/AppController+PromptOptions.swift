import Foundation
import CmdsCore

/// Picking an option of the menu an agent shows (#962): the menu bar's reply panel, the chat view and the assistant.
extension AppController {
    /// How often, and how many times, the screen is read again after the cursor keys before Return (about 1 s in all).
    static let pickCheckInterval: TimeInterval = 0.15
    static let pickChecks = 7

    /// Picks option `number` on the pane's live screen. A permission prompt or Codex's approval takes the digit. Claude
    /// Code's question selector takes a digit as text for "Type something else", so there the cursor is moved to the
    /// option and Return pressed once the same question shows with the cursor on it.
    /// `label` / `question`: what the person saw; nothing is sent unless the screen still shows them.
    /// What a pick did (#1021): `.pressing` once the digit is typed or the cursor moves toward the option (Return
    /// follows when it gets there); `.changed` when the screen no longer shows the option; `.cannotDrive` for a
    /// selector cmds does not recognise in full (nothing typed: a digit would be text there).
    enum PickOutcome { case pressing, changed, cannotDrive }

    @discardableResult
    func pickPromptOption(paneID: String, number: Int, label: String?, question: String?) -> PickOutcome {
        guard let pane = pane(id: paneID), let terminal = pane.terminal, let screen = terminal.liveScreenText() else {
            return .changed
        }
        // Claude Code's selector or, with agy in front, agy's (#1018): picked with ↑/↓ and Return; a digit would be
        // text or nothing.
        let antigravity = Self.runsAntigravity(pane, terminal)
        // Read at the terminal's width, as the chat read the question the person answers (a wrapped one is joined).
        let columns = terminal.gridSize?.cols
        guard let selector = Self.selector(screen, antigravity: antigravity, columns: columns) else {
            // A selector the rules do not recognise in full: a digit would become text there.
            if ClaudeQuestionScreen.hasSelectorHint(screen) { return .cannotDrive }
            if let menu = AgentPromptOptions.parse(screen, columns: columns),
               !Self.shows(menu.options, menu.question, number, label, question) {
                return .changed
            }
            terminal.typeText("\(number)")
            personTyped("\(number)", in: pane)
            return .pressing
        }
        guard Self.shows(selector.options, selector.question, number, label, question),
              let keys = selector.cursorKeys(to: number) else { return .changed }
        if !keys.isEmpty { terminal.typeText(keys) }
        confirmPick(paneID: paneID, selector: selector, antigravity: antigravity, number: number, checksLeft: Self.pickChecks)
        return .pressing
    }

    private static func selector(_ screen: String, antigravity: Bool, columns: Int?) -> ClaudeQuestionScreen? {
        ClaudeQuestionScreen.parse(screen, columns: columns)
            ?? (antigravity ? ClaudeQuestionScreen.parseAntigravity(screen, columns: columns) : nil)
    }

    /// The interactive Antigravity CLI is in front in the pane (a shell showing the same text is not agy's selector).
    private static func runsAntigravity(_ pane: Pane, _ terminal: TerminalSurface) -> Bool {
        let (foreground, group) = pane.inputForeground(terminal, now: Date())
        guard foreground == .agent, let group else { return false }
        return PaneProcessProbe.isInteractiveAntigravity(group)
    }

    /// Option `number` reads `label` and the question `question` (each when given).
    private static func shows(_ options: [AgentPromptOptions.Option], _ shown: String?, _ number: Int,
                              _ label: String?, _ question: String?) -> Bool {
        guard let option = options.first(where: { $0.number == number }) else { return false }
        if let label, option.label != label { return false }
        if let question, shown != question { return false }
        return true
    }

    /// Return once the cursor is on the option of the same selector; nothing when anything else changed, or after
    /// `pickChecks` reads without the cursor getting there.
    private func confirmPick(paneID: String, selector: ClaudeQuestionScreen, antigravity: Bool, number: Int,
                             checksLeft: Int) {
        guard checksLeft > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pickCheckInterval) { [weak self] in
            guard let self, let pane = self.pane(id: paneID), let terminal = pane.terminal,
                  let screen = terminal.liveScreenText(),
                  let now = Self.selector(screen, antigravity: antigravity, columns: terminal.gridSize?.cols),
                  now.heading == selector.heading, now.question == selector.question,
                  now.options.map(\.label) == selector.options.map(\.label) else { return }
            if now.options.first(where: \.selected)?.number == number {
                terminal.typeText("\r")
                self.personTyped("\r", in: pane)
            } else {
                self.confirmPick(paneID: paneID, selector: selector, antigravity: antigravity, number: number,
                                 checksLeft: checksLeft - 1)
            }
        }
    }
}

extension TerminalSurface {
    /// The live screen (its bottom rows) even while the view is scrolled back over old output; nil when it cannot be
    /// read. Decisions about what an agent shows now are made on this, never on old rows in view (#962).
    func liveScreenText() -> String? {
        guard let bar = scrollbar(), bar.offset + bar.rows < bar.total else { return visibleText() }
        return screenRows(max(0, bar.total - bar.rows)..<bar.total)?.joined(separator: "\n")
    }
}
