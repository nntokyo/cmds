import XCTest
@testable import CmdsCore

/// Simulators and emulators only; physical devices never come through (#861).
final class DeviceListTests: XCTestCase {
    func testSimctl() throws {
        let json = """
        {"devices": {
          "com.apple.CoreSimulator.SimRuntime.iOS-18-6": [
            {"udid": "B", "name": "iPhone 16 Pro", "state": "Shutdown", "isAvailable": true},
            {"udid": "C", "name": "iPad Air", "state": "Booted", "isAvailable": true},
            {"udid": "X", "name": "Gone", "state": "Shutdown", "isAvailable": false}
          ],
          "com.apple.CoreSimulator.SimRuntime.iOS-26-4": [
            {"udid": "A", "name": "iPhone 17 Pro", "state": "Booting", "isAvailable": true}
          ],
          "com.apple.CoreSimulator.SimRuntime.watchOS-11-0": [
            {"udid": "W", "name": "Apple Watch", "state": "Shutdown", "isAvailable": true}
          ],
          "com.apple.CoreSimulator.SimRuntime.iOS-15-2": []
        }}
        """
        let devices = DeviceList.parseSimctl(json: Data(json.utf8))
        XCTAssertEqual(devices.map(\.id), ["A", "C", "B"], "newest runtime first, then by name; unavailable and watchOS left out")
        XCTAssertEqual(devices[0].runtime, "iOS 26.4")
        XCTAssertEqual(devices[0].state, .booting)
        XCTAssertEqual(devices[1].state, .booted)
        XCTAssertEqual(DeviceList.parseSimctl(json: Data("not json".utf8)), [])
    }

    func testADBDropsPhones() {
        let text = """
        List of devices attached
        emulator-5554          device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:1
        R58M12ABCDE            device usb:1-1 product:beyond1 model:SM_G973F device:beyond1 transport_id:2
        adb-R58M12ABCDE-x._adb-tls-connect._tcp device product:beyond1 model:SM_G973F transport_id:3
        192.168.1.20:5555      device product:x model:Pixel_7 transport_id:4
        emulator-5556          offline transport_id:5
        emulator-5557          device transport_id:6
        emulator-5558          unauthorized transport_id:7
        emulator-6000          device transport_id:8
        """
        XCTAssertEqual(DeviceList.parseADB(text), ["emulator-5554"])
        XCTAssertFalse(DeviceList.isEmulatorSerial("emulator-05554"))
        XCTAssertFalse(DeviceList.isEmulatorSerial("emulator-"))
    }

    func testAVDs() {
        let avds = DeviceList.parseAVDs("INFO    | Storing crashdata in: /tmp\nPixel_9_Pro_XL_API_35\nSmall_API_35\n\n")
        XCTAssertEqual(avds, ["Pixel_9_Pro_XL_API_35", "Small_API_35"])
        let devices = DeviceList.androidDevices(avds: avds, running: ["emulator-5554": "Small_API_35", "emulator-5556": "Other_SDK"])
        XCTAssertEqual(devices.map(\.id), ["avd:Pixel_9_Pro_XL_API_35", "avd:Small_API_35"], "an emulator of an unknown AVD is left out")
        XCTAssertEqual(devices[0].name, "Pixel 9 Pro XL API 35")
        XCTAssertEqual(devices[0].runtime, "API 35")
        XCTAssertEqual(devices[0].state, .shutdown)
        XCTAssertEqual(devices[1].serial, "emulator-5554")
        XCTAssertEqual(devices[1].state, .booted)
        XCTAssertEqual(DeviceList.parseAVDName("Small_API_35\nOK\n"), "Small_API_35")
    }

    /// #914: the API level comes from the AVD's .ini when it names one, else from the name.
    func testAVDTarget() {
        XCTAssertEqual(DeviceList.avdTarget(ini: "avd.ini.encoding=UTF-8\npath=/x/test.avd\ntarget=android-35\n"), "API 35")
        XCTAssertEqual(DeviceList.avdTarget(ini: "target = android-37.0\r\n"), "API 37.0")
        XCTAssertEqual(DeviceList.avdTarget(ini: "target=Google Inc.:Google APIs:24\n"), "API 24")
        XCTAssertNil(DeviceList.avdTarget(ini: "target=android-Baklava\n"), "a preview name is not a level")
        XCTAssertNil(DeviceList.avdTarget(ini: "path=/x\n"))
        XCTAssertNil(DeviceList.avdTarget(ini: "mytarget=android-35\n"))
        let devices = DeviceList.androidDevices(avds: ["test", "Small_API_35", "Pixel_API_34"], running: [:],
                                                apiLevels: ["test": "API 36", "Pixel_API_34": "API 35"])
        XCTAssertEqual(devices.map(\.runtime), ["API 36", "API 35", "API 35"], "the .ini wins over the name")
    }

