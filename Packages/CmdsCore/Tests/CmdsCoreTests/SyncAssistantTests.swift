import XCTest
@testable import CmdsCore

final class SyncAssistantTests: XCTestCase {
    let codec = SyncCodec()

    func testAskRoundTrip() throws {
        let message = ClientMessage.assistantAsk(.init(id: "a1", text: "状況は？", spoken: true))
        let data = try codec.encode(message)
        XCTAssertEqual(codec.peekType(data), "assistantAsk")
        XCTAssertEqual(try codec.decodeClientMessage(data), message)
        XCTAssertEqual(String(decoding: try codec.encode(.assistantAsk(.init(id: "a1", text: "status", spoken: false))), as: UTF8.self),
                       #"{"id":"a1","spoken":false,"text":"status","type":"assistantAsk"}"#)
    }

    func testUpdateRoundTrip() throws {
        for update in [ServerMessage.AssistantUpdate(id: "a1", phase: .thinking),
                       .init(id: "a1", phase: .answer, text: "3 workspaces are working."),
                       .init(id: "a1", phase: .onMac, text: "Send “yes” to api?"),
                       .init(id: "a1", phase: .refused, reason: .off)] {
            let data = try codec.encode(.assistantUpdate(update))
            XCTAssertEqual(codec.peekType(data), "assistantUpdate")
            XCTAssertEqual(try codec.decodeServerMessage(data), .assistantUpdate(update))
        }
        XCTAssertFalse(ServerMessage.AssistantUpdate(id: "a", phase: .thinking).isFinal)
        XCTAssertTrue(ServerMessage.AssistantUpdate(id: "a", phase: .answer).isFinal)
        XCTAssertEqual(ServerMessage.AssistantUpdate(id: "a", phase: .refused, reason: .notAllowed).refusal, .notAllowed)
    }

    /// A newer Mac's phase or reason reaches an older phone, which ends the request instead of failing to decode.
    func testNewerPhaseAndReasonDecode() throws {
        let data = Data(#"{"type":"assistantUpdate","id":"a1","phase":"nap","reason":"sleepy"}"#.utf8)
        guard case .assistantUpdate(let update) = try codec.decodeServerMessage(data) else { return XCTFail() }
        XCTAssertNil(update.state)
        XCTAssertNil(update.refusal)
        XCTAssertTrue(update.isFinal)
    }

    func testCardRoundTripAndAnswer() throws {
        let action = AssistantAction(kind: .reply, workspaceID: "w1", workspaceTitle: "api", paneID: "p1", paneTitle: "claude",
                                     text: "git push", reasons: [.publish],
                                     also: [AssistantAction(kind: .startAgent(.claude, directory: "/tmp/web", task: nil), workspaceID: nil,
                                                            workspaceTitle: "web", paneID: nil, paneTitle: nil, text: "claude",
                                                            reasons: [])])
        let card = SyncAssistantCard(action)
        XCTAssertEqual(card.items.map(\.kind), ["reply", "start"])
        XCTAssertEqual(card.items.first?.pane, "claude")
        XCTAssertEqual(card.items.last?.pane, nil)
        XCTAssertEqual(card.reasons, ["publish"])
        let update = ServerMessage.AssistantUpdate(id: "a1", phase: .card, text: "Push in api?", card: card)
        XCTAssertFalse(update.isFinal, "the request goes on after its card")
        let data = try codec.encode(.assistantUpdate(update))
        XCTAssertEqual(try codec.decodeServerMessage(data), .assistantUpdate(update))
        // Pane and folder ids, paths and tasks are not sent: only what the HUD's card shows.
        let json = String(decoding: data, as: UTF8.self)
        for hidden in ["w1", "p1", "/tmp/web"] { XCTAssertFalse(json.contains(hidden), hidden) }

        let answer = ClientMessage.assistantCard(.init(id: "a1", confirm: true))
        let answerData = try codec.encode(answer)
        XCTAssertEqual(codec.peekType(answerData), "assistantCard")
        XCTAssertEqual(try codec.decodeClientMessage(answerData), answer)
        XCTAssertFalse(String(decoding: answerData, as: UTF8.self).contains("spoken"), "a tap sends no spoken field")
    }

    func testSpokenAnswerToCard() throws {
        let said = ClientMessage.assistantCard(.init(id: "a1", confirm: true, spoken: true))
        XCTAssertEqual(try codec.decodeClientMessage(try codec.encode(said)), said)
        // An older phone's answer (no spoken field) is a tap.
        let old = Data(#"{"type":"assistantCard","id":"a1","confirm":false}"#.utf8)
        XCTAssertEqual(try codec.decodeClientMessage(old), .assistantCard(.init(id: "a1", confirm: false)))

        XCTAssertTrue(SyncAssistantCard(items: [], reasons: []).allowsSpokenYes)
        XCTAssertFalse(SyncAssistantCard(items: [], reasons: ["destructive"]).allowsSpokenYes)
        for yes in ["はい", "yes", "OK", "お願いします", "Yes please"] { XCTAssertEqual(SyncAssistantCard.spokenAnswer(yes), true, yes) }
        for no in ["いいえ", "キャンセル", "no", "cancel", "やめて"] { XCTAssertEqual(SyncAssistantCard.spokenAnswer(no), false, no) }
        for other in ["", "what is api doing", "api の状況は"] { XCTAssertNil(SyncAssistantCard.spokenAnswer(other), other) }
    }

    func testTextIsTrimmedAndLimited() {
        XCTAssertEqual(SyncAssistant.text(of: .init(id: "a", text: "  status \n", spoken: false)), "status")
        XCTAssertNil(SyncAssistant.text(of: .init(id: "a", text: " \n ", spoken: false)))
        XCTAssertNil(SyncAssistant.text(of: .init(id: "a", text: String(repeating: "x", count: SyncAssistant.maxLength + 1), spoken: false)))
        XCTAssertNotNil(SyncAssistant.text(of: .init(id: "a", text: String(repeating: "x", count: SyncAssistant.maxLength), spoken: false)))
    }
}
