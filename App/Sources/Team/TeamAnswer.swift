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

    /// Reads while waiting for a key to show (every `answerCheckInterval`, about 3 s in all).
    static let answerCheckInterval: TimeInterval = 0.15
    static let answerChecks = 20

    /// macOS did not tell in time what runs in the pane: nothing is known, so nothing is typed.
    private static func lateLook(_ pane: Pane) -> RPCError {
        .invalidParams("macOS did not tell in time what runs in \(pane.id); nothing was answered")
    }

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
        if text != nil, !Self.answering.insert(pane.id).inserted { throw RPCError.invalidParams("cmds is typing into \(pane.id)") }
        defer { if text != nil { Self.answering.remove(pane.id) } }
        var typed = false
        let (now, answer) = try await typeAnswer(pane, terminal, question: wanted, first: first, target: target, keys: keys,
                                                 text: text, typed: &typed)
        answerLog.info("team answer to \(pane.id, privacy: .public) from \(from, privacy: .public): option \(target)")
        return .object(["pane": .string(pane.id), "question": .string(now.question ?? now.heading),
                        "choice": .number(Double(target)), "answer": .string(answer)])
    }

    /// Panes an answer in one's own words is being typed into: one at a time.
    private static var answering: Set<String> = []

    /// The person's own answer from the phone's chat (#1282) to the question `question`, typed into Claude Code's "Type
    /// something else"; nil once it was sent, else why not. Not an agent's: Settings' switch for those does not apply.
    func chatAnswer(_ pane: Pane, question: String, text: String) async -> SyncChatRefusal? {
        guard OwnAnswer.problem(text) == nil else { return .invalid }
        guard let terminal = pane.terminal, let screen = terminal.liveScreenText() else { return .noChat }
        let columns = terminal.gridSize?.cols
        guard let shown = OwnAnswer.question(onScreen: screen, columns: columns), shown.question == question else { return .questionChanged }
        // What the phone did a moment ago (the message or answer before this question) is the same person, not somebody
        // typing at the Mac.
        let acted = pane.phoneChatActedAt
        // A pick of an option may still press Return for about a second (`confirmPick`).
        if let picked = pane.phonePickedAt, Date().timeIntervalSince(picked) < Self.pickCheckInterval * Double(Self.pickChecks + 2) { return .notNow }
        guard let first = try? answerableQuestion(pane, question: question, typing: nil, columns: columns, person: acted),
              let keys = first.cursorKeys(to: shown.number), Self.answering.insert(pane.id).inserted else { return .notNow }
        defer { Self.answering.remove(pane.id) }
        pane.notePhoneChatAction()
        var typed = false
        do {
            _ = try await typeAnswer(pane, terminal, question: question, first: first, target: shown.number, keys: keys,
                                     text: text, typed: &typed, columns: columns, person: pane.phoneChatActedAt)
            return nil
        } catch {
            answerLog.info("own answer to \(pane.id, privacy: .public) not sent, typed: \(typed)")
            if typed { return .unsent }
            let still = terminal.liveScreenText().flatMap { OwnAnswer.question(onScreen: $0, columns: columns) }?.question == question
            return still ? .notNow : .questionChanged
        }
    }

    /// An error after the text was typed: it says where the text is.
    private static func unsent(_ error: RPCError) -> RPCError {
        .invalidParams(error.message + " (the typed text may remain in \"Type something else\")")
    }

    /// Moves the cursor to option `target`, types `text` there, and presses Return only when the screen shows it.
    /// `typed`: the text went to the terminal (it may still be there after an error). `person`: when the person this is for
    /// acted: not somebody else typing.
    private func typeAnswer(_ pane: Pane, _ terminal: TerminalSurface, question wanted: String, first: ClaudeQuestionScreen,
                            target: Int, keys: String, text: String?, typed: inout Bool, columns: Int? = nil,
                            person: Date? = nil) async throws -> (now: ClaudeQuestionScreen, answer: String) {
        let fixed = Self.fixedLabels(first, own: first.ownAnswerNumber)
        var late = ScheduleRunTiming.LateBudget()
        if !keys.isEmpty { terminal.typeText(keys) }
        // On "Type something else" Claude Code takes text at once ("enter to submit"), before any is typed.
        let own = target == first.ownAnswerNumber
        // Either hint until the cursor is there: the agent may draw the move later than the first look.
        var now = try await waitForQuestion(pane, question: wanted, fixed: fixed, of: first, typing: nil, columns: columns,
                                            person: person, late: &late) { screen in
            screen.options.first(where: \.selected)?.number == target && screen.editingOwnAnswer == own
        }
        var answer = now.options.first { $0.number == target }?.label ?? ""
        if let text {
            typed = true
            terminal.typeText(text)
            do {
                now = try await waitForQuestion(pane, question: wanted, fixed: fixed, of: first, typing: true, columns: columns,
                                                person: person, late: &late) { screen in
                    screen.editingOwnAnswer && screen.options.first(where: \.selected).map {
                        $0.number == target && Self.sameWords($0.label, text)
                    } == true
                }
            } catch let error as RPCError {
                throw Self.unsent(error)
            }
            answer = text
        }
        // The last look before Return: still the same question, the cursor on the answer, nobody else typing.
        do {
            let last = try await answerableQuestionWaiting(pane, question: wanted, typing: text != nil, columns: columns, person: person,
                                                           late: &late)
            guard Self.fixedLabels(last, own: first.ownAnswerNumber) == fixed,
                  let selected = last.options.first(where: \.selected), selected.number == target,
                  text.map({ Self.sameWords(selected.label, $0) }) ?? true else {
                throw RPCError.invalidParams("\(pane.id)'s question changed; nothing was answered")
            }
        } catch let error as RPCError {
            throw text == nil ? error : Self.unsent(error)
        }
        terminal.typeText("\r")
        return (now, answer)
    }

    /// Claude Code in the foreground, asking `question` as a question (never a permission prompt), with nothing else
    /// typing into the pane. `typing`: the cursor is on the own answer, which takes text ("enter to submit"); nil: either.
    /// `columns`: the terminal's width when `question` was read with it. `person`: see `typeAnswer`.
    /// Throws when it is late.
    private func answerableQuestion(_ pane: Pane, question: String, typing: Bool? = false, columns: Int? = nil,
                                    person: Date? = nil) throws -> ClaudeQuestionScreen {
        guard let screen = try answerableQuestionInTime(pane, question: question, typing: typing, columns: columns, person: person) else {
            throw Self.lateLook(pane)
        }
        return screen
    }

    /// `answerableQuestion` while an answer is on its way in: a late look is taken again while the budget lasts. Between the
    /// look it returns and what the caller types next nothing else runs.
    private func answerableQuestionWaiting(_ pane: Pane, question: String, typing: Bool?, columns: Int?, person: Date?,
                                           late: inout ScheduleRunTiming.LateBudget) async throws -> ClaudeQuestionScreen {
        while true {
            if let screen = try answerableQuestionInTime(pane, question: question, typing: typing, columns: columns, person: person) {
                return screen
            }
            guard late.spend() else { throw Self.lateLook(pane) }
            try await Task.sleep(nanoseconds: UInt64(PaneLooks.interval * 1_000_000_000))
        }
    }

    /// `answerableQuestion`; nil: late.
    private func answerableQuestionInTime(_ pane: Pane, question: String, typing: Bool?, columns: Int?,
                                          person: Date?) throws -> ClaudeQuestionScreen? {
        guard let terminal = pane.terminal else { throw RPCError.invalidParams("the pane has no terminal") }
        let now = Date()
        let front = pane.inputForegroundInTime(terminal, now: now)
        if front.late { return nil }
        guard front.foreground == .agent, front.agent == .claude else {
            throw RPCError.invalidParams("Claude Code is not in front in \(pane.id)")
        }
        if pane.isSwitchingAccount { throw RPCError.invalidParams("an account switch is moving \(pane.id)'s session") }
        if terminal.isComposing
            || terminal.lastKeyDownAt.map({ $0 != person && now.timeIntervalSince($0) < ScheduleRunTiming.personTypingQuiet }) == true {
            throw RPCError.invalidParams("someone is typing in \(pane.id)")
        }
        if scheduleRunner.active.contains(where: { $0.record.pane == pane.id }) || paneQueue.isTyping(in: pane) {
            throw RPCError.invalidParams("cmds is typing into \(pane.id)")
        }
        guard let text = terminal.liveScreenText() else { throw RPCError.invalidParams("\(pane.id)'s screen cannot be read") }
        guard AskDetector.kind(.claude, screen: text) == .question, let screen = ClaudeQuestionScreen.parse(text, columns: columns) else {
            throw RPCError.invalidParams("\(pane.id) does not show a question (a permission prompt is the user's to answer)")
        }
        // The question itself (its heading only when it has no text): headings are short and repeat.
        guard (screen.question ?? screen.heading) == question else {
            throw RPCError.invalidParams("\(pane.id) asks something else now")
        }
        guard !screen.severalQuestions, !screen.multipleChoice, typing == nil || screen.editingOwnAnswer == typing else {
            throw RPCError.invalidParams("\(pane.id)'s question changed; answer it at the pane")
        }
        return screen
    }

    /// Reads the screen until `done`; throws when the question changes or the time is up.
    private func waitForQuestion(_ pane: Pane, question: String, fixed: [String], of first: ClaudeQuestionScreen,
                                 typing: Bool?, columns: Int? = nil, person: Date? = nil, late: inout ScheduleRunTiming.LateBudget,
                                 done: (ClaudeQuestionScreen) -> Bool) async throws -> ClaudeQuestionScreen {
        for _ in 0..<Self.answerChecks {
            try await Task.sleep(nanoseconds: UInt64(Self.answerCheckInterval * 1_000_000_000))
            let screen = try await answerableQuestionWaiting(pane, question: question, typing: typing, columns: columns, person: person,
                                                             late: &late)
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
        switch OwnAnswer.problem(text) {
        case nil: return
        case .empty, .tooLong: throw RPCError.invalidParams("text must be 1 to \(OwnAnswer.limit) characters")
        case .control: throw RPCError.invalidParams("text must be one line without control characters")
        case .backslash: throw RPCError.invalidParams("text must not end with a backslash")
        case .misread: throw RPCError.invalidParams("text reads like a permission prompt or a check box; the user answers this one at the pane")
        }
    }

    /// The label as the screen shows it (wrapped rows joined with a space) holds the same words as `text`.
    static func sameWords(_ label: String, _ text: String) -> Bool {
        func squeezed(_ s: String) -> String { s.filter { !$0.isWhitespace } }
        return squeezed(label) == squeezed(text)
    }
}
