import Foundation
import XCTest
@testable import CmdsCore

/// A phone answering the Antigravity CLI's question (#1018) end to end, by hand: needs a real agy showing a question
/// with at least two options in a pane of an isolated instance with sync test pairing (docs/internals/testing.md,
/// "Sync against an isolated instance"). Set `CMDS_AGY_QUESTION_E2E_PAIRING` to its `sync-test-pairing.txt` and
/// `CMDS_AGY_QUESTION_E2E_PANE` to the pane. The phone follows the pane's chat, waits for the question in its
/// composer, picks option 2 as a tap would and checks that agy's selector is gone.
final class SyncAgyQuestionE2ETests: XCTestCase {
    func testPhonePicksAgysOption() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_AGY_QUESTION_E2E_PAIRING")
        guard let paneID = ProcessInfo.processInfo.environment["CMDS_AGY_QUESTION_E2E_PANE"] else {
            throw XCTSkip("set CMDS_AGY_QUESTION_E2E_PANE to the agy pane showing a question")
        }
        let phone = try SyncE2EPhone(instance, hello: .init(deviceName: "agy question test", deviceID: "agy-question-test",
                                                            features: [SyncFeature.chat],
                                                            pairingCode: instance.payload.code))
        try phone.send(.requestChat(.init(paneID: paneID, follow: true)))
        var composer: SyncChatComposer?
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, composer?.state != "question" {
            guard let message = try? phone.next(timeout: max(0.1, deadline.timeIntervalSinceNow)) else { break }
            if case .chat(let chat) = message, let shown = chat.composer { composer = shown }
        }
        let question = try XCTUnwrap(composer, "no composer for the pane")
        XCTAssertEqual(question.state, "question")
        XCTAssertEqual(question.agent, AgentKind.antigravity.rawValue)
        let option = try XCTUnwrap(question.options?.first { $0.number == 2 })

        try phone.send(.chatAction(.init(id: "pick-1", paneID: paneID, action: .pick, number: option.number,
                                         label: option.label, question: question.question)))
        var result: ServerMessage.ChatActionResult?
        let answerBy = Date().addingTimeInterval(10)
        while Date() < answerBy, result == nil {
            guard let message = try? phone.next(timeout: max(0.1, answerBy.timeIntervalSinceNow)) else { break }
            if case .chatActionResult(let answer) = message { result = answer }
        }
        XCTAssertEqual(result?.ok, true, "refused: \(String(describing: result?.reason))")

        // agy took the answer: its selector leaves the screen.
        var gone = false
        let goneBy = Date().addingTimeInterval(10)
        while Date() < goneBy, !gone {
            Thread.sleep(forTimeInterval: 0.5)
            let text = try instance.api.call("pane.read_text", params: ["pane": .string(paneID)])["text"]?.stringValue ?? ""
            gone = ClaudeQuestionScreen.parseAntigravity(text) == nil
        }
        XCTAssertTrue(gone, "agy still shows its question")
    }
}
