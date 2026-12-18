import XCTest

/// Preview files against the `-mock` demo Mac (simulator only).
/// Run: `-only-testing:CmdsDeviceDriver/PreviewFileTests` with the companion app installed on the simulator.
final class PreviewFileTests: XCTestCase {
    /// The Mac sends one file at a time: a preview opened while another file is on its way loads after it instead of
    /// failing (#1007).
    func testSecondPreviewWhileTheFirstLoads() throws {
        #if !targetEnvironment(simulator)
        // Never relaunch the app on a real phone: it may be connected to a Mac in use.
        throw XCTSkip("simulator only")
        #endif
        let app = XCUIApplication(bundleIdentifier: "tokyo.n-n.cmds.companion")
        app.launchArguments = ["-mock", "-noNotify", "-mockSlowFiles", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let workspace = app.staticTexts.matching(NSPredicate(format: "label == %@", "report")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        // The chart (focused) is on its way; open the notes before it arrives.
        let notesTab = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "NOTES.md")).firstMatch
        XCTAssertTrue(notesTab.waitForExistence(timeout: 5))
        notesTab.tap()

        let heading = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Report notes")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 15), "the notes never loaded")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "already being sent")).firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
