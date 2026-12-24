import XCTest
@testable import CmdsCore

final class SyncChatTests: XCTestCase {
    func testMessagesRoundTrip() throws {
        let codec = SyncCodec()
        let request = ClientMessage.requestChat(.init(paneID: "p1", before: 40))
        XCTAssertEqual(try codec.decodeClientMessage(codec.encode(request)), request)
        let action = ClientMessage.chatAction(.init(id: "a", paneID: "p1", action: .pick, number: 2, label: "Yes",
                                                    question: "Proceed?"))
        XCTAssertEqual(try codec.decodeClientMessage(codec.encode(action)), action)
        let chat = ServerMessage.chat(.init(paneID: "p1", session: "claude|s|", total: 3, start: 1,
                                            items: [.init(kind: "reply", text: "Hi")], reset: true,
                                            composer: .init(agent: "claude", state: "question", working: false,
                                                            question: "Proceed?", options: [.init(number: 1, label: "Yes")])))
        XCTAssertEqual(try codec.decodeServerMessage(codec.encode(chat)), chat)
        let result = ServerMessage.chatActionResult(.init(id: "a", ok: false, reason: .unsent))
        XCTAssertEqual(try codec.decodeServerMessage(codec.encode(result)), result)
    }

    /// An own answer (#1282): the option's number reaches the phone; a Mac that does not know it leaves it out.
    func testOwnAnswerRoundTrip() throws {
        let codec = SyncCodec()
        let action = ClientMessage.chatAction(.init(id: "a", paneID: "p1", action: .answer, text: "teal", question: "Color?"))
        XCTAssertEqual(try codec.decodeClientMessage(codec.encode(action)), action)
        let composer = SyncChatComposer(agent: "claude", state: "question", working: false, question: "Color?",
                                        options: [.init(number: 1, label: "Red")], ownAnswer: 2)
        XCTAssertEqual(try JSONDecoder().decode(SyncChatComposer.self, from: JSONEncoder().encode(composer)), composer)
        let older = Data(#"{"agent":"claude","state":"question","working":false,"question":"Color?"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SyncChatComposer.self, from: older).ownAnswer)
    }

    /// What is typed for a question goes only when the question is certainly over, not in a passing state (#1282).
    func testWhenAQuestionIsOver() {
        func composer(_ state: String, _ question: String? = nil) -> SyncChatComposer { .init(agent: "claude", state: state, working: false, question: question) }
        XCTAssertTrue(composer("ready").isPast(question: "Color?"))
        XCTAssertTrue(composer("question", "Size?").isPast(question: "Color?"))
        XCTAssertFalse(composer("question", "Color?").isPast(question: "Color?"))
        for state in ["notAtPrompt", "typed", "otherMode", "notRunning", "working", "somethingNew"] {
            XCTAssertFalse(composer(state).isPast(question: "Color?"), state)
        }
    }

    /// Errors name the refused request (#1001); an error without the field (older Macs) still reads.
    func testErrorNamesItsRequest() throws {
        let codec = SyncCodec()
        let named = ServerMessage.error(.init(code: .badRequest, message: "follow the pane's chat first",
                                              request: "requestChat"))
        XCTAssertEqual(try codec.decodeServerMessage(codec.encode(named)), named)
        let older = ServerMessage.error(.init(code: .notFound, message: "pane not found: p1"))
        let data = try codec.encode(older)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("request"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("paneID"))
        XCTAssertEqual(try codec.decodeServerMessage(data), older)
        let closed = ServerMessage.error(.init(code: .notFound, message: "pane not found: p1", request: "requestFile",
                                               paneID: "p1"))
        XCTAssertEqual(try codec.decodeServerMessage(codec.encode(closed)), closed)
    }

    func testUnknownRefusalReadsAsOther() {
        var result = ServerMessage.ChatActionResult(id: "a", ok: false)
        result.reason = "somethingNew"
        XCTAssertEqual(result.refusal, .other)
    }

    func testItems() {
        XCTAssertEqual(SyncChat.item(.prompt(text: "Do it", images: 2), time: nil),
                       SyncChatItem(kind: "prompt", text: "Do it", images: 2))
        let call = ChatTranscript.ToolCall(id: "t", name: "Bash", summary: "ls",
                                           result: String(repeating: "x", count: SyncChat.resultLimit + 10) + "\nerror: the end", failed: true)
        let item = SyncChat.item(.tool(call), time: nil)
        XCTAssertEqual(item.name, "Bash")
        // Start and end kept for the phone too (#1028), with how much is left out.
        XCTAssertLessThanOrEqual(item.result?.count ?? 0, SyncChat.resultLimit)
        XCTAssertTrue(item.result?.hasSuffix("\nerror: the end") == true)
        XCTAssertGreaterThan(OutputCut.omitted(in: item.result ?? ""), 0)
        let output = (1...2000).map(String.init).joined(separator: "\n")
        let command = SyncChat.item(.command(name: "! seq 2000", output: output), time: nil)
        XCTAssertTrue(command.text?.hasPrefix("1\n2\n") == true)
        XCTAssertTrue(command.text?.hasSuffix("\n2000") == true)
        XCTAssertLessThanOrEqual(command.text?.count ?? 0, SyncChat.resultLimit)
        XCTAssertEqual(item.failed, true)
        XCTAssertEqual(SyncChat.item(.images([Data(), Data()]), time: nil).images, 2)
    }

    func testPageIsAtMostPageSize() {
        let items = (0..<450).map { SyncChatItem(kind: "reply", text: "\($0)") }
        XCTAssertEqual(SyncChat.page(items, end: 450), 250)
        XCTAssertEqual(SyncChat.page(items, end: 250), 50)
        XCTAssertEqual(SyncChat.page(items, end: 50), 0)
        XCTAssertEqual(SyncChat.page([], end: 0), 0)
    }

    func testPageStopsAtItsByteBudget() {
        let big = String(repeating: "y", count: SyncChat.textLimit)
        let items = (0..<100).map { _ in SyncChatItem(kind: "reply", text: big) }
        let start = SyncChat.page(items, end: 100)
        XCTAssertGreaterThan(start, 80)
        XCTAssertLessThan(start, 100)
        // One item larger than the budget still makes a page.
        let huge = [SyncChatItem(kind: "reply", text: String(repeating: "z", count: SyncChat.pageBytes + 1))]
        XCTAssertEqual(SyncChat.page(huge, end: 1), 0)
    }

    func testFirstChange() {
        let a = SyncChatItem(kind: "reply", text: "a"), b = SyncChatItem(kind: "tool", name: "Bash")
        var done = b
        done.result = "ok"
        XCTAssertNil(SyncChat.firstChange([a, b], [a, b]))
        XCTAssertEqual(SyncChat.firstChange([a, b], [a, done]), 1)
        XCTAssertEqual(SyncChat.firstChange([a], [a, b]), 1)
        XCTAssertEqual(SyncChat.firstChange([a, b], [a]), 1)
    }
}
