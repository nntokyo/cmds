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
}
