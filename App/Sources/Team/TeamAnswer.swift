import Foundation
import CmdsCore
import os

private let answerLog = Logger(subsystem: "tokyo.n-n.cmds", category: "team-answer")

/// `cmds team answer` (#838): a manager answers Claude Code's question in another pane. Only its AskUserQuestion
/// selector with one question and one choice (`ClaudeQuestionScreen.isSimpleChoice`), never a permission prompt or
/// anything the rules cannot place (`AskDetector`): those stay the user's. Every step reads the live screen again
/// first, and Return goes only when the screen shows what is about to be sent.
extension AppController {
    /// Settings › Agents › Orchestration › Let a managing agent answer agents’ questions (off by default).
    static let teamAnswerKey = "orchestration.teamAnswer"
    static var teamAnswerEnabled: Bool { AppSettings.shared.defaults.bool(forKey: teamAnswerKey) }

    /// Characters a typed answer may have.
    static let answerTextLimit = 500
    /// Reads while waiting for a key to show (every `answerCheckInterval`, about 3 s in all).
    static let answerCheckInterval: TimeInterval = 0.15
    static let answerChecks = 20

    /// `from`: the caller's pane, verified (`APIServer.callerPane`); `peer`: the calling process. `label`: the option's
    /// label as the board showed it (with `choice`).
    func teamAnswer(paneID: String, question: String, choice: Int?, label: String?, text: String?, from: String?,
                    peer: pid_t?) async throws -> JSONValue {
        guard Self.teamAnswerEnabled else {
            throw RPCError.invalidParams("answering other agents' questions is off (Settings › Agents › Orchestration); the user answers them")
        }
        // Only an agent in another cmds pane: the caller proves which pane it runs in.
        guard let from else { throw RPCError.invalidParams("team answer runs from an agent in a cmds pane (from)") }
        let pane = try resolvePane(paneID)
        guard AppController.isScheduleTarget(pane), pane.ssh == nil else {
            throw RPCError.invalidParams("answers go to local terminal panes only")
        }
        if from == pane.id || peer.map({ PaneProcessProbe.runs($0, inTerminalOf: pane) }) == true {
            throw RPCError.invalidParams("a pane does not answer its own question")
        }
        if let text { try Self.checkAnswerText(text) }
        let wanted = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { throw RPCError.invalidParams("question is required: its text as the board shows it") }

        let first = try answerableQuestion(pane, question: wanted)
        guard first.isSimpleChoice else {
            throw RPCError.invalidParams("only a question with one choice can be answered; answer this one at the pane")
        }
        let target: Int
        if let choice {
            guard first.options.contains(where: { $0.number == choice }), choice != first.ownAnswerNumber else {
                throw RPCError.invalidParams("no option \(choice) (options: \(first.options.filter { $0.number != first.ownAnswerNumber }.map { "\($0.number)" }.joined(separator: ", ")); own words: --text)")
            }
            guard let label, first.options.first(where: { $0.number == choice })?.label == label else {
                throw RPCError.invalidParams("option \(choice) is not labelled as given (label: as the board shows it)")
            }
            target = choice
        } else {
            guard let own = first.ownAnswerNumber else { throw RPCError.invalidParams("this question takes no answer of one's own") }
            target = own
        }
        guard let keys = first.cursorKeys(to: target), let terminal = pane.terminal else {
            throw RPCError.invalidParams("the question's cursor cannot be found")
        }
        let fixed = Self.fixedLabels(first, own: first.ownAnswerNumber)

        if !keys.isEmpty { terminal.typeText(keys) }
        // On "Type something else" Claude Code takes text at once ("enter to submit"), before any is typed.
        let own = target == first.ownAnswerNumber
        var now = try await waitForQuestion(pane, question: wanted, fixed: fixed, of: first, typing: own) { screen in
            screen.options.first(where: \.selected)?.number == target
        }
        var answer = now.options.first { $0.number == target }?.label ?? ""
        if let text {
            terminal.typeText(text)
            do {
                now = try await waitForQuestion(pane, question: wanted, fixed: fixed, of: first, typing: true) { screen in
                    screen.editingOwnAnswer && screen.options.first(where: \.selected).map {
                        $0.number == target && Self.sameWords($0.label, text)
                    } == true
                }
            } catch let error as RPCError {
                throw RPCError.invalidParams(error.message + " (the typed text may remain in \"Type something else\")")
            }
            answer = text
        }
        // The last look before Return: still the same question, the cursor on the answer, nobody else typing.
        let last = try answerableQuestion(pane, question: wanted, typing: text != nil)
        guard Self.fixedLabels(last, own: first.ownAnswerNumber) == fixed,
              let selected = last.options.first(where: \.selected), selected.number == target,
              text.map({ Self.sameWords(selected.label, $0) }) ?? true else {
            throw RPCError.invalidParams("\(pane.id)'s question changed; nothing was answered")
        }
        terminal.typeText("\r")
        answerLog.info("team answer to \(pane.id, privacy: .public) from \(from ?? "-", privacy: .public): option \(target)")
        return .object(["pane": .string(pane.id), "question": .string(now.question ?? now.heading),
                        "choice": .number(Double(target)), "answer": .string(answer)])
    }

