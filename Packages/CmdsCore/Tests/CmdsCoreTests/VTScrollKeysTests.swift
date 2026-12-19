import XCTest
@testable import CmdsCore

final class VTScrollKeysTests: XCTestCase {
    private let j = UInt32(("j" as Unicode.Scalar).value)

    func testBindingsMatchLibghosttysMacDefaults() {
        XCTAssertEqual(VTScrollKey.binding(key: .home, mods: [.command], character: 0), .top)
        XCTAssertEqual(VTScrollKey.binding(key: .end, mods: [.command], character: 0), .bottom)
        XCTAssertEqual(VTScrollKey.binding(key: .pageUp, mods: [.command], character: 0), .page(up: true))
        XCTAssertEqual(VTScrollKey.binding(key: .pageDown, mods: [.command], character: 0), .page(up: false))
        XCTAssertEqual(VTScrollKey.binding(key: .arrowUp, mods: [.command], character: 0), .prompt(-1))
        XCTAssertEqual(VTScrollKey.binding(key: .arrowUp, mods: [.command, .shift], character: 0), .prompt(-1))
        XCTAssertEqual(VTScrollKey.binding(key: .arrowDown, mods: [.command], character: 0), .prompt(1))
        XCTAssertEqual(VTScrollKey.binding(key: .arrowDown, mods: [.command, .shift], character: 0), .prompt(1))
        XCTAssertEqual(VTScrollKey.binding(key: .keyJ, mods: [.command], character: j), .selection)
        // Lock keys are ignored.
        XCTAssertEqual(VTScrollKey.binding(key: .home, mods: [.command, .capsLock, .numLock], character: 0), .top)
    }

    func testOtherKeysGoToTheProgram() {
        XCTAssertNil(VTScrollKey.binding(key: .home, mods: [], character: 0))
        XCTAssertNil(VTScrollKey.binding(key: .pageUp, mods: [.shift], character: 0), "Shift+Page Up is not bound on a Mac")
        XCTAssertNil(VTScrollKey.binding(key: .home, mods: [.command, .shift], character: 0))
        XCTAssertNil(VTScrollKey.binding(key: .arrowUp, mods: [.command, .alt], character: 0))
        XCTAssertNil(VTScrollKey.binding(key: .arrowUp, mods: [.ctrl, .shift], character: 0), "Linux's binding")
        XCTAssertNil(VTScrollKey.binding(key: .keyJ, mods: [.command, .shift], character: j))
        // ⌘J goes by the character typed with ⌘: "Dvorak - QWERTY ⌘" gives "j" for the J key, "c" for the C key.
        XCTAssertNil(VTScrollKey.binding(key: .keyJ, mods: [.command], character: UInt32(("c" as Unicode.Scalar).value)))
        XCTAssertEqual(VTScrollKey.binding(key: .keyC, mods: [.command], character: j), .selection)
    }
}

#if os(macOS)
final class VTSessionScrollKeysTests: XCTestCase {
    func testKeysMoveTheViewport() throws {
        let output = (1...10).map { "line \($0)" }.joined(separator: "\r\n") + "\r\nend"
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", "printf '%s' \"$1\"; sleep 2", "sh", output],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil,
                            size: VTPTYSize(rows: 4, columns: 10))
        let session = VTSession(pty: pty, rows: 4, columns: 10, delegateQueue: DispatchQueue(label: "test.scrollkeys"))
        session.start()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.scrollbackText(maxLines: 100).contains("end") { usleep(20_000) }
        defer { session.close() }

        XCTAssertTrue(session.perform(.top) == (true, true))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 1")
        XCTAssertTrue(session.perform(.page(up: false)) == (true, true))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 5")
        XCTAssertTrue(session.perform(.page(up: true)) == (true, true))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 1")
        XCTAssertTrue(session.perform(.bottom) == (true, true))
        XCTAssertTrue(session.viewportIsActive)
        XCTAssertTrue(session.perform(.bottom) == (true, false), "taken even when it does not move")

        XCTAssertTrue(session.perform(.selection) == (false, false), "⌘J without a selection goes to the program")
        session.selection = VTSelection(start: .init(row: 2, column: 0), end: .init(row: 3, column: 3))
        XCTAssertTrue(session.perform(.selection) == (true, true))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 3")
        // No prompts marked: taken, nothing moves.
        XCTAssertTrue(session.perform(.prompt(-1)).taken)
    }
}
#endif
