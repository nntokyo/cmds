import XCTest

/// The workspace list in sections by the Mac's sidebar groups (#529), against the `-mock` demo Mac with
/// `-mockGroups`: "Client A" (api-server, dotfiles) open, "Reports" (report) collapsed as on the Mac; cmds without a
/// group, without a header. Opening and closing a group on the phone is the phone's own.
/// Run: `-only-testing:CmdsDeviceDriver/WorkspaceGroupsTests` on a simulator.
final class WorkspaceGroupsTests: XCTestCase {
    private func text(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }

    func testSectionsFollowTheMacsGroups() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-mockGroups", "YES"]
        app.launch()
        defer { app.terminate() }

        let clientA = app.buttons["group-Client A"]
        XCTAssertTrue(clientA.waitForExistence(timeout: 10), "a header per group")
        XCTAssertTrue((clientA.value as? String)?.contains("Expanded") == true, String(describing: clientA.value))
        XCTAssertTrue(text(app, "api-server").exists)
        XCTAssertTrue(text(app, "dotfiles").exists)
        XCTAssertTrue(text(app, "cmds").exists, "a workspace without a group")

        let reports = app.buttons["group-Reports"]
        XCTAssertTrue(reports.exists)
        XCTAssertTrue((reports.value as? String)?.contains("Collapsed") == true, "collapsed as on the Mac")
        XCTAssertFalse(text(app, "report").exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "workspace-groups"
        shot.lifetime = .keepAlways
        add(shot)

        reports.tap()
        XCTAssertTrue(text(app, "report").waitForExistence(timeout: 5), "opened on the phone")
        clientA.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: text(app, "api-server"))
        wait(for: [gone], timeout: 5)
        XCTAssertTrue(text(app, "cmds").exists)
    }
}