    /// Claude Code in the foreground, asking `question` as a question (never a permission prompt), with nothing else
    /// typing into the pane. `typing`: the cursor is on the own answer, which takes text ("enter to submit").
    private func answerableQuestion(_ pane: Pane, question: String, typing: Bool = false) throws -> ClaudeQuestionScreen {
        guard let terminal = pane.terminal else { throw RPCError.invalidParams("the pane has no terminal") }
        let now = Date()
        let (foreground, group) = pane.inputForeground(terminal, now: now)
        guard foreground == .agent, group.flatMap(PaneProcessProbe.agentKind(of:)) == .claude else {
            throw RPCError.invalidParams("Claude Code is not in front in \(pane.id)")
        }
        if pane.isSwitchingAccount { throw RPCError.invalidParams("an account switch is moving \(pane.id)'s session") }
        if terminal.isComposing
            || terminal.lastKeyDownAt.map({ now.timeIntervalSince($0) < ScheduleRunTiming.personTypingQuiet }) == true {
            throw RPCError.invalidParams("someone is typing in \(pane.id)")
        }
        if scheduleRunner.active.contains(where: { $0.record.pane == pane.id }) || paneQueue.isTyping(in: pane) {
            throw RPCError.invalidParams("cmds is typing into \(pane.id)")
        }
        guard let text = terminal.liveScreenText() else { throw RPCError.invalidParams("\(pane.id)'s screen cannot be read") }
        guard AskDetector.kind(.claude, screen: text) == .question, let screen = ClaudeQuestionScreen.parse(text) else {
            throw RPCError.invalidParams("\(pane.id) does not show a question (a permission prompt is the user's to answer)")
        }
        // The question itself (its heading only when it has no text): headings are short and repeat.
        guard (screen.question ?? screen.heading) == question else {
            throw RPCError.invalidParams("\(pane.id) asks something else now")
        }
        guard !screen.severalQuestions, !screen.multipleChoice, screen.editingOwnAnswer == typing else {
            throw RPCError.invalidParams("\(pane.id)'s question changed; answer it at the pane")
        }
        return screen
    }

    /// Reads the screen until `done`; throws when the question changes or the time is up.
    private func waitForQuestion(_ pane: Pane, question: String, fixed: [String], of first: ClaudeQuestionScreen,
                                 typing: Bool = false, done: (ClaudeQuestionScreen) -> Bool) async throws -> ClaudeQuestionScreen {
        for _ in 0..<Self.answerChecks {
            try await Task.sleep(nanoseconds: UInt64(Self.answerCheckInterval * 1_000_000_000))
            let screen = try answerableQuestion(pane, question: question, typing: typing)
            guard Self.fixedLabels(screen, own: first.ownAnswerNumber) == fixed, screen.heading == first.heading else {
                throw RPCError.invalidParams("\(pane.id)'s question changed; nothing was answered")
            }
            if done(screen) { return screen }
        }
        throw RPCError.invalidParams("\(pane.id) did not take the keys in time; nothing was answered (the cursor may have moved)")
    }

    /// The options' labels but the own answer's (`own`: its number on the first look; it shows the text being typed,
    /// so it is no longer found by its label).
    private static func fixedLabels(_ screen: ClaudeQuestionScreen, own: Int?) -> [String] {
        screen.options.filter { $0.number != own }.map(\.label)
    }

    /// A typed answer: one line of text, no control characters.
    static func checkAnswerText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, text.count <= answerTextLimit else {
            throw RPCError.invalidParams("text must be 1 to \(answerTextLimit) characters")
        }
        let bad: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        guard !text.unicodeScalars.contains(where: { bad.contains($0.properties.generalCategory) }) else {
            throw RPCError.invalidParams("text must be one line without control characters")
        }
        // A trailing backslash makes Claude Code's input take Return as a new line.
        guard !text.trimmingCharacters(in: .whitespaces).hasSuffix("\\") else {
            throw RPCError.invalidParams("text must not end with a backslash")
        }
    }

    /// The label as the screen shows it (wrapped rows joined with a space) holds the same words as `text`.
    static func sameWords(_ label: String, _ text: String) -> Bool {
        func squeezed(_ s: String) -> String { s.filter { !$0.isWhitespace } }
        return squeezed(label) == squeezed(text)
    }
}
