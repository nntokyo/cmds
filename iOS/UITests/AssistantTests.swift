import XCTest

/// Asking the Mac's assistant from the phone (#243 P3a) against the `-mock` demo Mac: a typed request gets the answer,
/// "start …" says the card waits on the Mac, and with `-mockAssistantOff` the refusal says why. Typing only: the
/// microphone and speech recognition are not used here (they need a person and permissions).
/// Run: `-only-testing:CmdsDeviceDriver/AssistantTests` on a simulator.
final class AssistantTests: XCTestCase {
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        return app
    }

    private func ask(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        let field = app.textFields["assistantField"].exists ? app.textFields["assistantField"] : app.textViews["assistantField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
        app.buttons["assistantSend"].tap()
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

        XCTAssertTrue(ask(app, "start claude in api").label.contains("waits for your OK on the Mac"))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAssistantOffOnTheMacIsExplained() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch(["-mockAssistantOff", "YES", "-mockShowAssistant", "YES"])
        defer { app.terminate() }
        XCTAssertTrue(ask(app, "status?").label.contains("The assistant is off on the Mac"))
    }
}
