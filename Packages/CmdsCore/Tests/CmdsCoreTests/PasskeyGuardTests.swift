import Foundation
import XCTest
@testable import CmdsCore

/// The passkey guard (#162): the decision, the log line and the page scripts.
final class PasskeyGuardTests: XCTestCase {
    func testRefusal() {
        XCTAssertNil(PasskeyRequestCapture.refusal(agentWorking: false, shown: true, userActed: true))
        XCTAssertEqual(PasskeyRequestCapture.refusal(agentWorking: true, shown: true, userActed: true), .agentWorking)
        XCTAssertEqual(PasskeyRequestCapture.refusal(agentWorking: false, shown: false, userActed: true), .notShown)
        XCTAssertEqual(PasskeyRequestCapture.refusal(agentWorking: false, shown: true, userActed: false), .noUserAction)
        // Agent work is named first: it is what the guard is for.
        XCTAssertEqual(PasskeyRequestCapture.refusal(agentWorking: true, shown: false, userActed: false), .agentWorking)
    }

    func testUserActed() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(PasskeyRequestCapture.userActed(input: nil, lastAgentAction: nil, now: now))
        XCTAssertTrue(PasskeyRequestCapture.userActed(input: now.addingTimeInterval(-3), lastAgentAction: nil, now: now))
        XCTAssertFalse(PasskeyRequestCapture.userActed(input: now.addingTimeInterval(-11), lastAgentAction: nil, now: now))
        // The user's click counts only when it came after the agent's last action on the pane.
        XCTAssertTrue(PasskeyRequestCapture.userActed(input: now.addingTimeInterval(-2), lastAgentAction: now.addingTimeInterval(-30),
                                                      now: now))
        XCTAssertFalse(PasskeyRequestCapture.userActed(input: now.addingTimeInterval(-5), lastAgentAction: now.addingTimeInterval(-4),
                                                       now: now))
        XCTAssertFalse(PasskeyRequestCapture.userActed(input: now.addingTimeInterval(5), lastAgentAction: nil, now: now))
    }

    func testLogLineKeepsOneLine() {
        let line = PasskeyRequestCapture.logLine(time: Date(timeIntervalSince1970: 0), origin: "https://evil.example\n2026\tfake",
                                                 method: "create", refusal: .agentWorking, mainFrame: false, pane: "p1")
        XCTAssertTrue(line.hasSuffix("\n"))
        XCTAssertEqual(line.dropLast().components(separatedBy: "\n").count, 1)
        let fields = line.dropLast().components(separatedBy: "\t")
        XCTAssertEqual(fields.count, 6)
        XCTAssertEqual(fields[1], "https://evil.example2026fake")
        XCTAssertEqual(Array(fields[2...]), ["create", "refused:agentWorking", "subframe", "p1"])
        let allowed = PasskeyRequestCapture.logLine(time: Date(), origin: "https://github.com", method: "anything",
                                                    refusal: nil, mainFrame: true, pane: "p2")
        XCTAssertEqual(Array(allowed.dropLast().components(separatedBy: "\t")[2...]), ["get", "allowed", "main", "p2"])
    }

    func testScriptsWaitForTheAnswer() {
        let hook = PasskeyRequestCapture.hook(eventName: "cmds-passkey-x")
        XCTAssertTrue(hook.contains("'NotAllowedError'"))
        XCTAssertTrue(hook.contains("name + '-reply'"))
        XCTAssertTrue(hook.contains("finish(false), \(PasskeyRequestCapture.answerTimeout * 1000))"))
        XCTAssertTrue(hook.contains("options.mediation !== 'conditional'"))
        let listener = PasskeyRequestCapture.listener(eventName: "cmds-passkey-x")
        XCTAssertTrue(listener.contains("messageHandlers.\(PasskeyRequestCapture.handlerName).postMessage(method)"))
        XCTAssertTrue(listener.contains("=== true"))
        // Ids are digits only (the listener drops anything else): no exponent form of Math.random().
        XCTAssertTrue(hook.contains("Math.floor(random() * 1e15)"))
        XCTAssertTrue(hook.contains("'contentWindow'"))
        XCTAssertTrue(PasskeyRequestCapture.refuseAllHook.contains("'NotAllowedError'"))
        XCTAssertFalse(PasskeyRequestCapture.refuseAllHook.contains("postMessage"))
    }
}
