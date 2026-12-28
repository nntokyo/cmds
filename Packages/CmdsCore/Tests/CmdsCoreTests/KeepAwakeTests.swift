import XCTest
@testable import CmdsCore

/// Fake `pmset`: never touches the real power settings.
private final class FakeSleepSystem: SleepDisabledSystem {
    var value: Bool?
    var calls: [Bool] = []
    var answer = AdministratorScript.Outcome.done

    init(_ value: Bool?) { self.value = value }

    func readSleepDisabled() -> Bool? { value }

    /// The administrator dialog and its command.
    func dialog(_ disabled: Bool) -> AdministratorScript.Outcome {
        calls.append(disabled)
        if answer == .done { value = disabled }
        return answer
    }
}

private extension LidSleepController {
    func change(_ disabled: Bool, _ system: FakeSleepSystem) throws {
        if try begin(sleepDisabled: disabled) { try ended(sleepDisabled: disabled, system.dialog(disabled)) }
    }
    func quit(_ system: FakeSleepSystem) -> Bool {
        quit(open: nil, cancel: { XCTFail("no dialog is open") }, wait: { XCTFail("no dialog is open"); return .cancelled }, ask: { system.dialog(false) })
    }
}

private final class MemoryMarkers: LidSleepMarkerStore {
    var exists = false
    var writes = 0
    func write(enabledAt: Date, pid: Int32) throws { exists = true; writes += 1 }
    func remove() { exists = false }
}

final class KeepAwakeCommandTests: XCTestCase {
    func testCommandsAreFixedPmsetInvocations() {
        XCTAssertEqual(SleepDisabledCommand.shellCommand(sleepDisabled: true), "/usr/bin/pmset -a disablesleep 1")
        XCTAssertEqual(SleepDisabledCommand.shellCommand(sleepDisabled: false), "/usr/bin/pmset -a disablesleep 0")
        XCTAssertEqual(SleepDisabledCommand.arguments(sleepDisabled: true), ["-a", "disablesleep", "1"])
        XCTAssertEqual(SleepDisabledCommand.manualRestore, "sudo /usr/bin/pmset -a disablesleep 0")
    }

