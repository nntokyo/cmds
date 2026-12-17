import CmdsCore
import XCTest

final class DeviceUsersTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    /// The last pane to use a device has it; the earlier one no longer does.
    func testLastUserHasTheDevice() {
        var users = DeviceUsers()
        users.note(device: "u1", name: "iPhone 17", pane: "p1", at: now)
        users.note(device: "avd:Pixel", name: "Pixel", pane: "p1", at: now)
        XCTAssertEqual(users.names(pane: "p1", now: now), ["Pixel", "iPhone 17"])
        users.note(device: "u1", name: "iPhone 17", pane: "p2", at: now)
        XCTAssertEqual(users.names(pane: "p1", now: now), ["Pixel"])
        XCTAssertEqual(users.names(pane: "p2", now: now), ["iPhone 17"])
        XCTAssertNil(users.names(pane: "p3", now: now))
    }

    /// Shut down, no longer running, closed pane or unused for long: gone.
    func testDevicesLeave() {
        var users = DeviceUsers()
        users.note(device: "u1", name: "A", pane: "p1", at: now)
        users.note(device: "u2", name: "B", pane: "p1", at: now)
        users.note(device: "u3", name: "C", pane: "p2", at: now)
        users.forget(device: "u1")
        XCTAssertEqual(users.names(pane: "p1", now: now), ["B"])
        users.keep(running: ["u3"])
        XCTAssertNil(users.names(pane: "p1", now: now))
        XCTAssertEqual(users.names(pane: "p2", now: now), ["C"])
        XCTAssertNil(users.names(pane: "p2", now: now.addingTimeInterval(DeviceUsers.keepFor)))
        users.forget(pane: "p2")
        XCTAssertTrue(users.uses.isEmpty)
    }
}
