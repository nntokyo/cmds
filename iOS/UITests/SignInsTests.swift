import XCTest

/// ⋯ › Sign-ins against the `-mock` demo Mac (`SyncFeature.signIns`): saved passwords show as sites and user names
/// (never a password) and can be searched and removed after a confirmation; login profiles show the panes using them;
/// a new profile can be made and chosen for a workspace's new browser panes. `-mockNoSignIns`: the empty state.
/// Run: `-only-testing:CmdsDeviceDriver/SignInsTests` on a simulator.
final class SignInsTests: XCTestCase {
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-mockShowSignIns", "YES"] + extra
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testPasswordsListSearchAndRemove() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch()
        defer { app.terminate() }
        let github = element(app, "password-https://github.com-octo-dev")
        XCTAssertTrue(github.waitForExistence(timeout: 10), "the demo Mac's passwords")
        XCTAssertTrue(github.label.contains("github.com"))
        XCTAssertTrue(github.label.contains("octo-dev"))
        XCTAssertTrue(element(app, "password-http://localhost:3000-admin").exists)
        XCTAssertTrue(app.staticTexts["Saved Passwords"].exists || app.staticTexts["SAVED PASSWORDS"].exists)
        screenshot(app, "sign-ins")

        // Search narrows the passwords and hides the profile sections.
        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("staging")
        XCTAssertTrue(element(app, "password-https://staging.example.com-qa@example.com").waitForExistence(timeout: 5))
        XCTAssertFalse(github.exists)
        XCTAssertFalse(element(app, "profile-testing").exists)
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "staging".count))

        // Remove asks first; then the row is gone.
        XCTAssertTrue(github.waitForExistence(timeout: 5))
        github.swipeLeft()
        app.buttons["Remove"].firstMatch.tap()
        let confirm = app.buttons["Remove Password"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "a confirmation first")
        confirm.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: github)
        wait(for: [gone], timeout: 5)
        XCTAssertTrue(element(app, "password-http://localhost:3000-admin").exists, "only that one")
    }

    func testProfilesCreateAndChoose() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch()
        defer { app.terminate() }
        let testing = element(app, "profile-testing")
        XCTAssertTrue(testing.waitForExistence(timeout: 10))
        // The demo's browser pane is in "api-server", which chose "testing".
        XCTAssertTrue(testing.label.contains("api-server › Sign in — api"), testing.label)
        XCTAssertTrue(testing.label.contains("Default of 1 workspace"), testing.label)
        XCTAssertTrue(element(app, "profile-").label.contains("Shared"))

        // New profile.
        app.buttons["newLoginProfile"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("work")
        app.alerts.buttons["Create"].tap()
        let work = element(app, "profile-work")
        XCTAssertTrue(work.waitForExistence(timeout: 5))
        XCTAssertTrue(work.label.contains("No panes"), work.label)

        // A taken name is refused with the Mac's reason.
        app.buttons["newLoginProfile"].tap()
        XCTAssertTrue(app.alerts.textFields.firstMatch.waitForExistence(timeout: 5))
        app.alerts.textFields.firstMatch.typeText("work")
        app.alerts.buttons["Create"].tap()
        let refusal = app.alerts["Couldn’t Change Sign-ins"]
        XCTAssertTrue(refusal.waitForExistence(timeout: 5))
        XCTAssertTrue(refusal.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "exists already")).firstMatch.exists)
        refusal.buttons["OK"].tap()

        // Choose it for the "cmds" workspace's new browser panes.
        let picker = element(app, "workspaceProfile-w-cmds")
        for _ in 0..<4 where !picker.isHittable { app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        app.buttons["work"].firstMatch.tap()
        let chosen = expectation(for: NSPredicate(format: "label CONTAINS %@", "Default of 1 workspace"), evaluatedWith: work)
        wait(for: [chosen], timeout: 5)
        screenshot(app, "sign-ins-profiles")
    }

    func testEmptyMac() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = launch(["-mockNoSignIns", "YES"])
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["No saved passwords."].waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "profile-").exists, "the shared data is always listed")
    }
}
