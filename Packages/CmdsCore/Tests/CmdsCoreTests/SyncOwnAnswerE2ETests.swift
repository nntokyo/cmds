import Foundation
import XCTest
@testable import CmdsCore

/// A phone answering Claude Code's questions in its own words (#1282) end to end, by hand: an isolated instance with sync
/// test pairing and a pane that runs scripts/perf/question-stub.py as `claude` (docs/internals/testing.md). Set
/// `CMDS_OWN_ANSWER_E2E_PAIRING` to its `sync-test-pairing.txt`, `CMDS_OWN_ANSWER_E2E_PANE` to the pane and
/// `CMDS_OWN_ANSWER_E2E_FILE` to the file the stand-in writes what it was answered.
final class SyncOwnAnswerE2ETests: XCTestCase {
    func testAnswersArriveAsTyped() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_OWN_ANSWER_E2E_PAIRING")
        let env = ProcessInfo.processInfo.environment
        let paneID = try XCTUnwrap(env["CMDS_OWN_ANSWER_E2E_PANE"]), file = try XCTUnwrap(env["CMDS_OWN_ANSWER_E2E_FILE"])
        let phone = try SyncE2EPhone(instance, hello: .init(deviceName: "own answer test", deviceID: "own-answer-test",
                                                            features: [SyncFeature.chat], pairingCode: instance.payload.code))
        try phone.send(.requestChat(.init(paneID: paneID, follow: true)))
        // The second question comes right after the first answer, within the time somebody's typing would hold it.
        let answers = ["teal, 青緑 (not \"red\")", String(repeating: "長い回答", count: OwnAnswer.limit / 4)]
        var composer: SyncChatComposer?
        for (index, text) in answers.enumerated() {
            let question = "Question number \(index + 1)?"
            var result: ServerMessage.ChatActionResult?
            let deadline = Date().addingTimeInterval(25)
            var sent = false
            while Date() < deadline, result == nil {
                guard let message = try? phone.next(timeout: max(0.1, deadline.timeIntervalSinceNow)) else { break }
                if case .chat(let chat) = message, let shown = chat.composer { composer = shown }
                if case .chatActionResult(let answer) = message { result = answer }
                if !sent, composer?.question == question, composer?.ownAnswer == 3 {
                    sent = true
                    try phone.send(.chatAction(.init(id: "answer-\(index)", paneID: paneID, action: .answer, text: text, question: question)))
                }
            }
            XCTAssertTrue(sent, "\(question) was not offered: \(String(describing: composer))")
            XCTAssertEqual(result?.ok, true, "\(question) refused: \(String(describing: result?.reason))")
        }
        Thread.sleep(forTimeInterval: 1)
        let got = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(got, answers)
    }
}
