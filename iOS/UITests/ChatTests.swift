import XCTest

/// The phone chat (#593) against the `-mock` demo Mac (simulator only).
/// Run: `-only-testing:CmdsDeviceDriver/ChatTests` with the companion app installed on the simulator.
final class ChatTests: XCTestCase {
    /// Show Earlier loads the pages before the latest one until the first message, and the newest stays (#997).
    func testShowEarlierLoadsEveryPage() throws {
        #if !targetEnvironment(simulator)
        // Never relaunch the app on a real phone: it may be connected to a Mac in use.
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-mockLongChat", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "api-server")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        let toggle = app.segmentedControls["pane.chatToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.buttons["Chat"].tap()

        let newest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "5 attempts per minute")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 10), "latest page not shown")
        let first = app.staticTexts["Earlier message 1"]
        XCTAssertFalse(first.exists, "the first message came with the latest page")

        let earlier = app.buttons["chat.earlier"]
        var taps = 0
        while !first.exists, taps < 6 {
            for _ in 0..<12 where !earlier.isHittable { app.swipeDown(velocity: .fast) }
            XCTAssertTrue(earlier.waitForExistence(timeout: 5), "no Show Earlier while earlier items remain")
            earlier.tap()
            taps += 1
            Thread.sleep(forTimeInterval: 1)
            for _ in 0..<12 where !first.exists { app.swipeDown(velocity: .fast) }
        }
        XCTAssertTrue(first.exists, "the first message never showed")
        XCTAssertGreaterThanOrEqual(taps, 2, "expected more than one earlier page")
        XCTAssertFalse(earlier.exists, "Show Earlier still offered at the start")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A reply's code block, heading and list are drawn, not shown as typed Markdown (#1028).
    func testReplyBlocksDrawn() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "api-server")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        let toggle = app.segmentedControls["pane.chatToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.buttons["Chat"].tap()

        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "5 attempts per minute")).firstMatch
            .waitForExistence(timeout: 10), "reply not shown")
        let code = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Code, ts")).firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 5), "no code block")
        XCTAssertTrue((code.value as? String)?.contains("rateLimit") == true, "code block without its code")
        let heading = app.staticTexts["Change"]
        XCTAssertTrue(heading.exists, "heading not drawn")
        let fences = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "```", "## "))
        XCTAssertEqual(fences.count, 0, "Markdown shown as typed")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Limit per IP")).firstMatch.exists, "list item not drawn")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A half-written message and the Chat choice stay while the person looks at the terminal or leaves the pane (#1028).
    func testDraftAndChatChoiceStay() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "api-server")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        let toggle = app.segmentedControls["pane.chatToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.buttons["Chat"].tap()
        let field = app.descendants(matching: .any).matching(identifier: "chat.message").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("half-written")

        toggle.buttons["Terminal"].tap()
        XCTAssertFalse(field.waitForExistence(timeout: 2), "chat still shown")
        toggle.buttons["Chat"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "half-written", "draft lost on the way to Terminal and back")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the pane came back as Terminal")
        XCTAssertEqual(field.value as? String, "half-written", "draft lost on leaving the pane")
    }

    /// A Mac that does not answer: the message comes back to the box with a word about it, and leaves it again when the
    /// late answer says it was sent, so it is not sent twice (#1281).
    func testAMessageWithoutAnAnswerComesBack() throws {
        let (app, field, alert) = try sendToASilentMac("push it")
        defer { app.terminate() }
        // The answer comes 20 s after sending.
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: alert)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 30), .completed, "still says so after the answer")
        XCTAssertNotEqual(field.value as? String, "push it", "a message that was sent is still in the box")
    }

    /// The same, the message changed in the box before the late answer: it stays, and the chat says the first was sent.
    func testAChangedMessageStaysWhenTheAnswerComesLate() throws {
        let (app, field, alert) = try sendToASilentMac("push it")
        defer { app.terminate() }
        alert.buttons.firstMatch.tap()
        field.tap()
        field.typeText(" now")
        let changed = try XCTUnwrap(field.value as? String)
        XCTAssertNotEqual(changed, "push it")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 30), "nothing says that it was sent")
        XCTAssertTrue(app.alerts.firstMatch.label.contains("your earlier message was sent"), app.alerts.firstMatch.label)
        XCTAssertEqual(field.value as? String, changed)
    }

    /// The mock's chat with `text` sent and given up (`-mockSilentChat`): the app, its message box and the alert.
    private func sendToASilentMac(_ text: String) throws -> (app: XCUIApplication, field: XCUIElement, alert: XCUIElement) {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-mockSilentChat", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "api-server")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        let toggle = app.segmentedControls["pane.chatToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.buttons["Chat"].tap()
        let field = app.descendants(matching: .any).matching(identifier: "chat.message").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
        app.buttons["chat.send"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "waits without an end")
        XCTAssertTrue(alert.label.contains("The Mac has not answered"), alert.label)
        XCTAssertEqual(field.value as? String, text, "the message is not back in the box")
        return (app, field, alert)
    }

    /// What VoiceOver reads of each row, in both languages (#1283).
    func testVoiceOverReadsStatesAndTimes() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        for (language, locale, chat, expected) in [
            ("en", "en_US", "Chat", ["Your message, 2:05", "Edit, Done, Lines added: 18, removed: 2, auth.ts, 2:05", "Bash, Failed, npm test",
                                     "Bash, Done, Output shortened, cat build.log", "Reply from the agent, 2:05", "Bash, Running, npm run lint"]),
            ("ja", "ja_JP", "チャット", ["あなたのメッセージ, 14:05", "Edit, 完了, 追加 18 行、削除 2 行, auth.ts, 14:05", "Bash, 失敗, npm test",
                                      "Bash, 完了, 出力は一部省略, cat build.log", "エージェントの返事, 14:05", "Bash, 実行中, npm run lint"]),
        ] {
            let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
            app.launchArguments = ["-mock", "-mockToolStates", "-noNotify", "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
            app.launch()
            defer { app.terminate() }
            let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "api-server")).firstMatch
            XCTAssertTrue(workspace.waitForExistence(timeout: 10))
            workspace.tap()
            let toggle = app.segmentedControls["pane.chatToggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 10))
            toggle.buttons[chat].tap()
            for label in expected {
                let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 5), "\(language): nothing reads “\(label)”")
            }
            // Messages are groups: their text is still read by itself.
            XCTAssertTrue(app.staticTexts["Run the checks."].exists)
            XCTAssertTrue(app.staticTexts["One test fails."].exists)
            // A tool still opens, and its output is read.
            let log = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", expected[3])).firstMatch
            XCTAssertTrue(log.exists, "\(language): a tool is no button")
            log.tap()
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "one line of a long log")).firstMatch
                .waitForExistence(timeout: 5), "\(language): the output does not open")
            // An image sent alone is a message too.
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", expected[0], "2 "))
                .firstMatch.exists, "\(language): the images")
        }
    }

    /// A question that takes an own answer has a field for it, apart from the message box, and exactly that text goes (#1282).
    func testOwnAnswerToAQuestion() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-mockOwnAnswer", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "api-server")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        let toggle = app.segmentedControls["pane.chatToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.buttons["Chat"].tap()
        let message = app.descendants(matching: .any).matching(identifier: "chat.message").firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        message.tap()
        message.typeText("push it")
        app.buttons["chat.send"].tap()

        let answer = app.textFields["chat.answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 10), "no field for an own answer")
        XCTAssertTrue(app.buttons["chat.option.2"].exists)
        XCTAssertFalse(app.buttons["chat.option.3"].exists, "Type something else is still a button")
        let send = app.buttons["chat.answer.send"]
        XCTAssertFalse(send.isEnabled, "an empty answer can be sent")
        message.tap()
        message.typeText("for later")
        answer.tap()
        answer.typeText("release/2.1 please")
        send.tap()
        XCTAssertTrue(app.staticTexts["Your answer: release/2.1 please"].waitForExistence(timeout: 10), "not the text typed")
        XCTAssertFalse(answer.exists, "the question is still open")
        XCTAssertEqual(message.value as? String, "for later", "the message box took part in the answer")
    }

    /// Reading earlier messages is not pulled back to the end; Latest goes there (#1028).
    func testLatestAfterScrollingBack() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-mockLongChat", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "api-server")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        let toggle = app.segmentedControls["pane.chatToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.buttons["Chat"].tap()
        let newest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "5 attempts per minute")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 10))
        let latest = app.buttons["chat.latest"]
        XCTAssertFalse(latest.exists, "Latest shown at the end")

        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(latest.waitForExistence(timeout: 5), "no Latest after scrolling back")
        latest.tap()
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue(newest.isHittable, "Latest did not go to the newest message")
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: latest)
        waitForExpectations(timeout: 5)
    }

    /// The question's options show (in their own scrolling area) and answer the question (#1028).
    func testQuestionOptionsShowAndAnswer() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "api-server")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        let toggle = app.segmentedControls["pane.chatToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.buttons["Chat"].tap()
        let field = app.descendants(matching: .any).matching(identifier: "chat.message").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("push it")
        app.buttons["chat.send"].tap()

        for number in 1...3 {
            let option = app.buttons["chat.option.\(number)"]
            XCTAssertTrue(option.waitForExistence(timeout: 10), "option \(number) missing")
            XCTAssertTrue(option.isHittable, "option \(number) not on screen")
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["chat.option.1"].tap()
        let reply = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Pushed")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "the pick did not answer")
        XCTAssertTrue(reply.isHittable, "the answer's result is not in view")
        XCTAssertFalse(app.buttons["chat.latest"].exists, "at the end, yet Latest is shown")
    }
}
