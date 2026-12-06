import XCTest

/// Asking the Mac's assistant from the phone (#243 P3a to P3c) against the `-mock` demo Mac: a typed request gets the
/// answer; "start …" shows a card that Confirm carries out, "delete …" one with a caution that Cancel drops; a spoken
/// yes confirms only the first; with `-mockAssistantOff` the refusal says why. Typing only: the
/// microphone and speech recognition are not used here (they need a person and permissions).
/// Run: `-only-testing:CmdsDeviceDriver/AssistantTests` on a simulator.
final class AssistantTests: XCTestCase {
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        return app
    }

    private func type(_ app: XCUIApplication, _ text: String) {
        let field = app.textFields["assistantField"].exists ? app.textFields["assistantField"] : app.textViews["assistantField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
        app.buttons["assistantSend"].tap()
    }

    private func answer(_ app: XCUIApplication) -> XCUIElement {
        let answer = app.descendants(matching: .any).matching(identifier: "assistantAnswer").firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10), "no answer")
        return answer
    }

    private func ask(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        type(app, text)
        let answer = app.descendants(matching: .any).matching(identifier: "assistantAnswer").firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10), "no answer to \(text)")
        return answer
    }

    func testTypedRequestsGetAnswers() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch()
        defer { app.terminate() }
        let button = app.buttons["askAssistant"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "the demo Mac has the assistant")
        button.tap()

        XCTAssertTrue(ask(app, "status?").label.contains("Two agents are working"))
        XCTAssertTrue(app.staticTexts["status?"].exists, "the question stays shown")

        // A card: what it would do, then Confirm.
        type(app, "start claude in api")
        let confirm = app.buttons["assistantConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "no card")
        XCTAssertTrue(app.staticTexts["New workspace in api"].exists)
        XCTAssertTrue(app.staticTexts["claude"].exists, "the exact command is shown")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "assistantCardCaution").firstMatch.exists)
        XCTAssertEqual(confirm.label, "Start")
        confirm.tap()
        XCTAssertTrue(answer(app).label.contains("Done"))

        // A card the Mac would want a click for: the caution says why; Cancel drops it.
        type(app, "delete dist in web")
        let cancel = app.buttons["assistantCancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "no card")
        let caution = app.descendants(matching: .any).matching(identifier: "assistantCardCaution").firstMatch
        XCTAssertTrue(caution.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "it may delete things")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["rm -rf dist"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
        cancel.tap()
        XCTAssertTrue(answer(app).label.contains("Cancelled"))
    }

    /// A spoken request's card (#243 P3c): "yes" confirms one without cautions; for one that needs care a spoken yes
    /// is not sent and the card waits for a tap. The heard answer comes from `-mockAssistantSpokenAnswer` (no
    /// microphone in tests).
    func testSpokenYesAnswersOnlyCardsWithoutCautions() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let spoken = ["-mockShowAssistant", "YES", "-mockAssistantSpoken", "YES", "-mockAssistantSpokenAnswer", "yes"]
        var app = launch(spoken + ["-mockAssistantAsk", "start claude in api"])
        XCTAssertTrue(answer(app).label.contains("Done"), "a spoken yes confirms a card without cautions")
        app.terminate()

        app = launch(spoken + ["-mockAssistantAsk", "delete dist in web"])
        defer { app.terminate() }
        let confirm = app.buttons["assistantConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "no card")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(confirm.isEnabled, "a spoken yes answered a card that needs a tap")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "assistantAnswer").firstMatch.exists)
        confirm.tap()
        XCTAssertTrue(answer(app).label.contains("Done"), "a tap still confirms it")
    }

    func testAssistantOffOnTheMacIsExplained() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch(["-mockAssistantOff", "YES", "-mockShowAssistant", "YES"])
        defer { app.terminate() }
        XCTAssertTrue(ask(app, "status?").label.contains("The assistant is off on the Mac"))
    }

    /// A Siri or Shortcuts request (#243 P3c, `AskMacIntent`): the app opens the assistant and sends it once
    /// connected. `-mockAskIntent` leaves the request as the shortcut would (Siri itself cannot run in a test).
    func testAShortcutRequestOpensTheAssistantAndIsSent() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch(["-mockAskIntent", "status?"])
        defer { app.terminate() }
        XCTAssertTrue(answer(app).label.contains("Two agents are working"))
        XCTAssertTrue(app.staticTexts["status?"].exists, "the request shows as asked")
    }

    /// A Mac without the assistant: the request is not sent and the screen says why.
    func testAShortcutRequestToAMacWithoutTheAssistantSaysSo() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch(["-mockAskIntent", "status?", "-mockNoAssistant", "YES"])
        defer { app.terminate() }
        let problem = app.descendants(matching: .any).matching(identifier: "assistantProblem").firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 10))
        XCTAssertTrue(problem.label.contains("not available"), problem.label)
    }

    /// A shortcut's card is confirmed only by a tap: the phone does not listen for "yes" (an automation may run with
    /// nobody at the phone). `-mockAssistantSpokenAnswer yes` would answer at once if it listened.
    func testAShortcutsCardWaitsForATap() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch(["-mockAskIntent", "start claude in api", "-mockAssistantSpokenAnswer", "yes"])
        defer { app.terminate() }
        let confirm = app.buttons["assistantConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "no card")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(confirm.isEnabled, "a spoken yes answered a shortcut's card")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "assistantAnswer").firstMatch.exists)
        confirm.tap()
        XCTAssertTrue(answer(app).label.contains("Done"), "a tap confirms it")
    }
}