    func testAppleScriptAsksForAdministratorPrivileges() {
        let on = SleepDisabledCommand.appleScript(sleepDisabled: true, pid: 42)
        XCTAssertTrue(on.hasPrefix("do shell script \"/bin/kill -0 42 && /usr/bin/pmset -a disablesleep 1\" with prompt \""))
        XCTAssertTrue(on.hasSuffix("\" with administrator privileges"))
        XCTAssertFalse(on.contains("password"))
        let off = SleepDisabledCommand.appleScript(sleepDisabled: false)
        XCTAssertTrue(off.hasPrefix("do shell script \"/usr/bin/pmset -a disablesleep 0\""))
        XCTAssertEqual(AdministratorScript.literal(#"a"b\c"#), #""a\"b\\c""#)
    }

    func testParsesPmsetOutput() {
        let on = "System-wide power settings:\n SleepDisabled\t\t1\nCurrently in use:\n standby              1\n"
        XCTAssertEqual(SleepDisabledCommand.parseSleepDisabled(pmsetOutput: on), true)
        let off = "System-wide power settings:\n SleepDisabled\t\t0\nCurrently in use:\n"
        XCTAssertEqual(SleepDisabledCommand.parseSleepDisabled(pmsetOutput: off), false)
        let missing = "Currently in use:\n standby              1\n sleep                1\n"
        XCTAssertEqual(SleepDisabledCommand.parseSleepDisabled(pmsetOutput: missing), false)
        XCTAssertNil(SleepDisabledCommand.parseSleepDisabled(pmsetOutput: ""))
        XCTAssertNil(SleepDisabledCommand.parseSleepDisabled(pmsetOutput: "pmset: error"))
    }

    func testStatusRoundTripsAndSnapshotDecodesWithoutIt() throws {
        let status = KeepAwakeStatus(idleAssertion: true, lidCloseDisabled: false, lidCloseByCmds: false)
        let snapshot = StatsSnapshot(system: nil, workspaces: [], keepAwake: status)
        let data = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(StatsSnapshot.self, from: data), snapshot)
        let old = try JSONDecoder().decode(StatsSnapshot.self, from: Data(#"{"workspaces":[]}"#.utf8))
        XCTAssertNil(old.keepAwake)
        XCTAssertEqual(status.summary, "idle sleep blocked · closing the lid sleeps")
        XCTAssertTrue(KeepAwakeStatus(idleAssertion: false, lidCloseDisabled: true, lidCloseByCmds: true).summary
            .contains("restored on quit"))
        XCTAssertEqual(KeepAwakeStatus(idleAssertion: true, lidCloseDisabled: false, forSchedule: true).summary,
                       "idle sleep blocked for a scheduled run · closing the lid sleeps")
        let older = try JSONDecoder().decode(KeepAwakeStatus.self, from: Data(#"{"idleAssertion":true}"#.utf8))
        XCTAssertNil(older.forSchedule)
    }
}

final class LidSleepControllerTests: XCTestCase {
    func testEnableAndDisableRunOnePromptEach() throws {
        let system = FakeSleepSystem(false)
        let markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        XCTAssertEqual(controller.refresh(), .off)
        try controller.change(true, system)
        XCTAssertEqual(system.calls, [true])
        XCTAssertTrue(markers.exists)
        XCTAssertEqual(controller.state, .onByCmds)
        try controller.change(false, system)
        XCTAssertEqual(system.calls, [true, false])
        XCTAssertFalse(markers.exists)
        XCTAssertEqual(controller.state, .off)
    }

    func testCancelledEnableLeavesNoMarker() {
        let system = FakeSleepSystem(false)
        system.answer = .cancelled
        let markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        XCTAssertThrowsError(try controller.change(true, system)) { XCTAssertEqual($0 as? LidSleepError, .cancelled) }
        XCTAssertEqual(markers.writes, 1) // written before the dialog, so a crash during it is noticed next launch
        XCTAssertFalse(markers.exists)
        XCTAssertEqual(controller.state, .off)
    }

    func testNeverTakesOverASettingMadeOutsideCmds() {
        let system = FakeSleepSystem(true)
        let markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        XCTAssertEqual(controller.refresh(), .onOutsideCmds)
        XCTAssertThrowsError(try controller.change(true, system)) {
            XCTAssertEqual($0 as? LidSleepError, .alreadyDisabledOutsideCmds)
        }
        XCTAssertNoThrow(try controller.change(false, system))
        XCTAssertTrue(controller.quit(system))
        XCTAssertEqual(system.calls, [])
        XCTAssertEqual(controller.launchCheck(), .nothing)
        XCTAssertFalse(controller.shouldOfferTurnOff(onBattery: true))
    }

    func testIsolatedInstanceNeverRunsPmset() {
        let system = FakeSleepSystem(false)
        let markers = MemoryMarkers()
        markers.exists = true // even with a marker lying around
        let controller = LidSleepController(isAvailable: false, system: system, markers: markers)
        XCTAssertThrowsError(try controller.change(true, system)) { XCTAssertEqual($0 as? LidSleepError, .unavailable) }
        XCTAssertNoThrow(try controller.change(false, system))
        XCTAssertTrue(controller.quit(system))
        XCTAssertEqual(controller.launchCheck(), .nothing)
        XCTAssertEqual(system.calls, [])
    }

    func testQuitRestoresAndKeepsMarkerWhenCancelled() throws {
        let system = FakeSleepSystem(false)
        let markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        try controller.change(true, system)
        system.answer = .cancelled
        XCTAssertFalse(controller.quit(system))
        XCTAssertTrue(markers.exists)
        XCTAssertEqual(system.value, true)
        system.answer = .done
        XCTAssertTrue(controller.quit(system))
        XCTAssertFalse(markers.exists)
        XCTAssertEqual(system.value, false)
    }

    /// #1360: cmds goes on while the dialog is open, so it can also be quit then.
    func testQuitWhileTheDialogThatTurnsItOnIsOpen() throws {
        for ranAnyway in [false, true] {
            let system = FakeSleepSystem(false), markers = MemoryMarkers()
            let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
            XCTAssertTrue(try controller.begin(sleepDisabled: true))
            var closed = false
            let restored = controller.quit(open: true, cancel: { closed = true; system.value = ranAnyway },
                                           wait: { XCTFail("nobody answers it any more"); return .cancelled }, ask: { system.dialog(false) })
            XCTAssertTrue(closed)
            XCTAssertTrue(restored)
            XCTAssertEqual(system.value, false)
            XCTAssertEqual(system.calls, ranAnyway ? [false] : [], "it asks only when there is something to restore")
            XCTAssertEqual(markers.exists, !ranAnyway, "without a sure end the next launch looks")
        }
    }

    func testQuitWhileTheDialogThatRestoresIsOpen() throws {
        for answer in [AdministratorScript.Outcome.done, .cancelled] {
            let system = FakeSleepSystem(false), markers = MemoryMarkers()
            let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
            try controller.change(true, system)
            XCTAssertTrue(try controller.begin(sleepDisabled: false))
            system.answer = answer
            let restored = controller.quit(open: false, cancel: { XCTFail("closed") }, wait: { system.dialog(false) }, ask: { XCTFail("asked twice"); return .cancelled })
            XCTAssertEqual(restored, answer == .done)
            XCTAssertEqual(markers.exists, answer != .done)
        }
    }

    func testTheMarkerStaysWhenTheCommandFailedAfterItsEffect() throws {
        let system = FakeSleepSystem(false), markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        XCTAssertTrue(try controller.begin(sleepDisabled: true))
        system.value = true
        XCTAssertThrowsError(try controller.ended(sleepDisabled: true, .failed("x"))) { XCTAssertEqual($0 as? LidSleepError, .failed("x")) }
        XCTAssertEqual(controller.state, .onByCmds)
    }

    /// Someone else turned it on while the dialog was open, and the person closed the dialog: not cmds' to undo.
    func testACancelledDialogNeverOwnsTheSetting() throws {
        let system = FakeSleepSystem(false), markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        XCTAssertTrue(try controller.begin(sleepDisabled: true))
        system.value = true
        XCTAssertThrowsError(try controller.ended(sleepDisabled: true, .cancelled))
        XCTAssertEqual(controller.state, .onOutsideCmds)
    }

    /// A setting that cannot be read is never taken for one that is off.
    func testTheMarkerStaysWhileTheSettingCannotBeRead() throws {
        for outcome in [AdministratorScript.Outcome.failed("x"), .stopped] {
            let system = FakeSleepSystem(false), markers = MemoryMarkers()
            let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
            XCTAssertTrue(try controller.begin(sleepDisabled: true))
            system.value = nil
            XCTAssertThrowsError(try controller.ended(sleepDisabled: true, outcome))
            XCTAssertTrue(markers.exists)
        }
        let system = FakeSleepSystem(false), markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        XCTAssertTrue(try controller.begin(sleepDisabled: true))
        XCTAssertFalse(controller.quit(open: true, cancel: { system.value = nil }, wait: { .stopped }, ask: { XCTFail("asked"); return .cancelled }), "said to be restored")
        XCTAssertTrue(markers.exists)
    }

    func testLaunchAfterCrashOffersRestore() throws {
        let system = FakeSleepSystem(true) // left on by a run that was killed
        let markers = MemoryMarkers()
        markers.exists = true
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        XCTAssertEqual(controller.launchCheck(), .offerRestore)
        XCTAssertEqual(controller.state, .onByCmds)
        try controller.change(false, system)
        XCTAssertEqual(system.calls, [false])
        XCTAssertEqual(controller.state, .off)
    }

    func testLaunchClearsStaleMarkerWhenRestoredManually() {
        let system = FakeSleepSystem(false) // user ran sudo pmset -a disablesleep 0
        let markers = MemoryMarkers()
        markers.exists = true
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        XCTAssertEqual(controller.launchCheck(), .clearedStaleMarker)
        XCTAssertFalse(markers.exists)
        XCTAssertEqual(system.calls, [])
    }

    func testDisableWithoutPromptWhenAlreadyRestored() throws {
        let system = FakeSleepSystem(false)
        let markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        try controller.change(true, system)
        system.value = false // restored outside cmds meanwhile
        try controller.change(false, system)
        XCTAssertEqual(system.calls, [true])
        XCTAssertFalse(markers.exists)
    }

    func testBatteryOfferOnlyWhileOwned() throws {
        let system = FakeSleepSystem(false)
        let markers = MemoryMarkers()
        let controller = LidSleepController(isAvailable: true, system: system, markers: markers)
        controller.refresh()
        XCTAssertFalse(controller.shouldOfferTurnOff(onBattery: true))
        try controller.change(true, system)
        XCTAssertTrue(controller.shouldOfferTurnOff(onBattery: true))
        XCTAssertFalse(controller.shouldOfferTurnOff(onBattery: false))
    }

    func testFileMarkerStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-ka-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileLidSleepMarkerStore(url: dir.appendingPathComponent("lid-sleep-disabled.json"))
        XCTAssertFalse(store.exists)
        try store.write(enabledAt: Date(timeIntervalSince1970: 1), pid: 42)
        XCTAssertTrue(store.exists)
        let text = try String(contentsOf: store.url, encoding: .utf8)
        XCTAssertTrue(text.contains("sudo /usr/bin/pmset -a disablesleep 0"))
        store.remove()
        XCTAssertFalse(store.exists)
    }
}

/// Real scripts that ask nobody (#1360).
final class AdministratorScriptTests: XCTestCase {
    func testEndsAreToldApart() {
        XCTAssertEqual(AdministratorScript(source: "return 1").wait(), .done)
        XCTAssertEqual(AdministratorScript(source: "error number -128").wait(), .cancelled)
        XCTAssertEqual(AdministratorScript(source: #"error "pmset: (no) such" number 5"#).wait(), .failed("pmset: (no) such"))
        XCTAssertEqual(AdministratorScript(source: "do shell script \(AdministratorScript.literal(#"[ 'a"b\c' = 'a"b\c' ]"#))").wait(), .done)
    }

    /// An alert that is run at the end must not hold up the rest of cmds.
    @MainActor func testTheMainQueueGoesOnInTheBody() async {
        let end = expectation(description: "ended")
        AdministratorScript(source: "return 1").whenEnded { _ in
            var ran = false
            DispatchQueue.main.async { ran = true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            XCTAssertTrue(ran)
            end.fulfill()
        }
        await fulfillment(of: [end], timeout: 10)
    }

    /// The dialog may outlive the cmds that asked.
    func testTurningItOnNeedsTheCmdsThatAsked() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        for (pid, runs) in [(getpid(), true), (child.processIdentifier, false)] {
            let whole = SleepDisabledCommand.appleScript(sleepDisabled: true, pid: pid)
            // The same words without the privileges and with a harmless command.
            let script = try XCTUnwrap(whole.components(separatedBy: " with prompt ").first).replacingOccurrences(of: "/usr/bin/pmset -a disablesleep 1", with: "/usr/bin/true")
            XCTAssertFalse(script.contains("pmset"))
            XCTAssertEqual(AdministratorScript(source: script).wait() == .done, runs)
        }
    }

    func testTheWordsOfOsascript() {
        func outcome(_ text: String) -> AdministratorScript.Outcome { AdministratorScript.outcome(exited: true, status: 1, stderr: text) }
        XCTAssertEqual(outcome("0:52: execution error: User canceled. (-128)\n"), .cancelled)
        XCTAssertEqual(outcome("0:52: 実行エラー: ユーザによってキャンセルされました。 (-128)\n"), .cancelled)
        XCTAssertEqual(outcome("0:52: execution error: ln: /usr/local/bin/cmds: Read-only file system (1)\n"), .failed("ln: /usr/local/bin/cmds: Read-only file system"))
        XCTAssertEqual(outcome(""), .failed("osascript ended with status 1"))
    }

    @MainActor func testTheMainThreadGoesOnAndCancelEndsIt() async {
        let script = AdministratorScript(source: "delay 30"), started = Date()
        let end = expectation(description: "ended")
        script.whenEnded { XCTAssertEqual($0, .stopped); end.fulfill() }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "it does not wait for the script")
        XCTAssertTrue(script.cancel())
        await fulfillment(of: [end], timeout: 5)
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
    }
}
