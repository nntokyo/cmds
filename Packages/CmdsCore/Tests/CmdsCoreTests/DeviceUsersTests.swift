import CmdsCore
import XCTest

final class DeviceUsersTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func device(_ id: String, _ name: String, _ state: DeviceInfo.State = .booted) -> DeviceInfo {
        DeviceInfo(id: id, platform: id.hasPrefix("avd:") ? .android : .ios, name: name, state: state)
    }

    /// The last pane to use a device has it; the earlier one no longer does.
    func testLastUserHasTheDevice() {
        var users = DeviceUsers()
        users.note(device("u1", "iPhone 17"), pane: "p1", at: now)
        users.note(device("avd:Pixel", "Pixel"), pane: "p1", at: now)
        XCTAssertEqual(users.names(pane: "p1", now: now), ["Pixel", "iPhone 17"])
        users.note(device("u1", "iPhone 17"), pane: "p2", at: now)
        XCTAssertEqual(users.names(pane: "p1", now: now), ["Pixel"])
        XCTAssertEqual(users.names(pane: "p2", now: now), ["iPhone 17"])
        XCTAssertNil(users.names(pane: "p3", now: now))
    }

    /// Shut down, closed pane or unused for long: gone.
    func testDevicesLeave() {
        var users = DeviceUsers()
        users.note(device("u1", "A"), pane: "p1", at: now)
        users.note(device("u2", "B"), pane: "p1", at: now)
        users.note(device("u3", "C"), pane: "p2", at: now)
        users.forget(device: "u1")
        XCTAssertEqual(users.names(pane: "p1", now: now), ["B"])
        XCTAssertNil(users.names(pane: "p2", now: now.addingTimeInterval(DeviceUsers.keepFor)))
        users.forget(pane: "p2")
        XCTAssertEqual(Set(users.uses.keys), ["u2"])
    }

    /// A listing frees a stopped device only when its platform's tools answered and it was not used meanwhile.
    func testListingFreesOnlyWhatItKnowsStopped() {
        var users = DeviceUsers()
        users.note(device("u1", "iPhone"), pane: "p1", at: now)
        users.note(device("avd:Pixel", "Pixel"), pane: "p1", at: now)
        let listing = [device("u1", "iPhone", .shutdown), device("avd:Pixel", "Pixel", .shutdown)]
        // adb did not answer: the emulator stays; simctl did: the simulator goes.
        users.apply(listing: listing, answered: [.ios], startedAt: now.addingTimeInterval(1))
        XCTAssertEqual(users.names(pane: "p1", now: now), ["Pixel"])
        // A use after the listing started (a boot that just finished) stays.
        users.note(device("avd:Pixel", "Pixel"), pane: "p1", at: now.addingTimeInterval(5))
        users.apply(listing: listing, answered: [.ios, .android], startedAt: now.addingTimeInterval(2))
        XCTAssertEqual(users.names(pane: "p1", now: now.addingTimeInterval(5)), ["Pixel"])
        users.apply(listing: listing, answered: [.ios, .android], startedAt: now.addingTimeInterval(6))
        XCTAssertNil(users.names(pane: "p1", now: now.addingTimeInterval(6)))
        // Running devices stay.
        users.note(device("u1", "iPhone"), pane: "p1", at: now)
        users.apply(listing: [device("u1", "iPhone", .booting)], answered: [.ios, .android], startedAt: now.addingTimeInterval(9))
        XCTAssertEqual(users.names(pane: "p1", now: now), ["iPhone"])
    }
}
