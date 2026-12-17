import XCTest
@testable import CmdsCore

final class FlutterRunTests: XCTestCase {
    let tool = ["/f/bin/cache/dart-sdk/bin/dart", "--packages=/f/packages/flutter_tools/.dart_tool/package_config.json",
                "/f/bin/cache/flutter_tools.snapshot"]

    func testReadsRunAndItsDevice() {
        XCTAssertEqual(FlutterRun.parse(tool + ["run", "-d", "emulator-5554"]), FlutterRun(device: "emulator-5554"))
        XCTAssertEqual(FlutterRun.parse(tool + ["-v", "run", "--device-id=ABC"]), FlutterRun(device: "ABC"))
        XCTAssertEqual(FlutterRun.parse(tool + ["run", "-dXYZ", "--flavor", "dev"]), FlutterRun(device: "XYZ"))
        XCTAssertEqual(FlutterRun.parse(tool + ["attach"]), FlutterRun(device: nil))
        XCTAssertEqual(FlutterRun.parse(tool + ["run", "--", "-d", "x"]), FlutterRun(device: nil))
        XCTAssertEqual(FlutterRun.parse(tool + ["-d", "emulator-5554", "run"]), FlutterRun(device: "emulator-5554"))
        XCTAssertEqual(FlutterRun.parse(tool + ["--local-engine", "host_debug", "attach"]), FlutterRun(device: nil))
    }

    func testOtherCommandsAndProgramsAreNot() {
        XCTAssertNil(FlutterRun.parse(tool + ["build", "apk"]))
        XCTAssertNil(FlutterRun.parse(tool))
        XCTAssertNil(FlutterRun.parse(["/usr/bin/vim", "run"]))
        XCTAssertNil(FlutterRun.parse(["/x/flutter_tools.snapshot.txt", "run"]))
    }

    func testPicksTheRunForTheDevice() {
        let pixel = DeviceInfo(id: "avd:Pixel_9", platform: .android, name: "Pixel 9", state: .booted, serial: "emulator-5554")
        let phone = DeviceInfo(id: "UDID-1", platform: .ios, name: "iPhone 17", state: .booted)
        XCTAssertTrue(FlutterRun(device: "EMULATOR-5554").targets(pixel))
        XCTAssertTrue(FlutterRun(device: "Pixel_9").targets(pixel))
        XCTAssertTrue(FlutterRun(device: "iphone 17").targets(phone))
        XCTAssertFalse(FlutterRun(device: nil).targets(phone))

        let runs: [(String, FlutterRun)] = [("a", FlutterRun(device: "emulator-5554")), ("b", FlutterRun(device: nil))]
        XCTAssertEqual(FlutterRun.pick(for: pixel, among: runs), "a")
        XCTAssertEqual(FlutterRun.pick(for: phone, among: runs), "b")
        XCTAssertNil(FlutterRun.pick(for: phone, among: runs + [("c", FlutterRun(device: nil))]))
        XCTAssertNil(FlutterRun.pick(for: pixel, among: runs + [("c", FlutterRun(device: "Pixel 9"))]))
        XCTAssertNil(FlutterRun.pick(for: phone, among: [(String, FlutterRun)]()))
    }
}
