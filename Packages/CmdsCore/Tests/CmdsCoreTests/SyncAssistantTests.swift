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
        let data = Data(#"{"type":"assistantUpdate","id":"a1","phase":"card","reason":"sleepy"}"#.utf8)
        guard case .assistantUpdate(let update) = try codec.decodeServerMessage(data) else { return XCTFail() }
        XCTAssertNil(update.state)
        XCTAssertNil(update.refusal)
        XCTAssertTrue(update.isFinal)
    }

    func testTextIsTrimmedAndLimited() {
        XCTAssertEqual(SyncAssistant.text(of: .init(id: "a", text: "  status \n", spoken: false)), "status")
        XCTAssertNil(SyncAssistant.text(of: .init(id: "a", text: " \n ", spoken: false)))
        XCTAssertNil(SyncAssistant.text(of: .init(id: "a", text: String(repeating: "x", count: SyncAssistant.maxLength + 1), spoken: false)))
        XCTAssertNotNil(SyncAssistant.text(of: .init(id: "a", text: String(repeating: "x", count: SyncAssistant.maxLength), spoken: false)))
    }
}
