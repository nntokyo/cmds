import XCTest
@testable import CmdsCore

final class AttentionKindTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func call(_ pane: String, _ kind: AttentionKind, _ at: TimeInterval) -> AttentionTour.Call { .init(pane: pane, kind: kind, since: start + at) }

    func testNotificationsThatAreNoQuestions() {
        for type in [nil, "permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "quota_auto_resume_stale"] { XCTAssertTrue(ClaudeHook.asks(type: type), type ?? "-") }
        for type in ["auth_success", "elicitation_complete", "agent_completed", "agent_needs_input", "something_new"] {
            XCTAssertFalse(ClaudeHook.asks(type: type), type)
            XCTAssertEqual(ClaudeHook.waits(type: type), type == "agent_needs_input", type)
        }
        XCTAssertTrue(ClaudeHook.waits(type: nil) && ClaudeHook.waits(type: "permission_prompt"))
    }

    func testTextThatAnswersAQuestion() {
        for text in ["\u{1B}", "\r", "1", "y", "no", "\u{1B}[A\r", "\u{1B}[200~yes\u{1B}[201~", "\u{3}"] { XCTAssertTrue(AttentionKind.answers(text: text), text.debugDescription) }
        for text in ["\u{1B}[A", "\u{1B}OB", "\u{1B}[Z", "\t", "\u{1B}[B\u{1B}[B", "\u{1B}[5~", "\u{1B}[1;2C", ""] { XCTAssertFalse(AttentionKind.answers(text: text), text.debugDescription) }
    }

    func testQuestionsComeFirstAndPressesGoRound() {
        var calls = [call("done1", .finished, 1), call("bell", .notice, 0), call("ask2", .question, 9), call("fail", .failure, 3), call("ask1", .question, 5), call("done2", .finished, 2)]
        XCTAssertEqual(AttentionTour.order(calls).map(\.pane), ["ask1", "ask2", "fail", "done1", "done2", "bell"])
        var tour = AttentionTour(), focused: String? = "elsewhere", went: [String] = []
        for _ in 0..<8 {
            guard let next = tour.next(calls, focused: focused) else { return XCTFail("no pane") }
            went.append(next); focused = next
            // Looking clears all but a question.
            calls.removeAll { $0.pane == next && $0.kind.endsWhenSeen }
        }
        XCTAssertEqual(went, ["ask1", "ask2", "fail", "done1", "done2", "bell", "ask1", "ask2"])
        // A new question is next, before the round goes on.
        calls.append(call("ask3", .question, 20))
        XCTAssertEqual(tour.next(calls, focused: focused), "ask3")
        XCTAssertNil(tour.next([], focused: focused))
    }

    func testThePaneThePersonIsAtIsNotGoneTo() {
        var tour = AttentionTour()
        XCTAssertEqual(tour.next([call("a", .question, 1), call("b", .question, 2)], focused: "a"), "b")
        XCTAssertEqual(tour.next([call("a", .question, 1), call("b", .question, 2)], focused: "b"), "a")
        // The only one: its keyboard focus may be elsewhere.
        XCTAssertEqual(tour.next([call("a", .question, 1)], focused: "a"), "a")
    }

    func testABellDoesNotHideAQuestion() {
        for kind in AttentionKind.allCases {
            XCTAssertEqual(AttentionKind.replaces(.question, with: kind), kind == .question)
            XCTAssertTrue(AttentionKind.replaces(.finished, with: kind))
            XCTAssertTrue(AttentionKind.replaces(nil, with: kind))
            XCTAssertEqual(kind.endsWhenSeen, kind != .question)
        }
        XCTAssertFalse(AttentionKind.answers(keyCode: 125), "down")
        for code: UInt16 in [36, 53, 18, 16, 49] { XCTAssertTrue(AttentionKind.answers(keyCode: code)) }
    }

    /// Every way in which a question ends, and what does not end it.
    func testAQuestionEndsWhenTheAgentGoesOnStopsOrEnds() {
        var asked = AgentSignals()
        asked.hasUsage = true
        asked.hook = .needsInput; asked.hookAt = start
        asked.titleGlyph = .idle; asked.titleChangedAt = start + 1  // the title follows the question
        asked.titleAnimatedAt = start + 1
        asked.reportChangedAt = start + 2
        XCTAssertFalse(asked.questionIsOver(since: start, at: start + 3600))
        func after(_ change: (inout AgentSignals) -> Void) -> Bool {
            var signals = asked; change(&signals); return signals.questionIsOver(since: start, at: start + 60)
        }
        XCTAssertTrue(after { $0.hook = .busy; $0.hookAt = start + 30 }, "answered")
        XCTAssertTrue(after { $0.hook = .finished; $0.hookAt = start + 30 }, "stopped")
        XCTAssertTrue(after { $0.titleGlyph = .busy; $0.titleChangedAt = start + 30; $0.titleAnimatedAt = start + 30 }, "works again, without hooks")
        XCTAssertTrue(after { $0.reportChangedAt = start + 30 }, "called the model")
        XCTAssertTrue(after { $0.titleChangedAt = start + 30 }, "refused with Esc")
        XCTAssertTrue(after { $0.endedAt = start + 30 }, "ended")
        XCTAssertFalse(AgentSignals().questionIsOver(since: start, at: start + 60), "an agent that reported nothing yet asks whether to trust the folder")
        XCTAssertFalse(after { $0.hookAt = start + 30 }, "asked again")
    }

    func testOlderAndLaterVersionsReadEachOther() throws {
        struct Old: Codable { var id: String; var attention: Bool }
        var pane = PaneInfo(id: "p1", kind: .terminal, title: "t", focused: false, attention: true)
        pane.attentionKind = .question
        let data = try JSONEncoder().encode(pane)
        XCTAssertTrue(try JSONDecoder().decode(Old.self, from: data).attention)
        XCTAssertEqual(try JSONDecoder().decode(PaneInfo.self, from: data).attentionKind, .question)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["attentionKind"] = "something of later"
        XCTAssertEqual(try JSONDecoder().decode(PaneInfo.self, from: JSONSerialization.data(withJSONObject: object)).attentionKind, .notice)
        object["attentionKind"] = nil
        XCTAssertNil(try JSONDecoder().decode(PaneInfo.self, from: JSONSerialization.data(withJSONObject: object)).attentionKind)
    }
}
