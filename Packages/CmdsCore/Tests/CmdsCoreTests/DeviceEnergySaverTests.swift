@testable import CmdsCore
import Foundation
import XCTest

/// Energy saver for devices cmds starts (#1097).
final class DeviceEnergySaverTests: XCTestCase {
    func testEmulatorArgumentsCapMemoryCoresAudioAndCameras() {
        let args = DeviceInput.energySaverEmulatorArguments(avdMemoryMB: 4096)
        XCTAssertEqual(args.firstIndex(of: "-memory").map { args[$0 + 1] }, "2048")
        XCTAssertEqual(args.firstIndex(of: "-cores").map { args[$0 + 1] }, "2")
        XCTAssertTrue(args.contains("-no-audio"))
        XCTAssertEqual(args.firstIndex(of: "-camera-back").map { args[$0 + 1] }, "none")
        XCTAssertEqual(args.firstIndex(of: "-camera-front").map { args[$0 + 1] }, "none")
        XCTAssertLessThan(DeviceInput.memoryNeeded(.android, energySaver: true), DeviceInput.memoryNeeded(.android))
        let small = DeviceInput.energySaverEmulatorArguments(avdMemoryMB: 1536)
        XCTAssertEqual(small.firstIndex(of: "-memory").map { small[$0 + 1] }, "1536", "never more than the AVD's own")
    }

    func testAVDMemoryFromConfig() {
        XCTAssertEqual(DeviceInput.avdMemoryMB(configINI: "a=1\nhw.ramSize=2048\n"), 2048)
        XCTAssertEqual(DeviceInput.avdMemoryMB(configINI: "hw.ramSize = 1536M"), 1536)
        XCTAssertEqual(DeviceInput.avdMemoryMB(configINI: "hw.ramSize=4G"), 4096)
        XCTAssertNil(DeviceInput.avdMemoryMB(configINI: "hw.cpu.ncore=4"))
    }

    func testOnlyUnshownDevicesIdleLongEnoughAreShutDown() {
        let now = Date(timeIntervalSince1970: 100_000)
        let idle = DeviceInput.energySaverIdleShutdown
        let ids = ["avd:Pixel", "UDID-1", "UDID-2", "UDID-3"]
        let lastUse: [String: Date] = [
            "avd:Pixel": now.addingTimeInterval(-idle - 1),  // idle: shut down
            "UDID-1": now.addingTimeInterval(-idle + 60),   // used a minute short of it
            "UDID-2": now.addingTimeInterval(-idle * 2),    // idle but shown in a live view
        ]
        let since = now.addingTimeInterval(-idle * 3)       // UDID-3: never used since it was seen
        XCTAssertEqual(DeviceInput.idleDevices(started: ids, shown: ["UDID-2"], lastUse: lastUse, since: since, now: now),
                       ["avd:Pixel", "UDID-3"])
        XCTAssertEqual(DeviceInput.idleDevices(started: ids, shown: [], lastUse: lastUse, since: now, now: now),
                       ["avd:Pixel", "UDID-2"], "a device first seen now waits its full time")
    }
}