    func testAVDHomes() {
        XCTAssertEqual(DeviceList.avdHomes(environment: [:], home: "/Users/u"), ["/Users/u/.android/avd"])
        XCTAssertEqual(DeviceList.avdHomes(environment: ["ANDROID_AVD_HOME": "/a", "ANDROID_USER_HOME": "/b",
                                                         "ANDROID_SDK_HOME": "/c", "ANDROID_HOME": "/d"], home: "/Users/u"),
                       ["/a", "/c/.android/avd", "/c/avd", "/b/avd", "/Users/u/.android/avd"])
        XCTAssertEqual(DeviceList.avdHomes(environment: ["ANDROID_PREFS_ROOT": "/p", "ANDROID_EMULATOR_HOME": "/e"], home: "/h"),
                       ["/p/.android/avd", "/p/avd", "/e/avd", "/h/.android/avd"])
        XCTAssertEqual(DeviceList.avdHomes(environment: ["ANDROID_AVD_HOME": "/Users/u/.android/avd"], home: "/Users/u"),
                       ["/Users/u/.android/avd"])
        XCTAssertTrue(DeviceList.isPlainAVDName("Pixel_9.1-test"))
        XCTAssertFalse(DeviceList.isPlainAVDName(".."))
        XCTAssertFalse(DeviceList.isPlainAVDName("../x"))
        XCTAssertFalse(DeviceList.isPlainAVDName(""))
    }

    func testResolve() {
        let devices = [DeviceInfo(id: "A", platform: .ios, name: "iPhone 17 Pro", state: .shutdown),
                       DeviceInfo(id: "B", platform: .ios, name: "iPhone 17 Pro Max", state: .shutdown),
                       DeviceInfo(id: "avd:Small_API_35", platform: .android, name: "Small API 35", state: .shutdown)]
        XCTAssertEqual(DeviceList.resolve("a", in: devices), .one(devices[0]))
        XCTAssertEqual(DeviceList.resolve("iphone 17 pro", in: devices), .one(devices[0]), "an exact name beats a prefix")
        XCTAssertEqual(DeviceList.resolve("iPhone", in: devices), .several(Array(devices[0...1])))
        XCTAssertEqual(DeviceList.resolve("small_api_35", in: devices), .one(devices[2]), "the AVD name works too")
        XCTAssertEqual(DeviceList.resolve("Pixel", in: devices), .none)
    }

    func testInputChecks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("devicelist-\(UUID().uuidString)")
        let app = folder.appendingPathComponent("Runner.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let apk = folder.appendingPathComponent("app-debug.apk")
        try Data().write(to: apk)
        let link = folder.appendingPathComponent("link.apk")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertNoThrow(try DeviceInput.appPath(app.path, platform: .ios).get())
        XCTAssertNoThrow(try DeviceInput.appPath(apk.path, platform: .android).get())
        XCTAssertThrowsError(try DeviceInput.appPath(apk.path, platform: .ios).get())
        XCTAssertThrowsError(try DeviceInput.appPath(link.path, platform: .android).get(), "a link is checked as what it points to")
        XCTAssertEqual(DeviceInput.appPath(folder.appendingPathComponent("none.apk").path, platform: .android),
                       .failure(.noSuchFile(folder.appendingPathComponent("none.apk").path)))

        XCTAssertNoThrow(try DeviceInput.openURL("https://example.com/a?b=1").get())
        XCTAssertNoThrow(try DeviceInput.openURL("myapp://open/item/3").get())
        XCTAssertEqual(DeviceInput.openURL("file:///etc/passwd"), .failure(.schemeNotAllowed("file")))
        XCTAssertEqual(DeviceInput.openURL("JavaScript:alert(1)"), .failure(.schemeNotAllowed("javascript")))
        XCTAssertThrowsError(try DeviceInput.openURL("no scheme").get())

        XCTAssertTrue(DeviceInput.isAppIdentifier("com.example.mini_game"))
        XCTAssertFalse(DeviceInput.isAppIdentifier("--user 0"))
        XCTAssertFalse(DeviceInput.isAppIdentifier("a;b"))
    }

    /// Ports in use include emulators still starting; none of them is talked to (review of #861).
    func testEmulatorSerialsAnyState() {
        let text = "List of devices attached\nemulator-5554\toffline\nemulator-5556\tdevice\nR58M\tdevice\nemulator-5558\tunauthorized\n"
        XCTAssertEqual(DeviceList.emulatorSerials(text), ["emulator-5554", "emulator-5556", "emulator-5558"])
        XCTAssertEqual(DeviceList.parseADB(text), ["emulator-5556"])
    }
}
